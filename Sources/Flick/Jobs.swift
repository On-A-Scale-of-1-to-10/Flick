import AppKit
import os

/// Which queue a job waits in (SPEC §4): media one at a time (hardware encoder), documents one at a time
/// (they drive Keynote/Pages), everything else in parallel.
enum QueueClass: String, Codable {
    case serial, document, parallel
}

struct Action {
    let id: String
    let title: String
    let symbol: String
    /// What the hub shows while the slice is hovered, e.g. "→ 2000 px JPEG, ~500 KB".
    var preview: String = ""
    let queue: QueueClass
    /// One job for all files together (merge, zip) instead of one per file.
    var batch = false
    var minFiles = 1
    var isCustom = false
    /// Runs at once on the main thread with the files instead of as a job (copy paths).
    var immediate: (([URL]) -> Void)? = nil
    var perform: (JobContext) throws -> Void = { _ in }
}

/// A plain-language failure for the notification ("Couldn't convert Pitch.pptx: …").
struct FlickError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

final class Job {
    let id = UUID()
    let title: String
    let action: Action
    let inputs: [URL]
    let started = Date()
    fileprivate(set) var progress: Double = 0
    fileprivate(set) var running = false
    fileprivate(set) var runningSince: Date?
    fileprivate(set) var cancelled = false
    fileprivate let lock = NSLock()
    fileprivate var process: Process?

    init(action: Action, inputs: [URL]) {
        self.action = action
        self.inputs = inputs
        title = inputs.count == 1 ? inputs[0].lastPathComponent : "\(inputs.count) files"
    }

    /// "42% · 1:20 left" once there's enough progress to estimate.
    var status: String {
        guard running else { return "Waiting" }
        let percent = "\(Int(progress * 100))%"
        guard let since = runningSince, progress > 0.03 else { return percent }
        let left = Date().timeIntervalSince(since) * (1 - progress) / progress
        return "\(percent) · \(Self.duration(left)) left"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let p = process
        lock.unlock()
        p?.terminate()
    }
}

/// What an action gets while it runs.
final class JobContext {
    let job: Job
    var inputs: [URL] { job.inputs }
    private(set) var outputs: [URL] = []
    private(set) var logText = ""
    /// The end of the last tool's stderr (ffmpeg prints its analysis there).
    private(set) var lastStderr = ""
    private let onProgress: (Double) -> Void

    fileprivate init(job: Job, onProgress: @escaping (Double) -> Void) {
        self.job = job
        self.onProgress = onProgress
    }

    var isCancelled: Bool { job.lock.withLock { job.cancelled } }

    func checkCancelled() throws {
        if isCancelled { throw CancellationError() }
    }

    func progress(_ fraction: Double) {
        onProgress(min(max(fraction, 0), 1))
    }

    /// Shown with the "done" notification ("missing fonts: Gotham").
    private(set) var warnings: [String] = []
    func warn(_ text: String) {
        warnings.append(text)
        log("warning: \(text)")
    }

    func log(_ line: String) {
        logText += line + "\n"
    }

    /// `Clip.mov` + "_youtube" + "mp4" → a free `Clip_youtube.mp4` next to the original.
    func output(for input: URL, suffix: String, ext: String) -> URL {
        output(in: input.deletingLastPathComponent(), base: input.deletingPathExtension().lastPathComponent + suffix, ext: ext)
    }

    /// Records a file the action made some other way (an in-place replacement), so "done" can reveal it.
    /// Only call once nothing can fail any more: on failure every output is deleted.
    func produced(_ url: URL) {
        outputs.append(url)
    }

    func output(in dir: URL, base: String, ext: String) -> URL {
        let url = Output.reserve(in: dir, base: base, ext: ext)
        outputs.append(url)
        return url
    }

    /// A scratch file that's always deleted afterwards.
    func temporary(ext: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("flick-\(UUID().uuidString).\(ext)")
        scratch.append(url)
        return url
    }
    fileprivate var scratch: [URL] = []

    /// Runs a tool, streaming stdout lines to `onLine`. Throws with the end of stderr if it fails.
    @discardableResult
    func run(_ executable: URL, _ arguments: [String], cwd: URL? = nil, onLine: ((String) -> Void)? = nil) throws -> String {
        try checkCancelled()
        log("$ \(executable.path) \(arguments.map { $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " "))")
        let p = Process()
        p.executableURL = executable
        p.arguments = arguments
        if let cwd { p.currentDirectoryURL = cwd }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice

        var stdout = Data()
        var stderr = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            var pending = Data()
            while true {
                let chunk = out.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                stdout.append(chunk)
                guard let onLine else { continue }
                pending.append(chunk)
                while let nl = pending.firstIndex(of: 0x0A) {
                    onLine(String(decoding: pending[pending.startIndex..<nl], as: UTF8.self))
                    pending.removeSubrange(pending.startIndex...nl)
                }
            }
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            stderr = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        job.lock.withLock { job.process = p }
        try p.run()
        p.waitUntilExit()
        group.wait()
        job.lock.withLock { job.process = nil }
        try checkCancelled()

        let errText = String(decoding: stderr.suffix(4000), as: UTF8.self)
        lastStderr = errText
        if !errText.isEmpty { log(errText) }
        guard p.terminationStatus == 0 else {
            let lastLine = errText.split(separator: "\n").last.map(String.init) ?? "exit code \(p.terminationStatus)"
            throw FlickError("\(executable.lastPathComponent) failed: \(lastLine)")
        }
        return String(decoding: stdout, as: UTF8.self)
    }
}

/// Runs jobs, tracks progress for the menu bar, and sends one notification per submitted batch (SPEC §4).
final class JobCenter {
    static let shared = JobCenter()

    /// Called on the main thread whenever jobs start, progress or finish.
    var onChange: (() -> Void)?
    private(set) var jobs: [Job] = []

    private let log = Logger(subsystem: "io.github.on-a-scale-of-1-to-10.flick", category: "jobs")
    private let queues: [QueueClass: OperationQueue] = {
        func make(_ name: String, _ width: Int) -> OperationQueue {
            let q = OperationQueue()
            q.name = name
            q.maxConcurrentOperationCount = width
            q.qualityOfService = .userInitiated
            return q
        }
        return [.serial: make("media", 1), .document: make("documents", 1),
                .parallel: make("parallel", max(2, ProcessInfo.processInfo.activeProcessorCount - 2))]
    }()
    private var sleepBlock: NSObjectProtocol?

    var isBusy: Bool { !jobs.isEmpty }

    /// Mean progress of everything queued or running, for the menu-bar ring.
    var overallProgress: Double {
        jobs.isEmpty ? 0 : jobs.map(\.progress).reduce(0, +) / Double(jobs.count)
    }

    func submit(_ action: Action, files: [URL]) {
        if let immediate = action.immediate {
            immediate(files)
            return
        }
        let groups = action.batch ? [files] : files.map { [$0] }
        let batch = Batch(action: action, total: groups.count)
        for inputs in groups {
            let job = Job(action: action, inputs: inputs)
            jobs.append(job)
            queues[action.queue]!.addOperation { [weak self] in self?.execute(job, batch: batch) }
        }
        changed()
    }

    /// Whether jobs of this class are queued (and, unless excluded, running). Safe from any thread.
    func hasPending(_ queue: QueueClass, excludingRunning: Bool) -> Bool {
        let count = queues[queue]!.operationCount
        return excludingRunning ? count > 1 : count > 0
    }

    func cancelAll() {
        jobs.forEach { $0.cancel() }
    }

    /// Runs `action` on `files` right away on this thread; used by `Flick --run` to test actions headless.
    func runNow(_ action: Action, files: [URL]) -> (outputs: [URL], error: Error?) {
        let job = Job(action: action, inputs: files)
        let ctx = JobContext(job: job) { _ in }
        let error = perform(ctx)
        return (ctx.outputs, error)
    }

    private func execute(_ job: Job, batch: Batch) {
        DispatchQueue.main.sync {
            job.running = true
            job.runningSince = Date()
            if job.action.queue == .serial { holdSleep(true) }
            changed()
        }
        let ctx = JobContext(job: job) { [weak self] fraction in
            DispatchQueue.main.async {
                job.progress = fraction
                self?.changed()
            }
        }
        let error = job.lock.withLock({ job.cancelled }) ? CancellationError() : perform(ctx)
        if let error, !(error is CancellationError) {
            log.error("\(job.action.title, privacy: .public) failed on \(job.title, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        DispatchQueue.main.async { [self] in
            jobs.removeAll { $0 === job }
            if !jobs.contains(where: { $0.action.queue == .serial }) { holdSleep(false) }
            batch.finish(job: job, outputs: ctx.outputs, error: error, log: ctx.logText, warnings: ctx.warnings)
            changed()
        }
    }

    /// Runs the action; on failure or cancel removes partial output. Returns the error, if any.
    private func perform(_ ctx: JobContext) -> Error? {
        defer {
            ctx.outputs.forEach(Output.release)
            // Tools derive extra files from a scratch name (x264 writes <name>-0.log and .mbtree), so clear by prefix.
            let tmp = FileManager.default.temporaryDirectory
            let names = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []
            for prefix in ctx.scratch.map({ $0.deletingPathExtension().lastPathComponent }) {
                names.filter { $0.hasPrefix(prefix) }.forEach { try? FileManager.default.removeItem(at: tmp.appendingPathComponent($0)) }
            }
        }
        do {
            // No cancel check after a successful perform: in-place actions list the original's path as output.
            try ctx.job.action.perform(ctx)
            return nil
        } catch {
            for url in ctx.outputs { try? FileManager.default.removeItem(at: url) }
            return error
        }
    }

    private func holdSleep(_ hold: Bool) {
        if hold, sleepBlock == nil {
            sleepBlock = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Encoding")
        } else if !hold, let block = sleepBlock {
            ProcessInfo.processInfo.endActivity(block)
            sleepBlock = nil
        }
    }

    private func changed() { onChange?() }
}

/// Collects a submission's results so a batch gets one notification ("30 images done").
private final class Batch {
    let action: Action
    let total: Int
    private var done = 0
    private var outputs: [URL] = []
    private var failures: [(Job, Error, String)] = []
    private var cancelled = 0
    private var warnings: [String] = []

    init(action: Action, total: Int) {
        self.action = action
        self.total = total
    }

    func finish(job: Job, outputs: [URL], error: Error?, log: String, warnings: [String]) {
        done += 1
        self.warnings += warnings.filter { !self.warnings.contains($0) }
        if let error {
            if error is CancellationError { cancelled += 1 } else { failures.append((job, error, log)) }
        } else {
            self.outputs += outputs
        }
        guard done == total else { return }

        if let (job, error, log) = failures.first {
            let logURL = Notifier.saveLog(log, name: "\(action.title) - \(job.title)")
            let prefix = total == 1 ? "Couldn't \(action.title.lowercased()) \(job.title)" : "\(failures.count) of \(total) failed"
            Notifier.post(title: prefix, body: error.localizedDescription, log: logURL)
        }
        let succeeded = total - failures.count - cancelled
        if succeeded > 0 && !outputs.isEmpty {
            let what = outputs.count == 1 ? outputs[0].lastPathComponent : "\(succeeded) \(succeeded == 1 ? "file" : "files")"
            let body = warnings.isEmpty ? action.title : "\(action.title) · \(warnings.joined(separator: "; "))"
            Notifier.post(title: "\(what) done", body: body, reveal: outputs)
        }
    }
}
