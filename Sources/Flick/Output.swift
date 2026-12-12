import Foundation

/// Output files go next to the original with a suffix, and never overwrite anything (SPEC §4).
enum Output {
    private static let lock = NSLock()
    private static var reserved = Set<String>()

    /// "Pitch" + "" + "pdf" → Pitch.pdf, then Pitch-2.pdf, Pitch-3.pdf … for the first name that's free.
    static func name(base: String, ext: String, attempt: Int) -> String {
        let stem = attempt <= 1 ? base : "\(base)-\(attempt)"
        return ext.isEmpty ? stem : "\(stem).\(ext)"
    }

    /// Picks a free name and holds it until `release`, so parallel jobs can't choose the same file.
    static func reserve(in dir: URL, base: String, ext: String) -> URL {
        lock.lock()
        defer { lock.unlock() }
        var attempt = 1
        while true {
            let url = dir.appendingPathComponent(name(base: base, ext: ext, attempt: attempt))
            if !reserved.contains(url.path) && !FileManager.default.fileExists(atPath: url.path) {
                reserved.insert(url.path)
                return url
            }
            attempt += 1
        }
    }

    static func release(_ url: URL) {
        lock.lock()
        reserved.remove(url.path)
        lock.unlock()
    }

    static func selfTest() {
        precondition(name(base: "Pitch", ext: "pdf", attempt: 1) == "Pitch.pdf")
        precondition(name(base: "Shot_email", ext: "jpg", attempt: 3) == "Shot_email-3.jpg")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("flick-selftest-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        FileManager.default.createFile(atPath: dir.appendingPathComponent("A.pdf").path, contents: Data())
        let first = reserve(in: dir, base: "A", ext: "pdf")
        let second = reserve(in: dir, base: "A", ext: "pdf")
        precondition(first.lastPathComponent == "A-2.pdf", "existing file is skipped")
        precondition(second.lastPathComponent == "A-3.pdf", "reserved name is skipped")
        release(first); release(second)
        print("Output self-test passed")
    }
}
