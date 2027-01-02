@testable import StupidChatKit
import UIKit
import XCTest

@MainActor
final class ChatMessageCellTests: XCTestCase {
    private func fittedHeight(of cell: ChatListRowView, width: CGFloat) -> CGFloat {
        cell.contentView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel,
        ).height
    }

    /// A system caption sizes its cell: a long one used to overflow into the messages after it.
    func testSystemCaptionSizesTheCell() {
        let width: CGFloat = 390
        let text = String(repeating: "Could not connect to the server. ", count: 30)
        let body = NSAttributedString(string: text, attributes: [.font: UIFont.preferredFont(forTextStyle: .footnote)])
        let message = ChatMessage(
            id: "notice",
            sender: ChatUser(id: "system", name: nil, avatarURL: nil, isSystem: true),
            timestamp: Date(),
            text: text,
            isOwn: false,
            isNotice: true,
        )
        let cell = ChatMessageCell(frame: CGRect(x: 0, y: 0, width: width, height: 44))
        cell.configure(
            message: message,
            layout: ChatBubbleLayout(isOwn: false, isSystem: true, showsName: false, showsAvatar: false, startsGroup: true),
            reply: nil,
            avatarURL: nil,
            body: body,
            embeds: [],
            reactions: [],
            actions: .init(),
            availableWidth: width,
        )
        let textHeight = body.boundingRect(with: CGSize(width: width * 0.85, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height
        XCTAssertGreaterThanOrEqual(fittedHeight(of: cell, width: width), ceil(textHeight))
    }

    /// A reused cell sizes to the bubble again after showing a system caption.
    func testBubbleSizesTheCellAfterACaption() {
        let width: CGFloat = 390
        let cell = ChatMessageCell(frame: CGRect(x: 0, y: 0, width: width, height: 44))
        let caption = NSAttributedString(string: "Today", attributes: [.font: UIFont.preferredFont(forTextStyle: .footnote)])
        cell.configure(
            message: ChatMessage(id: "c", sender: ChatUser(id: "system", name: nil, avatarURL: nil, isSystem: true), timestamp: nil, text: "Today", isOwn: false, isNotice: true),
            layout: ChatBubbleLayout(isOwn: false, isSystem: true, showsName: false, showsAvatar: false, startsGroup: true),
            reply: nil, avatarURL: nil, body: caption, embeds: [], reactions: [], actions: .init(), availableWidth: width,
        )
        let text = String(repeating: "A long message in a bubble. ", count: 20)
        let body = NSAttributedString(string: text, attributes: [.font: UIFont.preferredFont(forTextStyle: .body)])
        cell.configure(
            message: ChatMessage(id: "m", sender: ChatUser(id: "ada", name: "Ada", avatarURL: nil), timestamp: Date(), text: text, isOwn: false),
            layout: ChatBubbleLayout(isOwn: false, isSystem: false, showsName: false, showsAvatar: true, startsGroup: true),
            reply: nil, avatarURL: nil, body: body, embeds: [], reactions: [], actions: .init(), availableWidth: width,
        )
        let textHeight = body.boundingRect(with: CGSize(width: width * 0.8, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height
        XCTAssertGreaterThanOrEqual(fittedHeight(of: cell, width: width), ceil(textHeight))
    }

    /// Text starting with a quote or a list was measured a line short, which cut off its end under the time.
    func testIndentedTextSizesTheCell() {
        let width: CGFloat = 402
        let font = UIFont.preferredFont(forTextStyle: .body)
        for (marker, words) in ["> ", "- "].flatMap({ marker in (1 ... 40).map { (marker, $0) } }) {
            let markdown = marker + Array(repeating: "quoted", count: words).joined(separator: " ") + "\n\nhmm what about using some kind of tunnel for that"
            let body = ChatAttributedText.make(
                ChatMarkdown.parse(markdown), color: .label, linkColor: .link, codeBackground: .gray, underlinesMentions: false,
                mentionPattern: nil, mentionNames: [:], redactsMentions: false, font: font, formatsQuotes: true,
            )
            let cell = ChatMessageCell(frame: CGRect(x: 0, y: 0, width: width, height: 44))
            cell.configure(
                message: ChatMessage(id: "q", sender: ChatUser(id: "ada", name: "Ada", avatarURL: nil), timestamp: Date(), text: markdown, isOwn: false),
                layout: ChatBubbleLayout(isOwn: false, isSystem: false, showsName: false, showsAvatar: true, startsGroup: true),
                reply: nil, avatarURL: nil, body: body, embeds: [], reactions: [], actions: .init(), availableWidth: width,
            )
            cell.frame.size.height = fittedHeight(of: cell, width: width)
            cell.layoutIfNeeded()
            guard let label = Self.label(in: cell), let text = label.attributedText else { return XCTFail("no text") }

            let storage = NSTextStorage(attributedString: text)
            let layoutManager = NSLayoutManager()
            let container = NSTextContainer(size: CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            storage.addLayoutManager(layoutManager)
            layoutManager.ensureLayout(for: container)
            // The two differ by a point or two in line spacing, never by a line.
            XCTAssertGreaterThan(label.bounds.height + font.lineHeight / 2, layoutManager.usedRect(for: container).height, "\(words) words after \(marker)")
        }
    }

    private static func label(in view: UIView) -> ChatLinkLabel? {
        view as? ChatLinkLabel ?? view.subviews.lazy.compactMap(label).first
    }

    /// A post sizes its cell, shows twelve lines of a long text until opened, and its quote adds to it.
    func testPostSizesTheCellAndOpensToItsWholeText() {
        let width: CGFloat = 390
        let long = String(repeating: "A long post that runs on for a while. ", count: 30)
        func height(_ post: ChatPost, expanded: Bool) -> CGFloat {
            let cell = ChatMessageCell(frame: CGRect(x: 0, y: 0, width: width, height: 44))
            var actions = ChatMessageCell.Actions()
            actions.isEmbedExpanded = { _ in expanded }
            cell.configure(
                message: ChatMessage(id: "p", sender: ChatUser(id: "ada", name: "Ada", avatarURL: nil), timestamp: Date(), text: nil, embeds: [.post(post)], isOwn: false),
                layout: ChatBubbleLayout(isOwn: false, isSystem: false, showsName: false, showsAvatar: true, startsGroup: true),
                reply: nil, avatarURL: nil, body: nil, embeds: [.post(post)], reactions: [], actions: actions, availableWidth: width,
            )
            return fittedHeight(of: cell, width: width)
        }
        let short = ChatPost(authorName: "Ada", authorHandle: "@ada", isVerified: true, date: Date(), text: "Hello")
        let collapsed = height(ChatPost(authorName: "Ada", text: long), expanded: false)
        let expanded = height(ChatPost(authorName: "Ada", text: long), expanded: true)
        let quoting = height(ChatPost(authorName: "Ada", text: "Hello", quoted: ChatPost(authorName: "Grace", text: "Quoted")), expanded: false)
        let lineHeight = UIFont.preferredFont(forTextStyle: .subheadline).lineHeight
        XCTAssertGreaterThan(height(short, expanded: false), 36 + 20, "the header and the frame's margins")
        XCTAssertGreaterThanOrEqual(collapsed, 12 * lineHeight)
        XCTAssertGreaterThan(expanded, collapsed + lineHeight)
        XCTAssertGreaterThan(quoting, height(short, expanded: false) + lineHeight)
    }

    func testPostDateReadsLikeANetworks() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        XCTAssertEqual(ChatMessageCell.postDate(now.addingTimeInterval(-30), now: now, calendar: calendar), "now")
        XCTAssertEqual(ChatMessageCell.postDate(now.addingTimeInterval(-5 * 60), now: now, calendar: calendar), "5m")
        XCTAssertEqual(ChatMessageCell.postDate(now.addingTimeInterval(-3 * 3600), now: now, calendar: calendar), "3h")
        XCTAssertFalse(ChatMessageCell.postDate(now.addingTimeInterval(-3 * 86400), now: now, calendar: calendar).contains("20"), "no year within this year")
        XCTAssertTrue(ChatMessageCell.postDate(now.addingTimeInterval(-400 * 86400), now: now, calendar: calendar).contains("2025"))
    }

    func testPostCountsReadLikeXs() {
        let counts = [0, 999, 1000, 1250, 1299, 12345, 123_456, 999_999, 3_450_000, 2_100_000_000]
        XCTAssertEqual(counts.map { ChatMessageCell.compactCount($0, locale: Locale(identifier: "en_US")) }, ["0", "999", "1K", "1.2K", "1.2K", "12K", "123K", "999K", "3.4M", "2.1B"])
    }

    /// Counts add a row under the post; with none to show, there is no row.
    func testPostCountsAddARow() {
        let width: CGFloat = 390
        func height(_ counts: ChatPost.Counts?) -> CGFloat {
            let post = ChatPost(authorName: "Ada", text: "Hello", counts: counts)
            let cell = ChatMessageCell(frame: CGRect(x: 0, y: 0, width: width, height: 44))
            cell.configure(
                message: ChatMessage(id: "p", sender: ChatUser(id: "ada", name: "Ada", avatarURL: nil), timestamp: Date(), text: nil, embeds: [.post(post)], isOwn: false),
                layout: ChatBubbleLayout(isOwn: false, isSystem: false, showsName: false, showsAvatar: true, startsGroup: true),
                reply: nil, avatarURL: nil, body: nil, embeds: [.post(post)], reactions: [], actions: .init(), availableWidth: width,
            )
            return fittedHeight(of: cell, width: width)
        }
        XCTAssertGreaterThan(height(ChatPost.Counts(replies: 3, reposts: 10, likes: 1250)), height(nil) + 10)
        XCTAssertEqual(height(ChatPost.Counts(replies: nil, reposts: nil, likes: nil)), height(nil))
    }

    /// A message reloaded with its photo's URL signed again keeps showing the photo while the new URL loads.
    func testPhotoStaysWhenItsURLIsSignedAgain() async throws {
        let width: CGFloat = 390
        let file = FileManager.default.temporaryDirectory.appending(path: "chat-cell-photo-\(UUID().uuidString).png")
        let data = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }.pngData())
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let first = try XCTUnwrap(URL(string: file.absoluteString + "?ex=1"))
        let resigned = try XCTUnwrap(URL(string: file.absoluteString + "?ex=2"))
        XCTAssertTrue(ChatMessageCell.isSameFile(first, resigned))
        XCTAssertFalse(ChatMessageCell.isSameFile(first, file.deletingLastPathComponent().appending(path: "other.png")))
        _ = await ChatMediaImageCache.shared.load(first)

        let cell = ChatMessageCell(frame: CGRect(x: 0, y: 0, width: width, height: 44))
        func configure(_ url: URL) {
            let embed = ChatEmbed.image(url: url, aspectRatio: 1, alt: nil, link: nil, opensViewer: true)
            cell.configure(
                message: ChatMessage(id: "photo", sender: ChatUser(id: "ada", name: "Ada", avatarURL: nil), timestamp: Date(), text: nil, embeds: [embed], isOwn: false),
                layout: ChatBubbleLayout(isOwn: false, isSystem: false, showsName: false, showsAvatar: true, startsGroup: true),
                reply: nil, avatarURL: nil, body: nil, embeds: [embed], reactions: [], actions: .init(), availableWidth: width,
            )
        }
        func photo() -> UIImageView? {
            var views: [UIView] = [cell.contentView]
            while let view = views.popLast() {
                if let imageView = view as? UIImageView, imageView.isUserInteractionEnabled { return imageView }
                views += view.subviews
            }
            return nil
        }
        configure(first)
        XCTAssertNotNil(photo()?.image)
        configure(resigned)
        XCTAssertNotNil(photo()?.image)
    }

    /// Reactions wrap into lines that fill before the next, rather than overflowing the bubble into the time.
    func testReactionsWrapIntoLines() {
        let wrapped = ChatMessageCell.reactionLines(widths: [60, 60, 60, 60, 60], spacing: 6, maxWidth: 200, timeWidth: 50)
        XCTAssertEqual(wrapped.lines, [0 ..< 3, 3 ..< 5])
        XCTAssertEqual(wrapped.lineWidths, [192, 126])
        XCTAssertTrue(wrapped.timeFits)

        // The time takes a line of its own when the last line leaves it no room.
        let full = ChatMessageCell.reactionLines(widths: [60, 60, 60], spacing: 6, maxWidth: 200, timeWidth: 50)
        XCTAssertEqual(full.lines, [0 ..< 3])
        XCTAssertFalse(full.timeFits)

        // A chip wider than a line takes one of its own.
        let wide = ChatMessageCell.reactionLines(widths: [250, 40], spacing: 6, maxWidth: 200, timeWidth: 0)
        XCTAssertEqual(wide.lines, [0 ..< 1, 1 ..< 2])

        XCTAssertEqual(ChatMessageCell.reactionLines(widths: [], maxWidth: 200, timeWidth: 50).lines, [])
    }

    /// Every reaction shows, inside the bubble, however many there are.
    func testManyReactionsStayInsideTheBubble() {
        let width: CGFloat = 390
        let cell = ChatMessageCell(frame: CGRect(x: 0, y: 0, width: width, height: 44))
        let reactions = ["👆", "🔥", "🫡", "🎈", "🖖", "😂", "❤️", "👍", "🙏"].enumerated().map {
            ChatReaction(emoji: $0.element, count: $0.offset + 1, includesYou: $0.offset == 0)
        }
        let body = NSAttributedString(string: "Happy Thanksgiving!", attributes: [.font: UIFont.preferredFont(forTextStyle: .body)])
        cell.configure(
            message: ChatMessage(id: "m", sender: ChatUser(id: "ada", name: "Ada", avatarURL: nil), timestamp: Date(), text: body.string, isOwn: false),
            layout: ChatBubbleLayout(isOwn: false, isSystem: false, showsName: true, showsAvatar: true, startsGroup: true),
            reply: nil, avatarURL: nil, body: body, embeds: [], reactions: reactions, actions: .init(), availableWidth: width,
        )
        let height = fittedHeight(of: cell, width: width)
        cell.frame.size.height = height
        cell.layoutIfNeeded()
        var chips: [UIButton] = []
        var views: [UIView] = [cell.contentView]
        while let view = views.popLast() {
            if let button = view as? UIButton, button.accessibilityLabel?.contains(", ") == true { chips.append(button) }
            views += view.subviews
        }
        XCTAssertEqual(chips.count, reactions.count)
        var bubble: UIView = chips[0]
        while let parent = bubble.superview, parent !== cell.contentView {
            bubble = parent
        }
        let rows = Set(chips.map { $0.convert($0.bounds, to: cell.contentView).minY })
        XCTAssertGreaterThan(rows.count, 1)
        for chip in chips {
            let frame = chip.convert(chip.bounds, to: cell.contentView)
            XCTAssertGreaterThanOrEqual(frame.minX, bubble.frame.minX)
            XCTAssertLessThanOrEqual(frame.maxX, bubble.frame.maxX)
            XCTAssertLessThanOrEqual(frame.maxY, height)
        }
    }

    /// A touch beside the bubble lands on the row, which is then asked about the list's scrolling too: it refuses only
    /// its own swipe to reply.
    func testARowLetsTheListScrollFromBesideItsBubble() {
        let cell = ChatMessageCell(frame: CGRect(x: 0, y: 0, width: 390, height: 44))
        XCTAssertTrue(cell.gestureRecognizerShouldBegin(UIScrollView().panGestureRecognizer))
    }

    private func configureSteps(_ cell: ChatMessageCell, _ steps: [ChatActivity], open: Set<Int>) {
        var actions = ChatMessageCell.Actions()
        actions.isEmbedExpanded = { open.contains($0) }
        cell.configure(
            message: ChatMessage(id: "steps", sender: ChatUser(id: "ada", name: "Ada", avatarURL: nil), timestamp: Date(), text: nil, isOwn: false),
            layout: ChatBubbleLayout(isOwn: false, isSystem: false, showsName: false, showsAvatar: true, startsGroup: true),
            reply: nil, avatarURL: nil, body: nil, embeds: [.activity(ChatActivity(title: "Working", systemImage: "list.bullet", steps: steps))],
            reactions: [], actions: actions, availableWidth: 390,
        )
        cell.layoutIfNeeded()
    }

    private func activityViews(in view: UIView) -> [ChatActivityView] {
        view.subviews.flatMap { ($0 as? ChatActivityView).map { [$0] } ?? activityViews(in: $0) }
    }

    /// A step added to an open group leaves the rows already there: rebuilding them all froze long groups.
    func testAnotherStepKeepsTheOpenGroupsRows() throws {
        let cell = ChatMessageCell(frame: CGRect(x: 0, y: 0, width: 390, height: 44))
        let steps = (0 ..< 4).map { ChatActivity(title: "Step \($0)", systemImage: "brain", detail: "Detail \($0)") }
        configureSteps(cell, Array(steps.prefix(3)), open: [0])
        let group = try XCTUnwrap(activityViews(in: cell).first)
        let rows = group.stepViews
        XCTAssertEqual(rows.count, 3)
        let height = fittedHeight(of: cell, width: 390)

        configureSteps(cell, steps, open: [0])
        XCTAssertTrue(activityViews(in: cell).first === group)
        XCTAssertEqual(group.stepViews.count, 4)
        XCTAssertTrue(zip(rows, group.stepViews).allSatisfy { $0 === $1 })
        XCTAssertGreaterThan(fittedHeight(of: cell, width: 390), height)
    }

    /// Steps' details open and close, and closing the group takes its rows away.
    func testOpeningAStepGrowsTheCell() {
        let cell = ChatMessageCell(frame: CGRect(x: 0, y: 0, width: 390, height: 44))
        let steps = (0 ..< 3).map { ChatActivity(title: "Step \($0)", systemImage: "brain", detail: String(repeating: "Some detail. ", count: 30)) }
        configureSteps(cell, steps, open: [0])
        let listed = fittedHeight(of: cell, width: 390)
        configureSteps(cell, steps, open: [0, 10001])
        XCTAssertGreaterThan(fittedHeight(of: cell, width: 390), listed + 40)
        configureSteps(cell, steps, open: [0])
        XCTAssertEqual(fittedHeight(of: cell, width: 390), listed, accuracy: 0.5)
        configureSteps(cell, steps, open: [])
        XCTAssertLessThan(fittedHeight(of: cell, width: 390), listed)
        XCTAssertEqual(activityViews(in: cell).first?.stepViews.count, 0)
    }

    /// In a wide window a bubble stops at a readable width, as in Telegram; on a phone the row's share still decides.
    func testBubbleWidthIsCappedInWideWindows() {
        XCTAssertEqual(ChatMessageCell.maxContentWidth(availableWidth: 1400, isOwn: false), ChatMessageCell.maxBubbleWidth - 24)
        XCTAssertEqual(ChatMessageCell.maxContentWidth(availableWidth: 1400, isOwn: true), ChatMessageCell.maxBubbleWidth - 24)
        XCTAssertEqual(ChatMessageCell.maxContentWidth(availableWidth: 390, isOwn: true), 390 * 0.8 - 24)
    }
}
