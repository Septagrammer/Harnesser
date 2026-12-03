import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ChatPhoto: Codable, Identifiable, Sendable, Equatable {
    let id: UUID
    let width: Int
    let height: Int
    var filename: String { id.uuidString + ".jpg" }
}

enum ChatPhotoError: LocalizedError {
    case invalid, tooLarge, limit, unsupported
    var errorDescription: String? {
        switch self {
        case .invalid: "Could not read this photo. Choose another image."
        case .tooLarge: "This photo is too large. Choose an image smaller than 30 MB."
        case .limit: "Attach up to four photos per message."
        case .unsupported: "This agent does not support photos. Choose a vision model or remove the photos."
        }
    }
}

actor ChatPhotoStore {
    let root: URL
    init(root: URL) { self.root = root.appendingPathComponent("Photos", isDirectory: true) }
    func url(for photo: ChatPhoto) -> URL { root.appendingPathComponent(photo.filename) }
    func importImage(_ data: Data) throws -> ChatPhoto {
        guard data.count <= 30 * 1024 * 1024 else { throw ChatPhotoError.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw ChatPhotoError.invalid }
        let photo = ChatPhoto(id: UUID(), width: image.width, height: image.height)
        let output = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { throw ChatPhotoError.invalid }
        // Re-encode pixels only: orientation is applied and location metadata is omitted.
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(writer), output.length <= 5 * 1024 * 1024 else { throw ChatPhotoError.tooLarge }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try (output as Data).write(to: url(for: photo), options: .atomic)
        return photo
    }
}
