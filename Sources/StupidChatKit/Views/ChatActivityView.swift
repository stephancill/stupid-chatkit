import UIKit

/// An activity as a plain row spanning the message: its symbol, its title on one line (glimmering while it runs), a
/// warning when it failed and a chevron when it opens. Open, a group lists its steps under it, indented past the
/// symbol, and a step shows its detail in a rounded box.
///
/// A working assistant's group grows by a step every few seconds and can reach hundreds, so the view stays across
/// updates, touching only the steps that changed, and lays itself out with frames: to Auto Layout it is one view with
/// a height. As stack views, rebuilt on each update, an open group froze the chat for half a second per step.
final class ChatActivityView: UIView {
    /// Open states and taps, by the row's key: the embed's index, and for a step its group's key and position.
    struct Actions {
        var isExpanded: (Int) -> Bool
        var toggle: (Int) -> Void
    }

    /// What the row itself shows, apart from its steps.
    private struct Shown: Equatable {
        let title: String
        let systemImage: String
        let detail: String?
        let state: ChatActivity.State
        let link: URL?
        let opens: Bool
        let isExpanded: Bool
        let key: Int
        let contentSize: UIContentSizeCategory
    }

    private static let iconWidth: CGFloat = 20
    private static let iconGap: CGFloat = 8
    private static let spacing: CGFloat = 6
    private static let stepIndent = iconWidth + iconGap
    /// Under an open group's steps.
    private static let stepsBottom: CGFloat = 4

    private let isStep: Bool
    private let actions: Actions
    private var shown: Shown?

    private let header = ChatGlimmerView()
    private let icon = UIImageView()
    private let title = UILabel()
    private var warning: UIImageView?
    private var chevron: UIImageView?
    private var box: UIView?
    private var detailLabel: UILabel?
    private(set) var stepViews: [ChatActivityView] = []

    private var headerHeight: CGFloat = 0
    private var fitted: (width: CGFloat, height: CGFloat)?

    /// The width its height is for, as a label's `preferredMaxLayoutWidth`: the detail wraps at it.
    var preferredLayoutWidth: CGFloat = 0 {
        didSet {
            if preferredLayoutWidth != oldValue { invalidateIntrinsicContentSize() }
        }
    }

    init(isStep: Bool = false, actions: Actions) {
        self.isStep = isStep
        self.actions = actions
        super.init(frame: .zero)
        icon.contentMode = .center
        title.lineBreakMode = .byTruncatingTail
        header.addSubview(icon)
        header.addSubview(title)
        header.isAccessibilityElement = true
        addSubview(header)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Shows the activity, and returns whether anything changed.
    @discardableResult
    func update(_ activity: ChatActivity, key: Int) -> Bool {
        let opens = activity.link == nil && (!activity.steps.isEmpty || activity.detail != nil)
        let next = Shown(
            title: activity.title,
            systemImage: activity.systemImage,
            detail: activity.detail,
            state: activity.state,
            link: activity.link,
            opens: opens,
            isExpanded: opens && actions.isExpanded(key),
            key: key,
            contentSize: UIApplication.shared.preferredContentSizeCategory,
        )
        var changed = false
        if next != shown {
            shown = next
            updateHeader(next)
            updateDetail(next.isExpanded && activity.steps.isEmpty ? activity.detail : nil)
            changed = true
        }
        if updateSteps(next.isExpanded ? activity.steps : [], key: key) { changed = true }
        if changed {
            fitted = nil
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
        return changed
    }

    private func updateSteps(_ steps: [ChatActivity], key: Int) -> Bool {
        var changed = stepViews.count != steps.count
        while stepViews.count > steps.count {
            stepViews.removeLast().removeFromSuperview()
        }
        for (position, step) in steps.enumerated() {
            if position == stepViews.count {
                let view = ChatActivityView(isStep: true, actions: actions)
                stepViews.append(view)
                addSubview(view)
            }
            if stepViews[position].update(step, key: (key + 1) * 10000 + position) { changed = true }
        }
        return changed
    }

    private func updateHeader(_ shown: Shown) {
        let font = UIFont.preferredFont(forTextStyle: isStep ? .footnote : .subheadline)
        let symbol = UIImage.SymbolConfiguration(font: font, scale: .medium)
        let isRunning = shown.state == .running
        // A running row is drawn in the label color under the glimmer's mask, which dims it between sweeps.
        let color = isRunning ? UIColor.label : .secondaryLabel
        icon.image = UIImage(systemName: shown.systemImage, withConfiguration: symbol)
        icon.tintColor = color
        title.font = font
        title.textColor = color
        title.text = shown.title

        warning?.removeFromSuperview()
        warning = shown.state == .failed ? accessory("exclamationmark.triangle", symbol, .secondaryLabel) : nil
        chevron?.removeFromSuperview()
        chevron = shown.opens || shown.link != nil
            ? accessory(shown.isExpanded ? "chevron.down" : "chevron.right", UIImage.SymbolConfiguration(font: font, scale: .small), .tertiaryLabel)
            : nil

        let content = [title, icon, warning, chevron].compactMap { $0?.intrinsicContentSize.height }.max() ?? 0
        headerHeight = pixels(content) + (isStep ? 8 : 12)

        header.isGlimmering = isRunning
        header.accessibilityLabel = shown.title
        header.accessibilityValue = switch shown.state {
        case .running: "In progress"
        case .failed: "Failed"
        case .done: nil
        }
        header.gestureRecognizers?.forEach(header.removeGestureRecognizer)
        header.accessibilityTraits = shown.opens || shown.link != nil ? .button : []
        header.accessibilityHint = nil
        if let link = shown.link {
            header.addGestureRecognizer(ChatLinkTapGesture(link: link))
        } else if shown.opens {
            header.accessibilityHint = shown.isExpanded ? "Hides the details" : "Shows the details"
            let key = shown.key
            header.addGestureRecognizer(ChatActionTapGesture { [actions] in actions.toggle(key) })
        }
    }

    private func accessory(_ name: String, _ configuration: UIImage.SymbolConfiguration, _ color: UIColor) -> UIImageView {
        let view = UIImageView(image: UIImage(systemName: name, withConfiguration: configuration))
        view.tintColor = color
        header.addSubview(view)
        return view
    }

    private func updateDetail(_ detail: String?) {
        guard let detail else {
            box?.removeFromSuperview()
            box = nil
            detailLabel = nil
            return
        }
        let label = detailLabel ?? UILabel()
        label.font = UIFont.preferredFont(forTextStyle: .footnote)
        label.textColor = .label
        label.numberOfLines = 0
        label.text = detail
        guard box == nil else { return }
        let box = UIView()
        box.backgroundColor = .tertiarySystemFill
        box.layer.cornerRadius = 12
        box.layer.cornerCurve = .continuous
        box.addSubview(label)
        addSubview(box)
        self.box = box
        detailLabel = label
    }

    // MARK: Layout

    /// Rounded up to whole pixels.
    private func pixels(_ length: CGFloat) -> CGFloat {
        let scale = max(traitCollection.displayScale, 1)
        return (length * scale).rounded(.up) / scale
    }

    /// Where a group's steps and its own detail start; a step's detail lines up with the step.
    private var contentIndent: CGFloat { isStep ? 0 : Self.stepIndent }

    func height(width: CGFloat) -> CGFloat {
        if let fitted, fitted.width == width { return fitted.height }
        var height = headerHeight
        let contentWidth = max(0, width - contentIndent)
        if !stepViews.isEmpty {
            height += stepViews.reduce(0) { $0 + $1.height(width: contentWidth) } + Self.stepsBottom
        } else if detailLabel != nil {
            height += 2 + boxHeight(width: contentWidth) + 6
        }
        fitted = (width, height)
        return height
    }

    private func boxHeight(width: CGFloat) -> CGFloat {
        guard let detailLabel else { return 0 }
        return pixels(detailLabel.sizeThatFits(CGSize(width: max(0, width - 20), height: .greatestFiniteMagnitude)).height) + 16
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: height(width: preferredLayoutWidth))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        place(header, CGRect(x: 0, y: 0, width: width, height: headerHeight), in: width)
        layoutHeader(width: width)
        let indent = contentIndent
        let contentWidth = max(0, width - indent)
        var y = headerHeight
        for view in stepViews {
            let height = view.height(width: contentWidth)
            place(view, CGRect(x: indent, y: y, width: contentWidth, height: height), in: width)
            y += height
        }
        if let box, let detailLabel {
            let height = boxHeight(width: contentWidth)
            place(box, CGRect(x: indent, y: y + 2, width: contentWidth, height: height), in: width)
            detailLabel.frame = CGRect(x: 10, y: 8, width: max(0, contentWidth - 20), height: height - 16)
        }
    }

    private func layoutHeader(width: CGFloat) {
        func center(_ view: UIView, x: CGFloat, size: CGSize) {
            // Symbols draw past the size they report, which their alignment rect accounts for.
            let frame = CGRect(x: x, y: (headerHeight - size.height) / 2, width: size.width, height: size.height)
            place(view, view.frame(forAlignmentRect: frame), in: width)
        }
        center(icon, x: 0, size: CGSize(width: Self.iconWidth, height: icon.intrinsicContentSize.height))
        // The warning and chevron follow the title rather than sitting at the row's end; a long title makes room, and
        // for a gap after them.
        let accessories = [warning, chevron].compactMap(\.self)
        let accessoriesWidth = accessories.reduce(0) { $0 + Self.spacing + $1.intrinsicContentSize.width }
        let titleSize = title.intrinsicContentSize
        let titleWidth = max(0, min(ceil(titleSize.width), width - Self.stepIndent - accessoriesWidth - Self.spacing))
        center(title, x: Self.stepIndent, size: CGSize(width: titleWidth, height: titleSize.height))
        var x = Self.stepIndent + titleWidth
        for view in accessories {
            let size = view.intrinsicContentSize
            center(view, x: x + Self.spacing, size: size)
            x += Self.spacing + size.width
        }
        header.glimmerWidth = min(width, x)
    }

    /// Sets a frame given from the leading edge.
    private func place(_ view: UIView, _ frame: CGRect, in width: CGFloat) {
        var frame = frame
        if effectiveUserInterfaceLayoutDirection == .rightToLeft { frame.origin.x = width - frame.maxX }
        if view.frame != frame { view.frame = frame }
    }
}

/// A row that glimmers while its work runs: dimmed, with a band of full brightness sweeping across it every couple of
/// seconds. With Reduce Motion it stays dimmed.
final class ChatGlimmerView: UIView {
    var isGlimmering = false {
        didSet { updateGlimmer() }
    }

    private let gradient = CAGradientLayer()
    private static let dim = UIColor.white.withAlphaComponent(0.4).cgColor
    private static let bright = UIColor.white.cgColor

    override func layoutSubviews() {
        super.layoutSubviews()
        guard isGlimmering else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = glimmerFrame
        CATransaction.commit()
    }

    /// Up to the end of the content, so the band crosses the text rather than the empty end of the row. The mask hides
    /// what lies past it, which is empty.
    private var glimmerFrame: CGRect {
        let x = effectiveUserInterfaceLayoutDirection == .rightToLeft ? bounds.width - glimmerWidth : 0
        return CGRect(x: x, y: 0, width: glimmerWidth, height: bounds.height)
    }

    /// How far the row's content reaches from its leading edge.
    var glimmerWidth: CGFloat = 0 {
        didSet {
            if glimmerWidth != oldValue { setNeedsLayout() }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Animations are removed while a view is off screen, such as a cell scrolled away.
        updateGlimmer()
    }

    private func updateGlimmer() {
        guard isGlimmering else {
            layer.mask = nil
            gradient.removeAllAnimations()
            return
        }
        gradient.colors = [Self.dim, Self.bright, Self.dim]
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.locations = [-0.3, -0.15, 0]
        gradient.frame = glimmerFrame
        layer.mask = gradient
        guard window != nil, !UIAccessibility.isReduceMotionEnabled, gradient.animation(forKey: "glimmer") == nil else { return }
        let sweep = CABasicAnimation(keyPath: "locations")
        sweep.fromValue = [-0.3, -0.15, 0]
        sweep.toValue = [1, 1.15, 1.3]
        sweep.duration = 1.1
        sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        let cycle = CAAnimationGroup()
        cycle.animations = [sweep]
        cycle.duration = 2.2
        cycle.repeatCount = .infinity
        gradient.add(cycle, forKey: "glimmer")
    }
}
