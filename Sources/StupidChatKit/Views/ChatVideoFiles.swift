import AVFoundation
import Photos
import UIKit
import UniformTypeIdentifiers

/// Videos picked for the composer (`ChatVideoSending`) and the frames shown for local ones.
enum ChatVideoFiles {
    /// Whether a staged file is a video.
    static func isVideo(_ attachment: ChatAttachment) -> Bool {
        attachment.mimeType.hasPrefix("video/")
    }

    /// The video as the composer stages it: copied out of `url` (the system deletes a picker's copy once its callback
    /// returns), then mapped rather than read, since videos run to hundreds of megabytes.
    static func attachment(copying url: URL, filename: String) throws -> ChatAttachment {
        let type = UTType(filenameExtension: (filename as NSString).pathExtension) ?? .quickTimeMovie
        let copy = FileManager.default.temporaryDirectory.appending(path: "picked-\(UUID().uuidString)").appendingPathExtension(type.preferredFilenameExtension ?? "mov")
        try FileManager.default.copyItem(at: url, to: copy)
        return try ChatAttachment(
            data: Data(contentsOf: copy, options: .mappedIfSafe),
            mimeType: type.preferredMIMEType ?? "video/quicktime",
            filename: filename,
            isImage: false,
        )
    }

    /// A video from Photos as it is now: the edited version when it has one, under the original's name.
    static func attachment(for asset: PHAsset) async -> ChatAttachment? {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = resources.first(where: { $0.type == .fullSizeVideo }) ?? resources.first(where: { $0.type == .video }) else { return nil }
        let original = resources.first(where: { $0.type == .video }) ?? resource
        let type = UTType(resource.uniformTypeIdentifier) ?? .quickTimeMovie
        let name = (original.originalFilename as NSString).deletingPathExtension
        let filename = "\(name.isEmpty ? "video" : name).\(type.preferredFilenameExtension ?? "mov")"
        let file = FileManager.default.temporaryDirectory.appending(path: "picked-\(UUID().uuidString)").appendingPathExtension(type.preferredFilenameExtension ?? "mov")
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        let written: Bool = await withCheckedContinuation { continuation in
            PHAssetResourceManager.default().writeData(for: resource, toFile: file, options: options) { error in
                continuation.resume(returning: error == nil)
            }
        }
        guard written, let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return ChatAttachment(data: data, mimeType: type.preferredMIMEType ?? "video/quicktime", filename: filename, isImage: false)
    }

    /// A video an item provider holds (the photo library, a drop), or nil when it holds none.
    static func attachment(from provider: NSItemProvider) async -> ChatAttachment? {
        guard let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .movie) }) else { return nil }
        let baseName = provider.suggestedName.map { ($0 as NSString).deletingPathExtension } ?? "video"
        let filename = "\(baseName).\(type.preferredFilenameExtension ?? "mov")"
        return await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(for: type) { url, _, _ in
                continuation.resume(returning: url.flatMap { try? attachment(copying: $0, filename: filename) })
            }
        }
    }

    /// A length as Photos shows it: 0:04, 12:30, 1:02:03.
    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let (hours, minutes, rest) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    private nonisolated(unsafe) static let posters = NSCache<NSURL, UIImage>()

    /// A frame from the start of a video on the device, upright, for its tile and bubble.
    static func poster(for url: URL) async -> UIImage? {
        if let poster = posters.object(forKey: url as NSURL) { return poster }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 800, height: 800)
        guard let frame = try? await generator.image(at: .zero).image else { return nil }
        let poster = UIImage(cgImage: frame)
        posters.setObject(poster, forKey: url as NSURL)
        return poster
    }
}
