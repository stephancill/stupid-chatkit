import UIKit

/// A drag that starts on a button in a row (a link, a reaction, a photo) scrolls the list, as it does in a table: a
/// plain scroll view leaves such a touch with the button and doesn't move.
private final class ChatListScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
        view is UITextInput ? super.touchesShouldCancel(in: view) : true
    }
}

@MainActor
protocol ChatListViewDelegate: AnyObject {
    /// Rows of one kind share views.
    func chatList(_ list: ChatListView, kindOf id: String) -> String
    func chatList(_ list: ChatListView, makeViewOfKind kind: String) -> UIView
    /// Shows the row in the view, which has the list's width; the list then measures it.
    func chatList(_ list: ChatListView, configure view: UIView, for id: String)
    func chatList(_ list: ChatListView, willReuse view: UIView)
    func chatListDidScroll(_ list: ChatListView)
    func chatListWillBeginDragging(_ list: ChatListView)
    /// The user's scroll came to rest.
    func chatListDidEndScrolling(_ list: ChatListView)
    /// What keeps its place when the list's size or insets change; `nil` for the list's choice (the bottom when it
    /// was there, else the top of the screen).
    func chatListAnchorForLayout(_ list: ChatListView) -> ChatListView.Anchor?
}

/// The message list: rows stacked top to bottom in a scroll view, built the way Telegram builds its chat history.
///
/// - A row is measured exactly before it is shown, and only rows near the screen exist, so nothing is ever placed
///   from an estimate and corrected afterwards. The scroll view's content is a stretch of room around the rows that
///   exist, with the real edge only where the first or last row is among them.
/// - Every change is one pass (`apply`): it names what keeps its place (`Anchor`), writes each row's final position
///   at once, and, when animated, shows each row on its way there from wherever it was drawn, on one spring
///   (`ChatListSpring`). A row that doesn't move is never touched, so one change can't restart another's motion.
final class ChatListView: UIView, UIScrollViewDelegate {
    enum Edge {
        case top
        case bottom
    }

    enum Position {
        /// Its top this far under the top of the visible area.
        case top(inset: CGFloat)
        /// In the middle of the visible area, or from its top when it is taller than that.
        case center
        case bottom
    }

    enum Anchor {
        /// The last row's bottom at the bottom of the visible area.
        case bottom
        /// The row at that edge of the visible area stays where it is: its top for `.top`, its bottom for `.bottom`.
        case visible(Edge)
        case item(String, Position)
    }

    /// Where rows a pass brings in from far away arrive from, when none of what was on screen stays.
    enum Travel {
        case fromAbove
        case fromBelow
    }

    private final class Row {
        let id: String
        let kind: String
        let view: UIView
        /// The settled top, in the scroll view's content.
        var y: CGFloat = 0
        var height: CGFloat
        var track: ChatListTrack?

        init(id: String, kind: String, view: UIView, height: CGFloat) {
            self.id = id
            self.kind = kind
            self.view = view
            self.height = height
        }

        var maxY: CGFloat {
            y + height
        }
    }

    /// A row that left the list, shown until its fade or its slide off the screen ends.
    private final class Ghost {
        let kind: String
        let view: UIView

        init(kind: String, view: UIView) {
            self.kind = kind
            self.view = view
        }
    }

    private struct Shown {
        /// The settled top on screen, and the top as drawn (mid-move), with its speed.
        var settled: CGFloat
        var drawn: CGFloat
        var velocity: Double
        var height: CGFloat
    }

    let scrollView: UIScrollView = ChatListScrollView()
    weak var delegate: ChatListViewDelegate?
    private(set) var ids: [String] = []
    private var indexById: [String: Int] = [:]
    /// The rows that exist: consecutive ids from `firstIndex`.
    private var rows: [Row] = []
    private var firstIndex = 0
    /// Measured heights at the current width, kept for rows that scrolled away.
    private var heights: [String: CGFloat] = [:]
    private var pool: [String: [UIView]] = [:]
    private var ghosts: [Ghost] = []
    private var isApplying = false
    private var laidOutSize = CGSize.zero
    private var laidOutInsets = UIEdgeInsets.zero
    /// The anchor of a pass asked for before the list had a size.
    private var pendingAnchor: Anchor?
    private var wasAtBottom = true

    /// How far past the screen rows are kept ready.
    private static let band: CGFloat = 500
    /// The room kept beyond rows that aren't the first or last.
    private static let slack: CGFloat = 20000
    private static let trackKey = "chat-list-track"

    override init(frame: CGRect) {
        super.init(frame: frame)
        scrollView.delegate = self
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .always
        // The top of the content is only real once the first row exists.
        scrollView.scrollsToTop = false
        addSubview(scrollView)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: Geometry

    private var insets: UIEdgeInsets {
        scrollView.adjustedContentInset
    }

    /// The top and bottom of the area rows show in, in the list's coordinates.
    var visibleTop: CGFloat {
        insets.top
    }

    var visibleBottom: CGFloat {
        bounds.height - insets.bottom
    }

    /// Rows keep clear of the screen's sides, such as a notch's in landscape.
    private var rowWidth: CGFloat {
        max(0, bounds.width - insets.left - insets.right)
    }

    private var offsetY: CGFloat {
        scrollView.contentOffset.y
    }

    private var isLastLoaded: Bool {
        !rows.isEmpty && firstIndex + rows.count == ids.count
    }

    /// How far the list is scrolled up from its newest row; `nil` when that row is too far away to exist.
    var distanceFromBottom: CGFloat? {
        guard !ids.isEmpty else { return 0 }
        guard isLastLoaded, let last = rows.last else { return nil }
        return max(0, last.maxY - offsetY - visibleBottom)
    }

    /// How far the list is scrolled down from its first row; `nil` when that row is too far away to exist.
    var distanceFromTop: CGFloat? {
        guard !ids.isEmpty else { return 0 }
        guard firstIndex == 0, let first = rows.first else { return nil }
        return max(0, visibleTop - (first.y - offsetY))
    }

    /// The rows that exist, top to bottom, with their settled frames in the list's coordinates.
    var loadedRows: [(id: String, frame: CGRect)] {
        rows.map { ($0.id, CGRect(x: insets.left, y: $0.y - offsetY, width: rowWidth, height: $0.height)) }
    }

    func view(for id: String) -> UIView? {
        guard let index = indexById[id], index >= firstIndex, index < firstIndex + rows.count else { return nil }
        return rows[index - firstIndex].view
    }

    /// The row's settled frame in the list's coordinates, when it exists.
    func frame(of id: String) -> CGRect? {
        guard let index = indexById[id], index >= firstIndex, index < firstIndex + rows.count else { return nil }
        let row = rows[index - firstIndex]
        return CGRect(x: insets.left, y: row.y - offsetY, width: rowWidth, height: row.height)
    }

    /// The row at a point in the list's coordinates.
    func id(at point: CGPoint) -> String? {
        let y = point.y + offsetY
        return rows.first { y >= $0.y && y < $0.maxY }?.id
    }

    func contains(_ id: String) -> Bool {
        indexById[id] != nil
    }

    // MARK: Passes

    /// Shows `ids`, top to bottom. `changed` names rows whose content changed, which are shown and measured again.
    /// With `animated`, rows move to their new places on the list's spring, a changed row grows or shrinks on it, new
    /// rows at the end slide in with the rows they push up, other new rows fade in, and removed ones fade out.
    /// `bottomInset` changes the composer's height in the same pass, so the rows move once for both.
    func apply(ids newIds: [String], changed: Set<String> = [], anchor: Anchor, animated: Bool = false, travel: Travel? = nil, bottomInset: CGFloat? = nil) {
        guard bounds.width > 0, bounds.height > 0 else {
            if let bottomInset {
                setBottomInset(bottomInset)
            }
            ids = newIds
            indexById = Dictionary(newIds.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            pendingAnchor = anchor
            return
        }
        pass(newIds: newIds, changed: changed, anchor: anchor, animated: animated, travel: travel, bottomInset: bottomInset)
    }

    /// Shows rows again whose content changed.
    func reconfigure(_ changed: Set<String>, anchor: Anchor, animated: Bool = false) {
        apply(ids: ids, changed: changed, anchor: anchor, animated: animated)
    }

    /// Moves the list without changing its rows.
    func scroll(to anchor: Anchor, animated: Bool, travel: Travel? = nil) {
        apply(ids: ids, anchor: anchor, animated: animated, travel: travel)
    }

    /// The composer's height under the rows. Applied at once, so a caller in an animation moves the rows with it.
    func setBottomInset(_ inset: CGFloat) {
        guard scrollView.contentInset.bottom != inset else { return }
        isApplying = true
        scrollView.contentInset.bottom = inset
        scrollView.verticalScrollIndicatorInsets.bottom = inset
        isApplying = false
        layoutRowsIfGeometryChanged()
    }

    private func pass(newIds: [String], changed: Set<String>, anchor requested: Anchor, animated: Bool, travel: Travel?, remeasure: Bool = false, bottomInset: CGFloat? = nil) {
        guard !isApplying, let delegate else { return }
        isApplying = true
        defer {
            isApplying = false
            wasAtBottom = (distanceFromBottom ?? .infinity) < 1
        }
        pendingAnchor = nil
        // A pass that takes the list somewhere ends the momentum of the scroll before it, which would carry on from
        // the new place.
        if scrollView.isDecelerating {
            switch requested {
            case .bottom, .item: scrollView.setContentOffset(scrollView.contentOffset, animated: false)
            case .visible: break
            }
        }
        let now = CACurrentMediaTime()
        let animated = animated && window != nil

        var shown: [String: Shown] = [:]
        for row in rows {
            let settled = row.y - offsetY
            shown[row.id] = Shown(
                settled: settled, drawn: settled + CGFloat(row.track?.value(at: now) ?? 0), velocity: row.track?.velocity(at: now) ?? 0, height: row.height,
            )
        }
        // After the rows' places on screen are taken, since a scroll view moves its content when its insets change.
        if let bottomInset, scrollView.contentInset.bottom != bottomInset {
            scrollView.contentInset.bottom = bottomInset
            scrollView.verticalScrollIndicatorInsets.bottom = bottomInset
        }
        laidOutSize = bounds.size
        laidOutInsets = insets
        let base = offsetY
        let visibleTop = visibleTop, visibleBottom = visibleBottom
        let oldRows = rows
        let oldIndexById = indexById
        let oldFirstVisible = oldRows.first { shown[$0.id].map { $0.settled + $0.height > visibleTop } ?? false }

        ids = newIds
        indexById = Dictionary(newIds.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        if remeasure {
            heights.removeAll()
        }
        for id in changed {
            heights[id] = nil
        }
        heights = heights.filter { indexById[$0.key] != nil }

        guard !newIds.isEmpty else {
            UIView.performWithoutAnimation {
                for row in oldRows {
                    retire(row, shown: shown[row.id], animated: animated, removed: true, displacement: 0, now: now)
                }
                rows = []
                firstIndex = 0
                scrollView.contentSize = CGSize(width: rowWidth, height: 0)
            }
            return
        }

        // What keeps its place: a row, and where its top goes on screen given its height.
        var anchorIndex = newIds.count - 1
        var place: (CGFloat) -> CGFloat = { visibleBottom - $0 }
        switch requested {
        case .bottom:
            break
        case let .visible(edge):
            let survivors = oldRows.filter { indexById[$0.id] != nil }
            let visible = survivors.filter { row in
                guard let was = shown[row.id] else { return false }
                return was.settled + was.height > visibleTop && was.settled < visibleBottom
            }
            let pick: Row? = switch edge {
            case .top: visible.first { (shown[$0.id]?.settled ?? 0) >= visibleTop } ?? visible.first
            case .bottom: visible.last
            }
            if let pick, let was = shown[pick.id], let index = indexById[pick.id] {
                anchorIndex = index
                place = switch edge {
                case .top: { _ in was.settled }
                case .bottom: { was.settled + was.height - $0 }
                }
            }
        case let .item(id, position):
            if let index = indexById[id] {
                anchorIndex = index
                place = switch position {
                case let .top(inset): { _ in visibleTop + inset }
                case .center: { height in visibleTop + max(0, (visibleBottom - visibleTop - height) / 2) }
                case .bottom: { visibleBottom - $0 }
                }
            }
        }

        var available = Dictionary(oldRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var resized: [(row: Row, from: CGFloat)] = []
        var created: Set<String> = []

        UIView.performWithoutAnimation {
            @MainActor func obtain(_ index: Int) -> Row {
                let id = newIds[index]
                let kind = delegate.chatList(self, kindOf: id)
                if let row = available[id], row.kind == kind {
                    available[id] = nil
                    if changed.contains(id) || remeasure {
                        let before = row.height
                        configure(row.view, id: id)
                        row.height = measure(row.view, id: id)
                        if abs(row.height - before) > 0.5 {
                            resized.append((row, before))
                        }
                    }
                    return row
                }
                created.insert(id)
                return makeRow(id: id, kind: kind)
            }

            let anchorRow = obtain(anchorIndex)
            anchorRow.y = base + place(anchorRow.height)
            var built = [anchorRow]
            var first = anchorIndex
            var top = anchorRow.y
            var bottom = anchorRow.maxY

            @MainActor func extendDown() {
                while bottom < base + bounds.height + Self.band, first + built.count < newIds.count {
                    let row = obtain(first + built.count)
                    row.y = bottom
                    bottom += row.height
                    built.append(row)
                }
            }
            @MainActor func extendUp() {
                var above: [Row] = []
                while top > base - Self.band, first > 0 {
                    first -= 1
                    let row = obtain(first)
                    top -= row.height
                    row.y = top
                    above.append(row)
                }
                built.insert(contentsOf: above.reversed(), at: 0)
            }
            @MainActor func shift(_ delta: CGFloat) {
                guard delta != 0 else { return }
                for row in built {
                    row.y += delta
                }
                top += delta
                bottom += delta
            }
            extendDown()
            extendUp()
            // The list never shows room past its last row, nor above its first unless everything fits on screen,
            // where the rows sit at the bottom.
            if first + built.count == newIds.count, bottom < base + visibleBottom {
                shift(base + visibleBottom - bottom)
                extendUp()
            }
            if first == 0, top > base + visibleTop {
                shift(base + visibleTop - top)
                extendDown()
                if first + built.count == newIds.count, bottom < base + visibleBottom {
                    shift(base + visibleBottom - bottom)
                }
            }

            rows = built
            firstIndex = first
        }

        // Rows on their way: each starts from where it was drawn. Rows with no past move with their neighbours,
        // so what arrives travels as one piece with what it pushes.
        var displacements: [Double?] = rows.map { row in
            shown[row.id].map { Double($0.drawn - (row.y - base)) }
        }
        let known = displacements.compactMap(\.self)
        let far: Double = {
            guard known.isEmpty, let oldFirstVisible else { return 0 }
            let direction: Travel? = travel ?? {
                guard let oldIndex = indexById[oldFirstVisible.id] else { return nil }
                return oldIndex < firstIndex ? .fromBelow : .fromAbove
            }()
            switch direction {
            case .fromBelow: return Double(bounds.height)
            case .fromAbove: return -Double(bounds.height)
            case nil: return 0
            }
        }()
        var carried: Double? = known.first
        for index in displacements.indices {
            if let value = displacements[index] {
                carried = value
            } else {
                displacements[index] = carried ?? far
            }
        }
        let passDisplacement = known.first ?? far

        // New rows at the end arrive by sliding in; new rows anywhere else fade in where they belong.
        var arriving: Set<String> = []
        for id in newIds.reversed() {
            guard oldIndexById[id] == nil else { break }
            arriving.insert(id)
        }

        UIView.performWithoutAnimation {
            for row in oldRows where available[row.id] != nil {
                retire(row, shown: shown[row.id], animated: animated, removed: indexById[row.id] == nil, displacement: passDisplacement, now: now)
            }
            let resizing = Dictionary(resized.map { (ObjectIdentifier($0.row), $0.from) }, uniquingKeysWith: { first, _ in first })
            for (index, row) in rows.enumerated() {
                let was = shown[row.id]
                let moved = was.map { abs($0.settled - (row.y - base)) > 0.01 } ?? true
                let from = animated ? resizing[ObjectIdentifier(row)] : nil
                position(row, height: from ?? row.height)
                if created.contains(row.id) {
                    row.view.layoutIfNeeded()
                }
                guard moved else { continue }
                let displacement = displacements[index] ?? 0
                if animated, abs(displacement) > 0.01 || abs(was?.velocity ?? 0) > 1 {
                    row.track = ChatListTrack(displacement: displacement, velocity: was?.velocity ?? 0, start: now)
                } else {
                    row.track = nil
                }
                install(row.track, on: row.view, now: now)
            }
            updateExtents()
        }

        guard animated else { return }
        for row in rows where created.contains(row.id) && oldIndexById[row.id] == nil && !arriving.contains(row.id) && !oldIndexById.isEmpty {
            row.view.alpha = 0
            UIView.animate(withDuration: 0.2, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                row.view.alpha = 1
            }
        }
        if !resized.isEmpty {
            for (row, _) in resized {
                row.view.layoutIfNeeded()
            }
            let animator = ChatListSpring.animator()
            animator.addAnimations {
                for (row, _) in resized {
                    row.view.bounds.size.height = row.height
                    row.view.layoutIfNeeded()
                }
            }
            animator.startAnimation()
        }
    }

    // MARK: Rows

    private func makeRow(id: String, kind: String) -> Row {
        let view: UIView
        if let reused = pool[kind]?.popLast() {
            view = reused
        } else {
            guard let delegate else { preconditionFailure("A chat list makes rows only with a delegate.") }
            view = delegate.chatList(self, makeViewOfKind: kind)
            // From its top, so a row that changes height keeps its position.
            view.layer.anchorPoint = CGPoint(x: 0.5, y: 0)
            scrollView.addSubview(view)
        }
        view.isHidden = false
        view.alpha = 1
        configure(view, id: id)
        let height = heights[id] ?? measure(view, id: id)
        return Row(id: id, kind: kind, view: view, height: height)
    }

    private func configure(_ view: UIView, id: String) {
        if view.bounds.width != rowWidth {
            view.bounds.size.width = rowWidth
        }
        delegate?.chatList(self, configure: view, for: id)
    }

    private func measure(_ view: UIView, id: String) -> CGFloat {
        let fitting = view.systemLayoutSizeFitting(
            CGSize(width: rowWidth, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel,
        )
        let scale = max(traitCollection.displayScale, 1)
        let height = (fitting.height * scale).rounded(.up) / scale
        heights[id] = height
        return height
    }

    private func position(_ row: Row, height: CGFloat) {
        let size = CGSize(width: rowWidth, height: height)
        if row.view.bounds.size != size {
            row.view.bounds.size = size
        }
        let center = CGPoint(x: rowWidth / 2, y: row.y)
        if row.view.center != center {
            row.view.center = center
        }
    }

    private func install(_ track: ChatListTrack?, on view: UIView, now: CFTimeInterval) {
        view.layer.removeAnimation(forKey: Self.trackKey)
        if let animation = track?.animation(from: now) {
            view.layer.add(animation, forKey: Self.trackKey)
        }
    }

    private func recycle(_ view: UIView, kind: String) {
        view.layer.removeAnimation(forKey: Self.trackKey)
        view.isHidden = true
        view.alpha = 1
        delegate?.chatList(self, willReuse: view)
        pool[kind, default: []].append(view)
    }

    /// Takes a row out of the list. In an animated pass one that was on screen stays drawn for a moment: a removed
    /// row fades where it was, and a row the list moved away from travels off with everything else.
    private func retire(_ row: Row, shown: Shown?, animated: Bool, removed: Bool, displacement: Double, now: CFTimeInterval) {
        guard animated, let shown, shown.drawn + shown.height > 0, shown.drawn < bounds.height, removed || abs(displacement) > 0.01 else {
            recycle(row.view, kind: row.kind)
            return
        }
        let ghost = Ghost(kind: row.kind, view: row.view)
        ghosts.append(ghost)
        let finish = { [weak self, weak ghost] in
            guard let self, let ghost, let index = ghosts.firstIndex(where: { $0 === ghost }) else { return }
            ghosts.remove(at: index)
            recycle(ghost.view, kind: ghost.kind)
        }
        if removed {
            row.view.center.y = offsetY + shown.drawn
            install(nil, on: row.view, now: now)
            row.view.isUserInteractionEnabled = false
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState]) {
                row.view.alpha = 0
            } completion: { _ in
                row.view.isUserInteractionEnabled = true
                finish()
            }
        } else {
            row.view.center.y = offsetY + shown.drawn - CGFloat(displacement)
            install(ChatListTrack(displacement: displacement, velocity: shown.velocity, start: now), on: row.view, now: now)
            DispatchQueue.main.asyncAfter(deadline: .now() + ChatListSpring.duration) { finish() }
        }
    }

    /// Puts the rows where the scroll view's content has them: from zero when the first row exists, else with room
    /// above; ending at the last row when it exists, else with room below.
    private func updateExtents() {
        guard let first = rows.first, let last = rows.last else { return }
        var delta: CGFloat = 0
        if firstIndex == 0 {
            // Everything fits on screen: the rows sit at the bottom of the visible area.
            let room = isLastLoaded ? max(0, visibleBottom - visibleTop - (last.maxY - first.y)) : 0
            delta = room - first.y
        } else if first.y < Self.slack / 2 || first.y > Self.slack * 2 {
            delta = Self.slack - first.y
        }
        if delta != 0 {
            for row in rows {
                row.y += delta
                row.view.center.y = row.y
            }
            for ghost in ghosts {
                ghost.view.center.y += delta
            }
        }
        // The room below is kept as it is while there is enough of it: a scroll view given a new content size
        // brings its offset back in range, which would cut a bounce at the other edge short.
        let current = scrollView.contentSize.height
        let height: CGFloat = if isLastLoaded {
            last.maxY
        } else if delta == 0, current >= last.maxY + Self.slack / 2, current <= last.maxY + Self.slack * 2 {
            current
        } else {
            last.maxY + Self.slack
        }
        // The offset is taken before the size changes: a scroll view under the finger or in its momentum pulls its
        // offset into a smaller size at once, which would put the rows, moved by `delta`, off the screen.
        let offset = offsetY
        let size = CGSize(width: rowWidth, height: height)
        if scrollView.contentSize != size {
            scrollView.contentSize = size
        }
        if delta != 0 {
            scrollView.contentOffset.y = offset + delta
        }
    }

    /// Makes the rows the scroll brought near the screen and lets go of those it left behind.
    private func fill() {
        guard !isApplying, !rows.isEmpty, delegate != nil else { return }
        isApplying = true
        defer {
            isApplying = false
            wasAtBottom = (distanceFromBottom ?? .infinity) < 1
        }
        // Past either end (a bounce) there is nothing to bring in, and the rows stay as they are until it's back.
        let range = -insets.top ... max(-insets.top, scrollView.contentSize.height - bounds.height + insets.bottom)
        guard range.contains(offsetY) else { return }
        let now = CACurrentMediaTime()
        UIView.performWithoutAnimation {
            let upper = offsetY - Self.band, lower = offsetY + bounds.height + Self.band
            while rows.count > 1, let first = rows.first, first.maxY < upper - 200 {
                rows.removeFirst()
                firstIndex += 1
                recycle(first.view, kind: first.kind)
            }
            while rows.count > 1, let last = rows.last, last.y > lower + 200 {
                rows.removeLast()
                recycle(last.view, kind: last.kind)
            }
            while let last = rows.last, last.maxY < lower, firstIndex + rows.count < ids.count {
                let row = makeRow(id: ids[firstIndex + rows.count], kind: delegate!.chatList(self, kindOf: ids[firstIndex + rows.count]))
                row.y = last.maxY
                join(row, to: last, now: now)
                rows.append(row)
            }
            while let first = rows.first, first.y > upper, firstIndex > 0 {
                firstIndex -= 1
                let row = makeRow(id: ids[firstIndex], kind: delegate!.chatList(self, kindOf: ids[firstIndex]))
                row.y = first.y - row.height
                join(row, to: first, now: now)
                rows.insert(row, at: 0)
            }
            updateExtents()
        }
    }

    /// A row made beside one that is moving moves with it.
    private func join(_ row: Row, to neighbour: Row, now: CFTimeInterval) {
        position(row, height: row.height)
        row.view.layoutIfNeeded()
        if let track = neighbour.track, !track.isFinished(at: now) {
            row.track = track
        }
        install(row.track, on: row.view, now: now)
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        if scrollView.frame != bounds {
            isApplying = true
            scrollView.frame = bounds
            isApplying = false
        }
        layoutRowsIfGeometryChanged()
    }

    private func layoutRowsIfGeometryChanged() {
        guard !isApplying, bounds.width > 0, bounds.height > 0 else { return }
        let insets = insets
        guard bounds.size != laidOutSize || insets != laidOutInsets else { return }
        let widthChanged = bounds.width - insets.left - insets.right != laidOutSize.width - laidOutInsets.left - laidOutInsets.right
        let isFirst = laidOutSize == .zero || pendingAnchor != nil
        laidOutSize = bounds.size
        laidOutInsets = insets
        guard !ids.isEmpty else { return }
        let anchor: Anchor = if isFirst, let pendingAnchor {
            pendingAnchor
        } else if scrollView.isTracking {
            // The finger moving the list is also moving its insets (dragging the keyboard away): following the
            // inset as well would move the rows twice.
            .visible(.top)
        } else {
            delegate?.chatListAnchorForLayout(self) ?? (wasAtBottom ? .bottom : .visible(.top))
        }
        let animated = !isFirst && !widthChanged && !scrollView.isTracking && UIView.inheritedAnimationDuration > 0
        pass(newIds: ids, changed: [], anchor: anchor, animated: animated, travel: nil, remeasure: widthChanged)
    }

    // MARK: UIScrollViewDelegate

    func scrollViewDidScroll(_: UIScrollView) {
        guard !isApplying else { return }
        fill()
        delegate?.chatListDidScroll(self)
    }

    func scrollViewDidChangeAdjustedContentInset(_: UIScrollView) {
        layoutRowsIfGeometryChanged()
    }

    func scrollViewWillBeginDragging(_: UIScrollView) {
        delegate?.chatListWillBeginDragging(self)
    }

    func scrollViewDidEndDragging(_: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            delegate?.chatListDidEndScrolling(self)
        }
    }

    func scrollViewDidEndDecelerating(_: UIScrollView) {
        delegate?.chatListDidEndScrolling(self)
    }
}
