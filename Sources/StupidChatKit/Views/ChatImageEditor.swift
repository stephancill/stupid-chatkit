import AVFoundation
import PencilKit
import UIKit

/// Edits a staged photo before it's sent: drawing on it with PencilKit's tools, and cropping and rotating it.
/// Done hands back the edited photo (only if it changed, unless `returnsUnchanged`); leaving with changes asks before
/// discarding them.
final class ChatImageEditor: UIViewController, PKCanvasViewDelegate, PKToolPickerObserver {
    private enum Mode {
        case viewing
        case drawing
        /// Cropping, with the photo as it was before cropping started, so Cancel can undo a rotation too.
        case cropping(before: UIImage)
    }

    private let original: UIImage
    private var image: UIImage
    private let onDone: (UIImage) -> Void
    private let doneTitle: String?
    private let returnsUnchanged: Bool
    private var mode = Mode.viewing
    private var edited = false

    private let imageView = UIImageView()
    private let canvas = PKCanvasView()
    private let toolPicker = PKToolPicker()
    private let cropOverlay = ChatCropOverlay()
    /// The image's frame on screen, which the canvas and the crop overlay follow.
    private var imageFrame: CGRect = .zero

    private lazy var undoItem = UIBarButtonItem(image: UIImage(systemName: "arrow.uturn.backward"), primaryAction: UIAction { [weak self] _ in
        self?.canvas.undoManager?.undo()
        self?.updateDrawingItems()
    })
    private lazy var clearItem = UIBarButtonItem(title: "Clear All", primaryAction: UIAction { [weak self] _ in
        self?.canvas.drawing = PKDrawing()
        self?.updateDrawingItems()
    })

    init(image: UIImage, doneTitle: String? = nil, returnsUnchanged: Bool = false, onDone: @escaping (UIImage) -> Void) {
        self.doneTitle = doneTitle
        self.returnsUnchanged = returnsUnchanged
        let upright = Self.upright(image)
        original = upright
        self.image = upright
        self.onDone = onDone
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    /// The editor in a full-screen, dark navigation controller.
    func wrapped() -> UINavigationController {
        let navigation = UINavigationController(rootViewController: self)
        navigation.modalPresentationStyle = .fullScreen
        navigation.overrideUserInterfaceStyle = .dark
        navigation.isToolbarHidden = false
        return navigation
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        undoItem.accessibilityLabel = "Undo"

        imageView.image = image
        imageView.contentMode = .scaleToFill
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = "Photo"
        view.addSubview(imageView)

        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .anyInput
        // Ink keeps the color it was drawn in rather than adapting to dark mode.
        canvas.overrideUserInterfaceStyle = .light
        canvas.isScrollEnabled = false
        canvas.delegate = self
        canvas.isUserInteractionEnabled = false
        view.addSubview(canvas)

        toolPicker.colorUserInterfaceStyle = .light
        // A bold red pen stands out on most photos; PencilKit's default is a thin black one.
        toolPicker.selectedTool = PKInkingTool(.pen, color: .systemRed, width: 12)
        toolPicker.addObserver(canvas)
        toolPicker.addObserver(self)

        cropOverlay.isHidden = true
        view.addSubview(cropOverlay)

        apply(.viewing)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutImage()
    }

    /// Fits the image between the bars (or above the tool picker while drawing), scaling any drawing with it.
    private func layoutImage() {
        var bottom = view.safeAreaInsets.bottom
        if case .drawing = mode {
            bottom = max(bottom, view.bounds.maxY - toolPicker.frameObscured(in: view).minY)
        }
        let area = CGRect(
            x: 12,
            y: view.safeAreaInsets.top + 12,
            width: view.bounds.width - 24,
            height: view.bounds.height - view.safeAreaInsets.top - bottom - 24,
        )
        guard area.width > 0, area.height > 0, image.size.width > 0 else { return }
        let frame = AVMakeRect(aspectRatio: image.size, insideRect: area).integral
        guard frame != imageFrame else { return }
        let old = imageFrame
        imageFrame = frame
        imageView.frame = frame
        if old.width > 0, !canvas.drawing.strokes.isEmpty {
            canvas.drawing = canvas.drawing.transformed(using: CGAffineTransform(scaleX: frame.width / old.width, y: frame.height / old.height))
        }
        canvas.frame = frame
        cropOverlay.frame = view.bounds
        if case .cropping = mode {
            cropOverlay.reset(to: frame)
        }
    }

    // MARK: - Modes

    private func apply(_ mode: Mode) {
        self.mode = mode
        switch mode {
        case .viewing:
            navigationItem.leftBarButtonItems = [UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.cancel() })]
            let finish = UIAction { [weak self] _ in self?.finish() }
            navigationItem.rightBarButtonItem = prominent(doneTitle.map { UIBarButtonItem(title: $0, primaryAction: finish) } ?? UIBarButtonItem(systemItem: .done, primaryAction: finish))
            toolbarItems = [
                .flexibleSpace(),
                toolbarItem(title: "Crop", image: "crop") { [weak self] in self?.startCropping() },
                .flexibleSpace(),
                toolbarItem(title: "Draw", image: "pencil.tip.crop.circle") { [weak self] in self?.startDrawing() },
                .flexibleSpace(),
            ]
            navigationController?.setToolbarHidden(false, animated: true)
            canvas.isUserInteractionEnabled = false
            toolPicker.setVisible(false, forFirstResponder: canvas)
            canvas.resignFirstResponder()
            cropOverlay.isHidden = true
        case .drawing:
            navigationItem.leftBarButtonItems = [undoItem, clearItem]
            navigationItem.rightBarButtonItem = prominent(UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.apply(.viewing)
            }))
            navigationController?.setToolbarHidden(true, animated: true)
            canvas.isUserInteractionEnabled = true
            toolPicker.setVisible(true, forFirstResponder: canvas)
            canvas.becomeFirstResponder()
            updateDrawingItems()
        case .cropping:
            navigationItem.leftBarButtonItems = [UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.cancelCropping() })]
            navigationItem.rightBarButtonItem = prominent(UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.applyCrop() }))
            toolbarItems = [
                .flexibleSpace(),
                toolbarItem(title: "Rotate", image: "rotate.left") { [weak self] in self?.rotate() },
                .flexibleSpace(),
                UIBarButtonItem(title: "Reset", primaryAction: UIAction { [weak self] _ in
                    guard let self else { return }
                    cropOverlay.reset(to: imageFrame)
                }),
                .flexibleSpace(),
            ]
            navigationController?.setToolbarHidden(false, animated: true)
            cropOverlay.isHidden = false
            cropOverlay.reset(to: imageFrame)
        }
        view.setNeedsLayout()
    }

    private func prominent(_ item: UIBarButtonItem) -> UIBarButtonItem {
        if #available(iOS 26.0, *) {
            item.style = .prominent
        } else {
            item.style = .done
        }
        return item
    }

    private func toolbarItem(title: String, image: String, action: @escaping () -> Void) -> UIBarButtonItem {
        let item = UIBarButtonItem(title: title, image: UIImage(systemName: image), primaryAction: UIAction { _ in action() })
        item.accessibilityLabel = title
        return item
    }

    // MARK: - Drawing

    private func startDrawing() {
        apply(.drawing)
    }

    private func updateDrawingItems() {
        undoItem.isEnabled = canvas.undoManager?.canUndo ?? false
        clearItem.isEnabled = !canvas.drawing.strokes.isEmpty
    }

    func canvasViewDrawingDidChange(_: PKCanvasView) {
        updateDrawingItems()
    }

    func toolPickerFramesObscuredDidChange(_: PKToolPicker) {
        view.setNeedsLayout()
    }

    /// Draws the strokes into the photo, so cropping and rotating carry them along.
    private func flattenDrawing() {
        guard !canvas.drawing.strokes.isEmpty, canvas.bounds.width > 0 else { return }
        let scale = image.size.width / canvas.bounds.width
        var ink = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            ink = canvas.drawing.image(from: canvas.bounds, scale: scale)
        }
        image = Self.render(size: image.size) { [image] _ in
            image.draw(at: .zero)
            ink.draw(in: CGRect(origin: .zero, size: image.size))
        }
        imageView.image = image
        canvas.drawing = PKDrawing()
        canvas.undoManager?.removeAllActions()
        edited = true
    }

    // MARK: - Cropping

    private func startCropping() {
        flattenDrawing()
        apply(.cropping(before: image))
    }

    private func cancelCropping() {
        if case let .cropping(before) = mode, before !== image {
            show(before)
        }
        apply(.viewing)
    }

    private func applyCrop() {
        let pixels = Self.pixelRect(crop: cropOverlay.cropRect, imageFrame: imageFrame, imageSize: image.size)
        if pixels != CGRect(origin: .zero, size: image.size), let cropped = image.cgImage?.cropping(to: pixels) {
            show(UIImage(cgImage: cropped))
            edited = true
        }
        if case let .cropping(before) = mode, before !== image {
            edited = true
        }
        apply(.viewing)
    }

    private func rotate() {
        let crop = Self.rotatedLeft(Self.unitRect(cropOverlay.cropRect, in: imageFrame))
        let size = CGSize(width: image.size.height, height: image.size.width)
        show(Self.render(size: size) { [image] context in
            context.cgContext.translateBy(x: 0, y: size.height)
            context.cgContext.rotate(by: -.pi / 2)
            image.draw(at: .zero)
        })
        cropOverlay.set(crop: CGRect(
            x: imageFrame.minX + crop.minX * imageFrame.width,
            y: imageFrame.minY + crop.minY * imageFrame.height,
            width: crop.width * imageFrame.width,
            height: crop.height * imageFrame.height,
        ), within: imageFrame)
    }

    /// A rectangle on screen as fractions of the photo's frame.
    static func unitRect(_ rect: CGRect, in frame: CGRect) -> CGRect {
        guard frame.width > 0, frame.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return CGRect(
            x: (rect.minX - frame.minX) / frame.width,
            y: (rect.minY - frame.minY) / frame.height,
            width: rect.width / frame.width,
            height: rect.height / frame.height,
        )
    }

    /// Where a crop, as fractions of the photo, lands once the photo turns a quarter counterclockwise.
    static func rotatedLeft(_ unit: CGRect) -> CGRect {
        CGRect(x: unit.minY, y: 1 - unit.maxX, width: unit.height, height: unit.width)
    }

    private func show(_ newImage: UIImage) {
        image = newImage
        imageView.image = newImage
        imageFrame = .zero
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    // MARK: - Leaving

    private var hasChanges: Bool {
        edited || !canvas.drawing.strokes.isEmpty
    }

    private func cancel() {
        guard hasChanges else { return dismiss(animated: true) }
        let alert = UIAlertController(title: "Discard Changes?", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Keep Editing", style: .cancel))
        alert.addAction(UIAlertAction(title: "Discard", style: .destructive) { [weak self] _ in self?.dismiss(animated: true) })
        present(alert, animated: true)
    }

    private func finish() {
        flattenDrawing()
        let result = image
        let changed = edited || returnsUnchanged
        let onDone = onDone
        dismiss(animated: true) { if changed { onDone(result) } }
    }

    // MARK: - Image operations

    /// The photo drawn upright at one pixel per point, so its size is its pixel size and crops line up.
    static func upright(_ image: UIImage) -> UIImage {
        let size = CGSize(width: (image.size.width * image.scale).rounded(), height: (image.size.height * image.scale).rounded())
        return render(size: size) { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    static func render(size: CGSize, actions: (UIGraphicsImageRendererContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image(actions: actions)
    }

    /// The crop rectangle on screen as whole pixels of the photo, kept within the photo.
    static func pixelRect(crop: CGRect, imageFrame: CGRect, imageSize: CGSize) -> CGRect {
        guard imageFrame.width > 0, imageFrame.height > 0 else { return CGRect(origin: .zero, size: imageSize) }
        let scaleX = imageSize.width / imageFrame.width
        let scaleY = imageSize.height / imageFrame.height
        let rect = CGRect(
            x: (crop.minX - imageFrame.minX) * scaleX,
            y: (crop.minY - imageFrame.minY) * scaleY,
            width: crop.width * scaleX,
            height: crop.height * scaleY,
        ).integral
        return rect.intersection(CGRect(origin: .zero, size: imageSize))
    }
}

/// The crop rectangle over the photo: everything outside it dimmed, a grid of thirds inside, and corners and edges
/// to drag. Dragging inside moves it.
final class ChatCropOverlay: UIView {
    private(set) var cropRect: CGRect = .zero
    private var bounds_: CGRect = .zero
    private let dim = CAShapeLayer()
    private let border = CAShapeLayer()
    private let grid = CAShapeLayer()
    private let corners = CAShapeLayer()

    private struct Grab: OptionSet {
        let rawValue: Int
        static let left = Grab(rawValue: 1)
        static let right = Grab(rawValue: 2)
        static let top = Grab(rawValue: 4)
        static let bottom = Grab(rawValue: 8)
    }

    private var grab: Grab = []
    private var moving = false
    private var startRect: CGRect = .zero
    private static let minimumSide: CGFloat = 60
    private static let reach: CGFloat = 28

    override init(frame: CGRect) {
        super.init(frame: frame)
        dim.fillRule = .evenOdd
        dim.fillColor = UIColor.black.withAlphaComponent(0.6).cgColor
        border.strokeColor = UIColor.white.cgColor
        border.fillColor = nil
        border.lineWidth = 1
        grid.strokeColor = UIColor.white.withAlphaComponent(0.5).cgColor
        grid.lineWidth = 0.5
        grid.fillColor = nil
        corners.strokeColor = UIColor.white.cgColor
        corners.lineWidth = 3
        corners.fillColor = nil
        [dim, grid, border, corners].forEach(layer.addSublayer)
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan)))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    /// Crops to the whole photo, which is also as far as the rectangle can go.
    func reset(to imageFrame: CGRect) {
        set(crop: imageFrame, within: imageFrame)
    }

    func set(crop: CGRect, within imageFrame: CGRect) {
        bounds_ = imageFrame
        cropRect = crop.intersection(imageFrame)
        redraw()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        isHidden ? nil : super.hitTest(point, with: event)
    }

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            startRect = cropRect
            grab = []
            let outer = cropRect.insetBy(dx: -Self.reach, dy: -Self.reach)
            guard outer.contains(point) else { moving = false; return }
            if abs(point.x - cropRect.minX) < Self.reach { grab.insert(.left) }
            if abs(point.x - cropRect.maxX) < Self.reach { grab.insert(.right) }
            if abs(point.y - cropRect.minY) < Self.reach { grab.insert(.top) }
            if abs(point.y - cropRect.maxY) < Self.reach { grab.insert(.bottom) }
            moving = grab.isEmpty && cropRect.contains(point)
        case .changed:
            let t = gesture.translation(in: self)
            if moving {
                var rect = startRect.offsetBy(dx: t.x, dy: t.y)
                rect.origin.x = min(max(rect.minX, bounds_.minX), bounds_.maxX - rect.width)
                rect.origin.y = min(max(rect.minY, bounds_.minY), bounds_.maxY - rect.height)
                cropRect = rect
            } else if !grab.isEmpty {
                var minX = startRect.minX, maxX = startRect.maxX, minY = startRect.minY, maxY = startRect.maxY
                let side = Self.minimumSide
                if grab.contains(.left) { minX = min(max(startRect.minX + t.x, bounds_.minX), maxX - side) }
                if grab.contains(.right) { maxX = max(min(startRect.maxX + t.x, bounds_.maxX), minX + side) }
                if grab.contains(.top) { minY = min(max(startRect.minY + t.y, bounds_.minY), maxY - side) }
                if grab.contains(.bottom) { maxY = max(min(startRect.maxY + t.y, bounds_.maxY), minY + side) }
                cropRect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            }
            redraw()
        default:
            grab = []
            moving = false
        }
    }

    private func redraw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let outside = UIBezierPath(rect: bounds)
        outside.append(UIBezierPath(rect: cropRect))
        dim.path = outside.cgPath
        border.path = UIBezierPath(rect: cropRect).cgPath
        let lines = UIBezierPath()
        for step in 1 ... 2 {
            let x = cropRect.minX + cropRect.width * CGFloat(step) / 3
            let y = cropRect.minY + cropRect.height * CGFloat(step) / 3
            lines.move(to: CGPoint(x: x, y: cropRect.minY))
            lines.addLine(to: CGPoint(x: x, y: cropRect.maxY))
            lines.move(to: CGPoint(x: cropRect.minX, y: y))
            lines.addLine(to: CGPoint(x: cropRect.maxX, y: y))
        }
        grid.path = lines.cgPath
        let length: CGFloat = 20
        let r = cropRect.insetBy(dx: -1.5, dy: -1.5)
        let marks = UIBezierPath()
        for (corner, dx, dy) in [
            (CGPoint(x: r.minX, y: r.minY), length, length),
            (CGPoint(x: r.maxX, y: r.minY), -length, length),
            (CGPoint(x: r.minX, y: r.maxY), length, -length),
            (CGPoint(x: r.maxX, y: r.maxY), -length, -length),
        ] {
            marks.move(to: CGPoint(x: corner.x + dx, y: corner.y))
            marks.addLine(to: corner)
            marks.addLine(to: CGPoint(x: corner.x, y: corner.y + dy))
        }
        corners.path = marks.cgPath
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        redraw()
    }
}
