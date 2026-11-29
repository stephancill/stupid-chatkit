@testable import StupidChatKit
import SwiftUI
import UIKit
import XCTest

@MainActor
final class ChatBottomInsetTests: XCTestCase {
    /// An app's own bar at the bottom (`chatBottomInset`) becomes the chat's extra bottom safe area, which the composer
    /// and the list follow, and goes when the bar does.
    func testChatBottomInsetIsTheChatsExtraBottomSafeArea() throws {
        let viewModel = try QuietChat(network: .apron, chatKey: "test:bottom-inset", title: "Chat", subtitle: "", canReply: false, draftStore: ChatDraftStore(defaults: XCTUnwrap(UserDefaults(suiteName: "ChatBottomInsetTests"))))
        let inset = Inset(value: 52)
        let host = UIHostingController(rootView: InsetChat(viewModel: viewModel, inset: inset))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        let chat = try XCTUnwrap(waitForChat(in: host))
        XCTAssertEqual(chat.additionalSafeAreaInsets.bottom, 52)

        inset.value = 0
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(chat.additionalSafeAreaInsets.bottom, 0)
    }

    /// A chat with nothing to load.
    final class QuietChat: ChatViewModel {
        override func connect() async {}
    }

    @Observable final class Inset {
        var value: CGFloat
        init(value: CGFloat) {
            self.value = value
        }
    }

    struct InsetChat: View {
        let viewModel: ChatViewModel
        let inset: Inset

        var body: some View {
            NavigationStack {
                ChatView(viewModel: viewModel)
            }
            .environment(\.chatBottomInset, inset.value)
        }
    }

    private func waitForChat(in root: UIViewController) -> ChatViewController? {
        for _ in 0 ..< 20 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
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
