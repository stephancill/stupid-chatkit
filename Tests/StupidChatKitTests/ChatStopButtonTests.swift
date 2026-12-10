@testable import StupidChatKit
import SwiftUI
import UIKit
import XCTest

@MainActor
final class ChatStopButtonTests: XCTestCase {
    /// While the adapter is busy the button stops it with an empty composer, and sends with something written.
    func testBusyComposerStopsWhenEmptyAndSendsWhenNot() throws {
        let viewModel = try BusyChat(network: .apron, chatKey: "test:stop-button", title: "Chat", subtitle: "", canReply: false, draftStore: ChatDraftStore(defaults: XCTUnwrap(UserDefaults(suiteName: "ChatStopButtonTests"))))
        viewModel.draft = ""
        let host = UIHostingController(rootView: NavigationStack { ChatView(viewModel: viewModel) })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        wait(1)
        XCTAssertNil(button("Stop", in: window))

        viewModel.isBusy = true
        wait(0.4)
        try XCTUnwrap(button("Stop", in: window)).sendActions(for: .primaryActionTriggered)
        XCTAssertEqual(viewModel.stops, 1)

        viewModel.draft = "One more thing"
        wait(0.4)
        XCTAssertNil(button("Stop", in: window))
        try XCTUnwrap(button("Send", in: window)).sendActions(for: .primaryActionTriggered)
        wait(0.4)
        XCTAssertEqual(viewModel.sent, ["One more thing"])
        XCTAssertEqual(viewModel.stops, 1)
        XCTAssertEqual(try XCTUnwrap(button("Stop", in: window)).alpha, 1)
    }

    final class BusyChat: ChatViewModel {
        var stops = 0
        var sent: [String] = []
        override func connect() async {}
        override func stopBusyWork() {
            stops += 1
        }

        override func send() async {
            sent.append(draft)
            draft = ""
        }
    }

    private var window: UIWindow?

    private func wait(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func button(_ label: String, in view: UIView) -> UIButton? {
        if let button = view as? UIButton, button.accessibilityLabel == label, !button.isHidden { return button }
        return view.subviews.lazy.compactMap { self.button(label, in: $0) }.first
    }
}
