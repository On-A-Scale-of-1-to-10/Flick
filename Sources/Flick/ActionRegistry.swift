import Foundation

/// Every action by id: built-ins plus the custom/preset JSON actions loaded at runtime.
enum ActionRegistry {
    static var builtIns: [Action] {
        [ImageActions.emailReady, ImageActions.toJPEG, ImageActions.stripMetadata, ImageActions.removeBackground,
         FileActions.mergePDFs, FileActions.mergePDFsByName, FileActions.compressPDF, FileActions.zip, FileActions.copyPaths]
            + CropActions.presets.map(CropActions.action) + [DocumentActions.toPDF]
            + [MediaActions.compress(megabytes: 25), MediaActions.compress(megabytes: 100), MediaActions.compressCustom,
               MediaActions.loudness(-14, title: "−14 LUFS"), MediaActions.loudness(-23, title: "−23 LUFS")]
    }

    static var all: [Action] { builtIns + CustomActionStore.shared.actions.map(\.action) }

    static func find(_ id: String) -> Action? {
        all.first { $0.id == id }
    }

    /// `Flick --run <action-id> <file>…`: runs one action synchronously and prints what it made. Exit 1 on failure.
    static func runFromCommandLine(_ args: [String]) -> Int32 {
        CustomActionStore.shared.reload()
        CustomActionStore.shared.errors.forEach { print("warning: \($0)") }
        guard args.count >= 2, let action = find(args[0]) else {
            print("usage: Flick --run <action-id> <file>…\nactions: \(all.map(\.id).joined(separator: " "))")
            return 2
        }
        var files = args.dropFirst().map { URL(fileURLWithPath: $0).standardizedFileURL }
        // `--queue [--cancel-after S]`: go through JobCenter (queues, notifications, cleanup) like the app does.
        if let q = CommandLine.arguments.firstIndex(of: "--queue") {
            files.removeAll { ["--queue", "--cancel-after"].contains($0.lastPathComponent) || Double($0.lastPathComponent) != nil }
            Notifier.shared.setUp()
            JobCenter.shared.submit(action, files: files)
            if let c = CommandLine.arguments.firstIndex(of: "--cancel-after"), let s = Double(CommandLine.arguments[c + 1]) {
                DispatchQueue.main.asyncAfter(deadline: .now() + s) { JobCenter.shared.cancelAll() }
            }
            _ = q
            while JobCenter.shared.isBusy { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
            RunLoop.main.run(until: Date().addingTimeInterval(1))  // let the notification post
            return 0
        }
        if let immediate = action.immediate {
            immediate(files)
            print("ok")
            return 0
        }
        let groups = action.batch ? [files] : files.map { [$0] }
        var failed = false
        for group in groups {
            let (outputs, error) = JobCenter.shared.runNow(action, files: group)
            if let error {
                print("FAILED \(group.map(\.lastPathComponent).joined(separator: ",")): \(error.localizedDescription)")
                failed = true
            } else {
                outputs.forEach { print($0.path) }
            }
        }
        return failed ? 1 : 0
    }
}
