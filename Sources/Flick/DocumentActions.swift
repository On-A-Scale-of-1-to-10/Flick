import AppKit

/// Documents → PDF by driving Keynote or Pages over Apple Events (SPEC §5). The app is launched hidden and never
/// activated; only documents Flick opened are closed, and the app is quit only if Flick launched it.
enum DocumentActions {
    static let toPDF = Action(id: "document.pdf", title: "PDF", symbol: "doc.richtext",
                              preview: "→ PDF via Keynote or Pages", queue: .document, perform: export)

    static let timeout: TimeInterval = 180

    struct App {
        let name: String, bundleID: String
    }

    static func app(for url: URL) -> App {
        ["key", "pptx", "ppt"].contains(url.pathExtension.lowercased())
            ? App(name: "Keynote", bundleID: "com.apple.iWork.Keynote")
            : App(name: "Pages", bundleID: "com.apple.iWork.Pages")
    }

    static func export(_ ctx: JobContext) throws {
        let input = ctx.inputs[0]
        let app = app(for: input)
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) else {
            throw FlickError("\(app.name) isn't installed")
        }
        let missing = missingFonts(in: input)
        let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).isEmpty
        if !wasRunning { try launchHidden(appURL) }
        defer { if !wasRunning { quit(app) } }

        let out = ctx.output(for: input, suffix: "", ext: "pdf")
        let script = ctx.temporary(ext: "applescript")
        try exportScript(app.name).write(to: script, atomically: true, encoding: .utf8)

        // osascript runs as a child of Flick, so the Automation prompt names Flick. A watchdog enforces the timeout,
        // which catches import/missing-font dialogs that would otherwise wait forever.
        let timedOut = ManagedFlag()
        let watchdog = DispatchWorkItem { timedOut.set(); ctx.job.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        defer { watchdog.cancel() }
        do {
            try ctx.run(URL(fileURLWithPath: "/usr/bin/osascript"), [script.path, input.path, out.path])
        } catch is CancellationError where timedOut.value {
            throw FlickError("\(app.name) didn't finish within \(Int(timeout / 60)) minutes; check for a dialog in \(app.name)")
        } catch let error as FlickError where error.message.contains("-1743") {
            throw FlickError("Flick isn't allowed to control \(app.name); allow it in System Settings → Privacy & Security → Automation")
        }
        guard FileManager.default.fileExists(atPath: out.path) else { throw FlickError("\(app.name) didn't write the PDF") }
        if !missing.isEmpty {
            ctx.warn("missing font\(missing.count == 1 ? "" : "s"): \(missing.joined(separator: ", "))")
        }
    }

    /// Exports `item 1 of argv` to `item 2`. Remembers whether the document was already open so the user's
    /// windows are left alone.
    static func exportScript(_ appName: String) -> String {
        """
        on run argv
            set inFile to POSIX file (item 1 of argv) as alias
            set outFile to POSIX file (item 2 of argv)
            tell application "\(appName)"
                set wasOpen to false
                repeat with d in documents
                    try
                        if POSIX path of ((file of d) as alias) is (POSIX path of inFile) then set wasOpen to true
                    end try
                end repeat
                set theDoc to open inFile
                with timeout of \(Int(timeout)) seconds
                    export theDoc to outFile as PDF
                end timeout
                if not wasOpen then close theDoc saving no
            end tell
        end run
        """
    }

    static func launchHidden(_ appURL: URL) throws {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        config.addsToRecentItems = false
        let done = DispatchSemaphore(value: 0)
        var failure: Error?
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, error in
            failure = error
            done.signal()
        }
        done.wait()
        if let failure { throw FlickError("couldn't start \(appURL.deletingPathExtension().lastPathComponent): \(failure.localizedDescription)") }
    }

    /// Quits the app Flick launched, once no other document jobs are waiting for it.
    static func quit(_ app: App) {
        guard !JobCenter.shared.hasPending(.document, excludingRunning: true) else { return }
        NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).forEach { $0.terminate() }
    }

    // MARK: Fonts

    /// Font families a .docx/.pptx names that aren't installed. Keynote/Pages packages don't expose theirs.
    static func missingFonts(in url: URL) -> [String] {
        let ext = url.pathExtension.lowercased()
        let parts: [String]
        switch ext {
        case "docx": parts = ["word/fontTable.xml", "word/document.xml", "word/styles.xml"]
        case "pptx": parts = ["ppt/theme/*.xml", "ppt/slides/*.xml", "ppt/slideMasters/*.xml", "ppt/slideLayouts/*.xml"]
        default: return []
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-p", url.path] + parts
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let xml = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        // Theme references ("+mj-lt") aren't fonts; the theme file names the real ones.
        let pattern = ext == "docx" ? #"(?:w:font w:name|w:ascii|w:hAnsi)="([^"+][^"]*)""# : #"typeface="([^"+][^"]*)""#
        let regex = try! NSRegularExpression(pattern: pattern)
        let names = Set(regex.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)).compactMap {
            Range($0.range(at: 1), in: xml).map { String(xml[$0]) }
        })
        return missing(names)
    }

    static func selfTest() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("flick-fonts-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir.appendingPathComponent("word"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try! #"<w:document><w:r><w:rPr><w:rFonts w:ascii="Gotham Bold Fake" w:hAnsi="Helvetica"/></w:rPr></w:r></w:document>"#
            .write(to: dir.appendingPathComponent("word/document.xml"), atomically: true, encoding: .utf8)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = dir
        zip.arguments = ["-q", "-r", "t.docx", "word"]
        try! zip.run()
        zip.waitUntilExit()
        let found = missingFonts(in: dir.appendingPathComponent("t.docx"))
        precondition(found == ["Gotham Bold Fake"], "found \(found)")
        print("Missing-font self-test passed")
    }

    static func missing(_ names: Set<String>) -> [String] {
        let installed = Set(NSFontManager.shared.availableFontFamilies.map { $0.lowercased() })
            .union(NSFontManager.shared.availableFonts.map { $0.lowercased() })
        // Office's symbol/legacy fonts that every Office file lists but rarely uses.
        let ignored: Set<String> = ["symbol", "wingdings", "ms mincho", "ms gothic", "simsun", "mangal", ""]
        return names.filter { !installed.contains($0.lowercased()) && !ignored.contains($0.lowercased()) }.sorted()
    }
}

/// A thread-safe one-way flag.
final class ManagedFlag {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
}
