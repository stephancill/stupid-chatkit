@testable import StupidChatKit
import UIKit
import XCTest

@MainActor
final class ChatMarkdownTests: XCTestCase {
    private func text(_ markdown: String) -> String {
        String(ChatMarkdown.parse(markdown).characters)
    }

    /// Each block's text, with what it is.
    private func blocks(_ markdown: String) -> [String] {
        let parsed = ChatMarkdown.parse(markdown)
        return parsed.runs[ChatMarkdownBlockAttribute.self].compactMap { block, range in
            block.map { "\($0): \(String(parsed[range].characters).trimmingCharacters(in: .newlines))" }
        }
    }

    private func rendered(_ markdown: String) -> NSAttributedString {
        ChatAttributedText.make(
            ChatMarkdown.parse(markdown), color: .label, linkColor: .link, codeBackground: .gray, underlinesMentions: false,
            mentionPattern: nil, mentionNames: [:], redactsMentions: false, font: .systemFont(ofSize: 17), formatsQuotes: true,
        )
    }

    func testPlainTextAndInlineMarkdownAreKept() {
        for plain in ["", "hello", "a\nb\n\nc", "5 - 3 = 2", "#hashtag", "1.5 kg", "a | b", "*", "-", "2024.", "x\n"] {
            XCTAssertEqual(text(plain), plain)
        }
        XCTAssertEqual(text("**bold** and `code`\nover *two\nlines*"), "bold and code\nover two\nlines")
    }

    func testHeadings() throws {
        XCTAssertEqual(text("Before.\n\n## Search **now** ##\nAfter."), "Before.\n\nSearch now\nAfter.")
        XCTAssertEqual(blocks("## Search now\nAfter."), ["heading(level: 2): Search now"])
        let heading = rendered("## Big\nsmall")
        let big = try XCTUnwrap(heading.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        let small = heading.attribute(.font, at: heading.length - 1, effectiveRange: nil) as! UIFont
        XCTAssertGreaterThan(big.pointSize, small.pointSize)
        XCTAssertTrue(big.fontDescriptor.symbolicTraits.contains(.traitBold))
    }

    func testLists() {
        XCTAssertEqual(text("- one\n  - two\n10. ten\n- [x] done\n- [ ] not"), "•\tone\n•\ttwo\n10.\tten\n☑\tdone\n☐\tnot")
        XCTAssertEqual(blocks("- one\n  - two"), ["item(depth: 0, marker: \"•\"): •\tone", "item(depth: 1, marker: \"•\"): •\ttwo"])
        XCTAssertEqual(text("1. one\n   more\n\n   and more\nAfter"), "1.\tone\n\tmore\n\n\tand more\nAfter")

        let list = rendered("- one\n  - two\n100. hundred")
        func style(at text: String) -> NSParagraphStyle {
            list.attribute(.paragraphStyle, at: (list.string as NSString).range(of: text).location, effectiveRange: nil) as! NSParagraphStyle
        }
        XCTAssertGreaterThan(style(at: "one").headIndent, 0)
        XCTAssertGreaterThan(style(at: "two").headIndent, style(at: "one").headIndent)
        XCTAssertGreaterThan(style(at: "hundred").headIndent, style(at: "one").headIndent)
    }

    func testCode() {
        XCTAssertEqual(text("Run:\n```sh\n# not a heading\n> not a quote\n- not an item\n```\nDone"), "Run:\n# not a heading\n> not a quote\n- not an item\nDone")
        XCTAssertEqual(blocks("```\n**x**"), ["code: **x**"], "still being written")
        XCTAssertEqual(rendered("```\n> x https://a.com\n```").string, "> x https://a.com")
        XCTAssertNil(rendered("```\nhttps://a.com\n```").attribute(.chatLink, at: 0, effectiveRange: nil))
    }

    func testTables() {
        XCTAssertEqual(text("| Name | What |\n|---|:--|\n| `a` | one \\| two |\n| b | three |\nAfter"), "a\none | two\n\nb\nthree\nAfter")
        XCTAssertEqual(text("Repo | Branch | Commit\n--- | --- | ---\nx | main | 1"), "x\nBranch: main\nCommit: 1")
    }

    func testQuotesAndRules() {
        let quote = rendered("> quoted\nnot")
        XCTAssertEqual(quote.string, "quoted\nnot")
        let newline = quote.attribute(.paragraphStyle, at: 6, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(newline?.headIndent, ChatAttributedText.quoteIndent, "the whole paragraph is indented")
        XCTAssertNil(quote.attribute(.paragraphStyle, at: 7, effectiveRange: nil))
        XCTAssertEqual(text("a\n\n---\n\nb"), "a\n\n\nb")
    }
}
