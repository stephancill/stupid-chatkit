import Foundation
import UniformTypeIdentifiers

/// Files pasted or dropped into the chat, told apart from text and links, which go into the composer.
enum ChatPastedFiles {
    /// What copying text or a link puts on the pasteboard. A file that is itself text has a type of its own
    /// (`public.comma-separated-values-text`, `public.json`).
    private static let textTypes: Set<UTType> = [
        .text, .plainText, .utf8PlainText, .utf16PlainText, .utf16ExternalPlainText, .html, .rtf, .rtfd, .flatRTFD, .webArchive, .url,
    ]

    /// Whether the provider holds something to attach. Videos only count with `videos` (`ChatVideoSending`).
    static func holdsFile(_ provider: NSItemProvider, videos: Bool) -> Bool {
        let types = provider.registeredContentTypes
        if !videos, types.contains(where: { $0.conforms(to: .movie) }) { return false }
        if types.contains(where: { $0.conforms(to: .image) || $0.conforms(to: .fileURL) }) { return true }
        return fileType(of: provider) != nil
    }

    private static func fileType(of provider: NSItemProvider) -> UTType? {
        let types = provider.registeredContentTypes
        // A file URL comes with the file's own type, which for a text file is one of the text types.
        if types.contains(.fileURL) { return types.first { $0.conforms(to: .data) && !$0.conforms(to: .url) } }
        // A copied text file has a name and one type; copied text has no name, and usually several.
        let data = types.filter { $0.conforms(to: .data) }
        if provider.suggestedName != nil, data.count == 1, !data[0].conforms(to: .url) { return data[0] }
        guard textTypes.isDisjoint(with: types) else { return nil }
        return types.first { $0.conforms(to: .data) && !$0.conforms(to: .url) && !$0.isDynamic }
    }

    /// The file as the composer stages it, under its own name, or nil when it can't be read.
    static func attachment(from provider: NSItemProvider) async -> ChatAttachment? {
        let name = provider.suggestedName
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let original: ChatAttachment? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    continuation.resume(returning: url.flatMap { $0.isFileURL ? try? attachment(copying: $0, name: $0.lastPathComponent, type: nil) : nil })
                }
            }
            if let original { return original }
        }
        guard let type = fileType(of: provider) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(for: type) { url, _, _ in
                continuation.resume(returning: url.flatMap { try? attachment(copying: $0, name: name ?? $0.lastPathComponent, type: type) })
            }
        }
    }

    /// Copied out of `url` (the system deletes its copy once the callback returns), then mapped rather than read.
    private static func attachment(copying url: URL, name: String, type: UTType?) throws -> ChatAttachment {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let filename = filename(name, type: type)
        let copy = FileManager.default.temporaryDirectory.appending(path: "picked-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: url, to: copy)
        let fileType = UTType(filenameExtension: (filename as NSString).pathExtension) ?? type
        return try ChatAttachment(
            data: Data(contentsOf: copy, options: .mappedIfSafe),
            mimeType: fileType?.preferredMIMEType ?? "application/octet-stream",
            filename: filename,
            isImage: false,
        )
    }

    /// The name with the type's extension, which the system leaves off a suggested name ("Invoice" for Invoice.pdf).
    static func filename(_ name: String, type: UTType?) -> String {
        guard let type, let fileExtension = type.preferredFilenameExtension else { return name }
        if let named = UTType(filenameExtension: (name as NSString).pathExtension), !named.isDynamic, named.conforms(to: type) { return name }
        return "\(name).\(fileExtension)"
    }
}
