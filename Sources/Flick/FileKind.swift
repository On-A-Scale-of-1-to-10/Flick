import Foundation
import UniformTypeIdentifiers

/// The type groups the ring is built from (SPEC §2, §5).
enum FileKind: String, CaseIterable {
    case document, video, audio, image, pdf, other

    static func of(_ url: URL) -> FileKind {
        let ext = url.pathExtension.lowercased()
        if ["key", "pptx", "ppt", "docx", "doc", "pages"].contains(ext) { return .document }
        if ["mxf", "mkv", "avi", "mts", "m2ts", "webm"].contains(ext) { return .video }  // not all map to a movie UTType
        guard let type = UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .image) { return .image }
        return .other
    }

    /// "2 images", "1 video", "1 Keynote".
    func label(count: Int, sample: URL?) -> String {
        let noun: String
        switch self {
        case .document:
            switch sample?.pathExtension.lowercased() {
            case "key": noun = "Keynote"
            case "pptx", "ppt": noun = "PowerPoint"
            case "pages": noun = "Pages doc"
            default: noun = "document"
            }
        case .video: noun = "video"
        case .audio: noun = "audio file"
        case .image: noun = "image"
        case .pdf: noun = "PDF"
        case .other: noun = "file"
        }
        return "\(count) \(noun)\(count == 1 || noun == "Keynote" || noun == "PowerPoint" ? "" : "s")"
    }

    var symbol: String {
        switch self {
        case .document: return "doc.richtext"
        case .video: return "film"
        case .audio: return "waveform"
        case .image: return "photo"
        case .pdf: return "doc.text"
        case .other: return "doc"
        }
    }
}
