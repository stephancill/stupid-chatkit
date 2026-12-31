import UIKit

/// The send button's menu (`ChatSendActing`): a glass capsule over the button, growing up and to the left of it, with a
/// row per action. Sliding the finger held on the button onto a row and letting go chooses it; letting go without
/// sliding, or elsewhere, leaves the menu open, to tap a row or tap outside to close it.
@MainActor
final class ChatSendMenu: UIView {
    private let actions: [ChatSendAction]
    private let onChoose: (ChatSendAction) -> Void
    private let glass: UIVisualEffectView
    private var rows: [UIView] = []
    private var highlighted: Int? {
        didSet {
            guard highlighted != oldValue else { return }
            for (index, row) in rows.enumerated() {
                row.backgroundColor = index == highlighted ? UIColor.label.withAlphaComponent(0.08) : .clear
            }
            if highlighted != nil { selection.selectionChanged() }
        }
    }

    private let selection = UISelectionFeedbackGenerator()
    private static let rowHeight: CGFloat = 52

    init(actions: [ChatSendAction], onChoose: @escaping (ChatSendAction) -> Void) {
        self.actions = actions
        self.onChoose = onChoose
        glass = ChatGlass.make(cornerRadius: actions.count == 1 ? Self.rowHeight / 2 : 22)
        super.init(frame: .zero)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        for action in actions {
            let row = Self.row(for: action)
            rows.append(row)
            stack.addArrangedSubview(row)
        }
        glass.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(stack)
        addSubview(glass)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: glass.contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
        ])
        glass.layer.shadowColor = UIColor.black.cgColor
        glass.layer.shadowOpacity = 0.12
        glass.layer.shadowRadius = 16
        glass.layer.shadowOffset = CGSize(width: 0, height: 4)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        accessibilityViewIsModal = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func row(for action: ChatSendAction) -> UIView {
        let row = UIView()
        row.isAccessibilityElement = true
        row.accessibilityLabel = action.title
        row.accessibilityTraits = .button
        let icon = UIImageView(image: action.systemImage.flatMap { UIImage(systemName: $0) })
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .title3)
        icon.tintColor = .label
        icon.contentMode = .center
        let label = UILabel()
        label.text = action.title
        label.font = .preferredFont(forTextStyle: .title3)
        label.textColor = .label
        let content = UIStackView(arrangedSubviews: [icon, label])
        content.spacing = 14
        content.alignment = .center
        content.translatesAutoresizingMaskIntoConstraints = false
        icon.isHidden = action.systemImage == nil
        row.addSubview(content)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: rowHeight),
            icon.widthAnchor.constraint(equalToConstant: 28),
            content.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            content.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 22),
            content.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -30),
        ])
        return row
    }

    /// Fills `container` and shows the capsule over `anchor`, its bottom trailing corner at the anchor's.
    func show(in container: UIView, over anchor: CGRect) {
        frame = container.bounds
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(self)
        let size = glass.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let width = min(size.width, container.bounds.width - 32)
        let x = min(anchor.maxX - width, container.bounds.width - 16 - width)
        glass.translatesAutoresizingMaskIntoConstraints = true
        glass.frame = CGRect(x: max(16, x), y: anchor.maxY - size.height, width: width, height: size.height)
        glass.layer.anchorPoint = CGPoint(x: 1, y: 1)
        glass.frame = CGRect(x: max(16, x), y: anchor.maxY - size.height, width: width, height: size.height)
        glass.alpha = 0
        glass.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        selection.prepare()
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.75, initialSpringVelocity: 0) {
            self.glass.alpha = 1
            self.glass.transform = .identity
        }
        UIAccessibility.post(notification: .screenChanged, argument: rows.first)
    }

    /// Where the finger held on the send button was as the menu opened, and whether it has slid away since.
    private var holdStart: CGPoint?
    private var slid = false

    /// The finger held on the send button moved: once it slides, the row under it is highlighted.
    func track(_ point: CGPoint) {
        guard let start = holdStart else { return holdStart = point }
        if !slid, hypot(point.x - start.x, point.y - start.y) < 10 { return }
        slid = true
        highlighted = row(at: point)
    }

    /// The finger held on the send button lifted: chooses the row it slid onto, if any.
    func release(at point: CGPoint) {
        highlighted = nil
        if slid, let index = row(at: point) { choose(index) }
    }

    private func row(at point: CGPoint) -> Int? {
        rows.firstIndex { $0.bounds.contains($0.convert(point, from: self)) }
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        if let index = row(at: gesture.location(in: self)) {
            choose(index)
        } else {
            dismiss()
        }
    }

    private func choose(_ index: Int) {
        let action = actions[index]
        dismiss()
        onChoose(action)
    }

    func dismiss() {
        isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.2, animations: {
            self.glass.alpha = 0
            self.glass.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        }, completion: { _ in self.removeFromSuperview() })
    }

    override func accessibilityPerformEscape() -> Bool {
        dismiss()
        return true
    }
}
