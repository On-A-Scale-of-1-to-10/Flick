import AppKit

/// Video/audio actions that need logic beyond one JSON command (SPEC §5): compress to a size, and loudness.
enum MediaActions {
    static let deinterlace = "bwdif=mode=send_frame:deint=interlaced"
    /// Tags set inside the filter chain: codec-level -color_* options get overridden by the frames' own (unknown) tags.
    static let bt709 = "setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709"

    // MARK: Compress to size

    static func compress(megabytes: Int) -> Action {
        Action(id: "video.compress.\(megabytes)", title: "\(megabytes) MB", symbol: "arrow.down.circle",
               preview: "→ under \(megabytes) MB (2-pass)", queue: .serial, perform: { try compress($0, megabytes: megabytes) })
    }

    /// Asks for a size, then queues the compress job.
    static let compressCustom = Action(id: "video.compress.custom", title: "Custom…", symbol: "slider.horizontal.3",
                                       preview: "Choose a size", queue: .serial, immediate: { files in
        guard let mb = Prompt.number(title: "Compress to what size?", detail: "Target size in MB", initial: 50) else { return }
        JobCenter.shared.submit(compress(megabytes: mb), files: files)
    })

    /// Video bitrate for a target file size, leaving 4% for the container. Returns nil when it can't fit.
    static func budget(megabytes: Int, duration: Double, hasAudio: Bool) -> (video: Int, audio: Int)? {
        guard duration > 0 else { return nil }
        let total = Double(megabytes) * 8_000 * 0.96 / duration  // kbps; 1 MB = 1,000,000 bytes
        let audio = !hasAudio ? 0 : total > 1500 ? 128 : total > 400 ? 96 : 64
        let video = Int(total) - audio
        return video >= 150 ? (video, audio) : nil
    }

    /// Lower bitrates get a smaller picture so they don't turn to mush.
    static func maxShortSide(videoKbps: Int) -> Int {
        videoKbps >= 4000 ? 1080 : videoKbps >= 1800 ? 720 : videoKbps >= 800 ? 540 : 360
    }

    static func compress(_ ctx: JobContext, megabytes: Int) throws {
        let input = ctx.inputs[0]
        let info = try MediaInfo.probe(input, ctx: ctx)
        guard info.hasVideo else { throw FlickError("\(input.lastPathComponent) has no video") }
        guard let (video, audio) = budget(megabytes: megabytes, duration: info.duration, hasAudio: info.audioChannels > 0) else {
            throw FlickError("\(input.lastPathComponent) is too long to fit in \(megabytes) MB")
        }
        let side = maxShortSide(videoKbps: video)
        let fit = "scale='if(gt(iw,ih),-2,min(\(side),iw))':'if(gt(iw,ih),min(\(side),ih),-2)':flags=lanczos"
        let passlog = ctx.temporary(ext: "log").deletingPathExtension().path
        let common = ["-map", "0:v:0", "-vf", "\(deinterlace),\(fit),format=yuv420p,\(bt709)", "-c:v", "libx264", "-preset", "medium",
                      "-profile:v", "high", "-b:v", "\(video)k", "-passlogfile", passlog,
                      "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709"]
        try ctx.ffmpeg(["-i", input.path] + common + ["-pass", "1", "-an", "-f", "mp4", "/dev/null"], duration: info.duration, span: 0...0.5)
        let out = ctx.output(for: input, suffix: "_\(megabytes)MB", ext: "mp4")
        let audioArgs = audio > 0 ? ["-map", "0:a:0", "-c:a", "aac", "-b:a", "\(audio)k", "-ar", "48000"] : []
        try ctx.ffmpeg(["-i", input.path] + common + ["-pass", "2"] + audioArgs + ["-movflags", "+faststart", out.path],
                       duration: info.duration, span: 0.5...1)
    }

    // MARK: Loudness

    static func loudness(_ lufs: Int, title: String) -> Action {
        Action(id: "audio.loudness.\(abs(lufs))", title: title, symbol: "speaker.wave.2",
               preview: "→ \(lufs) LUFS, −1 dBTP (two-pass)", queue: .serial, perform: { try normalize($0, lufs: lufs) })
    }

    /// Two-pass ffmpeg loudnorm: measure, then apply a linear gain to hit the target.
    static func normalize(_ ctx: JobContext, lufs: Int) throws {
        let input = ctx.inputs[0]
        let info = try MediaInfo.probe(input, ctx: ctx)
        guard info.audioChannels > 0 else { throw FlickError("\(input.lastPathComponent) has no audio") }
        let target = "I=\(lufs):TP=-1.0:LRA=20"
        try ctx.ffmpeg(["-i", input.path, "-map", "0:a:0", "-af", "loudnorm=\(target):print_format=json", "-f", "null", "-"],
                       duration: info.duration, span: 0...0.5)
        let m = try measurement(ctx.lastStderr)
        let apply = "loudnorm=\(target):measured_I=\(m["input_i"]!):measured_TP=\(m["input_tp"]!):measured_LRA=\(m["input_lra"]!)"
            + ":measured_thresh=\(m["input_thresh"]!):offset=\(m["target_offset"]!):linear=true"

        // Same format out as in; lossy sources are re-encoded at a high bitrate.
        let ext = input.pathExtension.lowercased()
        let codecs: [String: [String]] = [
            "wav": ["-c:a", "pcm_s24le"], "aif": ["-c:a", "pcm_s24be"], "aiff": ["-c:a", "pcm_s24be"], "flac": ["-c:a", "flac"],
            "mp3": ["-c:a", "libmp3lame", "-b:a", "320k"], "m4a": ["-c:a", "aac", "-b:a", "256k"], "aac": ["-c:a", "aac", "-b:a", "256k"],
        ]
        let outExt = codecs[ext] != nil ? ext : "wav"
        let out = ctx.output(for: input, suffix: "_\(lufs)LUFS", ext: outExt)
        try ctx.ffmpeg(["-i", input.path, "-map", "0:a:0", "-af", apply, "-ar", String(info.sampleRate)]
                       + (codecs[outExt] ?? ["-c:a", "pcm_s24le"]) + [out.path], duration: info.duration, span: 0.5...1)
    }

    /// The JSON block loudnorm prints at the end of its first pass.
    static func measurement(_ stderr: String) throws -> [String: String] {
        guard let start = stderr.range(of: "{", options: .backwards),
              let end = stderr.range(of: "}", options: .backwards), start.lowerBound < end.lowerBound,
              let json = try? JSONSerialization.jsonObject(with: Data(stderr[start.lowerBound...end.lowerBound].utf8)) as? [String: String],
              ["input_i", "input_tp", "input_lra", "input_thresh", "target_offset"].allSatisfy({ json[$0] != nil })
        else { throw FlickError("couldn't measure the loudness") }
        if json["input_i"] == "-inf" { throw FlickError("the audio is silent") }
        return json
    }

    static func selfTest() {
        let b = budget(megabytes: 25, duration: 60, hasAudio: true)!
        precondition(b.audio == 128 && b.video == 3072, "25 MB over a minute")
        precondition(budget(megabytes: 25, duration: 3 * 3600, hasAudio: true) == nil, "three hours can't fit in 25 MB")
        precondition(maxShortSide(videoKbps: 3072) == 720)
        let sample = "junk\n[Parsed_loudnorm_0 @ 0x1]\n{\n\t\"input_i\" : \"-20.5\",\n\t\"input_tp\" : \"-3.1\",\n\t\"input_lra\" : \"5.0\",\n\t\"input_thresh\" : \"-31.0\",\n\t\"output_i\" : \"-14.0\",\n\t\"target_offset\" : \"0.2\"\n}\n"
        precondition((try? measurement(sample))?["input_i"] == "-20.5")
        print("MediaActions self-test passed")
    }
}

/// Small modal questions for the actions that need a value first.
enum Prompt {
    static func number(title: String, detail: String, initial: Int) -> Int? {
        guard let text = text(title: title, detail: detail, initial: String(initial)), let n = Int(text), n > 0 else { return nil }
        return n
    }

    static func text(title: String, detail: String, initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)  // a question needs focus; this is the one place Flick takes it
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue.trimmingCharacters(in: .whitespaces) : nil
    }
}
