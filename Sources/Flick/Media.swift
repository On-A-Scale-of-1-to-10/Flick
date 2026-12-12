import Foundation

/// Locating ffmpeg and reading media properties.
enum Tools {
    /// The bundled binary first (SPEC §1), then Homebrew, so dev builds and `--run` work without one.
    static func find(_ name: String) throws -> URL {
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("bin/\(name)"),
            URL(fileURLWithPath: "/opt/homebrew/bin/\(name)"),
            URL(fileURLWithPath: "/usr/local/bin/\(name)"),
            URL(fileURLWithPath: "/usr/bin/\(name)"),
        ].compactMap { $0 }
        guard let url = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw FlickError("\(name) isn't installed")
        }
        return url
    }
}

struct MediaInfo {
    var width = 0, height = 0
    var fps = 0.0
    var duration = 0.0
    var audioChannels = 0
    var sampleRate = 48000
    var hasVideo: Bool { width > 0 }

    static func probe(_ url: URL, ctx: JobContext) throws -> MediaInfo {
        let json = try ctx.run(try Tools.find("ffprobe"), ["-v", "error", "-print_format", "json", "-show_streams", "-show_format", url.path])
        guard let root = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            throw FlickError("couldn't read \(url.lastPathComponent)")
        }
        var info = MediaInfo()
        info.duration = Double((root["format"] as? [String: Any])?["duration"] as? String ?? "") ?? 0
        for stream in root["streams"] as? [[String: Any]] ?? [] {
            switch stream["codec_type"] as? String {
            case "video" where info.width == 0 && (stream["disposition"] as? [String: Any])?["attached_pic"] as? Int != 1:
                info.width = stream["width"] as? Int ?? 0
                info.height = stream["height"] as? Int ?? 0
                info.fps = rate(stream["avg_frame_rate"] as? String) ?? rate(stream["r_frame_rate"] as? String) ?? 0
            case "audio" where info.audioChannels == 0:
                info.audioChannels = stream["channels"] as? Int ?? 2
                info.sampleRate = Int(stream["sample_rate"] as? String ?? "") ?? 48000
            default:
                break
            }
        }
        return info
    }

    /// "30000/1001" → 29.97
    private static func rate(_ s: String?) -> Double? {
        guard let parts = s?.split(separator: "/"), parts.count == 2, let n = Double(parts[0]), let d = Double(parts[1]), d > 0, n > 0 else { return nil }
        return n / d
    }

    /// YouTube's recommended SDR upload bitrate in kbps (SPEC §5), by the picture's short side and frame rate.
    static func youtubeKbps(shortSide: Int, fps: Double) -> Int {
        let high = fps > 31
        switch shortSide {
        case 1441...: return high ? 68000 : 45000
        case 1081...: return high ? 24000 : 16000
        case 721...: return high ? 12000 : 8000
        default: return high ? 7500 : 5000
        }
    }

    var shortSide: Int { min(width, height) }

    /// Values for the `{…}` placeholders in custom actions (SPEC §6).
    var placeholders: [String: String] {
        let yt = Self.youtubeKbps(shortSide: shortSide, fps: fps)
        let yt1080 = Self.youtubeKbps(shortSide: min(shortSide, 1080), fps: fps)
        return [
            "width": String(width), "height": String(height),
            "fps": String(format: "%.3f", fps), "duration": String(format: "%.3f", duration),
            "half_duration": String(format: "%.3f", duration / 2),
            "youtube_kbps": String(yt), "youtube_hw_kbps": String(yt * 3 / 2),
            "youtube_1080_kbps": String(yt1080), "youtube_1080_hw_kbps": String(yt1080 * 3 / 2),
            "audio_kbps": audioChannels > 2 ? "512" : "384",
            "sample_rate": String(sampleRate),
        ]
    }

    static func selfTest() {
        precondition(youtubeKbps(shortSide: 2160, fps: 25) == 45000)
        precondition(youtubeKbps(shortSide: 2160, fps: 59.94) == 68000)
        precondition(youtubeKbps(shortSide: 1080, fps: 29.97) == 8000)
        precondition(youtubeKbps(shortSide: 1080, fps: 50) == 12000)
        precondition(youtubeKbps(shortSide: 1440, fps: 24) == 16000)
        precondition(youtubeKbps(shortSide: 720, fps: 60) == 7500)
        precondition(rate("30000/1001").map { abs($0 - 29.97) < 0.01 } == true)
        print("MediaInfo self-test passed")
    }
}

extension JobContext {
    /// Runs ffmpeg with progress reporting. `span` is the share of the job this run covers (for multi-pass).
    func ffmpeg(_ arguments: [String], duration: Double, span: ClosedRange<Double> = 0...1) throws {
        let args = ["-hide_banner", "-nostdin", "-y", "-progress", "pipe:1", "-nostats"] + arguments
        do {
            try run(try Tools.find("ffmpeg"), args) { [weak self] line in
                guard duration > 0, line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)) else { return }
                self?.progress(span.lowerBound + (span.upperBound - span.lowerBound) * min(us / 1_000_000 / duration, 1))
            }
        } catch let error as FlickError {
            // Turn ffmpeg's commonest complaint into plain language.
            if lastStderr.contains("matches no streams") || lastStderr.contains("for option 'map'") {
                let audio = lastStderr.contains("'0:a")
                throw FlickError("there's no \(audio ? "audio" : "video") in this file")
            }
            throw error
        }
    }
}
