import AppKit
import Vision

/// Crop to a preset size, centred on faces or the most salient subject (SPEC §5).
enum CropActions {
    struct Preset {
        let id: String, title: String, width: Int, height: Int
        /// Instagram feed sizes share a submenu so the Crop ring stays within 8 slices.
        var instagram = false
    }

    // Sizes from SPEC §5; checked against current guides on 2026-12-12 (SPEC §9).
    static let presets: [Preset] = [
        Preset(id: "ig-square", title: "Square", width: 1080, height: 1080, instagram: true),
        Preset(id: "ig-portrait", title: "Portrait 4:5", width: 1080, height: 1350, instagram: true),
        Preset(id: "ig-3x4", title: "Portrait 3:4", width: 1080, height: 1440, instagram: true),
        Preset(id: "story", title: "Story / Reel", width: 1080, height: 1920),
        Preset(id: "yt-thumb", title: "YouTube thumbnail", width: 1280, height: 720),
        Preset(id: "link", title: "LinkedIn / X link", width: 1200, height: 630),
        Preset(id: "x-image", title: "LinkedIn / X image", width: 1600, height: 900),
        Preset(id: "fb-cover", title: "Facebook cover", width: 1640, height: 624),
    ]

    static func action(_ p: Preset) -> Action {
        Action(id: "image.crop.\(p.id)", title: p.instagram ? "Instagram \(p.title.lowercased())" : p.title, symbol: "crop", preview: "→ \(p.width)×\(p.height)", queue: .parallel, perform: {
            try crop($0, width: p.width, height: p.height, rect: nil)
        })
    }

    static func custom(width: Int, height: Int) -> Action {
        action(Preset(id: "custom-\(width)x\(height)", title: "Crop \(width)×\(height)", width: width, height: height))
    }

    /// Crops `ctx.inputs[0]` to `rect` (in oriented pixels, top-left origin) or, when nil, an automatic one,
    /// then scales to width×height.
    static func crop(_ ctx: JobContext, width: Int, height: Int, rect: CGRect?) throws {
        let input = ctx.inputs[0]
        let img = try ImageActions.load(input)
        let full = try ImageActions.oriented(img, maxSide: max(img.width, img.height))
        let size = CGSize(width: full.width, height: full.height)
        let box = rect ?? cropRect(image: size, aspect: Double(width) / Double(height), focus: focusPoint(full))
        let out = try ImageActions.sRGB(full, size: CGSize(width: width, height: height), crop: box)
        let png = img.hasAlpha
        let data = try png ? ImageActions.encode(out, as: .png) : ImageActions.encode(out, as: .jpeg, quality: 0.9)
        try data.write(to: ctx.output(for: input, suffix: "_\(width)x\(height)", ext: png ? "png" : "jpg"))
    }

    /// The largest rect of the given aspect that fits, centred on `focus` as far as the edges allow.
    /// Top-left-origin coordinates.
    static func cropRect(image: CGSize, aspect: Double, focus: CGPoint) -> CGRect {
        var w = image.width
        var h = w / aspect
        if h > image.height {
            h = image.height
            w = h * aspect
        }
        let x = min(max(focus.x - w / 2, 0), image.width - w)
        let y = min(max(focus.y - h / 2, 0), image.height - h)
        return CGRect(x: x.rounded(), y: y.rounded(), width: w.rounded(), height: h.rounded())
    }

    /// Centre of the faces if there are any, else of the salient objects, else of the image. Top-left origin.
    static func focusPoint(_ image: CGImage) -> CGPoint {
        let size = CGSize(width: image.width, height: image.height)
        let handler = VNImageRequestHandler(cgImage: image)
        let faces = VNDetectFaceRectanglesRequest()
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        try? handler.perform([faces, saliency])
        let boxes = faces.results.map { $0.map(\.boundingBox) }.flatMap { $0.isEmpty ? nil : $0 }
            ?? saliency.results?.first?.salientObjects?.map(\.boundingBox) ?? []
        guard let union = boxes.dropFirst().reduce(boxes.first, { $0?.union($1) }) else {
            return CGPoint(x: size.width / 2, y: size.height / 2)
        }
        // Vision boxes are normalised with a bottom-left origin.
        return CGPoint(x: union.midX * size.width, y: (1 - union.midY) * size.height)
    }

    static func selfTest() {
        let wide = cropRect(image: CGSize(width: 4000, height: 3000), aspect: 1, focus: CGPoint(x: 3900, y: 1500))
        precondition(wide == CGRect(x: 1000, y: 0, width: 3000, height: 3000), "square from landscape hugs the right edge")
        let tall = cropRect(image: CGSize(width: 1000, height: 3000), aspect: 16.0 / 9, focus: CGPoint(x: 500, y: 100))
        precondition(tall.width == 1000 && tall.minY == 0 && tall.height == 563, "16:9 from portrait stays inside the top")
        let centred = cropRect(image: CGSize(width: 2000, height: 2000), aspect: 1080.0 / 1920, focus: CGPoint(x: 1000, y: 1000))
        precondition(abs(centred.midX - 1000) <= 1 && centred.height == 2000, "story crop is centred")
        print("Crop self-test passed")
    }
}
