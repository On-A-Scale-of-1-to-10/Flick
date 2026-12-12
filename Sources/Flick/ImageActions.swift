import AppKit
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Image actions (SPEC §5): email-ready, crop, HEIC → JPG, strip metadata, remove background.
enum ImageActions {
    static var emailReady: Action { Action(
        id: "image.email", title: "Email-ready", symbol: "envelope",
        preview: "→ \(Prefs.emailMaxDimension) px, under ~\(Prefs.emailTargetKB) KB", queue: .parallel, perform: makeEmailReady) }

    static let toJPEG = Action(id: "image.jpeg", title: "HEIC → JPG", symbol: "photo.badge.arrow.down",
                               preview: "→ JPEG, keeps metadata", queue: .parallel, perform: makeJPEG)

    static let stripMetadata = Action(id: "image.strip", title: "Strip metadata", symbol: "location.slash",
                                      preview: "Removes GPS & EXIF; original to Trash", queue: .parallel, perform: strip)

    static let removeBackground = Action(id: "image.cutout", title: "Remove background", symbol: "person.crop.rectangle",
                                         preview: "→ transparent PNG", queue: .parallel, perform: cutOut)

    // MARK: Loading and saving

    struct Loaded {
        let source: CGImageSource
        let width: Int, height: Int
        let hasAlpha: Bool
        let type: UTType?
    }

    static func load(_ url: URL) throws -> Loaded {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              var w = props[kCGImagePropertyPixelWidth] as? Int, var h = props[kCGImagePropertyPixelHeight] as? Int
        else { throw FlickError("\(url.lastPathComponent) isn't an image Flick can read") }
        if let o = props[kCGImagePropertyOrientation] as? Int, o >= 5 { swap(&w, &h) }  // 90° rotations
        return Loaded(source: src, width: w, height: h, hasAlpha: props[kCGImagePropertyHasAlpha] as? Bool ?? false,
                      type: (CGImageSourceGetType(src) as String?).flatMap(UTType.init))
    }

    /// The image with its orientation applied to the pixels, longest side at most `maxSide` (never upscaled).
    static func oriented(_ img: Loaded, maxSide: Int) throws -> CGImage {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxSide, max(img.width, img.height)),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(img.source, 0, opts as CFDictionary) else {
            throw FlickError("couldn't decode the image")
        }
        return cg
    }

    /// Redraws into sRGB (keeping alpha), optionally at a new size.
    static func sRGB(_ image: CGImage, size: CGSize? = nil, crop: CGRect? = nil) throws -> CGImage {
        let target = size ?? CGSize(width: image.width, height: image.height)
        guard let ctx = CGContext(data: nil, width: Int(target.width), height: Int(target.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw FlickError("out of memory") }
        ctx.interpolationQuality = .high
        var source = image
        if let crop, let cropped = image.cropping(to: crop) { source = cropped }
        ctx.draw(source, in: CGRect(origin: .zero, size: target))
        guard let out = ctx.makeImage() else { throw FlickError("out of memory") }
        return out
    }

    static func encode(_ image: CGImage, as type: UTType, quality: Double? = nil) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw FlickError("can't write \(type.preferredFilenameExtension ?? "image") files")
        }
        var opts: [CFString: Any] = [:]
        if let quality { opts[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, image, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw FlickError("couldn't encode the image") }
        return data as Data
    }

    // MARK: Email-ready

    static func makeEmailReady(_ ctx: JobContext) throws {
        let input = ctx.inputs[0]
        let img = try load(input)
        let targetBytes = Prefs.emailTargetKB * 1024
        var maxSide = min(Prefs.emailMaxDimension, max(img.width, img.height))
        var quality = Prefs.emailJPEGQuality
        let first = try sRGB(oriented(img, maxSide: maxSide))
        // Transparency is never flattened, so anything with alpha stays PNG.
        let photo = !img.hasAlpha && isPhoto(first, sourceType: img.type)

        var image = first
        var data = try photo ? encode(image, as: .jpeg, quality: quality) : encode(image, as: .png)
        while data.count > targetBytes {
            try ctx.checkCancelled()
            if photo && quality > 0.62 {
                quality -= 0.08
            } else {
                maxSide = Int(Double(maxSide) * 0.85)
                if maxSide < 480 { break }  // smaller than this isn't useful in an email; accept the size
                image = try sRGB(oriented(img, maxSide: maxSide))
            }
            // shortcut: graphics stay full-colour PNG and only shrink in pixels; add palette quantisation if PNGs run large.
            data = try photo ? encode(image, as: .jpeg, quality: quality) : encode(image, as: .png)
        }
        let out = ctx.output(for: input, suffix: "_email", ext: photo ? "jpg" : "png")
        try data.write(to: out)  // a fresh encode carries no EXIF or GPS
    }

    /// Photo or screenshot/flat graphic? Camera formats are photos; otherwise count colours in a small copy.
    static func isPhoto(_ image: CGImage, sourceType: UTType?) -> Bool {
        if let t = sourceType, t.conforms(to: .jpeg) || t.conforms(to: .heic) || t.conforms(to: .heif) || t.conforms(to: .rawImage) {
            return true
        }
        return distinctColorRatio(image) > 0.3
    }

    /// Share of distinct colours (5 bits a channel) among 64×64 sampled pixels. Screenshots score low, photos high.
    static func distinctColorRatio(_ image: CGImage) -> Double {
        let side = 64
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return 1 }
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var seen = Set<UInt16>()
        for i in stride(from: 0, to: pixels.count, by: 4) {
            seen.insert(UInt16(pixels[i] >> 3) << 10 | UInt16(pixels[i + 1] >> 3) << 5 | UInt16(pixels[i + 2] >> 3))
        }
        return Double(seen.count) / Double(side * side)
    }

    // MARK: HEIC → JPG

    static func makeJPEG(_ ctx: JobContext) throws {
        let input = ctx.inputs[0]
        let img = try load(input)
        let out = ctx.output(for: input, suffix: "", ext: "jpg")
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw FlickError("can't write JPEG files")
        }
        // Re-encodes the pixels and carries the metadata (including orientation) across.
        CGImageDestinationAddImageFromSource(dest, img.source, 0, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw FlickError("couldn't write \(out.lastPathComponent)") }
    }

    // MARK: Strip metadata

    static func strip(_ ctx: JobContext) throws {
        let input = ctx.inputs[0]
        guard let src = CGImageSourceCreateWithURL(input as CFURL, nil), let type = CGImageSourceGetType(src),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        else { throw FlickError("\(input.lastPathComponent) isn't an image Flick can read") }

        // Written beside the original (same volume) under a hidden name, then swapped in.
        let temp = input.deletingLastPathComponent().appendingPathComponent(".flick-\(UUID().uuidString).\(input.pathExtension)")
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let dest = CGImageDestinationCreateWithURL(temp as CFURL, type, 1, nil) else { throw FlickError("can't write this format") }
        let count = CGImageSourceGetCount(src)
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        // Re-adding the pixels without the source's property dictionaries drops EXIF, GPS, IPTC and XMP.
        // Only the orientation tag is kept, so the photo still displays the right way up. Lossless for PNG/TIFF;
        // JPEG/HEIC are re-encoded at high quality.
        for i in 0..<count {
            guard let frame = CGImageSourceCreateImageAtIndex(src, i, nil) else { continue }
            var opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95]
            if orientation != 1 { opts[kCGImagePropertyOrientation] = orientation }
            CGImageDestinationAddImage(dest, frame, opts as CFDictionary)
        }
        guard CGImageDestinationFinalize(dest) else { throw FlickError("couldn't write the cleaned image") }

        try ctx.checkCancelled()
        try FileManager.default.trashItem(at: input, resultingItemURL: nil)  // original stays recoverable
        try FileManager.default.moveItem(at: temp, to: input)
        ctx.produced(input)
    }

    // MARK: Remove background

    static func cutOut(_ ctx: JobContext) throws {
        let input = ctx.inputs[0]
        let img = try load(input)
        let cg = try oriented(img, maxSide: max(img.width, img.height))
        let handler = VNImageRequestHandler(cgImage: cg)
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let mask = request.results?.first, !mask.allInstances.isEmpty else {
            throw FlickError("no foreground subject found")
        }
        let buffer = try mask.generateMaskedImage(ofInstances: mask.allInstances, from: handler, croppedToInstancesExtent: false)
        let ci = CIImage(cvPixelBuffer: buffer)
        guard let out = CIContext().createCGImage(ci, from: ci.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else {
            throw FlickError("couldn't render the cut-out")
        }
        try encode(out, as: .png).write(to: ctx.output(for: input, suffix: "_cutout", ext: "png"))
    }
}
