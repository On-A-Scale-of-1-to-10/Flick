import Foundation
import UniformTypeIdentifiers
import os

/// JSON actions (SPEC §6): the built-in video/audio presets bundled from the repo's `presets/` folder, plus the
/// user's own in ~/Library/Application Support/Flick/Actions, which is watched for changes.
struct CustomAction: Decodable {
    var id = ""
    let name: String
    let icon: String
    let types: [String]
    let ring: String
    var position: String?
    var queue: QueueClass?
    var suffix: String?
    let ext: String
    var preview: String?
    /// One command, or several run in order (multi-pass): each is an executable plus its arguments, never a shell string.
    let passes: [[String]]
    var builtIn = false

    private enum CodingKeys: String, CodingKey {
        case id, name, icon, types, ring, position, queue, suffix, ext, preview, command
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decode(String.self, forKey: .name)
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "gearshape"
        types = try c.decode([String].self, forKey: .types)
        ring = try c.decode(String.self, forKey: .ring)
        position = try c.decodeIfPresent(String.self, forKey: .position)
        queue = try c.decodeIfPresent(QueueClass.self, forKey: .queue)
        suffix = try c.decodeIfPresent(String.self, forKey: .suffix)
        ext = try c.decode(String.self, forKey: .ext)
        preview = try c.decodeIfPresent(String.self, forKey: .preview)
        if let many = try? c.decode([[String]].self, forKey: .command) {
            passes = many
        } else {
            passes = [try c.decode([String].self, forKey: .command)]
        }
        guard passes.allSatisfy({ !$0.isEmpty }) else {
            throw DecodingError.dataCorruptedError(forKey: .command, in: c, debugDescription: "empty command")
        }
    }

    var slicePosition: SlicePosition? {
        position.flatMap { p in SlicePosition.allCases.first { "\($0)".lowercased() == p.lowercased().replacingOccurrences(of: "-", with: "") } }
    }

    func applies(to url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        return types.contains { t in
            t.lowercased() == ext || (UTType(t).map { u in type?.conforms(to: u) ?? false } ?? false)
        }
    }

    var action: Action {
        let media = passes.contains { ["ffmpeg", "ffprobe"].contains($0[0]) }
        return Action(id: id, title: name, symbol: icon, preview: preview ?? "", queue: queue ?? (media ? .serial : .parallel),
                      isCustom: !builtIn, perform: { try run($0) })
    }

    func run(_ ctx: JobContext) throws {
        let input = ctx.inputs[0]
        let media = passes.contains { ["ffmpeg", "ffprobe"].contains($0[0]) }
        let info = media ? try MediaInfo.probe(input, ctx: ctx) : MediaInfo()
        let output = ctx.output(for: input, suffix: suffix ?? "", ext: ext)
        var values = info.placeholders
        values["input"] = input.path
        values["output"] = output.path
        values["basename"] = input.deletingPathExtension().lastPathComponent
        values["dir"] = input.deletingLastPathComponent().path
        values["ext"] = input.pathExtension
        values["passlog"] = ctx.temporary(ext: "log").deletingPathExtension().path

        for (i, pass) in passes.enumerated() {
            let args = pass.dropFirst().map { Self.substitute($0, values) }
            let span = Double(i) / Double(passes.count)...Double(i + 1) / Double(passes.count)
            if pass[0] == "ffmpeg" {
                try ctx.ffmpeg(args, duration: info.duration, span: span)
            } else {
                let exe = pass[0].hasPrefix("/") ? URL(fileURLWithPath: pass[0]) : try Tools.find(pass[0])
                try ctx.run(exe, args)
                ctx.progress(span.upperBound)
            }
        }
        guard FileManager.default.fileExists(atPath: output.path) else {
            throw FlickError("\(name) finished but made no file")
        }
    }

    /// Replaces `{name}` placeholders in one pass, so text inside a value (a file named "{output}.mov") is never
    /// expanded again. Unknown placeholders are left as they are.
    static func substitute(_ arg: String, _ values: [String: String]) -> String {
        var out = ""
        var rest = Substring(arg)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            out += rest[..<open]
            let key = String(rest[rest.index(after: open)..<close])
            out += values[key] ?? String(rest[open...close])
            rest = rest[rest.index(after: close)...]
        }
        return out + rest
    }

    static func selfTest() {
        let v = ["input": "/a/{output}.mov", "output": "/b/x.mp4", "fps": "25"]
        precondition(substitute("{input}", v) == "/a/{output}.mov", "values aren't re-expanded")
        precondition(substitute("fps={fps},{nope}", v) == "fps=25,{nope}")
        precondition(substitute("crop={width}", [:]) == "crop={width}")
        print("CustomAction self-test passed")
    }
}

final class CustomActionStore {
    static let shared = CustomActionStore()
    static let userFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Flick/Actions")

    private(set) var actions: [CustomAction] = []
    private(set) var errors: [String] = []
    private var watcher: DispatchSourceFileSystemObject?
    private let log = Logger(subsystem: "io.github.on-a-scale-of-1-to-10.flick", category: "custom")

    /// The repo's presets: in the app bundle, or next to the source when run from `.build`.
    static var builtInFolder: URL? {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("presets"),
           FileManager.default.fileExists(atPath: bundled.path) { return bundled }
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../presets").standardized
        return FileManager.default.fileExists(atPath: source.path) ? source : nil
    }

    func reload() {
        var loaded: [CustomAction] = []
        errors = []
        for (folder, builtIn) in [(Self.builtInFolder, true), (Self.userFolder, false)] {
            guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension.lowercased() == "json" {
                do {
                    var action = try JSONDecoder().decode(CustomAction.self, from: Data(contentsOf: file))
                    if action.id.isEmpty { action.id = (builtIn ? "preset." : "custom.") + file.deletingPathExtension().lastPathComponent }
                    action.builtIn = builtIn
                    loaded.removeAll { $0.id == action.id }  // a user file can replace a built-in preset of the same id
                    loaded.append(action)
                } catch {
                    errors.append("\(file.lastPathComponent): \(error.localizedDescription)")
                    log.error("bad action file \(file.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
                }
            }
        }
        actions = loaded
    }

    /// Reloads whenever the user's folder changes, so new files show up in the ring at once.
    func watch() {
        try? FileManager.default.createDirectory(at: Self.userFolder, withIntermediateDirectories: true)
        let fd = open(Self.userFolder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in self?.reload() }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }
}
