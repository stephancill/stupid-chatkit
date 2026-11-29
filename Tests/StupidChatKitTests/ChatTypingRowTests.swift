@testable import StupidChatKit
import SwiftUI
import UIKit
import XCTest

@MainActor
final class ChatTypingRowTests: XCTestCase {
    /// Typing that stops at once (an assistant between its reply and the end of its run) never adds the row, and
    /// typing that lasts does.
    func testTypingRowComesOnceTypingLasts() throws {
        let (viewModel, list) = try openChat()
        viewModel.publish(history: [message("1")], reactions: [:])
        wait(0.1)
        XCTAssertEqual(itemCount(list), 1)

        viewModel.typingNames = ["Ana"]
        wait(0.05)
        XCTAssertEqual(itemCount(list), 1, "the row came before typing lasted")
        viewModel.typingNames = []
        wait(0.5)
        XCTAssertEqual(itemCount(list), 1, "typing that stopped at once showed the row")

        viewModel.typingNames = ["Ana"]
        wait(0.5)
        XCTAssertEqual(itemCount(list), 2)
    }

    /// Typing stops just before the typed message arrives: the row stays until the message takes its place, so the
    /// list changes once.
    func testTypedMessageReplacesTypingRow() throws {
        let (viewModel, list) = try openChat()
        viewModel.publish(history: [message("1")], reactions: [:])
        viewModel.typingNames = ["Ana"]
        wait(0.5)
        XCTAssertEqual(itemCount(list), 2)

        viewModel.typingNames = []
        wait(0.01)
        XCTAssertEqual(itemCount(list), 2, "the row went before the message came")
        viewModel.publish(history: [message("1"), message("2")], reactions: [:])
        XCTAssertEqual(itemCount(list), 2, "the message didn't take the row's place")
        wait(0.5)
        XCTAssertEqual(itemCount(list), 2)
    }

    /// Typing that stops without a message takes the row away.
    func testTypingRowGoesWhenTypingStops() throws {
        let (viewModel, list) = try openChat()
        viewModel.publish(history: [message("1")], reactions: [:])
        viewModel.typingNames = ["Ana"]
        wait(0.5)
        viewModel.typingNames = []
        wait(0.5)
        XCTAssertEqual(itemCount(list), 1)
    }

    /// The typing row's avatar is the typer's from their newest message, or the one-to-one chat's person's.
    func testTypingUserComesFromMessagesOrTheChatsPerson() throws {
        let (viewModel, _) = try openChat()
        let photo = URL(string: "https://example.com/ana.jpg")
        viewModel.publish(history: [
            ChatMessage(id: "1", sender: ChatUser(id: "ana", name: "Ana", avatarURL: nil), timestamp: Date(), text: "Hi", isOwn: false),
            ChatMessage(id: "2", sender: ChatUser(id: "ana", name: "Ana", avatarURL: photo), timestamp: Date(), text: "Hi", isOwn: false),
            ChatMessage(id: "3", sender: ChatUser(id: "me", name: "Bo", avatarURL: nil), timestamp: Date(), text: "Hi", isOwn: true),
        ], reactions: [:])
        XCTAssertEqual(viewModel.typingUser(named: "Ana")?.avatarURL, photo)
        XCTAssertNil(viewModel.typingUser(named: "Bo"), "the user's own messages named the typer")

        viewModel.avatarUserId = "cy"
        viewModel.avatarURL = URL(string: "https://example.com/cy.jpg")
        XCTAssertEqual(viewModel.typingUser(named: "Cy")?.id, "cy")
        XCTAssertEqual(viewModel.typingUser(named: "Cy")?.avatarURL, viewModel.avatarURL)
    }

    /// A chat with nothing to load.
    final class QuietChat: ChatViewModel {
        override func connect() async {}
    }

    private var window: UIWindow?

    private func openChat() throws -> (ChatViewModel, UICollectionView) {
        let viewModel = try QuietChat(network: .apron, chatKey: "test:typing-row", title: "Chat", subtitle: "", canReply: false, draftStore: ChatDraftStore(defaults: XCTUnwrap(UserDefaults(suiteName: "ChatTypingRowTests"))))
        let host = UIHostingController(rootView: NavigationStack { ChatView(viewModel: viewModel) })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        let chat = try XCTUnwrap(waitForChat(in: host))
        return try (viewModel, XCTUnwrap(collectionView(in: chat.view)))
    }

    private func message(_ id: String) -> ChatMessage {
        ChatMessage(id: id, sender: ChatUser(id: "ana", name: "Ana", avatarURL: nil), timestamp: Date(), text: "Message \(id)", isOwn: false)
    }

    private func itemCount(_ list: UICollectionView) -> Int {
        (0 ..< list.numberOfSections).reduce(0) { $0 + list.numberOfItems(inSection: $1) }
    }

    private func wait(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func collectionView(in view: UIView) -> UICollectionView? {
        if let list = view as? UICollectionView { return list }
        for subview in view.subviews {
            if let list = collectionView(in: subview) { return list }
        }
        return nil
    }

    private func waitForChat(in root: UIViewController) -> ChatViewController? {
        for _ in 0 ..< 20 {
            wait(0.1)
            if let chat = find(in: root) { return chat }
        }
        return nil
    }

    private func find(in controller: UIViewController) -> ChatViewController? {
        if let chat = controller as? ChatViewController { return chat }
        for child in controller.children {
            if let chat = find(in: child) { return chat }
        }
        return nil
    }
}
