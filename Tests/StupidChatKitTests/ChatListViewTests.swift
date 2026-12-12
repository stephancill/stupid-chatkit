@testable import StupidChatKit
import UIKit
import XCTest

@MainActor
final class ChatListViewTests: XCTestCase {
    /// Rows of fixed heights, by id.
    private final class Rows: ChatListViewDelegate {
        var heights: [String: CGFloat] = [:]
        var defaultHeight: CGFloat = 50
        var made = 0
        var configured: [String] = []

        func chatList(_: ChatListView, kindOf _: String) -> String {
            "row"
        }

        func chatList(_: ChatListView, makeViewOfKind _: String) -> UIView {
            made += 1
            let view = UIView()
            let height = view.heightAnchor.constraint(equalToConstant: 0)
            height.priority = UILayoutPriority(999)
            height.identifier = "height"
            height.isActive = true
            return view
        }

        func chatList(_: ChatListView, configure view: UIView, for id: String) {
            configured.append(id)
            view.constraints.first { $0.identifier == "height" }?.constant = heights[id] ?? defaultHeight
        }

        func chatList(_: ChatListView, willReuse _: UIView) {}
        func chatListDidScroll(_: ChatListView) {}
        func chatListWillBeginDragging(_: ChatListView) {}
        func chatListDidEndScrolling(_: ChatListView) {}
        func chatListAnchorForLayout(_: ChatListView) -> ChatListView.Anchor? {
            nil
        }
    }

    private let size = CGSize(width: 320, height: 600)

    private func makeList(_ rows: Rows, in window: UIWindow? = nil) -> ChatListView {
        let list = ChatListView(frame: CGRect(origin: .zero, size: size))
        list.scrollView.contentInsetAdjustmentBehavior = .never
        list.delegate = rows
        window?.addSubview(list)
        list.layoutIfNeeded()
        return list
    }

    private func ids(_ range: Range<Int>) -> [String] {
        range.map { "m\($0)" }
    }

    func testOpensAtTheBottomWithOnlyTheRowsNearTheScreen() throws {
        let rows = Rows()
        let list = makeList(rows)
        list.apply(ids: ids(0 ..< 500), anchor: .bottom)

        XCTAssertEqual(try XCTUnwrap(list.frame(of: "m499")).maxY, 600)
        XCTAssertEqual(list.distanceFromBottom, 0)
        XCTAssertNil(list.distanceFromTop)
        XCTAssertNil(list.view(for: "m0"))
        XCTAssertLessThan(rows.made, 40)
    }

    func testAFewRowsSitAtTheBottom() throws {
        let rows = Rows()
        let list = makeList(rows)
        list.apply(ids: ids(0 ..< 3), anchor: .bottom)

        XCTAssertEqual(try XCTUnwrap(list.frame(of: "m2")).maxY, 600)
        XCTAssertEqual(try XCTUnwrap(list.frame(of: "m0")).minY, 450)
        XCTAssertEqual(list.distanceFromBottom, 0)
        XCTAssertEqual(list.distanceFromTop, 0)
    }

    func testEarlierHistoryLeavesTheScreenWhereItWas() throws {
        let rows = Rows()
        let list = makeList(rows)
        list.apply(ids: ids(100 ..< 200), anchor: .bottom)
        list.scroll(to: .item("m150", .top(inset: 0)), animated: false)
        let before = try XCTUnwrap(list.frame(of: "m152"))

        rows.defaultHeight = 80
        list.apply(ids: ids(0 ..< 200), anchor: .visible(.top))

        XCTAssertEqual(try XCTUnwrap(list.frame(of: "m152")), before)
        XCTAssertNotNil(list.view(for: "m149"))
    }

    func testAMessageArrivingAtTheBottomPushesTheRestUp() throws {
        let rows = Rows()
        let list = makeList(rows)
        list.apply(ids: ids(0 ..< 100), anchor: .bottom)
        rows.heights["m100"] = 70

        list.apply(ids: ids(0 ..< 101), anchor: .bottom)

        XCTAssertEqual(try XCTUnwrap(list.frame(of: "m100")), CGRect(x: 0, y: 530, width: 320, height: 70))
        XCTAssertEqual(try XCTUnwrap(list.frame(of: "m99")).maxY, 530)
    }

    func testAMessageArrivingWhileScrolledUpMovesNothing() throws {
        let rows = Rows()
        let list = makeList(rows)
        list.apply(ids: ids(0 ..< 100), anchor: .bottom)
        list.scroll(to: .item("m50", .center), animated: false)
        let before = try XCTUnwrap(list.frame(of: "m50"))

        list.apply(ids: ids(0 ..< 101), anchor: .visible(.top))

        XCTAssertEqual(try XCTUnwrap(list.frame(of: "m50")), before)
        XCTAssertGreaterThan(try XCTUnwrap(list.distanceFromBottom ?? .infinity), 100)
    }

    func testARowThatGrowsAboveTheScreenMovesNothingOnIt() throws {
        let rows = Rows()
        let list = makeList(rows)
        list.apply(ids: ids(0 ..< 100), anchor: .bottom)
        list.scroll(to: .item("m50", .top(inset: 0)), animated: false)
        let before = try XCTUnwrap(list.frame(of: "m51"))
        XCTAssertNotNil(list.view(for: "m45"))

        rows.heights["m45"] = 300
        list.reconfigure(["m45"], anchor: .visible(.top))

        XCTAssertEqual(try XCTUnwrap(list.frame(of: "m51")), before)
    }

    func testARowThatGrowsAtTheBottomStaysAboveTheComposer() throws {
        let rows = Rows()
        let list = makeList(rows)
        list.apply(ids: ids(0 ..< 100), anchor: .bottom)

        rows.heights["m99"] = 120
        list.reconfigure(["m99"], anchor: .bottom)

        XCTAssertEqual(try XCTUnwrap(list.frame(of: "m99")), CGRect(x: 0, y: 480, width: 320, height: 120))
        XCTAssertEqual(try XCTUnwrap(list.frame(of: "m98")).maxY, 480)
    }

    func testOnlyChangedRowsAreShownAgain() {
        let rows = Rows()
        let list = makeList(rows)
        list.apply(ids: ids(0 ..< 100), anchor: .bottom)
        rows.configured = []

        list.apply(ids: ids(0 ..< 100), changed: ["m99"], anchor: .bottom)

        XCTAssertEqual(rows.configured, ["m99"])
    }

    func testScrollingBringsInRowsAndReusesTheirViews() {
        let rows = Rows()
        let list = makeList(rows)
        list.apply(ids: ids(0 ..< 500), anchor: .bottom)
        let made = rows.made

        var steps = 0
        while list.distanceFromTop == nil, steps < 400 {
            list.scrollView.contentOffset.y -= 150
            steps += 1
        }

        XCTAssertNotNil(list.view(for: "m0"))
        XCTAssertGreaterThan(steps, 100)
        XCTAssertNil(list.view(for: "m499"))
        XCTAssertLessThan(rows.made, made + 16)
    }

    func testJumpingToAFarRowShowsItInTheMiddle() throws {
        let rows = Rows()
        let list = makeList(rows)
        list.apply(ids: ids(0 ..< 500), anchor: .bottom)

        list.scroll(to: .item("m20", .center), animated: false)

        XCTAssertEqual(try XCTUnwrap(list.frame(of: "m20")).midY, 300)
        XCTAssertNil(list.view(for: "m499"))
    }

    func testTheBottomFollowsTheComposer() throws {
        let rows = Rows()
        let list = makeList(rows)
        list.apply(ids: ids(0 ..< 100), anchor: .bottom)

        list.setBottomInset(300)

        XCTAssertEqual(try XCTUnwrap(list.frame(of: "m99")).maxY, 300)
        XCTAssertEqual(list.distanceFromBottom, 0)
    }

    func testAWidthChangeMeasuresTheRowsAgain() throws {
        let rows = Rows()
        let list = makeList(rows)
        list.apply(ids: ids(0 ..< 100), anchor: .bottom)
        rows.defaultHeight = 90

        list.frame.size.width = 400
        list.layoutIfNeeded()

        let last = try XCTUnwrap(list.frame(of: "m99"))
        XCTAssertEqual(last, CGRect(x: 0, y: 510, width: 400, height: 90))
    }

    func testRowsShownBeforeTheListHasASizeOpenAtTheirAnchor() throws {
        let rows = Rows()
        let list = ChatListView(frame: .zero)
        list.scrollView.contentInsetAdjustmentBehavior = .never
        list.delegate = rows
        list.apply(ids: ids(0 ..< 100), anchor: .item("m40", .top(inset: 10)))

        list.frame = CGRect(origin: .zero, size: size)
        list.layoutIfNeeded()

        XCTAssertEqual(try XCTUnwrap(list.frame(of: "m40")).minY, 10)
    }

    func testAnArrivingMessageStartsBelowTheScreenAndSlidesUpWithTheRest() throws {
        let rows = Rows()
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.isHidden = false
        let list = makeList(rows, in: window)
        list.apply(ids: ids(0 ..< 100), anchor: .bottom)

        list.apply(ids: ids(0 ..< 101), anchor: .bottom, animated: true)

        // Settled at once; drawn 50 points lower, where the rows were, and on its way.
        XCTAssertEqual(try XCTUnwrap(list.frame(of: "m100")).maxY, 600)
        for id in ["m100", "m99", "m95"] {
            let animation = try XCTUnwrap(list.view(for: id)?.layer.animation(forKey: "chat-list-track") as? CAKeyframeAnimation)
            XCTAssertTrue(animation.isAdditive)
            XCTAssertEqual(try XCTUnwrap(animation.values?.first as? Double), 50, accuracy: 0.001)
            XCTAssertEqual(try XCTUnwrap(animation.values?.last as? Double), 0, accuracy: 0.001)
        }
    }

    func testAChangeElsewhereDoesNotRestartARowsMove() throws {
        let rows = Rows()
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.isHidden = false
        let list = makeList(rows, in: window)
        list.apply(ids: ids(0 ..< 100), anchor: .bottom)
        list.apply(ids: ids(0 ..< 101), anchor: .bottom, animated: true)
        let moving = try XCTUnwrap(list.view(for: "m95")?.layer.animation(forKey: "chat-list-track"))

        // The newest row is shown again at the same height: nothing above it has anywhere new to go.
        list.reconfigure(["m100"], anchor: .bottom, animated: true)

        XCTAssertTrue(list.view(for: "m95")?.layer.animation(forKey: "chat-list-track") === moving)
    }

    /// Scrolling up through a message many screens tall brings the rows above it back, and the content above is cut to
    /// what they need: the message stays where it was on screen.
    func testScrollingUpToTheTopOfATallMessageKeepsItInPlace() throws {
        let rows = Rows()
        rows.heights["m2"] = 4000
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.isHidden = false
        let list = makeList(rows, in: window)
        list.apply(ids: ids(0 ..< 3), anchor: .bottom)
        XCTAssertNil(list.view(for: "m0"))

        var top = try XCTUnwrap(list.frame(of: "m2")).minY
        while list.view(for: "m0") == nil, top < 0 {
            list.scrollView.contentOffset.y -= 100
            let now = try XCTUnwrap(list.frame(of: "m2")).minY
            XCTAssertEqual(now, top + 100, accuracy: 0.5)
            top = now
        }
        XCTAssertNotNil(list.view(for: "m0"))
        XCTAssertEqual(list.distanceFromTop ?? -1, 100 - top, accuracy: 0.5)
    }

    /// A plain scroll view leaves a touch that starts on a button with the button; the list scrolls, as a table does.
    func testADragThatStartsOnAButtonScrollsTheList() {
        let list = makeList(Rows())
        XCTAssertTrue(list.scrollView.touchesShouldCancel(in: UIButton()))
        XCTAssertTrue(list.scrollView.touchesShouldCancel(in: UIView()))
    }

    func testTheSpringEndsWhereItIsGoingAndKeepsItsSpeedWhenInterrupted() {
        let track = ChatListTrack(displacement: 100, velocity: 0, start: 10)
        XCTAssertEqual(track.value(at: 10), 100)
        XCTAssertEqual(track.value(at: 10 + ChatListSpring.duration), 0)
        XCTAssertLessThan(track.value(at: 10.2), 15)

        let later = ChatListTrack(displacement: track.value(at: 10.05), velocity: track.velocity(at: 10.05), start: 10.05)
        XCTAssertEqual(later.value(at: 10.1), track.value(at: 10.1), accuracy: 0.0001)
    }
}
