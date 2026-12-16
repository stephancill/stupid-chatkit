import Foundation
@testable import StupidChatKit
import Testing
import UIKit
import UniformTypeIdentifiers

@MainActor
struct ChatPastedFilesTests {
    private nonisolated func provider(_ types: [UTType], data: Data = Data("contents".utf8), name: String? = nil) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = name
        for type in types {
            provider.registerDataRepresentation(for: type, visibility: .all) { completion in
                completion(data, nil)
                return nil
            }
        }
        return provider
    }

    @Test func `files attach and text does not`() {
        for type in [UTType.pdf, .zip, .json, .commaSeparatedText, .png] {
            #expect(ChatPastedFiles.holdsFile(provider([type]), videos: false), "\(type)")
        }
        #expect(!ChatPastedFiles.holdsFile(provider([.utf8PlainText]), videos: true))
        #expect(!ChatPastedFiles.holdsFile(provider([.webArchive, .html, .rtf, .utf8PlainText]), videos: true))
        #expect(!ChatPastedFiles.holdsFile(provider([.url, .utf8PlainText]), videos: true))
        #expect(!ChatPastedFiles.holdsFile(provider([.pdf, .rtf, .utf8PlainText]), videos: true))
        #expect(ChatPastedFiles.holdsFile(provider([.fileURL, .plainText]), videos: true))
    }

    @Test func `a text file is told from text by its name`() async throws {
        nonisolated(unsafe) let notes = provider([.plainText], name: "notes")
        #expect(ChatPastedFiles.holdsFile(notes, videos: false))
        let file = try #require(await ChatPastedFiles.attachment(from: notes))
        #expect(file.filename == "notes.txt")
        #expect(!ChatPastedFiles.holdsFile(provider([.plainText]), videos: false))
        #expect(!ChatPastedFiles.holdsFile(provider([.url], name: "Example"), videos: false))
    }

    @Test func `videos need the ability`() {
        #expect(!ChatPastedFiles.holdsFile(provider([.mpeg4Movie]), videos: false))
        #expect(ChatPastedFiles.holdsFile(provider([.mpeg4Movie]), videos: true))
    }

    @Test func `a file keeps its name and type`() async throws {
        nonisolated(unsafe) let invoice = provider([.pdf], name: "Invoice")
        let file = try #require(await ChatPastedFiles.attachment(from: invoice))
        #expect(file == ChatAttachment(data: Data("contents".utf8), mimeType: "application/pdf", filename: "Invoice.pdf", isImage: false))
    }

    @Test func `extensions are added once`() {
        #expect(ChatPastedFiles.filename("Invoice.pdf", type: .pdf) == "Invoice.pdf")
        #expect(ChatPastedFiles.filename("Report v1.2", type: .pdf) == "Report v1.2.pdf")
        #expect(ChatPastedFiles.filename("notes.md", type: nil) == "notes.md")
    }

    @Test func `pasting hands over only the files`() {
        defer { UIPasteboard.general.items = [] }
        let textView = ChatComposerTextView()
        var pasted: [NSItemProvider] = []
        textView.isPastedFile = { ChatPastedFiles.holdsFile($0, videos: false) }
        textView.onPasteFiles = { pasted = $0 }
        UIPasteboard.general.items = [[UTType.pdf.identifier: Data("%PDF".utf8)], [UTType.utf8PlainText.identifier: "hello"]]
        #expect(textView.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil))
        textView.paste(nil)
        #expect(pasted.count == 1)
        #expect(textView.text.isEmpty)
    }
}
