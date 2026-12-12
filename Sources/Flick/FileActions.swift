import AppKit
import PDFKit
import Quartz

/// PDF (SPEC §5) and any-file actions.
enum FileActions {
    static let mergePDFs = Action(id: "pdf.merge", title: "Merge PDFs", symbol: "doc.on.doc", preview: "→ one PDF, selection order",
                                  queue: .parallel, batch: true, minFiles: 2, perform: { try merge($0, byName: false) })

    static let mergePDFsByName = Action(id: "pdf.merge.name", title: "Merge by name", symbol: "textformat.abc", preview: "→ one PDF, A–Z",
                                        queue: .parallel, batch: true, minFiles: 2, perform: { try merge($0, byName: true) })

    static let compressPDF = Action(id: "pdf.compress", title: "Compress PDF", symbol: "arrow.down.right.and.arrow.up.left",
                                    preview: "→ smaller images for email", queue: .parallel, perform: compress)

    static let zip = Action(id: "any.zip", title: "Zip", symbol: "archivebox", preview: "→ .zip next to the files",
                            queue: .parallel, batch: true, perform: makeZip)

    static let copyPaths = Action(id: "any.copypath", title: "Copy path", symbol: "link", preview: "Copies the full path",
                                  queue: .parallel, immediate: { urls in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
    })

    static func merge(_ ctx: JobContext, byName: Bool) throws {
        let files = byName
            ? ctx.inputs.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            : ctx.inputs
        let merged = PDFDocument()
        for (i, url) in files.enumerated() {
            try ctx.checkCancelled()
            guard let doc = PDFDocument(url: url) else { throw FlickError("couldn't open \(url.lastPathComponent)") }
            if doc.isLocked { throw FlickError("\(url.lastPathComponent) is password-protected") }
            for p in 0..<doc.pageCount {
                if let page = doc.page(at: p) { merged.insert(page, at: merged.pageCount) }
            }
            ctx.progress(Double(i + 1) / Double(files.count))
        }
        let out = ctx.output(in: files[0].deletingLastPathComponent(), base: "Merged", ext: "pdf")
        guard merged.write(to: out) else { throw FlickError("couldn't write \(out.lastPathComponent)") }
    }

    static func compress(_ ctx: JobContext) throws {
        let input = ctx.inputs[0]
        guard let doc = PDFDocument(url: input) else { throw FlickError("couldn't open \(input.lastPathComponent)") }
        if doc.isLocked { throw FlickError("\(input.lastPathComponent) is password-protected") }
        let out = ctx.output(for: input, suffix: "_small", ext: "pdf")
        // macOS's own "Reduce File Size" filter: images to JPEG 0.7, 144 dpi, at most 2400 px. Text stays vector.
        guard let filter = QuartzFilter(url: URL(fileURLWithPath: "/System/Library/Filters/Reduce File Size.qfilter")) else {
            throw FlickError("macOS's Reduce File Size filter is missing")
        }
        guard doc.write(to: out, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter]) else { throw FlickError("couldn't write \(out.lastPathComponent)") }
        let before = (try? input.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let after = (try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if after >= before { throw FlickError("it's already as small as Flick can make it") }
    }

    static func makeZip(_ ctx: JobContext) throws {
        let first = ctx.inputs[0]
        let dir = first.deletingLastPathComponent()
        let base = ctx.inputs.count == 1 ? first.deletingPathExtension().lastPathComponent : "Archive"
        let out = ctx.output(in: dir, base: base, ext: "zip")
        if ctx.inputs.count == 1 {
            // ditto keeps macOS metadata and handles packages (.key, .app) like Finder's Compress.
            try ctx.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, out.path])
        } else {
            // Relative names when everything shares a folder (the usual Finder selection), else just the file names.
            let sameFolder = ctx.inputs.allSatisfy { $0.deletingLastPathComponent() == dir }
            // "./" keeps a name that starts with "-" from being read as an option.
            let names = sameFolder ? ctx.inputs.map { "./" + $0.lastPathComponent } : ctx.inputs.map(\.path)
            try ctx.run(URL(fileURLWithPath: "/usr/bin/zip"), ["-r", "-q", "-y"] + (sameFolder ? [] : ["-j"]) + [out.path] + names, cwd: dir)
        }
    }
}
