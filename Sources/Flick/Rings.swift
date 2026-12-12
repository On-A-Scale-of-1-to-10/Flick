import AppKit

/// Builds the ring for a set of files (SPEC §2, §3, §5). Fixed positions: top primary, right share/email,
/// left crop/trim, bottom More….
enum Rings {
    /// Positions filled in this order when an action doesn't ask for one. Bottom is kept for More….
    static let fillOrder: [SlicePosition] = [.top, .right, .left, .topRight, .topLeft, .bottomRight, .bottomLeft]

    static func root(for files: [URL]) -> Ring {
        let groups = Dictionary(grouping: files, by: FileKind.of)
        if groups.count == 1, let (kind, group) = groups.first {
            return ring(kind, group, title: title(for: files))
        }
        // Mixed selection: one slice per type group plus "Any file" (SPEC §2).
        var items: [RadialItem] = []
        let order: [FileKind] = [.image, .video, .document, .pdf, .audio, .other]
        var free = fillOrder.makeIterator()
        for kind in order {
            guard let group = groups[kind], let position = free.next() else { continue }
            let label = kind.label(count: group.count, sample: group.first)
            items.append(RadialItem(position: position, title: label, symbol: kind.symbol, kind: .open(ring(kind, group, title: label))))
        }
        items.append(RadialItem(position: .bottom, title: "Any file", symbol: "doc.on.doc",
                                kind: .open(anyRing(files, title: title(for: files)))))
        return Ring(title: title(for: files), items: items)
    }

    static func title(for files: [URL]) -> String {
        files.count == 1 ? files[0].lastPathComponent : "\(files.count) files"
    }

    /// The main ring for one type group.
    static func ring(_ kind: FileKind, _ files: [URL], title: String) -> Ring {
        var r = RingBuilder(files: files, kind: kind)
        switch kind {
        case .image:
            r.add(ImageActions.emailReady, at: .top)
            r.submenu("Crop", symbol: "crop", at: .left, preview: files.count > 1 ? "Automatic, centred on the subject" : "Frame it yourself · ⌥ for automatic", cropRing(files))
            r.add(ImageActions.removeBackground, at: .right)
            if files.contains(where: { !["jpg", "jpeg"].contains($0.pathExtension.lowercased()) }) {
                r.add(ImageActions.toJPEG, at: .topRight)
            }
            r.add(ImageActions.stripMetadata, at: .topLeft)
            if files.count == 1 {
                r.items.append(RadialItem(position: .bottomRight, title: "Markup", symbol: "pencil.tip.crop.circle",
                                          preview: "Draw, arrows, shapes, text → _markup copy", kind: .run { MarkupPanel.shared.open(files[0]) }))
            }
        case .video:
            r.custom(ring: "video.main")
            r.submenu("Compress", symbol: "arrow.down.circle", at: .right, preview: "To a file size", RingBuilder.ring(files, kind, title: "Compress to") {
                $0.add(MediaActions.compress(megabytes: 25), at: .top, preview: "→ under 25 MB · email, Slack")
                $0.add(MediaActions.compress(megabytes: 100), at: .right)
                $0.add(MediaActions.compressCustom, at: .left)
            })
            r.submenu("Extract audio", symbol: "waveform", at: .topLeft, preview: "WAV or MP3", RingBuilder.ring(files, kind, title: "Extract audio") {
                $0.custom(ring: "video.audio")
            })
        case .audio:
            r.add(MediaActions.loudness(-14, title: "−14 LUFS"), at: .top, preview: "→ −14 LUFS · YouTube, streaming")
            r.add(MediaActions.loudness(-23, title: "−23 LUFS"), at: .right, preview: "→ −23 LUFS · broadcast (EBU R128)")
        case .pdf:
            r.add(FileActions.compressPDF, at: .top)
            if files.count >= 2 {
                r.add(FileActions.mergePDFs, at: .right)
                r.add(FileActions.mergePDFsByName, at: .topRight)
            }
        case .document:
            r.add(DocumentActions.toPDF, at: .top)
        case .other:
            return anyRing(files, title: title)
        }
        r.custom(ring: "\(kind.rawValue).main")
        r.submenu("More…", symbol: "ellipsis.circle", at: .bottom, preview: "", moreRing(kind, files))
        return Ring(title: title, items: r.items)
    }

    static func cropRing(_ files: [URL]) -> Ring {
        // A single image opens the framing window (⌥ saves the automatic framing); batches are always automatic (SPEC §5).
        func slice(_ preset: CropActions.Preset, at position: SlicePosition) -> RadialItem {
            let action = CropActions.action(preset)
            return RadialItem(position: position, title: preset.title, symbol: "crop", preview: action.preview, kind: .run {
                if files.count == 1, !NSEvent.modifierFlags.contains(.option) {
                    CropPanel.shared.open(files[0], width: preset.width, height: preset.height)
                } else {
                    RingBuilder.submit(action, files, kind: .image)
                }
            })
        }
        let instagram = CropActions.presets.filter(\.instagram)
        let others = CropActions.presets.filter { !$0.instagram }
        var items = [RadialItem(position: .top, title: "Instagram", symbol: "camera", preview: "Square, 4:5 or 3:4",
                                kind: .open(Ring(title: "Instagram", items: zip(instagram, [SlicePosition.top, .right, .left]).map(slice))))]
        items += zip(others, [SlicePosition.topRight, .right, .bottomRight, .bottom, .bottomLeft]).map(slice)
        items.append(RadialItem(position: .left, title: "Custom…", symbol: "slider.horizontal.3", preview: "W × H or a ratio", kind: .run {
            guard let (w, h) = CropPanel.askSize() else { return }
            if files.count == 1, !NSEvent.modifierFlags.contains(.option) {
                CropPanel.shared.open(files[0], width: w, height: h)
            } else {
                RingBuilder.submit(CropActions.custom(width: w, height: h), files, kind: .image)
            }
        }))
        return Ring(title: "Crop", items: items)
    }

    /// Kind-specific extras plus the any-file actions.
    static func moreRing(_ kind: FileKind, _ files: [URL]) -> Ring {
        var r = RingBuilder(files: files, kind: kind)
        r.custom(ring: "\(kind.rawValue).more")
        r.anyFileActions()
        return Ring(title: "More", items: r.items)
    }

    static func anyRing(_ files: [URL], title: String) -> Ring {
        var r = RingBuilder(files: files, kind: .other)
        r.anyFileActions()
        r.custom(ring: "any.main")
        return Ring(title: title, items: r.items)
    }
}

/// Collects a ring's slices, keeping fixed positions and filling the rest in order.
struct RingBuilder {
    let files: [URL]
    let kind: FileKind
    var items: [RadialItem] = []

    init(files: [URL], kind: FileKind) {
        self.files = files
        self.kind = kind
    }

    static func ring(_ files: [URL], _ kind: FileKind, title: String, _ build: (inout RingBuilder) -> Void) -> Ring {
        var r = RingBuilder(files: files, kind: kind)
        build(&r)
        return Ring(title: title, items: r.items)
    }

    private func taken(_ p: SlicePosition) -> Bool { items.contains { $0.position == p } }

    private func slot(_ wanted: SlicePosition?) -> SlicePosition? {
        if let wanted, !taken(wanted) { return wanted }
        return Rings.fillOrder.first { !taken($0) }
    }

    mutating func add(_ action: Action, at position: SlicePosition? = nil, preview: String? = nil) {
        guard files.count >= action.minFiles, let p = slot(position) else { return }
        let files = files, kind = kind
        items.append(RadialItem(position: p, title: action.title, symbol: action.symbol, preview: preview ?? action.preview,
                                isCustom: action.isCustom, kind: .run { Self.submit(action, files, kind: kind) }))
    }

    mutating func submenu(_ title: String, symbol: String, at position: SlicePosition, preview: String, _ ring: Ring) {
        guard !ring.items.isEmpty, let p = position == .bottom ? (taken(.bottom) ? nil : .bottom) : slot(position) else { return }
        items.append(RadialItem(position: p, title: title, symbol: symbol, preview: preview, kind: .open(ring)))
    }

    /// JSON actions declared for this ring that apply to every file.
    mutating func custom(ring: String) {
        for c in CustomActionStore.shared.actions where c.ring == ring && files.allSatisfy(c.applies) {
            guard !items.contains(where: { $0.title == c.name }) else { continue }
            add(c.action, at: c.slicePosition)
        }
    }

    mutating func anyFileActions() {
        add(FileActions.zip)
        add(Action(id: FileActions.copyPaths.id, title: files.count == 1 ? "Copy path" : "Copy paths", symbol: FileActions.copyPaths.symbol,
                   preview: FileActions.copyPaths.preview, queue: .parallel, immediate: FileActions.copyPaths.immediate))
        if let repeatLast = Self.repeatLast(for: kind, files: files) { add(repeatLast) }
    }

    /// Runs an action and remembers it (with the file type it ran on) for Repeat last.
    static func submit(_ action: Action, _ files: [URL], kind: FileKind) {
        Prefs.lastActionID = "\(kind.rawValue)|\(action.id)"
        JobCenter.shared.submit(action, files: files)
    }

    /// "Repeat: Email-ready" when the last action ran on this type of file (or was an any-file action).
    static func repeatLast(for kind: FileKind, files: [URL]) -> Action? {
        guard let stored = Prefs.lastActionID, let bar = stored.firstIndex(of: "|") else { return nil }
        let lastKind = FileKind(rawValue: String(stored[..<bar]))
        let id = String(stored[stored.index(after: bar)...])
        // Dynamic actions (a custom crop or compress size) aren't in the registry, so they don't repeat.
        guard lastKind == kind || id.hasPrefix("any."), let action = ActionRegistry.find(id), files.count >= action.minFiles else {
            return nil
        }
        return Action(id: action.id, title: "Repeat: \(action.title)", symbol: "arrow.clockwise", preview: action.preview,
                      queue: action.queue, batch: action.batch, minFiles: action.minFiles, isCustom: action.isCustom,
                      immediate: action.immediate, perform: action.perform)
    }
}
