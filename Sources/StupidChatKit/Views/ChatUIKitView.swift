import AVKit
import Combine
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// UIKit chat shared by every network: a diffable list of self-sizing cells under a floating composer.
struct ChatUIKitView: UIViewControllerRepresentable {
    let viewModel: ChatViewModel
    /// A sender's avatar or a mention was tapped.
    var showProfile: (ChatUser) -> Void = { _ in }
    /// Escape was pressed in the composer.
    var goBack: () -> Void = {}
    /// `chatBottomInset`: added to the bottom safe area, which the composer (through the keyboard layout guide) and
    /// the list's insets follow.
    var bottomInset: CGFloat = 0

    func makeUIViewController(context _: Context) -> ChatViewController {
        let controller = ChatViewController(viewModel: viewModel)
        controller.showProfile = showProfile
        controller.goBack = goBack
        controller.additionalSafeAreaInsets.bottom = bottomInset
        return controller
    }

    func updateUIViewController(_ controller: ChatViewController, context _: Context) {
        controller.showProfile = showProfile
        controller.goBack = goBack
        if controller.additionalSafeAreaInsets.bottom != bottomInset {
            controller.additionalSafeAreaInsets.bottom = bottomInset
        }
    }
}

final class ChatViewController: UIViewController, UITextViewDelegate,
    PHPickerViewControllerDelegate, UIDocumentPickerDelegate, UIDropInteractionDelegate, UIContextMenuInteractionDelegate,
    UIImagePickerControllerDelegate, UINavigationControllerDelegate, UIPopoverPresentationControllerDelegate
{
    /// The list's rows: a day's date (`ChatDateHeaderView`) before its messages, the "New Messages" divider before
    /// the first unread one, and others typing after the newest.
    private enum RowKind {
        static let message = "message"
        static let day = "day"
        static let divider = "divider"
        static let typing = "typing"
    }

    private static let dividerRow = "divider"
    private static let typingRow = "typing"

    private let viewModel: ChatViewModel
    var showProfile: (ChatUser) -> Void = { _ in }
    var goBack: () -> Void = {}
    private var cancellables = Set<AnyCancellable>()
    private let list = ChatListView()
    /// The day each day row heads, and the day row each message row is under.
    private var days: [String: Date] = [:]
    private var dayRowByRow: [String: String] = [:]
    /// The date of the day at the top of the screen, over the messages, while its own row is scrolled away.
    private let floatingDateHeader = ChatDateHeaderView()
    /// A change that replaces every message, held for a turn so a jump that follows it moves the list once.
    private var pendingReplacement: (rows: [String], changed: Set<String>, previousNewest: Date?)?
    private var scrollsToLatestAfterReplacement = false
    private var messagesById: [String: ChatMessage] = [:]
    private var orderedMessages: [ChatMessage] = []
    private var indexById: [String: Int] = [:]
    /// What each cell was configured from: its message and its place in a sender group.
    /// Keyed by item key (`itemKey(for:)`), so a sent message compares with its "sending" copy.
    private var renderedMessages: [String: (message: ChatMessage, layout: ChatBubbleLayout, reply: ChatReplyQuote?)] = [:]
    private var attributedCache: [String: NSAttributedString] = [:]
    /// Set while a re-render for newly loaded custom emoji images is waiting, so a burst of loads renders once.
    private var emojiReconfigurePending = false
    /// Item keys back to message ids; see `itemKey(for:)`.
    private var messageIdByKey: [String: String] = [:]
    /// Names of the others typing, which the typing row at the end of the list shows.
    private var typingNames: [String] = []
    /// Adds or removes the typing row once typing has started or stopped for a moment; see `updateTypingRow(_:)`.
    private var typingRowChange: DispatchWorkItem?
    /// When the user last sent a message (or jumped to the newest); typing right after answers it.
    private var followedLatestAt = Date.distantPast
    /// Messages whose spoilers were tapped open; they stay open while the chat is.
    private var revealedSpoilers: Set<String> = []
    /// Messages in this chat with a reminder, by id, and when it is due.
    private var reminderDates: [String: Date] = [:]
    /// Message embeds tapped open to their full text, as `<message id>|<embed index>`; they stay open while the
    /// chat is.
    private var expandedEmbeds: Set<String> = []
    /// Voice messages being transcribed, folded away, or that failed (with why), by message id.
    private var transcribingVoices: Set<String> = []
    private var hiddenTranscripts: Set<String> = []
    private var failedTranscripts: [String: String] = [:]
    /// Hides the pinned date header a moment after scrolling stops.
    private var dateHeaderHideWork: DispatchWorkItem?
    /// What message text highlights while searching; see `ChatSearch`.
    private var searchQuery: String?
    private let searchBar = ChatGlass.make(cornerRadius: 22)
    private let searchStatusLabel = UILabel()
    private let searchSpinner = UIActivityIndicatorView(style: .medium)
    private let olderMatchButton = UIButton(type: .system)
    private let newerMatchButton = UIButton(type: .system)
    private var inputRow: UIStackView!
    private var isNearBottom: Bool {
        (list.distanceFromBottom ?? .infinity) < 80
    }

    /// Follows the newest message: set when the room opens at the bottom or the user scrolls back down,
    /// cleared when the user scrolls away. Layout changes while pinned re-anchor to the bottom.
    private var isPinnedToBottom = false
    /// Keeps the "New Messages" divider at the top while the room opens: history, reactions and quotes that
    /// arrive after the cached first frame change cell heights above it. Cleared once the user scrolls.
    private var isAnchoredToDivider = false
    private var hasScrolledInitially = false

    // Latest published composer state; @Published emits in willSet, so the view model still holds old values.
    private var state: ChatConnectionState = .connecting
    private var isSending = false
    private var isReadOnly = false
    private var isBusy = false
    private var draft = ""
    private var attachments: [ChatAttachment] = []
    private var replyingTo: ChatMessage?
    private var forwarding: ChatForward?
    private var editingMessage: ChatMessage?
    private var canAttach = false
    /// Whether the chat has shown once it connected, when an empty one focuses the composer.
    private var checkedEmptyFocus = false
    private let replyPreviewCancel = UIButton(type: .system)
    private var hasLater = false
    private var hasEarlier = false
    private let historySpinner = UIActivityIndicatorView(style: .medium)
    private var pendingJumpTarget: String?
    /// The send button's circle while a send from the composer waits for its message to appear, which then grows
    /// out of the button into its bubble, like Messages.
    private var sendFlightOrigin: CGRect?
    /// While set, layout updates the composer's inset but leaves the list where it is, for the caller to move.
    private var holdsListThroughLayout = false
    /// The item whose bubble is hidden while its copy flies from the send button.
    private var flyingKey: String?
    /// Typing that started while a sent message was flying, shown once it lands: added sooner, its row pushed the list
    /// up under the bubble, which then landed a row below where it ended up.
    private var typingAfterFlight: [String]?
    /// While a jump's scroll animates, the messages it passes neither page in history nor count as seen.
    private var isAnimatingJump = false
    private let jumpToLatestButton = UIButton(type: .system)
    private let jumpToLatestGlass = ChatGlass.make(cornerRadius: 20)
    private let unreadBadge = UIView()
    private let unreadBadgeLabel = UILabel()
    private var unreadCount = 0
    private let unseenReactionsButton = UIButton(type: .system)
    private let unseenReactionsGlass = ChatGlass.make(cornerRadius: 20)
    private let unseenReactionsBadge = UIView()
    private let unseenReactionsBadgeLabel = UILabel()
    private var unseenReactionCount = 0
    /// The heart sits above the jump-to-latest button while that shows, and takes its place otherwise.
    private var unseenReactionsAboveJump: NSLayoutConstraint!
    private var unseenReactionsInJumpPlace: NSLayoutConstraint!
    private var userHasScrolled = false
    private var reactionTotals: [String: [ChatReaction]] = [:]
    /// Reaction changes made while a message's context menu is up wait for it to finish dismissing, so the
    /// bubble doesn't grow under the dismissal preview.
    private var isShowingContextMenu = false
    private var pendingReactionTotals: [String: [ChatReaction]]?
    /// The receipts the cells last showed, so only messages whose receipt changed re-render.
    private var shownReceipts: [String: ChatReceipt] = [:]
    private var avatarPrefetches = Set<URL>()
    private let reactionHaptic = UISelectionFeedbackGenerator()
    private let recentReactions = ChatRecentReactions()
    private let audioPlayer = ChatAudioPreviewPlayer()
    /// The open Quick Look preview's file, which its weak data source needs kept.
    private var filePreviewSource: ChatFilePreviewSource?

    private let composer = UIStackView()
    private let mentionGlass = ChatGlass.make(cornerRadius: 18)
    private let mentionStack = UIStackView()
    /// The `@query` or `:query` word being completed, in the text view's text, and the suggestions shown for it.
    private var mentionRange: NSRange?
    private var shownSuggestionIds: [String] = []
    private let noticeView = ChatGlass.make(cornerRadius: 16)
    private let noticeLabel = UILabel()
    /// The toast showing, if any.
    private weak var toastLabel: UILabel?
    private let reconnectButton = UIButton(type: .system)
    private let attachButton = UIButton(type: .system)
    private let inputPill = ChatGlass.make(cornerRadius: 22)
    /// The staged files, scrolling sideways inside the input pill above the text.
    private let attachmentPreview = UIScrollView()
    private let attachmentStrip = UIStackView()
    /// Shown over the chat while something it can take is dragged over it.
    private let dropHighlight = UIView()
    private let replyPreview = UIStackView()
    private let replyPreviewName = UILabel()
    private let replyPreviewText = UILabel()
    private let textView = ChatComposerTextView()
    private let placeholderLabel = UILabel()
    private let sendButton = UIButton(configuration: .plain())
    private var sendMenuActions: [ChatSendAction] = []
    private lazy var sendHoldGesture = UILongPressGestureRecognizer(target: self, action: #selector(holdSend(_:)))
    private weak var sendMenu: ChatSendMenu?
    /// Swaps the keyboard for the sticker panel and back, where the network sends stickers.
    private let stickerButton = UIButton(configuration: .plain())
    private var stickerPanel: ChatStickerPanel?
    /// Records a voice message where the network sends them, in the send button's place while there's nothing to
    /// send, as in Messages. Hold to record, release to send and slide left to cancel, as in Telegram; with
    /// VoiceOver, a tap starts recording and the row's buttons delete or send it.
    private let voiceButton = UIButton(configuration: .plain())
    private let voiceRecorder = ChatVoiceRecorder()
    /// On the composer rather than the button, which hides with the text row while recording.
    private lazy var holdToRecordGesture = UILongPressGestureRecognizer(target: self, action: #selector(holdToRecord(_:)))
    /// While the finger that started recording is down; it ends with a send, or a cancel once slid far enough.
    private var isHoldingToRecord = false
    private var holdStartX: CGFloat = 0
    private let voiceHaptic = UIImpactFeedbackGenerator(style: .medium)
    /// Takes the text row's place while recording: the time so far, then "Slide to cancel" under a held finger, or
    /// delete and send buttons.
    private let recordingRow = UIStackView()
    private let recordingDot = UIView()
    private let recordingTimeLabel = UILabel()
    private let slideToCancelLabel = UILabel()
    private let recordingDeleteButton = UIButton(configuration: .plain())
    private let recordingSendButton = UIButton(configuration: .plain())
    private let holdingMicView = UIImageView(image: UIImage(systemName: "mic.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20)))
    private var recordingTimer: Timer?
    private let textRow = UIStackView()
    /// The chat's composer menu (`ChatComposerMenus`), such as the model an assistant answers with: an icon at the end
    /// of the text row.
    private let composerMenuButton = UIButton(configuration: .plain())
    /// Holds the button's place in the text row. The button itself sits outside the pill's glass, over this: a menu
    /// grows out of the glass its button is in, and the whole pill would turn into the menu rather than the menu
    /// opening over it.
    private let composerMenuSlot = UIView()
    private var showsStickerPanel = false
    /// The last on-screen keyboard's height, which the sticker panel takes.
    private var keyboardHeight: CGFloat = 0
    /// The composer sits on the keyboard.
    private lazy var composerBottom = composer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8)
    /// Holds the composer where the keyboard had it while a message is lifted; see `holdComposerForFocus()`.
    private var composerHeld: NSLayoutConstraint?
    private var keyboardReturnObserver: NSObjectProtocol?
    /// Whether the composer had the keyboard when a message was lifted, to give it back if the overlay took it.
    private var wasEditingBeforeFocus = false
    private let pillStack = UIStackView()
    private var textViewHeight: NSLayoutConstraint!
    private let maxComposerLines: CGFloat = 5
    private let minimumTextHeight: CGFloat = 36

    init(viewModel: ChatViewModel) {
        viewModel.prepareToShow()
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        configureList()
        configureComposer()
        configureJumpToLatestButton()
        configureUnseenReactionsButton()
        configureMentionSuggestions()
        bind()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // The stickers are ready before the panel opens.
        if viewModel.offersStickers, !isReadOnly {
            let width = ProcessInfo.processInfo.isiOSAppOnMac ? 420 : view.bounds.width
            makeStickerPanel().preload(width: width, scale: view.window?.screen.scale ?? traitCollection.displayScale)
        }
        // On a Mac, where focusing raises no on-screen keyboard, a chat opens ready to type, as in Messages.
        if ProcessInfo.processInfo.isiOSAppOnMac, textView.isEditable, presentedViewController == nil {
            textView.becomeFirstResponder()
        }
        focusComposerIfEmpty()
    }

    /// A chat with nothing in it yet opens ready to type, as a new conversation does in Messages: checked once, when
    /// the chat is on screen and connected, so its history has loaded.
    private func focusComposerIfEmpty() {
        guard !checkedEmptyFocus, view.window != nil, viewModel.state == .connected else { return }
        checkedEmptyFocus = true
        guard viewModel.messages.isEmpty, !viewModel.hasEarlierMessages, textView.isEditable, presentedViewController == nil else { return }
        textView.becomeFirstResponder()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        viewModel.holdSummaryWhileScrolling(false)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        audioPlayer.stop()
        if voiceRecorder.isRecording {
            cancelRecording()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        performInitialScrollIfNeeded()
        updateTextViewHeight()
        updateContentInsetForComposer()
    }

    // MARK: - Layout

    private func configureList() {
        list.delegate = self
        let scrollView = list.scrollView
        scrollView.keyboardDismissMode = .interactive
        // Tapping the messages dismisses the keyboard; touches still reach links, images and reactions.
        let dismissTap = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
        dismissTap.cancelsTouchesInView = false
        scrollView.addGestureRecognizer(dismissTap)
        // On a Mac a click and drag selects text, so messages lift only on a right-click.
        if !ProcessInfo.processInfo.isiOSAppOnMac {
            scrollView.addGestureRecognizer(messagePress)
            scrollView.addGestureRecognizer(messageLift)
        }
        list.addInteraction(UIContextMenuInteraction(delegate: self))
        if #available(iOS 26.0, *) {
            // UIKit's equivalent of `.scrollEdgeEffectStyle(.soft, for: .top)`: messages soften under the bar.
            scrollView.topEdgeEffect.style = .soft
        }
        list.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(list)
        setContentScrollView(scrollView)

        floatingDateHeader.alpha = 0
        floatingDateHeader.isUserInteractionEnabled = false
        floatingDateHeader.isAccessibilityElement = false
        view.addSubview(floatingDateHeader)

        // History loads as the user nears either end; a small spinner under the title shows it is coming.
        historySpinner.hidesWhenStopped = true
        historySpinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(historySpinner)
        NSLayoutConstraint.activate([
            historySpinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            historySpinner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
        ])
    }

    private func configureComposer() {
        // Notice capsule for connection state and send errors, floating above the input row.
        noticeLabel.font = .preferredFont(forTextStyle: .footnote)
        noticeLabel.numberOfLines = 0
        reconnectButton.setTitle("Reconnect", for: .normal)
        reconnectButton.titleLabel?.font = .preferredFont(forTextStyle: .footnote).withWeight(.semibold)
        reconnectButton.setContentHuggingPriority(.required, for: .horizontal)
        reconnectButton.addAction(UIAction { [weak self] _ in
            Task { await self?.viewModel.connect() }
        }, for: .primaryActionTriggered)
        let noticeRow = UIStackView(arrangedSubviews: [noticeLabel, reconnectButton])
        noticeRow.spacing = 8
        noticeRow.alignment = .center
        noticeRow.isLayoutMarginsRelativeArrangement = true
        noticeRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        noticeView.contentView.addSubview(noticeRow)
        noticeRow.pinToEdges(of: noticeView.contentView)
        noticeView.isHidden = true

        // Attachments button: its own glass circle to the left of the input.
        attachButton.setImage(UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)), for: .normal)
        attachButton.tintColor = .label
        attachButton.accessibilityLabel = "Add Attachment"
        attachButton.addAction(UIAction { [weak self] _ in self?.presentMediaPicker() }, for: .primaryActionTriggered)
        let attachGlass = ChatGlass.make(cornerRadius: 22)
        attachGlass.contentView.addSubview(attachButton)
        attachButton.pinToEdges(of: attachGlass.contentView)
        NSLayoutConstraint.activate([
            attachGlass.widthAnchor.constraint(equalToConstant: 44),
            attachGlass.heightAnchor.constraint(equalToConstant: 44),
        ])
        attachGlass.setContentHuggingPriority(.required, for: .horizontal)
        attachGlass.isHidden = !viewModel.offersAttachments

        // Staged attachments shown inside the input pill, above the text.
        attachmentStrip.axis = .horizontal
        attachmentStrip.spacing = 8
        attachmentStrip.alignment = .center
        attachmentStrip.translatesAutoresizingMaskIntoConstraints = false
        attachmentPreview.addSubview(attachmentStrip)
        attachmentPreview.showsHorizontalScrollIndicator = false
        attachmentPreview.alwaysBounceHorizontal = false
        NSLayoutConstraint.activate([
            attachmentStrip.topAnchor.constraint(equalTo: attachmentPreview.contentLayoutGuide.topAnchor, constant: 6),
            attachmentStrip.bottomAnchor.constraint(equalTo: attachmentPreview.contentLayoutGuide.bottomAnchor),
            attachmentStrip.leadingAnchor.constraint(equalTo: attachmentPreview.contentLayoutGuide.leadingAnchor),
            attachmentStrip.trailingAnchor.constraint(equalTo: attachmentPreview.contentLayoutGuide.trailingAnchor),
            attachmentStrip.heightAnchor.constraint(equalTo: attachmentPreview.frameLayoutGuide.heightAnchor, constant: -6),
            attachmentPreview.heightAnchor.constraint(equalToConstant: 62),
        ])
        attachmentPreview.isHidden = true

        textView.font = .preferredFont(forTextStyle: .body)
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        textView.isScrollEnabled = false
        // Without scrolling the text view's intrinsic width is its longest line; a long line would otherwise
        // squeeze the buttons beside it (it ties with their default resistance) rather than wrap.
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.delegate = self
        textView.onReturn = { [weak self] in
            // Return shouldn't trigger stop.
            guard let self, !showsStop, sendButton.isEnabled else { return }
            send()
        }
        textView.onEscape = { [weak self] in self?.goBack() }
        textView.canEditLast = { [weak self] in
            guard let self else { return false }
            return editingMessage == nil && viewModel.attachments.isEmpty && viewModel.lastEditableMessage != nil
        }
        textView.onEditLast = { [weak self] in
            guard let self, let message = viewModel.lastEditableMessage else { return }
            beginEditing(message.id)
        }
        textView.isPastedFile = { [weak self] in
            guard let self else { return false }
            return viewModel.canAttach && editingMessage == nil && ChatPastedFiles.holdsFile($0, videos: viewModel.attachesVideos)
        }
        textView.onPasteFiles = { [weak self] in self?.stageFiles(from: $0) }
        textView.accessibilityLabel = "Message"
        textViewHeight = textView.heightAnchor.constraint(equalToConstant: minimumTextHeight)
        textViewHeight.isActive = true

        placeholderLabel.text = "Message"
        placeholderLabel.font = textView.font
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        textView.addSubview(placeholderLabel)

        var sendConfiguration = UIButton.Configuration.plain()
        sendConfiguration.image = UIImage(systemName: "arrow.up.circle.fill")
        // A white arrow on the outgoing bubble color rather than the app's monochrome tint, in both appearances.
        sendConfiguration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 28)
            .applying(UIImage.SymbolConfiguration(paletteColors: [.white, .systemBlue]))
        sendConfiguration.contentInsets = .zero
        sendButton.configuration = sendConfiguration
        sendButton.accessibilityLabel = "Send"
        sendButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if showsStop { viewModel.stopBusyWork() } else { send() }
        }, for: .primaryActionTriggered)
        sendHoldGesture.minimumPressDuration = 0.35
        sendHoldGesture.isEnabled = false
        sendButton.addGestureRecognizer(sendHoldGesture)

        var stickerConfiguration = UIButton.Configuration.plain()
        stickerConfiguration.image = Self.stickerButtonImage(showsKeyboard: false)
        stickerConfiguration.baseForegroundColor = .secondaryLabel
        // 2 points at the bottom lift the symbol 1 point, which centres it in the pill (measured on screen).
        stickerConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 2, bottom: 2, trailing: 2)
        stickerButton.configuration = stickerConfiguration
        // As tall as one line of text, so the icon centres on the line it sits beside (the row aligns to the bottom).
        stickerButton.heightAnchor.constraint(equalToConstant: minimumTextHeight).isActive = true
        // Wide enough for the keyboard symbol too, so swapping the icons doesn't resize the button mid-animation.
        stickerButton.widthAnchor.constraint(equalToConstant: 32).isActive = true
        stickerButton.accessibilityLabel = "Stickers"
        stickerButton.isHidden = !viewModel.offersStickers
        stickerButton.setContentHuggingPriority(.required, for: .horizontal)
        stickerButton.addAction(UIAction { [weak self] _ in self?.toggleStickerPanel() }, for: .primaryActionTriggered)
        // A tap in the text while the stickers show brings the keyboard back.
        let typeTap = UITapGestureRecognizer(target: self, action: #selector(textTappedForKeyboard))
        typeTap.cancelsTouchesInView = false
        typeTap.delegate = self
        textView.addGestureRecognizer(typeTap)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillChangeFrame(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)

        var voiceConfiguration = UIButton.Configuration.plain()
        // The microphone is a tall symbol: smaller, it stands as high as the smiley beside it, and medium weight
        // draws its lines as thick as the smiley's at 20pt.
        voiceConfiguration.image = UIImage(systemName: "mic", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        voiceConfiguration.baseForegroundColor = .secondaryLabel
        voiceConfiguration.contentInsets = stickerConfiguration.contentInsets
        voiceButton.configuration = voiceConfiguration
        voiceButton.heightAnchor.constraint(equalToConstant: minimumTextHeight).isActive = true
        voiceButton.accessibilityLabel = "Record Voice Message"
        voiceButton.isHidden = !viewModel.offersVoiceNotes
        voiceButton.setContentHuggingPriority(.required, for: .horizontal)
        voiceButton.addAction(UIAction { [weak self] _ in self?.voiceButtonTapped() }, for: .primaryActionTriggered)
        holdToRecordGesture.minimumPressDuration = 0.15
        // A finger already sliding when the hold registers still records, and the slide counts from there.
        holdToRecordGesture.allowableMovement = .greatestFiniteMagnitude
        holdToRecordGesture.delegate = self

        configureComposerMenuButton(contentInsets: stickerConfiguration.contentInsets)
        for view in [textView, composerMenuSlot, stickerButton, sendButton, voiceButton] {
            textRow.addArrangedSubview(view)
        }
        textRow.alignment = .bottom
        textRow.spacing = 6
        configureReplyPreview()
        configureRecordingRow(sendConfiguration: sendConfiguration)
        pillStack.addArrangedSubview(replyPreview)
        pillStack.addArrangedSubview(attachmentPreview)
        pillStack.addArrangedSubview(textRow)
        pillStack.addArrangedSubview(recordingRow)
        pillStack.axis = .vertical
        pillStack.spacing = 4
        pillStack.isLayoutMarginsRelativeArrangement = true
        pillStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14)
        // A trailing button collapsing or growing as it swaps would otherwise draw past the pill.
        pillStack.clipsToBounds = true
        sendButton.isHidden = true
        inputPill.contentView.addSubview(pillStack)
        pillStack.pinToEdges(of: inputPill.contentView)

        inputRow = UIStackView(arrangedSubviews: [attachGlass, inputPill])
        inputRow.alignment = .bottom
        inputRow.spacing = 8
        // A quick look only reads the chat.
        inputRow.isHidden = viewModel.isQuickLook

        composer.axis = .vertical
        composer.spacing = 8
        composer.addArrangedSubview(noticeView)
        composer.addArrangedSubview(inputRow)
        composer.addArrangedSubview(configureSearchBar())
        composer.translatesAutoresizingMaskIntoConstraints = false
        composer.addGestureRecognizer(holdToRecordGesture)
        view.addSubview(composer)
        view.addSubview(composerMenuButton)
        pinComposerMenuButton()
        // One drop target for the whole chat: the composer's own text drop would otherwise take drops over it.
        for interaction in textView.interactions where interaction is UIDropInteraction {
            textView.removeInteraction(interaction)
        }
        view.addInteraction(UIDropInteraction(delegate: self))
        configureDropHighlight()
        if #available(iOS 26.0, *) {
            // The same soft edge as under the navigation bar, extended up behind the floating composer.
            list.scrollView.bottomEdgeEffect.style = .soft
            let edgeElement = UIScrollEdgeElementContainerInteraction()
            edgeElement.scrollView = list.scrollView
            edgeElement.edge = .bottom
            composer.addInteraction(edgeElement)
        }

        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: view.topAnchor),
            list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            composer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            composer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            composerBottom,

            placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: 5),
            placeholderLabel.topAnchor.constraint(equalTo: textView.topAnchor, constant: 8),

            // A fixed square keeps the symbol circular; the stack would otherwise stretch it.
            sendButton.widthAnchor.constraint(equalToConstant: minimumTextHeight),
            sendButton.heightAnchor.constraint(equalToConstant: minimumTextHeight),
        ])
    }

    private func configureComposerMenuButton(contentInsets: NSDirectionalEdgeInsets) {
        var configuration = UIButton.Configuration.plain()
        configuration.baseForegroundColor = .secondaryLabel
        configuration.contentInsets = contentInsets
        composerMenuButton.configuration = configuration
        composerMenuButton.showsMenuAsPrimaryAction = true
        composerMenuButton.translatesAutoresizingMaskIntoConstraints = false
        composerMenuButton.isHidden = true
        // Like the sticker button beside it: as tall as one line of text, so the icon centres on that line.
        composerMenuSlot.heightAnchor.constraint(equalToConstant: minimumTextHeight).isActive = true
        composerMenuSlot.widthAnchor.constraint(equalToConstant: 32).isActive = true
        composerMenuSlot.setContentHuggingPriority(.required, for: .horizontal)
        composerMenuSlot.isHidden = true
    }

    /// Pins the button over its slot; called once the composer is in the view, since the two have no other common
    /// ancestor.
    private func pinComposerMenuButton() {
        NSLayoutConstraint.activate([
            composerMenuButton.leadingAnchor.constraint(equalTo: composerMenuSlot.leadingAnchor),
            composerMenuButton.trailingAnchor.constraint(equalTo: composerMenuSlot.trailingAnchor),
            composerMenuButton.topAnchor.constraint(equalTo: composerMenuSlot.topAnchor),
            composerMenuButton.bottomAnchor.constraint(equalTo: composerMenuSlot.bottomAnchor),
        ])
    }

    private func updateComposerMenu(_ menu: ChatComposerMenu?) {
        if let menu {
            composerMenuButton.configuration?.image = UIImage(systemName: menu.systemImage, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17))
            composerMenuButton.accessibilityLabel = menu.accessibilityLabel
            composerMenuButton.accessibilityValue = menu.title
            composerMenuButton.menu = UIMenu(title: menu.title, children: menu.sections.map { section in
                UIMenu(options: .displayInline, children: section.map { item in
                    let action = UIAction(title: item.title, subtitle: item.subtitle, image: item.systemImage.flatMap { UIImage(systemName: $0) }) { [weak self] _ in
                        self?.viewModel.selectComposerMenuItem(item.id)
                    }
                    action.state = item.isSelected ? .on : .off
                    return action
                })
            })
        }
        let hides = menu == nil || editingMessage != nil
        composerMenuSlot.isHidden = hides
        composerMenuButton.isHidden = hides || voiceRecorder.isRecording
    }

    /// While searching, the input row gives way to where the shown match is among them, with arrows to older and newer
    /// matches, as in Telegram. The search field itself is in the navigation bar (`ChatView`).
    private func configureSearchBar() -> UIView {
        searchStatusLabel.font = .preferredFont(forTextStyle: .subheadline).monospacedDigits()
        searchStatusLabel.textColor = .secondaryLabel
        searchSpinner.hidesWhenStopped = true
        let symbol = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        olderMatchButton.setImage(UIImage(systemName: "chevron.up", withConfiguration: symbol), for: .normal)
        olderMatchButton.accessibilityLabel = "Previous Result"
        olderMatchButton.addAction(UIAction { [weak self] _ in
            Task { await self?.viewModel.showOlderMatch() }
        }, for: .primaryActionTriggered)
        newerMatchButton.setImage(UIImage(systemName: "chevron.down", withConfiguration: symbol), for: .normal)
        newerMatchButton.accessibilityLabel = "Next Result"
        newerMatchButton.addAction(UIAction { [weak self] _ in
            Task { await self?.viewModel.showNewerMatch() }
        }, for: .primaryActionTriggered)
        for button in [olderMatchButton, newerMatchButton] {
            button.widthAnchor.constraint(equalToConstant: 40).isActive = true
            button.setContentHuggingPriority(.required, for: .horizontal)
        }
        let row = UIStackView(arrangedSubviews: [searchSpinner, searchStatusLabel, olderMatchButton, newerMatchButton])
        row.alignment = .center
        row.spacing = 8
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 6)
        searchBar.contentView.addSubview(row)
        row.pinToEdges(of: searchBar.contentView)
        searchBar.heightAnchor.constraint(equalToConstant: 44).isActive = true
        searchBar.isHidden = true
        return searchBar
    }

    private func updateSearchBar() {
        let isSearching = viewModel.searchQuery != nil
        inputRow.isHidden = isSearching || viewModel.isQuickLook
        searchBar.isHidden = !isSearching
        guard isSearching else { return }
        let count = viewModel.searchMatchIds.count
        if viewModel.isSearchingEarlier {
            searchSpinner.startAnimating()
        } else {
            searchSpinner.stopAnimating()
        }
        if ChatSearch.normalized(viewModel.searchQuery ?? "").isEmpty {
            searchStatusLabel.text = nil
        } else if viewModel.isSearchingEarlier, count == 0 {
            searchStatusLabel.text = "Searching…"
        } else if count == 0 {
            searchStatusLabel.text = viewModel.hasEarlierMessages ? "No results yet" : "No results"
        } else if let index = viewModel.searchMatchIndex {
            searchStatusLabel.text = "\(index + 1) of \(count)\(viewModel.hasEarlierMessages ? "+" : "")"
        } else {
            searchStatusLabel.text = "\(count)\(viewModel.hasEarlierMessages ? "+" : "") \(count == 1 ? "result" : "results")"
        }
        olderMatchButton.isEnabled = viewModel.canShowOlderMatch && !viewModel.isSearchingEarlier
        newerMatchButton.isEnabled = viewModel.canShowNewerMatch
    }

    /// Re-renders messages whose highlights change with the query: those that matched it before or match it now.
    private func searchQueryDidChange(_ query: String?) {
        let previous = searchQuery
        searchQuery = query.map(ChatSearch.normalized).flatMap { $0.isEmpty ? nil : $0 }
        guard searchQuery != previous else { return }
        attributedCache.removeAll()
        reconfigure(messageRows { _, message in
            let text = viewModel.searchableText(of: message)
            return [previous, searchQuery].contains { $0.map { !ChatSearch.ranges(of: $0, in: text).isEmpty } ?? false }
        })
    }

    /// Messages scroll under the floating composer, so the list's bottom inset tracks its top edge.
    private var composerInset: CGFloat {
        max(0, view.bounds.maxY - composer.frame.minY + 8 - view.safeAreaInsets.bottom)
    }

    private func updateContentInsetForComposer() {
        guard !holdsListThroughLayout else { return }
        list.setBottomInset(composerInset)
    }

    /// What keeps its place when rows change: the divider while the chat opens at it, the bottom while the list
    /// follows it, else what is on screen (its lowest row when rows above grow in an animation, so they grow upward).
    private func anchor(growingUp: Bool = false) -> ChatListView.Anchor {
        if isAnchoredToDivider, list.contains(Self.dividerRow) {
            return dividerAnchor
        }
        if isPinnedToBottom, !hasLater {
            return .bottom
        }
        return .visible(growingUp ? .bottom : .top)
    }

    /// The divider at the top, under the pinned date.
    private var dividerAnchor: ChatListView.Anchor {
        .item(Self.dividerRow, .top(inset: floatingDateHeader.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height))
    }

    /// Shows rows again whose content changed (reactions, quotes, edits). Animated, they grow or shrink in place and
    /// the list moves with them: at the bottom it stays there, so growth pushes messages up rather than under the
    /// composer.
    private func reconfigure(_ rows: Set<String>, animated: Bool = false) {
        guard !rows.isEmpty else { return }
        let animated = animated && hasScrolledInitially
        list.reconfigure(rows, anchor: anchor(growingUp: animated), animated: animated)
        settleAtBottomIfReached()
        updateJumpToLatestButton()
    }

    /// The rows of the messages a test picks.
    private func messageRows(where test: (_ id: String, _ message: ChatMessage) -> Bool) -> Set<String> {
        Set(orderedMessages.filter { test($0.id, $0) }.map { rowId(for: $0.id) })
    }

    private func rowId(for messageId: String) -> String {
        "m:" + itemKey(for: messageId)
    }

    /// The message a row shows; `nil` for a row that isn't a message.
    private func messageId(ofRow row: String) -> String? {
        row.hasPrefix("m:") ? messageId(forKey: String(row.dropFirst(2))) : nil
    }

    private func cell(for messageId: String) -> ChatMessageCell? {
        list.view(for: rowId(for: messageId)) as? ChatMessageCell
    }

    /// A list held at the divider that has everything on screen follows the bottom instead.
    private func settleAtBottomIfReached() {
        if isAnchoredToDivider, (list.distanceFromBottom ?? .infinity) < 1 {
            isAnchoredToDivider = false
            isPinnedToBottom = true
        }
    }

    // MARK: - Binding

    private func bind() {
        // The divider too: it's placed after history arrives, once the messages already rendered.
        Publishers.CombineLatest4(viewModel.$messages, viewModel.$hasEarlierMessages, viewModel.$hasLaterMessages, viewModel.$firstUnreadMessageId.removeDuplicates())
            .sink { [weak self] messages, hasEarlier, hasLater, firstUnreadId in
                self?.hasLater = hasLater
                self?.hasEarlier = hasEarlier
                self?.applySnapshot(messages: messages, hasEarlier: hasEarlier, hasLater: hasLater, firstUnreadId: firstUnreadId)
                self?.updateJumpToLatestButton()
            }
            .store(in: &cancellables)

        viewModel.$isLoadingEarlier.dropFirst().sink { [weak self] loading in
            if loading { self?.historySpinner.startAnimating() } else { self?.historySpinner.stopAnimating() }
        }.store(in: &cancellables)

        // Deferred one turn so the window that `jump(to:)` publishes is applied before scrolling.
        viewModel.$jumpTarget.compactMap(\.self).sink { [weak self] target in
            self?.pendingJumpTarget = target
            DispatchQueue.main.async { self?.performPendingJump() }
        }.store(in: &cancellables)
        viewModel.$unseenReactionMessageIds.sink { [weak self] ids in
            guard let self else { return }
            unseenReactionCount = ids.count
            unseenReactionsBadgeLabel.text = ids.count > ChatViewModel.unreadBadgeCap ? "\(ChatViewModel.unreadBadgeCap)+" : "\(ids.count)"
            updateUnseenReactionsButton()
        }.store(in: &cancellables)
        viewModel.$unreadCount.sink { [weak self] count in
            guard let self else { return }
            unreadCount = count
            unreadBadgeLabel.text = count > ChatViewModel.unreadBadgeCap ? "\(ChatViewModel.unreadBadgeCap)+" : "\(count)"
            updateJumpToLatestButton()
        }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.reportVisibleRead() }
            .store(in: &cancellables)
        if let reminders = viewModel.reminders {
            reminderDates = reminders.dueDates()
            // Every minute too, so "Due in" counts down.
            NotificationCenter.default.publisher(for: reminders.didChange)
                .map { _ in () }
                .merge(with: Timer.publish(every: 60, on: .main, in: .common).autoconnect().map { _ in () })
                .sink { [weak self] in self?.reloadReminders() }
                .store(in: &cancellables)
        }
        viewModel.$typingNames.removeDuplicates().sink { [weak self] names in self?.updateTypingRow(names) }.store(in: &cancellables)
        viewModel.$composerMenu.removeDuplicates().sink { [weak self] menu in self?.updateComposerMenu(menu) }.store(in: &cancellables)
        viewModel.$scrollToLatestRequest.dropFirst().sink { [weak self] _ in
            self?.followedLatestAt = Date()
            self?.scrollsToLatestAfterReplacement = true
            DispatchQueue.main.async {
                self?.scrollsToLatestAfterReplacement = false
                self?.isAnchoredToDivider = false
                self?.isPinnedToBottom = true
                self?.scrollToBottom(animated: true)
            }
        }.store(in: &cancellables)
        Publishers.CombineLatest(viewModel.$referencedMessages, viewModel.$unavailableReferences)
            .dropFirst()
            .sink { [weak self] _, _ in DispatchQueue.main.async { self?.reconfigureReplies() } }
            .store(in: &cancellables)

        viewModel.$state.sink { [weak self] state in
            self?.state = state
            self?.refreshComposer()
            if state == .connected {
                DispatchQueue.main.async {
                    self?.reportVisibleRead()
                    self?.focusComposerIfEmpty()
                }
            }
        }.store(in: &cancellables)
        viewModel.$isSending.sink { [weak self] in self?.isSending = $0; self?.refreshComposer() }.store(in: &cancellables)
        viewModel.$isBusy.sink { [weak self] in self?.isBusy = $0; self?.refreshComposer() }.store(in: &cancellables)
        viewModel.$draft.sink { [weak self] in self?.draft = $0; self?.refreshComposer() }.store(in: &cancellables)
        viewModel.$attachments.sink { [weak self] in self?.attachments = $0; self?.rebuildAttachmentStrip(); self?.refreshComposer() }.store(in: &cancellables)
        viewModel.$errorMessage.sink { [weak self] _ in DispatchQueue.main.async { self?.refreshComposer() } }.store(in: &cancellables)
        viewModel.$replyingTo.sink { [weak self] in self?.replyingTo = $0; self?.refreshComposer() }.store(in: &cancellables)
        viewModel.$forwarding.sink { [weak self] in self?.forwarding = $0; self?.refreshComposer() }.store(in: &cancellables)
        viewModel.$editingMessage.sink { [weak self] in self?.editingMessage = $0; self?.refreshComposer() }.store(in: &cancellables)
        viewModel.$reactions.sink { [weak self] totals in self?.applyReactionTotals(totals) }.store(in: &cancellables)
        viewModel.$receipts.sink { [weak self] receipts in self?.applyReceipts(receipts) }.store(in: &cancellables)
        // Emitted in willSet, so re-render once the view model holds the new names.
        viewModel.$mentionNames.dropFirst().removeDuplicates()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.reconfigureMentions() } }
            .store(in: &cancellables)
        viewModel.$placeNames.removeDuplicates()
            .scan(([:], [:])) { ($0.1, $1) }.dropFirst()
            .sink { [weak self] (old: [String: String], new: [String: String]) in
                let changed = Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }
                DispatchQueue.main.async { self?.reconfigurePlaces(changed) }
            }
            .store(in: &cancellables)
        viewModel.$customEmojis.dropFirst().removeDuplicates()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.reconfigureCustomEmojis() } }
            .store(in: &cancellables)
        viewModel.$isReadOnly.sink { [weak self] isReadOnly in
            self?.isReadOnly = isReadOnly
            self?.textView.isEditable = !isReadOnly
            self?.placeholderLabel.text = isReadOnly ? "Read only" : "Message"
            self?.refreshComposer()
        }.store(in: &cancellables)
        // Emitted in willSet, so read the view model's search state a turn later.
        Publishers.MergeMany(
            viewModel.$searchQuery.map { _ in () }.eraseToAnyPublisher(),
            viewModel.$searchMatchIds.map { _ in () }.eraseToAnyPublisher(),
            viewModel.$searchMatchIndex.map { _ in () }.eraseToAnyPublisher(),
            viewModel.$isSearchingEarlier.map { _ in () }.eraseToAnyPublisher(),
            viewModel.$hasEarlierMessages.map { _ in () }.eraseToAnyPublisher(),
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in self?.updateSearchBar() }
        .store(in: &cancellables)
        viewModel.$searchQuery.removeDuplicates().dropFirst().sink { [weak self] query in
            DispatchQueue.main.async {
                self?.searchQueryDidChange(query)
                self?.updateMentionSuggestions()
                self?.view.setNeedsLayout()
            }
        }.store(in: &cancellables)
        viewModel.$canAttach.sink { [weak self] in self?.canAttach = $0; self?.refreshComposer() }.store(in: &cancellables)
    }

    /// Takes the published values rather than reading the view model, which still holds the old ones while it publishes.
    private func applySnapshot(messages: [ChatMessage], hasEarlier _: Bool, hasLater: Bool, firstUnreadId: String?) {
        let previousRows = list.ids
        let previousMessageRows = previousRows.filter { $0.hasPrefix("m:") }
        let previousSet = Set(previousMessageRows)
        let wasEmpty = previousMessageRows.isEmpty
        let previousNewest = orderedMessages.last?.timestamp

        messagesById = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        orderedMessages = messages
        indexById = Dictionary(messages.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { _, latest in latest })
        messageIdByKey = Dictionary(messages.map { (itemKey(for: $0.id), $0.id) }, uniquingKeysWith: { _, latest in latest })
        let items = messages.map { rowId(for: $0.id) }
        let itemSet = Set(items)
        let previousDividerItem = previousRows.firstIndex(of: Self.dividerRow).flatMap { $0 + 1 < previousRows.count ? previousRows[$0 + 1] : nil }
        // The view model moves the divider just before the messages that move it, so for that one update it can name a
        // message not shown yet: it stays where it was rather than going and coming back.
        let dividerItem: String? = if let row = firstUnreadId.map(rowId(for:)), itemSet.contains(row) {
            row
        } else if firstUnreadId != nil, let previousDividerItem, itemSet.contains(previousDividerItem) {
            previousDividerItem
        } else {
            nil
        }
        var rows: [String] = []
        days = [:]
        dayRowByRow = [:]
        for (day, dayMessages) in Self.days(of: messages) {
            let dayRow = "day:\(Int(day.timeIntervalSince1970))"
            days[dayRow] = day
            rows.append(dayRow)
            for message in dayMessages {
                let row = rowId(for: message.id)
                if row == dividerItem {
                    rows.append(Self.dividerRow)
                    dayRowByRow[Self.dividerRow] = dayRow
                }
                rows.append(row)
                dayRowByRow[row] = dayRow
            }
        }
        if showsTypingRow {
            rows.append(Self.typingRow)
        }

        // Edits, tombstones and finished uploads keep their id, and a new message can end the previous one's
        // group, so re-render items whose message or group position changed. A reply also re-renders when its
        // quote does, such as when an older page brings in the message it quotes.
        var changed: Set<String> = []
        for (index, message) in messages.enumerated() {
            let layout = bubbleLayout(at: index)
            let reply = message.replyToId.map(replyQuote(for:))
            let key = itemKey(for: message.id)
            if let rendered = renderedMessages[key], rendered.message != message || rendered.layout != layout || rendered.reply != reply {
                changed.insert("m:" + key)
            }
            renderedMessages[key] = (message, layout, reply)
        }

        let prepended = !wasEmpty && items.first != previousMessageRows.first && previousMessageRows.last == items.last
        let wasAtBottom = isPinnedToBottom
        // The divider can appear after the cached messages first render, once history shows newer unread, and move up
        // to unread messages a fetch brings before it.
        let dividerAppeared = rows.contains(Self.dividerRow) && !previousRows.contains(Self.dividerRow)
            || dividerItem != nil && previousDividerItem != nil && dividerItem != previousDividerItem
        // Messages after the last one shown slide in; anything else (a fetch filling in before the newest) is placed.
        let arrivedAtEnd = items.firstIndex { !previousSet.contains($0) }.map { first in
            items[first...].allSatisfy { !previousSet.contains($0) }
        } ?? true

        // Every message replaced, such as by the window around a message far back: the jump that asked for it
        // follows within the turn and says where the list goes, so the list moves once, there.
        if hasScrolledInitially, !wasEmpty, !items.isEmpty, previousSet.isDisjoint(with: itemSet) {
            let waiting = pendingReplacement?.changed ?? []
            pendingReplacement = (rows, changed.union(waiting), previousNewest)
            DispatchQueue.main.async { [weak self] in self?.applyPendingReplacement() }
            return
        }
        pendingReplacement = nil

        // The newest message the composer just sent, flying from the send button when the list follows the bottom.
        var flight: (key: String, origin: CGRect)?
        if let origin = sendFlightOrigin,
           let sent = messages.last(where: { $0.isOwn && $0.isSending && !previousSet.contains(rowId(for: $0.id)) })
        {
            sendFlightOrigin = nil
            if wasAtBottom, !hasLater, hasScrolledInitially, pendingJumpTarget == nil, !isAnchoredToDivider, !dividerAppeared {
                flight = (itemKey(for: sent.id), origin)
                flyingKey = flight?.key
            } else {
                finishSendFlight()
            }
        }

        // A send clears the reply, edit or attachments just before its message arrives, so the composer is about
        // to shrink. It is laid out first, with the list held still, and the list takes its new height in the same
        // pass as the message: the rows move once, to the composer's new top.
        var bottomInset: CGFloat?
        if hasScrolledInitially {
            holdsListThroughLayout = true
            view.layoutIfNeeded()
            holdsListThroughLayout = false
            bottomInset = composerInset
        }

        let anchor: ChatListView.Anchor
        var animated = false
        if pendingJumpTarget != nil {
            // A jump scrolls to its target once applied; don't also follow the bottom.
            anchor = .visible(.top)
        } else if !hasScrolledInitially {
            // Opens at the "New Messages" divider when there is one, like Telegram, otherwise at the newest message.
            let opensAtDivider = rows.contains(Self.dividerRow)
            anchor = opensAtDivider ? dividerAnchor : .bottom
            if !items.isEmpty {
                isPinnedToBottom = !opensAtDivider
                isAnchoredToDivider = opensAtDivider
            }
        } else if isAnchoredToDivider, rows.contains(Self.dividerRow) {
            // History, reactions and quotes that arrive while the chat opens change heights above the divider.
            anchor = dividerAnchor
        } else if dividerAppeared, !userHasScrolled {
            // Move to it in the same pass. Following the bottom first would animate past the new messages.
            isPinnedToBottom = false
            isAnchoredToDivider = true
            anchor = dividerAnchor
        } else if wasAtBottom, !hasLater {
            // At the bottom, new messages and rows that grew push the list up rather than under the composer.
            isAnchoredToDivider = false
            anchor = .bottom
            animated = arrivedAtEnd
        } else {
            // Elsewhere what is on screen stays where it is: earlier history goes in above it, and a message that
            // changes size, such as a link drawn as the post it points at once that loads, moves nothing else.
            isAnchoredToDivider = false
            anchor = .visible(.top)
            animated = arrivedAtEnd && !prepended
        }
        list.apply(ids: rows, changed: changed, anchor: anchor, animated: animated && hasScrolledInitially, bottomInset: bottomInset)
        performInitialScrollIfNeeded()
        settleAtBottomIfReached()
        if let flight { flySentMessage(key: flight.key, from: flight.origin) }
        updateFloatingDateHeader()
        DispatchQueue.main.async { [weak self] in self?.reportVisibleRead() }
    }

    /// Shows the messages that replaced every one shown, moving a screen's height toward them as Telegram does for a
    /// far jump: to the message a jump names, else to the newest.
    private func applyPendingReplacement() {
        guard let replacement = pendingReplacement else { return }
        pendingReplacement = nil
        let anchor: ChatListView.Anchor
        var travel = ChatListView.Travel.fromBelow
        if !scrollsToLatestAfterReplacement, let target = pendingJumpTarget, replacement.rows.contains(rowId(for: target)) {
            isPinnedToBottom = false
            anchor = .item(rowId(for: target), .center)
            if let from = replacement.previousNewest, let to = messagesById[target]?.timestamp, to < from {
                travel = .fromAbove
            }
        } else {
            isPinnedToBottom = !hasLater
            anchor = .bottom
        }
        isAnchoredToDivider = false
        list.apply(ids: replacement.rows, changed: replacement.changed, anchor: anchor, animated: true, travel: travel)
        updateJumpToLatestButton()
        updateFloatingDateHeader()
        DispatchQueue.main.async { [weak self] in self?.reportVisibleRead() }
    }

    /// Messages split by the day they were sent, in order. A message without a time joins the one before it, and one
    /// sent on a day already shown (out of order) stays in the current day, since a day is a section only once.
    private static func days(of messages: [ChatMessage], calendar: Calendar = .current) -> [(Date, [ChatMessage])] {
        var days: [(Date, [ChatMessage])] = []
        var seen: Set<Date> = []
        for message in messages {
            let day = message.timestamp.map(calendar.startOfDay(for:)) ?? days.last?.0 ?? calendar.startOfDay(for: Date())
            if days.isEmpty || !seen.contains(day) {
                seen.insert(day)
                days.append((day, [message]))
            } else {
                days[days.count - 1].1.append(message)
            }
        }
        return days
    }

    /// A sent message stays under the item of its "sending" copy, so confirming it reconfigures that cell rather
    /// than replacing it with a new one, whose estimated height would make the list jump.
    private func itemKey(for messageId: String) -> String {
        viewModel.sentLocalIds[messageId] ?? messageId
    }

    private func messageId(forKey key: String) -> String {
        messageIdByKey[key] ?? key
    }

    /// The quote shown in a reply, including targets outside the loaded window while they load.
    private func replyQuote(for targetId: String) -> ChatReplyQuote {
        // The view's own messages first: it renders from the view model's `messages` before that property is set.
        if let target = messagesById[targetId] ?? viewModel.message(withId: targetId) {
            let text = target.isDeleted ? target.previewText : mentionText(target.previewText)
            return ChatReplyQuote(name: ChatRedaction.name(target.sender.name), text: text, accentUserId: target.sender.id)
        }
        let unavailable = viewModel.isUnavailableReference(targetId)
        return ChatReplyQuote(name: "Reply", text: unavailable ? "Message unavailable" : "Loading…", accentUserId: nil)
    }

    /// Quote and reply-preview text with mentions by name, or redacted.
    private func mentionText(_ text: String) -> String {
        ChatRedaction.isEnabled ? ChatRedaction.mentions(in: text, pattern: viewModel.mentionPattern) : viewModel.showingMentionNames(text)
    }

    /// Mentions show names, so messages and quotes with any `@` render again when the known names change.
    private func reconfigureMentions() {
        attributedCache.removeAll()
        reconfigure(messageRows { _, message in
            let quoted = message.replyToId.flatMap { viewModel.message(withId: $0)?.text } ?? ""
            return (message.text ?? "").contains("@") || quoted.contains("@")
        })
    }

    /// Links and references to places show names, so messages holding a place's id render again when its name changes.
    private func reconfigurePlaces(_ ids: Set<String>) {
        attributedCache.removeAll()
        reconfigure(messageRows { _, message in
            guard let text = message.text else { return false }
            return ids.contains { text.contains($0) }
        })
    }

    /// Messages whose text or reactions may hold custom emoji render again when the catalog changes or images
    /// load. Cached text holds the attachments, so it goes too.
    private func reconfigureCustomEmojis() {
        attributedCache.removeAll()
        reconfigure(messageRows { id, message in
            !message.customEmojis.isEmpty || (message.text ?? "").contains(":") || (reactionTotals[id] ?? []).contains { $0.emoji.hasPrefix(":") }
        })
    }

    private func customEmojiImagesDidLoad() {
        guard !emojiReconfigurePending else { return }
        emojiReconfigurePending = true
        DispatchQueue.main.async { [weak self] in
            self?.emojiReconfigurePending = false
            self?.reconfigureCustomEmojis()
        }
    }

    /// Re-renders replies whose quote changed, such as when a quoted message outside the loaded ones arrives.
    private func reconfigureReplies() {
        reconfigure(messageRows { id, message in
            let key = itemKey(for: id)
            guard let target = message.replyToId, var rendered = renderedMessages[key] else { return false }
            let reply = replyQuote(for: target)
            guard rendered.reply != reply else { return false }
            rendered.reply = reply
            renderedMessages[key] = rendered
            return true
        })
    }

    private func performPendingJump() {
        guard let target = pendingJumpTarget else { return }
        pendingJumpTarget = nil
        viewModel.clearJumpTarget()
        guard let message = viewModel.message(withId: target), case let row = rowId(for: message.id), list.contains(row) else { return }
        isPinnedToBottom = false
        isAnchoredToDivider = false
        isAnimatingJump = true
        // Centred between the bars; a message taller than that (an album with the keyboard up) shows from its top, so
        // its name and start are on screen rather than its middle, with the caption under the composer.
        list.scroll(to: .item(row, .center), animated: true)
        updateJumpToLatestButton()
        updateFloatingDateHeader()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            (self?.list.view(for: row) as? ChatMessageCell)?.flash()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + ChatListSpring.duration) { [weak self] in self?.jumpDidEnd() }
    }

    /// Floating button that returns to the newest message, shown when scrolled up or viewing an older window.
    private func updateJumpToLatestButton() {
        let visible = hasLater || (!isNearBottom && hasScrolledInitially)
        let glass = jumpToLatestGlass
        unreadBadge.isHidden = !visible || unreadCount == 0
        guard glass.isHidden == visible else { return }
        unseenReactionsAboveJump.isActive = false
        unseenReactionsInJumpPlace.isActive = !visible
        unseenReactionsAboveJump.isActive = visible
        UIView.animate(withDuration: 0.2) { self.view.layoutIfNeeded() }
        if visible { glass.isHidden = false }
        UIView.animate(withDuration: 0.2, animations: {
            glass.alpha = visible ? 1 : 0
            glass.transform = visible ? .identity : CGAffineTransform(scaleX: 0.7, y: 0.7)
        }, completion: { _ in
            glass.isHidden = !visible
        })
    }

    private func refreshComposer() {
        let errorMessage = viewModel.errorMessage
        if case let .disconnected(reason) = state {
            noticeLabel.text = reason ?? "Disconnected"
            noticeLabel.textColor = .secondaryLabel
            reconnectButton.isHidden = false
            noticeView.isHidden = false
        } else if let errorMessage {
            noticeLabel.text = errorMessage
            noticeLabel.textColor = .systemRed
            reconnectButton.isHidden = true
            noticeView.isHidden = false
        } else {
            noticeView.isHidden = true
        }

        if textView.text != draft {
            textView.text = draft
            updateMentionSuggestions()
            updateTextViewHeight()
        }
        placeholderLabel.isHidden = !draft.isEmpty

        if let editingMessage {
            replyPreview.isHidden = false
            replyPreviewName.text = viewModel.isForking ? "Fork to New Chat" : "Edit Message"
            replyPreviewText.text = mentionText(editingMessage.previewText).replacingOccurrences(of: "\n", with: " ")
            replyPreviewCancel.accessibilityLabel = viewModel.isForking ? "Cancel Fork" : "Cancel Editing"
        } else if let forwarding {
            replyPreview.isHidden = false
            replyPreviewName.text = "Forward from \(ChatRedaction.name(forwarding.originName ?? forwarding.message.sender.name ?? "You"))"
            replyPreviewText.text = forwarding.message.previewText.replacingOccurrences(of: "\n", with: " ")
            replyPreviewCancel.accessibilityLabel = "Cancel Forward"
        } else if let replyingTo {
            replyPreview.isHidden = false
            replyPreviewName.text = "Reply to \(ChatRedaction.name(replyingTo.sender.name))"
            replyPreviewText.text = mentionText(replyingTo.previewText).replacingOccurrences(of: "\n", with: " ")
            replyPreviewCancel.accessibilityLabel = "Cancel Reply"
        } else {
            replyPreview.isHidden = true
        }
        let isRecording = voiceRecorder.isRecording
        if textRow.isHidden != isRecording {
            // Laid out in place: a row shown for the first time would otherwise grow from the pill's corner.
            UIView.performWithoutAnimation {
                textRow.isHidden = isRecording
                recordingRow.isHidden = !isRecording
                inputPill.layoutIfNeeded()
            }
        }
        // An edit changes only the text; recording hides the text row, slot and all.
        let hidesComposerMenu = viewModel.composerMenu == nil || editingMessage != nil
        composerMenuSlot.isHidden = hidesComposerMenu
        composerMenuButton.isHidden = hidesComposerMenu || isRecording
        // An edit changes only the text.
        let attaches = canAttach && editingMessage == nil && !isRecording && attachments.count < ChatViewModel.maxAttachments
        attachButton.isEnabled = attaches
        attachButton.alpha = attaches ? 1 : 0.35
        stickerButton.isHidden = !viewModel.offersStickers || editingMessage != nil || isReadOnly
        // A fork sends its message, in another chat.
        let savesEdit = editingMessage != nil && !viewModel.isForking
        let sendImage = showsStop ? "stop.circle.fill" : (!savesEdit ? "arrow.up.circle.fill" : "checkmark.circle.fill")
        if sendButton.configuration?.image != UIImage(systemName: sendImage) {
            sendButton.configuration?.image = UIImage(systemName: sendImage)
            sendButton.accessibilityLabel = showsStop ? "Stop" : (savesEdit ? "Save" : "Send")
        }

        // The send button appears only once there is something to send, like Messages — or as a stop button while busy.
        let showsSend = showsStop || hasContent || isSending
        let showsVoice = !showsSend && viewModel.offersVoiceNotes && editingMessage == nil && !isReadOnly
        let trailingMargin: CGFloat = showsSend || isRecording ? 4 : 14
        if sendButton.isHidden == showsSend || voiceButton.isHidden == showsVoice || pillStack.directionalLayoutMargins.trailing != trailingMargin {
            UIView.animate(withDuration: 0.2) { [self] in
                if sendButton.isHidden == showsSend {
                    sendButton.isHidden = !showsSend
                    sendButton.alpha = showsSend ? 1 : 0
                }
                if voiceButton.isHidden == showsVoice {
                    voiceButton.isHidden = !showsVoice
                    voiceButton.alpha = showsVoice ? 1 : 0
                }
                pillStack.directionalLayoutMargins.trailing = trailingMargin
                inputPill.layoutIfNeeded()
            }
        }
        voiceButton.isEnabled = !isReadOnly
        sendButton.isEnabled = showsStop || (!isSending && !isReadOnly && hasContent)
        refreshSendMenu()
        sendButton.configuration?.showsActivityIndicator = isSending && !showsStop
        view.setNeedsLayout()
    }

    /// Consecutive messages from one sender within 10 minutes on the same day form a group: the name heads it and
    /// the avatar ends it.
    private func bubbleLayout(at index: Int) -> ChatBubbleLayout {
        let message = orderedMessages[index]
        let previous = index > 0 ? orderedMessages[index - 1] : nil
        let next = index + 1 < orderedMessages.count ? orderedMessages[index + 1] : nil
        func grouped(_ earlier: ChatMessage?, _ later: ChatMessage?) -> Bool {
            guard let earlier, let later, !earlier.sender.isSystem, !later.sender.isSystem,
                  earlier.sender.id == later.sender.id,
                  let start = earlier.timestamp, let end = later.timestamp
            else { return false }
            return end.timeIntervalSince(start) < 600 && Calendar.current.isDate(start, inSameDayAs: end)
        }
        let isSystem = message.sender.isSystem
        let isOwn = !isSystem && message.isOwn
        let startsGroup = !grouped(previous, message)
        let endsGroup = !grouped(message, next)
        return ChatBubbleLayout(
            isOwn: isOwn,
            isSystem: isSystem,
            showsName: startsGroup && !isOwn && !isSystem && viewModel.showsSenderNames,
            showsAvatar: endsGroup && !isOwn && !isSystem,
            startsGroup: startsGroup,
        )
    }

    private func attributedBody(for message: ChatMessage, isOwn: Bool) -> NSAttributedString? {
        guard !message.isDeleted, let text = message.text, !text.isEmpty else { return nil }
        let hidesSpoilers = !message.spoilers.isEmpty && !revealedSpoilers.contains(message.id)
        // Mentions are in the key: a Telegram `@username` gets its user id once the user loads.
        // Custom emoji are in it too: they draw once the adapter's catalog has them.
        let emojis = message.customEmojis.compactMap { emoji in viewModel.customEmojis[emoji.key].map { (emoji.range, $0) } }
        let key = "\(message.id)|\(isOwn)|\(hidesSpoilers)|\(message.mentions.map(\.userId))|\(emojis.map(\.1.key))|\(searchQuery ?? "")|\(text)"
        if let cached = attributedCache[key] {
            return cached
        }
        let isSystem = message.sender.isSystem
        let rendered = ChatAttributedText.make(
            viewModel.renderedText(for: message),
            color: isSystem ? .secondaryLabel : isOwn ? .white : .label,
            linkColor: isOwn ? .white : .link,
            codeBackground: isOwn ? UIColor.white.withAlphaComponent(0.22) : UIColor.label.withAlphaComponent(0.08),
            // White text on the blue bubble can't use the link color, so mentions there are underlined instead.
            underlinesMentions: isOwn,
            mentionPattern: viewModel.mentionPattern,
            mentionNames: viewModel.mentionNames,
            redactsMentions: ChatRedaction.isEnabled,
            customEmojis: viewModel.customEmojis,
            emojiImageDidLoad: { [weak self] in self?.customEmojiImagesDidLoad() },
            places: ChatPlaces(
                label: { [viewModel] in viewModel.placeLabel(forLink: $0) },
                referencePattern: viewModel.referencePattern,
                referenceLabel: { [viewModel] in viewModel.placeLabel(forReference: $0) },
            ),
            font: isSystem ? .preferredFont(forTextStyle: .footnote) : .preferredFont(forTextStyle: .body),
            formatsQuotes: message.isMarkdown,
        )
        let marked = searchHighlighted(mentionsMarked(message.mentions, in: rendered, isOwn: isOwn), isOwn: isOwn)
        let hidden = NSMutableAttributedString(attributedString: marked)
        if hidesSpoilers {
            let color = isOwn ? UIColor.white : UIColor.label
            for range in message.spoilers where NSMaxRange(range) <= hidden.length {
                // A hidden link or mention reveals the spoiler instead of opening.
                hidden.removeAttribute(.chatLink, range: range)
                hidden.removeAttribute(.chatMention, range: range)
                hidden.addAttributes([.foregroundColor: UIColor.clear, .chatSpoiler: color], range: range)
            }
        }
        // Last, back to front: each replaces its fallback emoji with one character, which moves the ranges after it.
        for (range, emoji) in emojis.sorted(by: { $0.0.location > $1.0.location }) where NSMaxRange(range) <= hidden.length {
            var attributes = hidden.attributes(at: range.location, effectiveRange: nil)
            guard attributes[.chatSpoiler] == nil else { continue }
            let font = attributes[.font] as? UIFont ?? .preferredFont(forTextStyle: .body)
            attributes[.attachment] = ChatCustomEmojiImages.shared.attachment(for: emoji, font: font) { [weak self] in self?.customEmojiImagesDidLoad() }
            hidden.replaceCharacters(in: range, with: NSAttributedString(string: "\u{FFFC}", attributes: attributes))
        }
        attributedCache[key] = hidden
        return hidden
    }

    /// While searching, what the query matches is marked in the text.
    private func searchHighlighted(_ text: NSAttributedString, isOwn: Bool) -> NSAttributedString {
        guard let searchQuery else { return text }
        let ranges = ChatSearch.ranges(of: searchQuery, in: text.string)
        guard !ranges.isEmpty else { return text }
        let highlighted = NSMutableAttributedString(attributedString: text)
        // White text on the blue bubble can't take a yellow mark.
        let color = isOwn ? UIColor.white.withAlphaComponent(0.35) : UIColor.systemYellow.withAlphaComponent(0.45)
        for range in ranges {
            highlighted.addAttribute(.backgroundColor, value: color, range: range)
        }
        return highlighted
    }

    /// Mentions a network marks by position, styled and tappable like `@user_id` ones. They apply to plain text,
    /// whose rendering keeps the text's length.
    private func mentionsMarked(_ mentions: [ChatMessageMention], in text: NSAttributedString, isOwn: Bool) -> NSAttributedString {
        guard !mentions.isEmpty else { return text }
        let marked = NSMutableAttributedString(attributedString: text)
        for mention in mentions where NSMaxRange(mention.range) <= marked.length {
            marked.addAttribute(.chatMention, value: mention.userId, range: mention.range)
            // White text on the blue bubble can't use the link color, so mentions there are underlined instead.
            if isOwn {
                marked.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: mention.range)
            } else {
                marked.addAttribute(.foregroundColor, value: UIColor.link, range: mention.range)
            }
        }
        return marked
    }

    /// From here changes animate and follow the list's position; until the list has its size and something to show,
    /// each change only says where the chat opens.
    private func performInitialScrollIfNeeded() {
        guard !hasScrolledInitially, list.bounds.height > 0, !list.ids.isEmpty else { return }
        hasScrolledInitially = true
    }

    private func scrollToBottom(animated: Bool) {
        list.scroll(to: .bottom, animated: animated)
        updateJumpToLatestButton()
        updateFloatingDateHeader()
    }

    private var hasContent: Bool {
        !attachments.isEmpty || forwarding != nil || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// While the adapter is busy (an assistant answering) the send button is a stop button, until there's something
    /// to send.
    private var showsStop: Bool {
        isBusy && editingMessage == nil && !hasContent
    }

    /// Holding the send button offers the adapter's other ways to send (`ChatSendActing`), while it sends rather than
    /// stops or saves an edit.
    private func refreshSendMenu() {
        sendMenuActions = showsStop || editingMessage != nil || !hasContent ? [] : viewModel.sendActions
        sendHoldGesture.isEnabled = !sendMenuActions.isEmpty
    }

    @objc private func holdSend(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard !sendMenuActions.isEmpty, sendButton.isEnabled else { return }
            sendMenu?.dismiss()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            let menu = ChatSendMenu(actions: sendMenuActions) { [weak self] in self?.choose($0) }
            menu.show(in: view, over: sendButton.convert(sendButton.bounds, to: view))
            menu.track(gesture.location(in: menu))
            sendMenu = menu
        case .changed:
            sendMenu?.track(gesture.location(in: sendMenu))
        case .ended:
            sendMenu?.release(at: gesture.location(in: sendMenu))
        default:
            break
        }
    }

    private func choose(_ action: ChatSendAction) {
        guard action.asksForDate else { return send(with: ChatSendChoice(action: action)) }
        let picker = ChatSendDatePicker(title: action.title) { [weak self] date in
            self?.send(with: ChatSendChoice(action: action, date: date))
        }
        present(UINavigationController(rootViewController: picker), animated: true)
    }

    private func send(with choice: ChatSendChoice? = nil) {
        if editingMessage == nil, !sendButton.isHidden {
            let circle = sendButton.imageView.map { $0.convert($0.bounds, to: view) } ?? sendButton.convert(sendButton.bounds, to: view)
            let side = min(circle.width, circle.height)
            sendFlightOrigin = CGRect(x: circle.midX - side / 2, y: circle.midY - side / 2, width: side, height: side)
            // The button leaves as the message: no fading arrow under the copy that grows out of it.
            sendButton.alpha = 0
        }
        Task {
            if let choice {
                await viewModel.send(with: choice)
            } else {
                await viewModel.send()
            }
            // Nothing new to show (a failure, or a send that posts nothing): bring the button back.
            if sendFlightOrigin != nil {
                sendFlightOrigin = nil
                finishSendFlight()
            }
            // Like Messages, sending shows your message at the bottom.
            if viewModel.errorMessage == nil {
                await viewModel.jumpToLatest()
            }
        }
    }

    /// Grows a copy of the sent bubble out of the send button's circle and moves it to where the bubble settles, above
    /// the composer: the list's own insert would slide it up from behind the composer's glass.
    private func flySentMessage(key: String, from origin: CGRect) {
        guard let cell = list.view(for: "m:" + key) as? ChatMessageCell else { return finishSendFlight() }
        let bubble = cell.bubbleView
        // The list has written the row's final position, so this is where the bubble ends up.
        let target = bubble.convert(bubble.bounds, to: view)
        guard target.width > 0, target.height > 0, view.bounds.intersects(target) else { return finishSendFlight() }
        // The bubble is hidden while its copy flies; render it shown.
        cell.layoutIfNeeded()
        bubble.alpha = 1
        let snapshot = cell.focusSnapshot()
        bubble.alpha = 0

        let flight = UIView(frame: origin)
        flight.backgroundColor = bubble.backgroundColor == .clear ? .systemBlue : bubble.backgroundColor
        flight.layer.cornerRadius = origin.height / 2
        flight.layer.cornerCurve = .continuous
        flight.clipsToBounds = true
        flight.isUserInteractionEnabled = false
        // At its final size, held to the copy's trailing bottom corner, so the growing circle uncovers it.
        let content = UIImageView(image: snapshot.image)
        content.frame = CGRect(x: origin.width - target.width, y: origin.height - target.height, width: target.width, height: target.height)
        content.autoresizingMask = [.flexibleLeftMargin, .flexibleTopMargin]
        content.alpha = 0
        flight.addSubview(content)
        let arrow = UIImageView(image: UIImage(systemName: "arrow.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)))
        arrow.tintColor = .white
        arrow.center = CGPoint(x: origin.width / 2, y: origin.height / 2)
        arrow.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
        flight.addSubview(arrow)
        view.addSubview(flight)

        UIView.animate(withDuration: 0.12) { arrow.alpha = 0 }
        UIView.animate(withDuration: 0.18, delay: 0.04) { content.alpha = 1 }
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
            flight.frame = target
            flight.layer.cornerRadius = snapshot.cornerRadius
        } completion: { [weak self] _ in
            self?.finishSendFlight()
            flight.removeFromSuperview()
        }
    }

    /// Shows the bubble that flew and the send button again.
    private func finishSendFlight() {
        if let key = flyingKey {
            flyingKey = nil
            if let cell = list.view(for: "m:" + key) as? ChatMessageCell, key != focusedMessageId {
                cell.bubbleView.alpha = 1
            }
        }
        sendButton.alpha = 1
        if let names = typingAfterFlight {
            updateTypingRow(names)
        }
    }

    private func updateTextViewHeight() {
        guard let font = textView.font else { return }
        let width = textView.bounds.width
        guard width > 0 else { return }
        let maxHeight = font.lineHeight * maxComposerLines + textView.textContainerInset.top + textView.textContainerInset.bottom
        let fitting = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let height = min(max(fitting, minimumTextHeight), maxHeight)
        textView.isScrollEnabled = fitting > maxHeight
        if textViewHeight.constant != height {
            textViewHeight.constant = height
        }
    }

    // MARK: - Attachments

    /// Recent photos (and videos, for `ChatVideoSending`) to pick from, with the camera, the whole library and Files.
    private func presentMediaPicker() {
        let room = ChatViewModel.maxAttachments - attachments.count
        let picker = ChatMediaPicker(limit: room, videos: viewModel.attachesVideos) { [weak self] choice in
            guard let self else { return }
            switch choice {
            case let .assets(assets, edits):
                Task { @MainActor [weak self] in
                    var loaded: [ChatAttachment] = []
                    for asset in assets {
                        if let edited = edits[asset.localIdentifier] {
                            if let attachment = ChatMediaPicker.attachment(edited: edited, from: asset) { loaded.append(attachment) }
                        } else if let attachment = await ChatMediaPicker.attachment(for: asset) {
                            loaded.append(attachment)
                        }
                    }
                    self?.stage(loaded)
                }
            case .library: presentPhotoPicker()
            case .files: presentDocumentPicker()
            case .camera: presentCamera()
            }
        }
        present(picker.wrapped(), animated: true)
    }

    private func presentCamera() {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        if viewModel.attachesVideos {
            camera.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
            camera.videoQuality = .typeHigh
        }
        camera.delegate = self
        present(camera, animated: true)
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)
        if let video = info[.mediaURL] as? URL {
            do {
                try stage([ChatVideoFiles.attachment(copying: video, filename: "video.\(video.pathExtension.isEmpty ? "mov" : video.pathExtension.lowercased())")])
            } catch {
                viewModel.errorMessage = error.localizedDescription
            }
            return
        }
        guard let image = info[.originalImage] as? UIImage, let data = ChatImageEncoding.jpeg(from: image) else { return }
        stage([ChatAttachment(data: data, mimeType: "image/jpeg", filename: "photo.jpg", isImage: true)])
    }

    // MARK: - Voice messages

    private func configureRecordingRow(sendConfiguration: UIButton.Configuration) {
        var deleteConfiguration = UIButton.Configuration.plain()
        deleteConfiguration.image = UIImage(systemName: "trash", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18))
        deleteConfiguration.baseForegroundColor = .systemRed
        deleteConfiguration.contentInsets = .zero
        let delete = recordingDeleteButton
        delete.configuration = deleteConfiguration
        delete.accessibilityLabel = "Delete Recording"
        delete.addAction(UIAction { [weak self] _ in self?.cancelRecording() }, for: .primaryActionTriggered)
        let send = recordingSendButton
        send.configuration = sendConfiguration
        send.accessibilityLabel = "Send Voice Message"
        send.addAction(UIAction { [weak self] _ in self?.sendRecording() }, for: .primaryActionTriggered)
        let slideText = NSMutableAttributedString(attachment: NSTextAttachment(image: UIImage(systemName: "chevron.left") ?? UIImage()))
        slideText.append(NSAttributedString(string: " Slide to cancel"))
        slideToCancelLabel.attributedText = slideText
        slideToCancelLabel.font = .preferredFont(forTextStyle: .subheadline)
        slideToCancelLabel.textColor = .secondaryLabel
        slideToCancelLabel.accessibilityLabel = "Slide left to cancel"
        holdingMicView.tintColor = .systemRed
        holdingMicView.contentMode = .center
        recordingDot.backgroundColor = .systemRed
        recordingDot.layer.cornerRadius = 4
        recordingDot.isAccessibilityElement = false
        recordingTimeLabel.font = .preferredFont(forTextStyle: .body).monospacedDigits()
        recordingTimeLabel.textColor = .label
        let spacer = UIView()
        let trailingSpacer = UIView()
        for view in [delete, recordingDot, recordingTimeLabel, spacer, slideToCancelLabel, trailingSpacer, send, holdingMicView] {
            recordingRow.addArrangedSubview(view)
        }
        recordingRow.alignment = .center
        recordingRow.spacing = 10
        recordingRow.setCustomSpacing(16, after: delete)
        recordingRow.setCustomSpacing(6, after: recordingDot)
        recordingRow.isHidden = true
        NSLayoutConstraint.activate([
            recordingRow.heightAnchor.constraint(equalToConstant: minimumTextHeight),
            recordingDot.widthAnchor.constraint(equalToConstant: 8),
            recordingDot.heightAnchor.constraint(equalToConstant: 8),
            send.widthAnchor.constraint(equalToConstant: minimumTextHeight),
            send.heightAnchor.constraint(equalToConstant: minimumTextHeight),
            holdingMicView.widthAnchor.constraint(equalToConstant: minimumTextHeight),
            // Centres "Slide to cancel" between the time and the end of the row.
            trailingSpacer.widthAnchor.constraint(equalTo: spacer.widthAnchor),
        ])
    }

    /// A tap is too short to record, except with VoiceOver, where holding isn't practical.
    private func voiceButtonTapped() {
        if UIAccessibility.isVoiceOverRunning {
            startRecording()
        } else {
            showToast("Hold to record, release to send.")
        }
    }

    @objc private func holdToRecord(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            isHoldingToRecord = true
            holdStartX = gesture.location(in: composer).x
            voiceHaptic.impactOccurred()
            startRecording()
        case .changed:
            guard isHoldingToRecord, voiceRecorder.isRecording else { return }
            let distance = min(0, gesture.location(in: composer).x - holdStartX)
            let cancelDistance = min(120, inputPill.bounds.width * 0.4)
            if -distance >= cancelDistance {
                isHoldingToRecord = false
                voiceHaptic.impactOccurred()
                cancelRecording()
                return
            }
            // It follows the finger up to the time, fading as it goes.
            let room = slideToCancelLabel.frame.minX - recordingTimeLabel.frame.maxX - 8
            slideToCancelLabel.transform = CGAffineTransform(translationX: max(distance, -max(room, 0)), y: 0)
            slideToCancelLabel.alpha = 1 + distance / cancelDistance
        case .ended:
            guard isHoldingToRecord else { return }
            isHoldingToRecord = false
            // Released before the microphone started, such as at the permission prompt: nothing to send.
            if voiceRecorder.isRecording {
                sendRecording()
            }
        case .cancelled, .failed:
            guard isHoldingToRecord else { return }
            isHoldingToRecord = false
            cancelRecording()
        default:
            break
        }
    }

    private func startRecording() {
        guard !voiceRecorder.isRecording else { return }
        audioPlayer.stop()
        let holding = isHoldingToRecord
        Task {
            do {
                try await voiceRecorder.start()
            } catch {
                isHoldingToRecord = false
                showToast(error.localizedDescription)
                return
            }
            // The finger lifted while the microphone was starting.
            if holding, !isHoldingToRecord {
                voiceRecorder.cancel()
                return
            }
            recordingStateChanged()
        }
    }

    private func sendRecording() {
        let note = voiceRecorder.finish()
        recordingStateChanged()
        guard let note else { return }
        Task {
            await viewModel.send(voice: note)
            if viewModel.errorMessage == nil {
                await viewModel.jumpToLatest()
            }
        }
    }

    private func cancelRecording() {
        voiceRecorder.cancel()
        recordingStateChanged()
    }

    private func recordingStateChanged() {
        recordingTimer?.invalidate()
        recordingTimer = nil
        recordingDot.layer.removeAllAnimations()
        recordingDot.alpha = 1
        slideToCancelLabel.transform = .identity
        slideToCancelLabel.alpha = 1
        if voiceRecorder.isRecording {
            let holding = isHoldingToRecord
            for view in [slideToCancelLabel, holdingMicView] where view.isHidden == holding {
                view.isHidden = !holding
            }
            for view in [recordingDeleteButton, recordingSendButton] where view.isHidden != holding {
                view.isHidden = holding
            }
            updateRecordingTime()
            recordingTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateRecordingTime() }
            }
            if !UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: 0.7, delay: 0, options: [.autoreverse, .repeat, .allowUserInteraction]) { [recordingDot] in
                    recordingDot.alpha = 0.2
                }
            }
        }
        refreshComposer()
        if voiceRecorder.isRecording {
            UIAccessibility.post(notification: .layoutChanged, argument: recordingTimeLabel)
        }
    }

    private func updateRecordingTime() {
        let elapsed = voiceRecorder.elapsed
        if elapsed >= ChatVoiceRecorder.maximumDuration {
            isHoldingToRecord = false
            sendRecording()
            return
        }
        let seconds = Int(elapsed)
        recordingTimeLabel.text = String(format: "%d:%02d", seconds / 60, seconds % 60)
        recordingTimeLabel.accessibilityLabel = "Recording, " + (Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))
    }

    // MARK: - Stickers

    private func makeStickerPanel() -> ChatStickerPanel {
        if let stickerPanel { return stickerPanel }
        let panel = ChatStickerPanel(height: 300)
        let viewModel = viewModel
        panel.loadSets = { try await viewModel.stickerSets() }
        panel.loadStickers = { try await viewModel.stickers(inSet: $0) }
        panel.stickersForEmoji = { try await viewModel.stickers(forEmoji: $0) }
        panel.send = { [weak self, weak panel] sticker in
            panel?.didSend(sticker)
            Task { await self?.viewModel.send(sticker: sticker) }
        }
        stickerPanel = panel
        return panel
    }

    /// The sticker panel takes the keyboard's place, as in Telegram, so the chat stays in view; on a Mac, where
    /// there's no on-screen keyboard to replace, it opens as a popover from the sticker button, as Mac pickers do.
    private func toggleStickerPanel() {
        let panel = makeStickerPanel()
        if ProcessInfo.processInfo.isiOSAppOnMac {
            let sheet = UIViewController()
            sheet.view = panel
            sheet.preferredContentSize = CGSize(width: 420, height: 420)
            sheet.modalPresentationStyle = .popover
            if let popover = sheet.popoverPresentationController {
                popover.sourceView = stickerButton
                popover.sourceRect = stickerButton.bounds
                popover.permittedArrowDirections = [.down]
                popover.delegate = self
            }
            panel.send = { [weak self, weak panel, weak sheet] sticker in
                panel?.didSend(sticker)
                sheet?.dismiss(animated: true)
                Task { await self?.viewModel.send(sticker: sticker) }
            }
            panel.load()
            present(sheet, animated: true)
            return
        }
        showsStickerPanel.toggle()
        if showsStickerPanel {
            panel.height = keyboardHeight > 100 ? keyboardHeight : 336
            panel.load()
        }
        textView.inputView = showsStickerPanel ? panel : nil
        if textView.isFirstResponder {
            textView.reloadInputViews()
        } else {
            textView.becomeFirstResponder()
        }
        updateStickerButton()
    }

    /// Keeps the sticker popover a popover in the iPhone app's compact width on a Mac, rather than a sheet.
    func adaptivePresentationStyle(for _: UIPresentationController, traitCollection _: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }

    /// An outline face, as the microphone is: iOS 27's symbols swapped the two faces, so `face.smiling` is the
    /// filled one there and `face.smiling.inverse` the outline (observed 2026-11-07).
    private static func stickerButtonImage(showsKeyboard: Bool) -> UIImage? {
        let face = if #available(iOS 27.0, *) { "face.smiling.inverse" } else { "face.smiling" }
        return UIImage(systemName: showsKeyboard ? "keyboard" : face, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20))
    }

    /// Swapped outside the input view's animation, which would otherwise squeeze the old icon into the new one's frame.
    private func updateStickerButton() {
        UIView.performWithoutAnimation {
            stickerButton.configuration?.image = Self.stickerButtonImage(showsKeyboard: showsStickerPanel)
            stickerButton.layoutIfNeeded()
        }
        stickerButton.accessibilityLabel = showsStickerPanel ? "Keyboard" : "Stickers"
    }

    @objc private func textTappedForKeyboard() {
        if showsStickerPanel {
            toggleStickerPanel()
        }
    }

    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        guard !showsStickerPanel, let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let screen = view.window?.screen, frame.minY < screen.bounds.maxY
        else { return }
        let height = screen.bounds.maxY - frame.minY
        // A hardware keyboard leaves only a short bar.
        if height > 150 {
            keyboardHeight = height
        }
    }

    /// Picks as many photos (and videos, for `ChatVideoSending`) as the composer still has room for; they are added
    /// after what's already staged.
    private func presentPhotoPicker() {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = viewModel.attachesVideos ? .any(of: [.images, .videos]) : .images
        // Videos as they are, not transcoded to a compatible format first.
        configuration.preferredAssetRepresentationMode = .current
        configuration.selectionLimit = max(1, ChatViewModel.maxAttachments - attachments.count)
        configuration.selection = .ordered
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func presentDocumentPicker() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        stageFiles(from: results.map(\.itemProvider))
    }

    /// Loads what was picked, pasted or dropped together and stages it in the order given, up to the composer's limit.
    private func stageFiles(from providers: [NSItemProvider]) {
        let videos = viewModel.attachesVideos
        guard !providers.isEmpty else { return }
        Task { @MainActor [weak self] in
            let loaded = await withTaskGroup(of: (Int, ChatAttachment?).self) { group in
                for (index, provider) in providers.enumerated() {
                    // NSItemProvider loads on its own queues; it's only handed over here.
                    nonisolated(unsafe) let provider = provider
                    group.addTask {
                        if videos, let video = await ChatVideoFiles.attachment(from: provider) { return (index, video) }
                        if let image = await Self.imageAttachment(from: provider) { return (index, image) }
                        return await (index, ChatPastedFiles.attachment(from: provider))
                    }
                }
                var loaded = [ChatAttachment?](repeating: nil, count: providers.count)
                for await (index, attachment) in group {
                    loaded[index] = attachment
                }
                return loaded.compactMap(\.self)
            }
            self?.stage(loaded)
            if loaded.count < providers.count {
                self?.viewModel.errorMessage = providers.count == 1 ? "Couldn't attach the file." : "Some files couldn't be attached."
            }
        }
    }

    private func stage(_ files: [ChatAttachment]) {
        let room = ChatViewModel.maxAttachments - viewModel.attachments.count
        guard room > 0, !files.isEmpty else { return }
        viewModel.attachments.append(contentsOf: files.prefix(room))
    }

    private nonisolated static func imageAttachment(from provider: NSItemProvider) async -> ChatAttachment? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { return nil }
        let baseName = provider.suggestedName.map { ($0 as NSString).deletingPathExtension } ?? "photo"
        if provider.hasItemConformingToTypeIdentifier(UTType.gif.identifier) {
            // Keep GIFs as is so they stay animated.
            return await withCheckedContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: UTType.gif.identifier) { data, _ in
                    continuation.resume(returning: data.map { .init(data: $0, mimeType: "image/gif", filename: "\(baseName).gif", isImage: true) })
                }
            }
        }
        return await withCheckedContinuation { continuation in
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                let data = (object as? UIImage).flatMap { ChatImageEncoding.jpeg(from: $0) }
                continuation.resume(returning: data.map { .init(data: $0, mimeType: "image/jpeg", filename: "\(baseName).jpg", isImage: true) })
            }
        }
    }

    /// One tile per staged file: an image as a thumbnail that opens full screen, a file as its name, each with a
    /// remove button.
    private func rebuildAttachmentStrip() {
        attachmentStrip.arrangedSubviews.forEach { $0.removeFromSuperview() }
        attachmentPreview.isHidden = attachments.isEmpty
        for (index, attachment) in attachments.enumerated() {
            let tile = UIView()
            tile.translatesAutoresizingMaskIntoConstraints = false
            let content: UIView
            if attachment.isImage, let image = UIImage(data: attachment.data) {
                let thumbnail = UIImageView(image: image)
                thumbnail.contentMode = .scaleAspectFill
                thumbnail.clipsToBounds = true
                thumbnail.layer.cornerRadius = 8
                thumbnail.layer.cornerCurve = .continuous
                thumbnail.isUserInteractionEnabled = true
                thumbnail.isAccessibilityElement = true
                thumbnail.accessibilityLabel = "Attached Image"
                thumbnail.accessibilityTraits = [.image, .button]
                thumbnail.addGestureRecognizer(ChatActionTapGesture { [weak self] in self?.openStagedImage(at: index, attachment: attachment, image: image) })
                thumbnail.widthAnchor.constraint(equalToConstant: 52).isActive = true
                content = thumbnail
            } else if ChatVideoFiles.isVideo(attachment) {
                content = stagedVideoTile(attachment)
            } else {
                let icon = UIImageView(image: UIImage(systemName: "doc.fill"))
                icon.tintColor = .secondaryLabel
                icon.setContentHuggingPriority(.required, for: .horizontal)
                let name = UILabel()
                name.text = attachment.filename
                name.font = .preferredFont(forTextStyle: .footnote)
                name.textColor = .secondaryLabel
                name.lineBreakMode = .byTruncatingMiddle
                let row = UIStackView(arrangedSubviews: [icon, name])
                row.spacing = 6
                row.alignment = .center
                row.isLayoutMarginsRelativeArrangement = true
                row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 18)
                row.backgroundColor = .tertiarySystemFill
                row.layer.cornerRadius = 8
                row.layer.cornerCurve = .continuous
                row.widthAnchor.constraint(lessThanOrEqualToConstant: attachments.count == 1 ? 260 : 160).isActive = true
                content = row
            }
            content.translatesAutoresizingMaskIntoConstraints = false
            tile.addSubview(content)
            let remove = UIButton(type: .system)
            remove.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
            remove.tintColor = .secondaryLabel
            remove.accessibilityLabel = "Remove Attachment"
            remove.translatesAutoresizingMaskIntoConstraints = false
            remove.addAction(UIAction { [weak self] _ in
                guard let self, viewModel.attachments.indices.contains(index) else { return }
                viewModel.attachments.remove(at: index)
            }, for: .primaryActionTriggered)
            tile.addSubview(remove)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: tile.topAnchor),
                content.leadingAnchor.constraint(equalTo: tile.leadingAnchor),
                content.bottomAnchor.constraint(equalTo: tile.bottomAnchor),
                content.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -6),
                content.heightAnchor.constraint(equalToConstant: 52),
                remove.centerXAnchor.constraint(equalTo: content.trailingAnchor, constant: -2),
                remove.centerYAnchor.constraint(equalTo: content.topAnchor, constant: 2),
                remove.widthAnchor.constraint(equalToConstant: 24),
                remove.heightAnchor.constraint(equalToConstant: 24),
            ])
            attachmentStrip.addArrangedSubview(tile)
        }
    }

    /// A staged video: its first frame with a play symbol, playing full screen when tapped.
    private func stagedVideoTile(_ attachment: ChatAttachment) -> UIView {
        let thumbnail = UIImageView()
        thumbnail.backgroundColor = .secondarySystemFill
        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = 8
        thumbnail.layer.cornerCurve = .continuous
        thumbnail.isUserInteractionEnabled = true
        thumbnail.isAccessibilityElement = true
        thumbnail.accessibilityLabel = "Attached Video"
        thumbnail.accessibilityTraits = .button
        thumbnail.widthAnchor.constraint(equalToConstant: 52).isActive = true
        let play = UIImageView(image: UIImage(systemName: "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)))
        play.tintColor = .white
        play.layer.shadowColor = UIColor.black.cgColor
        play.layer.shadowOpacity = 0.6
        play.layer.shadowRadius = 2
        play.layer.shadowOffset = .zero
        play.translatesAutoresizingMaskIntoConstraints = false
        thumbnail.addSubview(play)
        NSLayoutConstraint.activate([
            play.centerXAnchor.constraint(equalTo: thumbnail.centerXAnchor),
            play.centerYAnchor.constraint(equalTo: thumbnail.centerYAnchor),
        ])
        let file = stagedFile(attachment)
        if let file {
            thumbnail.addGestureRecognizer(ChatActionTapGesture { [weak self] in
                let player = AVPlayerViewController()
                player.player = AVPlayer(url: file)
                self?.present(player, animated: true) { player.player?.play() }
            })
            Task { @MainActor [weak thumbnail] in
                thumbnail?.image = await ChatVideoFiles.poster(for: file)
            }
        }
        return thumbnail
    }

    /// A staged file on disk, written once per file and name, for players that read files.
    private func stagedFile(_ attachment: ChatAttachment) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "staged-\(attachment.data.count)-\(attachment.data.hashValue)", directoryHint: .isDirectory)
        let url = folder.appending(path: attachment.filename)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try attachment.data.write(to: url)
            return url
        } catch {
            viewModel.errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Shows a staged image full screen, from a temporary copy since the viewer reads (and saves) a file.
    /// A staged photo opens in the editor, and the edited photo takes its place. A GIF opens full screen, since
    /// editing would stop it moving.
    private func openStagedImage(at index: Int, attachment: ChatAttachment, image: UIImage) {
        guard attachment.mimeType != "image/gif" else { return showStagedImage(attachment, image: image) }
        let editor = ChatImageEditor(image: image) { [weak self] edited in
            guard let self, viewModel.attachments.indices.contains(index), viewModel.attachments[index] == attachment,
                  let data = ChatImageEncoding.jpeg(from: edited) else { return }
            let name = (attachment.filename as NSString).deletingPathExtension
            viewModel.attachments[index] = ChatAttachment(data: data, mimeType: "image/jpeg", filename: "\(name).jpg", isImage: true)
        }
        present(editor.wrapped(), animated: true)
    }

    /// While the composer has room for another file, a chat's image can be edited and attached from the viewer.
    private func attachEditedImage(named url: URL) -> ((UIImage) -> Void)? {
        guard canAttach, editingMessage == nil, attachments.count < ChatViewModel.maxAttachments else { return nil }
        let name = (url.lastPathComponent as NSString).deletingPathExtension
        return { [weak self] image in
            guard let self, let data = ChatImageEncoding.jpeg(from: image) else { return }
            stage([ChatAttachment(data: data, mimeType: "image/jpeg", filename: "\(name.isEmpty ? "image" : name).jpg", isImage: true)])
        }
    }

    private func showStagedImage(_ attachment: ChatAttachment, image: UIImage) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(attachment.filename)
        do {
            try attachment.data.write(to: url)
        } catch {
            viewModel.errorMessage = error.localizedDescription
            return
        }
        present(ChatImageViewerController(url: url, image: image, alt: attachment.filename), animated: true)
    }

    func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        do {
            let files = try urls.map { url in
                let type = UTType(filenameExtension: url.pathExtension)
                return try ChatAttachment(
                    data: Data(contentsOf: url),
                    mimeType: type?.preferredMIMEType ?? "application/octet-stream",
                    filename: url.lastPathComponent,
                    isImage: type?.conforms(to: .image) ?? false,
                )
            }
            stage(files)
        } catch {
            viewModel.errorMessage = error.localizedDescription
        }
    }

    // MARK: Drop

    private func configureDropHighlight() {
        dropHighlight.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.12)
        dropHighlight.layer.borderColor = UIColor.systemBlue.cgColor
        dropHighlight.layer.borderWidth = 2
        dropHighlight.layer.cornerRadius = 16
        dropHighlight.layer.cornerCurve = .continuous
        dropHighlight.isUserInteractionEnabled = false
        dropHighlight.alpha = 0
        dropHighlight.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.text = "Drop to Attach"
        label.font = .preferredFont(forTextStyle: .headline)
        label.textColor = .systemBlue
        label.translatesAutoresizingMaskIntoConstraints = false
        dropHighlight.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: dropHighlight.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: dropHighlight.centerYAnchor),
        ])
    }

    /// The highlight goes on the window so it covers the navigation bar too, and leaves it once faded out.
    private func setDropHighlighted(_ highlighted: Bool) {
        if highlighted, let window = view.window, dropHighlight.superview !== window {
            window.addSubview(dropHighlight)
            NSLayoutConstraint.activate([
                dropHighlight.topAnchor.constraint(equalTo: window.topAnchor),
                dropHighlight.bottomAnchor.constraint(equalTo: window.bottomAnchor),
                dropHighlight.leadingAnchor.constraint(equalTo: window.leadingAnchor),
                dropHighlight.trailingAnchor.constraint(equalTo: window.trailingAnchor),
            ])
        }
        dropHighlight.superview?.bringSubviewToFront(dropHighlight)
        UIView.animate(withDuration: 0.15) {
            self.dropHighlight.alpha = highlighted ? 1 : 0
        } completion: { _ in
            if self.dropHighlight.alpha == 0 {
                self.dropHighlight.removeFromSuperview()
            }
        }
    }

    /// The files a drop would attach, none when there's no room for them all.
    private func droppedFiles(_ session: UIDropSession) -> [NSItemProvider] {
        guard viewModel.canAttach, editingMessage == nil else { return [] }
        let files = session.items.map(\.itemProvider).filter { ChatPastedFiles.holdsFile($0, videos: viewModel.attachesVideos) }
        return files.count <= ChatViewModel.maxAttachments - attachments.count ? files : []
    }

    /// Files dropped anywhere on the chat are staged like picked ones; text goes into the composer, which no longer
    /// takes drops itself.
    func dropInteraction(_: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        canDrop(session)
    }

    func dropInteraction(_: UIDropInteraction, sessionDidEnter session: UIDropSession) {
        setDropHighlighted(!droppedFiles(session).isEmpty)
    }

    func dropInteraction(_: UIDropInteraction, sessionDidUpdate _: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }

    func dropInteraction(_: UIDropInteraction, sessionDidExit _: UIDropSession) {
        setDropHighlighted(false)
    }

    func dropInteraction(_: UIDropInteraction, sessionDidEnd _: UIDropSession) {
        setDropHighlighted(false)
    }

    func dropInteraction(_: UIDropInteraction, performDrop session: UIDropSession) {
        performDrop(session)
    }

    private func canDrop(_ session: UIDropSession) -> Bool {
        !droppedFiles(session).isEmpty || (textView.isEditable && session.canLoadObjects(ofClass: String.self))
    }

    private func performDrop(_ session: UIDropSession) {
        setDropHighlighted(false)
        let files = droppedFiles(session)
        if !files.isEmpty {
            stageFiles(from: files)
            return
        }
        _ = session.loadObjects(ofClass: String.self) { [weak self] strings in
            guard let self, let text = strings.first,
                  let range = textView.selectedTextRange ?? textView.textRange(from: textView.endOfDocument, to: textView.endOfDocument)
            else { return }
            textView.becomeFirstResponder()
            textView.replace(range, withText: text)
        }
    }

    // MARK: Videos and files

    /// Opens the message's photo or video in the app's viewer (`ChatKit.openChatMedia`) with the rest of the chat's,
    /// and returns whether it did. Media the gallery leaves out, such as a link preview's, opens in the chat's own.
    private func openInAppViewer(_ url: URL, of messageId: String) -> Bool {
        guard let open = ChatKit.openChatMedia,
              let item = ChatMediaItem.items(in: viewModel.messages).first(where: { $0.messageId == messageId && $0.url == url })
        else { return false }
        audioPlayer.stop()
        open(ChatMediaGallery(viewModel: viewModel, startKey: item.key))
        return true
    }

    private func playVideo(_ url: URL) {
        audioPlayer.stop()
        ChatVideoPlayer.present(url, from: self) { [weak self] error in
            self?.viewModel.errorMessage = "Couldn't play the video: \(error.localizedDescription)"
        }
    }

    private func openFile(_ url: URL, filename: String) async {
        do {
            let file = try await ChatMediaFiles.shared.file(for: url, filename: filename)
            let source = ChatFilePreviewSource(file: file)
            filePreviewSource = source
            let preview = QLPreviewController()
            preview.dataSource = source
            present(preview, animated: true)
        } catch {
            viewModel.errorMessage = "Couldn't open \(filename): \(error.localizedDescription)"
        }
    }

    @objc private func dismissKeyboard() {
        if viewModel.searchQuery != nil {
            // The search field is in the navigation bar, outside this view.
            view.window?.endEditing(true)
            return
        }
        guard textView.isFirstResponder else { return }
        textView.resignFirstResponder()
    }

    // MARK: - UITextViewDelegate

    func textViewDidChange(_ textView: UITextView) {
        viewModel.draft = textView.text
        viewModel.draftDidChange()
        updateTextViewHeight()
        updateMentionSuggestions()
    }

    func textViewDidChangeSelection(_: UITextView) {
        updateMentionSuggestions()
    }

    func textViewDidEndEditing(_: UITextView) {
        // Next time the composer is tapped, it's the keyboard.
        if showsStickerPanel {
            showsStickerPanel = false
            textView.inputView = nil
            updateStickerButton()
        }
        updateMentionSuggestions()
    }

    // MARK: - Scrolling

    private func jumpDidEnd() {
        guard isAnimatingJump else { return }
        isAnimatingJump = false
        reportVisibleRead()
    }

    /// The day at the top of the screen, pinned there over its messages while its own row is scrolled away, and
    /// pushed up by the next day's row as that arrives, as in Telegram.
    private func updateFloatingDateHeader() {
        let rows = list.loadedRows
        let top = list.visibleTop
        guard let first = rows.first(where: { $0.frame.maxY > top + 0.5 }), let dayRow = days[first.id] != nil ? first.id : dayRowByRow[first.id], let day = days[dayRow] else {
            floatingDateHeader.isHidden = true
            return
        }
        floatingDateHeader.configure(day: day)
        let height = floatingDateHeader.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height
        var y = top
        if let next = rows.first(where: { $0.id != dayRow && days[$0.id] != nil && $0.frame.minY > top - 0.5 }), next.frame.minY < top + height {
            y = next.frame.minY - height
        }
        // In its own place, above its day's first message, the row itself is what shows.
        let ownRowIsShowing = first.id == dayRow && first.frame.minY >= top - 0.5
        floatingDateHeader.isHidden = ownRowIsShowing
        floatingDateHeader.frame = CGRect(x: 0, y: y, width: view.bounds.width, height: height)
    }

    /// The pinned date shows while the list moves and fades out a moment after it stops, as in Telegram.
    private func showDateHeaders() {
        if floatingDateHeader.alpha < 1 {
            UIView.animate(withDuration: 0.3, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { self.floatingDateHeader.alpha = 1 }
        }
        dateHeaderHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hideFloatingDateHeaders() }
        dateHeaderHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    private func hideFloatingDateHeaders() {
        guard !list.scrollView.isTracking, !list.scrollView.isDecelerating else {
            showDateHeaders()
            return
        }
        UIView.animate(withDuration: 0.4, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { self.floatingDateHeader.alpha = 0 }
    }

    /// Marks read up to the newest message fully on screen, only while the chat is visible and the app active (§4.6).
    /// Before the chat connects, the view model keeps it until it has.
    private func reportVisibleRead() {
        guard hasScrolledInitially, !isAnimatingJump, view.window != nil, UIApplication.shared.applicationState == .active else { return }
        let visibleBottom = list.visibleBottom
        let visibleTop = list.visibleTop
        var newest: Int?
        var shown: Set<String> = []
        for (row, frame) in list.loadedRows {
            guard frame.maxY > 0, frame.minY < list.bounds.height,
                  let id = messageId(ofRow: row), let index = indexById[id], !orderedMessages[index].isNotice
            else { continue }
            // Reactions sit at the bottom of the bubble, so they show once its bottom is on screen and clear of
            // the header by about a chip's height; just under the header they're still hidden by its blur.
            if frame.maxY <= visibleBottom + 1, frame.maxY >= visibleTop + 40 {
                shown.insert(orderedMessages[index].id)
            }
            guard frame.maxY <= visibleBottom + 1 else { continue }
            newest = max(newest ?? index, index)
        }
        if let newest {
            viewModel.markRead(upTo: orderedMessages[newest])
        }
        if !shown.isEmpty, unseenReactionCount > 0 {
            viewModel.reactionsSeen(on: shown)
        }
    }

    /// Pages history automatically within about a screen of either end; there are no load buttons.
    private func loadMoreIfNeeded() {
        guard hasScrolledInitially, pendingJumpTarget == nil, !isAnimatingJump else { return }
        let prefetch = list.bounds.height
        if hasEarlier, let distance = list.distanceFromTop, distance < prefetch, !viewModel.isLoadingEarlier {
            Task { await viewModel.loadEarlier() }
        }
        // In an older window, nearing the bottom pages forward toward the newest messages.
        if hasLater, let distance = list.distanceFromBottom, distance < prefetch, !viewModel.isLoadingLater {
            Task { await viewModel.loadLater() }
        }
    }

    // MARK: - Context menus

    /// The long-press lift and highlight follow the bubble's rounded shape, not the whole row.
    func contextMenuInteraction(_: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, highlightPreviewForItemWithIdentifier _: any NSCopying) -> UITargetedPreview? {
        bubblePreview(for: configuration)
    }

    func contextMenuInteraction(_: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, dismissalPreviewForItemWithIdentifier _: any NSCopying) -> UITargetedPreview? {
        bubblePreview(for: configuration)
    }

    func contextMenuInteraction(_: UIContextMenuInteraction, willDisplayMenuFor _: UIContextMenuConfiguration, animator _: (any UIContextMenuInteractionAnimating)?) {
        isShowingContextMenu = true
    }

    func contextMenuInteraction(_: UIContextMenuInteraction, willEndFor _: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        let finish = { [weak self] in
            guard let self else { return }
            isShowingContextMenu = false
            if let totals = pendingReactionTotals {
                pendingReactionTotals = nil
                applyReactionTotals(totals)
            }
        }
        if let animator { animator.addCompletion(finish) } else { finish() }
    }

    private func bubblePreview(for configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let row = configuration.identifier as? String, let cell = list.view(for: row) as? ChatMessageCell, cell.window != nil else { return nil }
        let bubble = cell.bubbleView
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: bubble.bounds, cornerRadius: bubble.layer.cornerRadius)
        return UITargetedPreview(view: bubble, parameters: parameters)
    }

    /// A long press on a message lifts it (`liftMessage`); the context menu is left for presses beside bubbles,
    /// not on reaction chips, whose own menu lists who reacted. On a Mac, where the context menu is a right-click
    /// (which never reaches the long press), a right-click on a bubble lifts it the same way.
    func contextMenuInteraction(_: UIContextMenuInteraction, configurationForMenuAtLocation point: CGPoint) -> UIContextMenuConfiguration? {
        guard let row = list.id(at: point), let id = messageId(ofRow: row), let cell = list.view(for: row) as? ChatMessageCell,
              !cell.isOnReactions(at: list.convert(point, to: cell))
        else { return nil }
        if let target = focusTarget(at: point) {
            if ProcessInfo.processInfo.isiOSAppOnMac, presentedViewController == nil {
                // Presented after the context menu interaction has declined, so it doesn't race the overlay.
                DispatchQueue.main.async { [weak self] in self?.lift(target) }
            }
            return nil
        }
        guard let menu = messageMenu(for: id) else { return nil }
        return UIContextMenuConfiguration(identifier: row as NSString, actionProvider: { _ in menu.uiMenu })
    }

    /// The message whose bubble is at a point in the list, when it has a menu to show.
    private func focusTarget(at point: CGPoint) -> (id: String, cell: ChatMessageCell)? {
        guard let row = list.id(at: point), let id = messageId(ofRow: row),
              let cell = list.view(for: row) as? ChatMessageCell,
              cell.isFocusTarget(at: list.convert(point, to: cell)),
              messageMenu(for: id) != nil
        else { return nil }
        return (id, cell)
    }

    /// Shrinks the bubble while the finger rests, before `messageLift` lifts it, as a context menu's press does.
    private lazy var messagePress: UILongPressGestureRecognizer = {
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressMessage))
        press.minimumPressDuration = 0.1
        press.cancelsTouchesInView = false
        press.delegate = messagePressFeedbackFilter
        return press
    }()

    private lazy var messageLift: UILongPressGestureRecognizer = {
        let press = UILongPressGestureRecognizer(target: self, action: #selector(liftMessage))
        press.minimumPressDuration = 0.45
        press.delegate = messagePressFilter
        return press
    }()

    private lazy var messagePressFilter = ChatGestureFilter { [weak self] gesture in
        self?.canLiftMessage(at: gesture) ?? false
    }

    private lazy var messagePressFeedbackFilter = ChatGestureFilter(isPassive: true) { [weak self] gesture in
        self?.canLiftMessage(at: gesture) ?? false
    }

    private func canLiftMessage(at gesture: UIGestureRecognizer) -> Bool {
        guard presentedViewController == nil else { return false }
        return focusTarget(at: gesture.location(in: list)) != nil
    }

    private var pressedCell: ChatMessageCell?
    private var pressStart = CGPoint.zero
    /// The lifted message, whose bubble stays hidden in the list until it settles back.
    private var focusedMessageId: String?

    @objc private func pressMessage(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            pressStart = gesture.location(in: list)
            pressedCell = focusTarget(at: pressStart)?.cell
            pressedCell?.setPressed(true)
        case .changed:
            // A press that has begun doesn't fail when the finger moves, so a drag lets go of the bubble here.
            let location = gesture.location(in: list)
            if hypot(location.x - pressStart.x, location.y - pressStart.y) > 10 {
                gesture.isEnabled = false
                gesture.isEnabled = true
            }
        case .ended, .cancelled, .failed:
            // A lift takes the bubble as it is; otherwise it springs back.
            if focusedMessageId == nil {
                pressedCell?.setPressed(false)
            }
            pressedCell = nil
        default:
            break
        }
    }

    @objc private func liftMessage(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let target = focusTarget(at: gesture.location(in: list)) else { return }
        lift(target)
    }

    /// Lifts a message into the focus overlay with its reactions and actions: a long press, or a right-click on a Mac.
    private func lift(_ target: (id: String, cell: ChatMessageCell)) {
        guard presentedViewController == nil, focusedMessageId == nil,
              let message = messagesById[target.id],
              let menu = messageMenu(for: target.id)
        else { return }
        let id = target.id
        let bubble = target.cell.bubbleView
        let snapshot = target.cell.focusSnapshot()
        let sourceFrame = bubbleFrameInWindow(bubble)
        // Set now, so the press ending as the overlay presents leaves the bubble pressed rather than springing back.
        focusedMessageId = id
        let focus = ChatMessageFocusController(
            snapshot: snapshot,
            sourceFrame: sourceFrame,
            currentSourceFrame: { [weak self] in
                guard let self, let cell = cell(for: id) else { return nil }
                return bubbleFrameInWindow(cell.bubbleView)
            },
            isOwn: message.isOwn,
            menu: menu,
            openLink: { [weak self] in self?.openLink($0) },
            didLift: {
                // The overlay starts from the pressed size, so the bubble left behind can be reset as it hides.
                bubble.transform = .identity
                bubble.alpha = 0
            },
            didClose: { [weak self] in
                guard let self else { return }
                focusedMessageId = nil
                cell(for: id)?.bubbleView.alpha = 1
                // Selecting the lifted text or searching reactions takes the keyboard from the composer.
                if wasEditingBeforeFocus, !textView.isFirstResponder {
                    textView.becomeFirstResponder()
                }
                releaseComposerAfterFocus()
            },
        )
        wasEditingBeforeFocus = textView.isFirstResponder
        holdComposerForFocus()
        focus.show(over: self, keyboardIsUp: composerHeld != nil)
    }

    /// A lifted message leaves the keyboard up, but selecting its text or searching its reactions takes the keyboard
    /// from the composer, which gets it back when the overlay closes. Following that, the composer and the messages
    /// dropped under the lifted bubble and came back up after it had settled, so the bubble landed where its message
    /// no longer was. Instead the chat stays as the keyboard had it for as long as the overlay is up.
    private func holdComposerForFocus() {
        guard composerHeld == nil, view.window != nil else { return }
        view.layoutIfNeeded()
        let keyboardTop = view.keyboardLayoutGuide.layoutFrame.minY
        guard keyboardTop < view.bounds.maxY - view.safeAreaInsets.bottom - 1 else { return }
        let held = composer.bottomAnchor.constraint(equalTo: view.topAnchor, constant: composer.frame.maxY)
        composerBottom.isActive = false
        held.isActive = true
        composerHeld = held
    }

    /// Puts the composer back on the keyboard once it has returned, or, when it isn't coming back, lets the chat down
    /// to the bottom.
    private func releaseComposerAfterFocus() {
        guard let held = composerHeld, focusedMessageId == nil else { return }
        guard textView.isFirstResponder, view.keyboardLayoutGuide.layoutFrame.minY > composer.frame.maxY + 9 else {
            return putComposerBackOnKeyboard(releasing: held)
        }
        keyboardReturnObserver = NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidShowNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.putComposerBackOnKeyboard(releasing: held) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.putComposerBackOnKeyboard(releasing: held) }
    }

    private func putComposerBackOnKeyboard(releasing held: NSLayoutConstraint) {
        guard composerHeld === held else { return }
        keyboardReturnObserver.map(NotificationCenter.default.removeObserver)
        keyboardReturnObserver = nil
        composerHeld = nil
        held.isActive = false
        composerBottom.isActive = true
        let animator = ChatListSpring.animator()
        animator.addAnimations { self.view.layoutIfNeeded() }
        animator.startAnimation()
    }

    /// The bubble's frame in the window without the press's shrink.
    private func bubbleFrameInWindow(_ bubble: UIView) -> CGRect {
        let center = bubble.superview?.convert(bubble.center, to: nil) ?? .zero
        return CGRect(x: center.x - bubble.bounds.width / 2, y: center.y - bubble.bounds.height / 2, width: bubble.bounds.width, height: bubble.bounds.height)
    }

    private func messageMenu(for id: String) -> ChatMessageMenu? {
        guard let message = messagesById[id], message.isUserMessage, !viewModel.isQuickLook else { return nil }
        let text = message.isDeleted ? "" : message.text ?? ""
        var menu = ChatMessageMenu()
        if viewModel.canReact, !message.isDeleted {
            let mine = Set(viewModel.yourEmojis(on: id))
            // A row of small elements holds four, so three reactions leave room for More Reactions; recent ones first.
            menu.reactions = viewModel.menuReactions(recent: recentReactions.keys).prefix(3).map { emoji in
                ChatMessageMenu.Action(title: emoji, isOn: mine.contains(emoji)) { [weak self] in self?.toggleReaction(emoji, on: id) }
            }
            menu.reactions.append(ChatMessageMenu.Action(title: "More Reactions", image: UIImage(systemName: "face.smiling"), expandsReactions: true) { [weak self] in
                self?.presentReactionPicker(for: id)
            })
            menu.reactionGrid = ChatMessageMenu.ReactionGrid(
                customEmojis: viewModel.customEmojis,
                choices: viewModel.reactionChoices,
                recent: recentReactions.keys,
                selected: mine,
            ) { [weak self] emoji in
                self?.toggleReaction(emoji, on: id)
            }
        }
        if viewModel.canReply, !message.isDeleted {
            menu.items.append(.action(ChatMessageMenu.Action(title: "Reply", image: UIImage(systemName: "arrowshape.turn.up.left")) { [weak self] in
                self?.beginReply(to: id)
            }))
        }
        if viewModel.canForward(message) {
            menu.items.append(.action(ChatMessageMenu.Action(title: "Forward", image: UIImage(systemName: "arrowshape.turn.up.right")) { [weak self] in
                guard let self else { return }
                Task { await self.viewModel.startForward(message) }
            }))
        }
        for action in viewModel.actions(on: message) {
            menu.items.append(.action(ChatMessageMenu.Action(title: action.title, image: action.systemImage.flatMap { UIImage(systemName: $0) }) { [weak self] in
                guard let self else { return }
                Task { await self.viewModel.perform(action, on: message) }
            }))
        }
        if viewModel.canEdit(message) {
            menu.items.append(.action(ChatMessageMenu.Action(title: "Edit", image: UIImage(systemName: "pencil")) { [weak self] in
                self?.beginEditing(id)
            }))
        }
        if viewModel.canFork(message) {
            menu.items.append(.action(ChatMessageMenu.Action(title: "Fork", image: UIImage(systemName: "arrow.triangle.branch")) { [weak self] in
                self?.beginForking(id)
            }))
        }
        if !text.isEmpty {
            menu.items.append(.action(ChatMessageMenu.Action(title: "Copy", image: UIImage(systemName: "doc.on.doc")) {
                UIPasteboard.general.string = text
            }))
        }
        if let link = viewModel.link(toMessage: id) {
            menu.items.append(.action(ChatMessageMenu.Action(title: "Copy Link", image: UIImage(systemName: "link")) {
                // As text too: on a Mac, a URL alone is `public.url`, which most text fields don't paste.
                UIPasteboard.general.setItems([[
                    UTType.url.identifier: link,
                    UTType.utf8PlainText.identifier: link.absoluteString,
                ]])
            }))
        }
        if let languages = transcriptionMenu(for: message) {
            menu.items.append(languages)
        }
        // A message with a reminder offers Mark as Done in place of Remind Me.
        if let reminders = viewModel.reminders, reminderDates[id] != nil {
            menu.items.append(.action(ChatMessageMenu.Action(title: "Mark as Done", image: UIImage(systemName: "checkmark.circle")) {
                reminders.markDone(messageId: id)
            }))
        } else if let reminders = viewModel.reminders, !message.isDeleted {
            var delays = ChatReminderDelay.allCases.map { delay in
                ChatMessageMenu.Action(title: delay.title) { [weak self] in self?.remind(of: message, in: reminders, at: delay.dueDate(), delay: delay) }
            }
            delays.append(ChatMessageMenu.Action(title: "Custom…", image: UIImage(systemName: "calendar")) { [weak self] in
                self?.presentReminderDatePicker(for: message, in: reminders)
            })
            menu.items.append(.submenu(title: "Remind Me", image: UIImage(systemName: "alarm"), children: delays))
        }
        if viewModel.canDelete(message) {
            menu.items.append(.action(ChatMessageMenu.Action(title: "Delete", image: UIImage(systemName: "trash"), isDestructive: true) { [weak self] in
                self?.confirmDelete(id)
            }))
        }
        return menu.isEmpty ? nil : menu
    }

    /// A link to a message or member of this chat shows it here; app links (such as Apron links, relative ones
    /// against `linkBaseURL`) open in the app. Message text is untrusted, so otherwise only web and mail links open.
    private func openLink(_ url: URL) {
        switch viewModel.linkTarget(for: url) {
        case let .user(user):
            showProfile(ChatUser(id: user, name: nil, avatarURL: nil))
            return
        case let .message(message):
            Task { await viewModel.jump(to: message) }
            return
        case .chat:
            return
        case nil:
            break
        }
        guard !ChatKit.openAppLink(url, viewModel.linkBaseURL) else { return }
        guard ["http", "https", "mailto"].contains(url.scheme?.lowercased()) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - Message buttons

    private func use(_ button: ChatMessageButton, on id: String) async {
        switch button.action {
        case let .link(url):
            confirmOpening(url)
        case let .copy(text):
            UIPasteboard.general.string = text
            showToast("Copied")
        case .press:
            guard let message = messagesById[id], let answer = await viewModel.press(button, on: message) else { return }
            if let url = answer.url {
                openLink(url)
            }
            guard let text = answer.text else { return }
            if answer.isAlert {
                let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                present(alert, animated: true)
            } else {
                showToast(text)
            }
        case .unsupported:
            break
        }
    }

    /// A button's link doesn't show where it goes, so it shows before opening, as in Telegram.
    private func confirmOpening(_ url: URL) {
        let alert = UIAlertController(title: "Open Link?", message: url.absoluteString, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Open", style: .default) { [weak self] _ in self?.openLink(url) })
        present(alert, animated: true)
    }

    /// A short notice over the top of the chat that fades after a moment, such as a bot's answer to a button.
    private func showToast(_ text: String) {
        toastLabel?.superview?.removeFromSuperview()
        let label = UILabel()
        label.text = text
        label.numberOfLines = 3
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        let toast = UIView()
        toast.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        toast.layer.cornerRadius = 14
        toast.layer.cornerCurve = .continuous
        toast.isUserInteractionEnabled = false
        toast.translatesAutoresizingMaskIntoConstraints = false
        toast.addSubview(label)
        view.addSubview(toast)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: toast.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: toast.bottomAnchor, constant: -10),
            label.leadingAnchor.constraint(equalTo: toast.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: toast.trailingAnchor, constant: -14),
            toast.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toast.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),
        ])
        toastLabel = label
        toast.alpha = 0
        UIView.animate(withDuration: 0.2) { toast.alpha = 1 } completion: { _ in
            UIView.animate(withDuration: 0.3, delay: 2.5) { toast.alpha = 0 } completion: { _ in
                toast.removeFromSuperview()
            }
        }
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    // MARK: - Replies and reactions

    private func configureJumpToLatestButton() {
        let glass = jumpToLatestGlass
        jumpToLatestButton.setImage(UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)), for: .normal)
        jumpToLatestButton.tintColor = .label
        jumpToLatestButton.accessibilityLabel = "Jump to Latest"
        jumpToLatestButton.addAction(UIAction { [weak self] _ in
            Task { await self?.viewModel.jumpToLatest() }
        }, for: .primaryActionTriggered)
        glass.contentView.addSubview(jumpToLatestButton)
        jumpToLatestButton.pinToEdges(of: glass.contentView)
        // Unread count badge on the down arrow, like Telegram.
        // A capsule sized by its padded label keeps the count centered at any width.
        unreadBadgeLabel.font = UIFont.systemFont(ofSize: 12, weight: .bold).monospacedDigits()
        unreadBadgeLabel.textColor = .white
        unreadBadgeLabel.textAlignment = .center
        unreadBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        unreadBadge.addSubview(unreadBadgeLabel)
        unreadBadge.backgroundColor = .systemBlue
        unreadBadge.layer.cornerRadius = 10
        unreadBadge.isHidden = true
        unreadBadge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            unreadBadgeLabel.centerYAnchor.constraint(equalTo: unreadBadge.centerYAnchor),
            unreadBadgeLabel.leadingAnchor.constraint(equalTo: unreadBadge.leadingAnchor, constant: 6),
            unreadBadgeLabel.trailingAnchor.constraint(equalTo: unreadBadge.trailingAnchor, constant: -6),
        ])
        glass.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(glass)
        NSLayoutConstraint.activate([
            glass.widthAnchor.constraint(equalToConstant: 40),
            glass.heightAnchor.constraint(equalToConstant: 40),
            glass.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
            glass.bottomAnchor.constraint(equalTo: composer.topAnchor, constant: -10),
        ])
        view.addSubview(unreadBadge)
        NSLayoutConstraint.activate([
            unreadBadge.centerXAnchor.constraint(equalTo: glass.centerXAnchor),
            unreadBadge.centerYAnchor.constraint(equalTo: glass.topAnchor),
            unreadBadge.heightAnchor.constraint(equalToConstant: 20),
            unreadBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 20),
        ])
        glass.isHidden = true
        glass.alpha = 0
    }

    /// A heart over the jump-to-latest button, as in Telegram, while the user's messages have reactions they
    /// haven't seen; it scrolls to the oldest one, which counts as seen once on screen.
    private func configureUnseenReactionsButton() {
        let glass = unseenReactionsGlass
        unseenReactionsButton.setImage(UIImage(systemName: "heart", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)), for: .normal)
        unseenReactionsButton.tintColor = .label
        unseenReactionsButton.accessibilityLabel = "Next Unseen Reaction"
        unseenReactionsButton.addAction(UIAction { [weak self] _ in
            Task { await self?.viewModel.jumpToNextUnseenReaction() }
        }, for: .primaryActionTriggered)
        glass.contentView.addSubview(unseenReactionsButton)
        unseenReactionsButton.pinToEdges(of: glass.contentView)
        unseenReactionsBadgeLabel.font = UIFont.systemFont(ofSize: 12, weight: .bold).monospacedDigits()
        unseenReactionsBadgeLabel.textColor = .white
        unseenReactionsBadgeLabel.textAlignment = .center
        unseenReactionsBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        unseenReactionsBadge.addSubview(unseenReactionsBadgeLabel)
        unseenReactionsBadge.backgroundColor = .systemBlue
        unseenReactionsBadge.layer.cornerRadius = 10
        unseenReactionsBadge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            unseenReactionsBadgeLabel.centerYAnchor.constraint(equalTo: unseenReactionsBadge.centerYAnchor),
            unseenReactionsBadgeLabel.leadingAnchor.constraint(equalTo: unseenReactionsBadge.leadingAnchor, constant: 6),
            unseenReactionsBadgeLabel.trailingAnchor.constraint(equalTo: unseenReactionsBadge.trailingAnchor, constant: -6),
        ])
        glass.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(glass)
        unseenReactionsAboveJump = glass.bottomAnchor.constraint(equalTo: jumpToLatestGlass.topAnchor, constant: -14)
        unseenReactionsInJumpPlace = glass.bottomAnchor.constraint(equalTo: composer.topAnchor, constant: -10)
        NSLayoutConstraint.activate([
            glass.widthAnchor.constraint(equalToConstant: 40),
            glass.heightAnchor.constraint(equalToConstant: 40),
            glass.trailingAnchor.constraint(equalTo: jumpToLatestGlass.trailingAnchor),
            unseenReactionsInJumpPlace,
        ])
        view.addSubview(unseenReactionsBadge)
        NSLayoutConstraint.activate([
            unseenReactionsBadge.centerXAnchor.constraint(equalTo: glass.centerXAnchor),
            unseenReactionsBadge.centerYAnchor.constraint(equalTo: glass.topAnchor),
            unseenReactionsBadge.heightAnchor.constraint(equalToConstant: 20),
            unseenReactionsBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 20),
        ])
        glass.isHidden = true
        glass.alpha = 0
        unseenReactionsBadge.isHidden = true
    }

    private func updateUnseenReactionsButton() {
        let visible = unseenReactionCount > 0
        let glass = unseenReactionsGlass
        unseenReactionsBadge.isHidden = !visible
        guard glass.isHidden == visible else { return }
        if visible { glass.isHidden = false }
        UIView.animate(withDuration: 0.2, animations: {
            glass.alpha = visible ? 1 : 0
            glass.transform = visible ? .identity : CGAffineTransform(scaleX: 0.7, y: 0.7)
        }, completion: { _ in
            glass.isHidden = !visible
        })
    }

    // MARK: - Mention suggestions

    /// Members matching the `@` word at the caret, in a glass card above the composer.
    private func configureMentionSuggestions() {
        mentionStack.axis = .vertical
        mentionStack.isLayoutMarginsRelativeArrangement = true
        mentionStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
        mentionGlass.contentView.addSubview(mentionStack)
        mentionStack.pinToEdges(of: mentionGlass.contentView)
        mentionGlass.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mentionGlass)
        NSLayoutConstraint.activate([
            mentionGlass.leadingAnchor.constraint(equalTo: composer.leadingAnchor),
            mentionGlass.trailingAnchor.constraint(equalTo: composer.trailingAnchor),
            mentionGlass.bottomAnchor.constraint(equalTo: composer.topAnchor, constant: -8),
        ])
        mentionGlass.isHidden = true
    }

    /// The word ending at the caret, if the caret is in one that starts with `prefix` and continues with only
    /// `characters`: its range including the prefix, and the text after it.
    private func wordQuery(prefix: String, characters: CharacterSet) -> (range: NSRange, query: String)? {
        let selection = textView.selectedRange
        guard selection.length == 0, textView.isFirstResponder else { return nil }
        let text = textView.text as NSString
        var start = selection.location
        while start > 0, let scalar = UnicodeScalar(text.character(at: start - 1)), !CharacterSet.whitespacesAndNewlines.contains(scalar) {
            start -= 1
        }
        let range = NSRange(location: start, length: selection.location - start)
        let word = text.substring(with: range)
        guard word.hasPrefix(prefix), word.dropFirst().unicodeScalars.allSatisfy(characters.contains) else { return nil }
        return (range, String(word.dropFirst()))
    }

    private static let mentionCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.+:-")
    /// A custom emoji name (`ext:emoji`); a bare `:` offers every emoji, and a closing `:` ends the word, so a
    /// finished key suggests nothing.
    private static let emojiNameCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_+-")

    /// Members for an `@` word, emoji for a `:` word, or places for a reference such as a `#` word, at the caret.
    private func updateMentionSuggestions() {
        var match = wordQuery(prefix: ":", characters: Self.emojiNameCharacters)
        let emojis = match.map { viewModel.emojiSuggestions(for: $0.query) } ?? []
        var users: [ChatUser] = []
        if emojis.isEmpty {
            match = wordQuery(prefix: "@", characters: Self.mentionCharacters)
            users = match.map { viewModel.mentionSuggestions(for: $0.query) } ?? []
        }
        var places: [ChatReferenceSuggestion] = []
        if emojis.isEmpty, users.isEmpty, let prefix = viewModel.referencePrefix {
            match = wordQuery(prefix: prefix, characters: Self.mentionCharacters)
            places = match.map { viewModel.referenceSuggestions(for: $0.query) } ?? []
        }
        let isEmpty = emojis.isEmpty && users.isEmpty && places.isEmpty
        mentionRange = isEmpty ? nil : match?.range
        let ids = emojis.map(\.id) + users.map { "@\($0.id)" } + places.map { "#\($0.reference)" }
        guard ids != shownSuggestionIds else { return }
        shownSuggestionIds = ids
        mentionStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if !emojis.isEmpty {
            mentionStack.addArrangedSubview(emojiStrip(for: emojis))
        }
        for user in users {
            mentionStack.addArrangedSubview(mentionRow(for: user))
        }
        for place in places {
            mentionStack.addArrangedSubview(referenceRow(for: place))
        }
        mentionGlass.isHidden = isEmpty
    }

    private func mentionRow(for user: ChatUser) -> UIView {
        let avatar = ChatAvatarView()
        let userName = ChatRedaction.name(user.name)
        avatar.configure(name: userName, color: ChatUserColor.color(for: user.id), url: viewModel.avatarURL(for: user))
        avatar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            avatar.widthAnchor.constraint(equalToConstant: 28),
            avatar.heightAnchor.constraint(equalToConstant: 28),
        ])
        let name = UILabel()
        name.text = userName
        name.font = .preferredFont(forTextStyle: .subheadline)
        name.setContentHuggingPriority(.required, for: .horizontal)
        let userId = UILabel()
        userId.text = ChatRedaction.isEnabled ? "@Redacted" : "@\(user.id)"
        userId.font = .preferredFont(forTextStyle: .footnote)
        userId.textColor = .secondaryLabel
        userId.lineBreakMode = .byTruncatingMiddle
        let row = UIStackView(arrangedSubviews: [avatar, name, userId])
        row.spacing = 8
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        row.isAccessibilityElement = true
        row.accessibilityLabel = "\(userName), \(userId.text ?? "")"
        row.accessibilityTraits = .button
        row.addGestureRecognizer(ChatActionTapGesture { [weak self] in self?.insertMention(of: user) })
        return row
    }

    /// A place for a reference word, like a member row: its kind's icon, its name and the reference it inserts.
    private func referenceRow(for place: ChatReferenceSuggestion) -> UIView {
        let icon = UIImageView(image: UIImage(systemName: place.systemImage))
        icon.tintColor = .secondaryLabel
        icon.contentMode = .center
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 28),
            icon.heightAnchor.constraint(equalToConstant: 28),
        ])
        let prefix = viewModel.referencePrefix ?? ""
        let name = UILabel()
        name.text = place.title
        name.font = .preferredFont(forTextStyle: .subheadline)
        name.setContentHuggingPriority(.required, for: .horizontal)
        let reference = UILabel()
        reference.text = "\(prefix)\(place.reference)"
        reference.font = .preferredFont(forTextStyle: .footnote)
        reference.textColor = .secondaryLabel
        reference.lineBreakMode = .byTruncatingMiddle
        let row = UIStackView(arrangedSubviews: [icon, name, reference])
        row.spacing = 8
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        row.isAccessibilityElement = true
        row.accessibilityLabel = "\(place.title), \(reference.text ?? "")"
        row.accessibilityTraits = .button
        row.addGestureRecognizer(ChatActionTapGesture { [weak self] in self?.insertSuggestion("\(prefix)\(place.reference)") })
        return row
    }

    /// The emoji matching a `:` word, in a row that scrolls sideways; tapping one inserts it, or a custom emoji's key.
    private func emojiStrip(for emojis: [ChatEmojiSuggestion]) -> UIView {
        let row = UIStackView()
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6)
        for emoji in emojis {
            let button = UIButton(type: .custom, primaryAction: UIAction { [weak self] _ in
                self?.insertSuggestion(emoji.text)
            })
            // A fixed cell per emoji, so the strip never relies on the button's own size for an emoji (they
            // overlapped on a Mac).
            var width: CGFloat = 44
            switch emoji {
            case let .custom(custom):
                let image = ChatCustomEmojiImages.shared.image(for: custom, height: 32) { [weak self] in
                    // Rebuilt with the image once it loads.
                    self?.shownSuggestionIds = []
                    self?.updateMentionSuggestions()
                }
                button.setImage(image, for: .normal)
                width = max(width, image.size.width + 12)
            case let .unicode(character, _):
                button.setTitle(character, for: .normal)
                button.titleLabel?.font = .systemFont(ofSize: 28)
            }
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: width),
                button.heightAnchor.constraint(equalToConstant: 44),
            ])
            button.accessibilityLabel = emoji.label
            // Long press shows the key or name, as the strip has no room for them.
            button.toolTip = emoji.label
            row.addArrangedSubview(button)
        }
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 44),
        ])
        return scroll
    }

    /// Replaces the `@` word with the user's `@user_id` and a space; messages then show it by name.
    private func insertMention(of user: ChatUser) {
        insertSuggestion("@\(user.id)")
    }

    /// Replaces the word being completed with `text` and a space, which also keeps a key apart from a mention
    /// after it (a mention can contain `:`).
    private func insertSuggestion(_ text: String) {
        guard let range = mentionRange else { return }
        let replacement = "\(text) "
        textView.text = (textView.text as NSString).replacingCharacters(in: range, with: replacement)
        textView.selectedRange = NSRange(location: range.location + (replacement as NSString).length, length: 0)
        textViewDidChange(textView)
    }

    /// Others typing show at the end of the list, unless it's an older window that doesn't reach the newest message.
    private var showsTypingRow: Bool {
        !typingNames.isEmpty && !hasLater
    }

    /// Adds, updates or removes the typing row, following the bottom as it comes and goes.
    ///
    /// Typing usually stops just before the message being typed arrives, often a turn or two later. The row stays a
    /// moment for it, so `applySnapshot` replaces the row with the message in one change, rather than the list moving
    /// down as the row goes and back up as the message comes. The row comes once typing has lasted a moment, so typing
    /// that stops at once (an assistant between its reply and the end of its run) doesn't add the row and take it away
    /// again; typing that answers the user's message just sent shows at once, with the sent message.
    private func updateTypingRow(_ names: [String]) {
        typingRowChange?.cancel()
        typingRowChange = nil
        typingAfterFlight = nil
        let isShown = list.ids.last == Self.typingRow
        if flyingKey != nil, !names.isEmpty, !isShown {
            typingAfterFlight = names
            return
        }
        if names.isEmpty {
            typingNames = []
            if isShown { changeTypingRow(after: 0.15, names: []) }
        } else if isShown || Date().timeIntervalSince(followedLatestAt) < 1 {
            typingNames = names
            applyTypingRow()
        } else {
            changeTypingRow(after: 0.25, names: names)
        }
    }

    private func changeTypingRow(after delay: TimeInterval, names: [String]) {
        let change = DispatchWorkItem { [weak self] in
            self?.typingRowChange = nil
            self?.typingNames = names
            self?.applyTypingRow()
        }
        typingRowChange = change
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: change)
    }

    private func applyTypingRow() {
        var rows = list.ids
        let isShown = rows.last == Self.typingRow
        switch (isShown, showsTypingRow) {
        case (false, true): rows.append(Self.typingRow)
        case (true, false): rows.removeLast()
        case (true, true):
            reconfigure([Self.typingRow])
            return
        case (false, false): return
        }
        guard !rows.isEmpty else { return }
        list.apply(ids: rows, anchor: anchor(growingUp: true), animated: hasScrolledInitially)
        updateJumpToLatestButton()
    }

    private func configureReplyPreview() {
        let bar = UIView()
        bar.backgroundColor = .link
        bar.layer.cornerRadius = 1.5
        bar.widthAnchor.constraint(equalToConstant: 3).isActive = true
        replyPreviewName.font = UIFont.preferredFont(forTextStyle: .footnote).withWeight(.semibold)
        replyPreviewName.textColor = .link
        replyPreviewText.font = .preferredFont(forTextStyle: .footnote)
        replyPreviewText.textColor = .secondaryLabel
        let labels = UIStackView(arrangedSubviews: [replyPreviewName, replyPreviewText])
        labels.axis = .vertical
        labels.spacing = 1
        let cancel = replyPreviewCancel
        cancel.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        cancel.tintColor = .secondaryLabel
        cancel.accessibilityLabel = "Cancel Reply"
        cancel.setContentHuggingPriority(.required, for: .horizontal)
        cancel.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if editingMessage != nil {
                viewModel.cancelEditing()
            } else if forwarding != nil {
                viewModel.cancelForward()
            } else {
                viewModel.cancelReply()
            }
        }, for: .primaryActionTriggered)
        replyPreview.addArrangedSubview(bar)
        replyPreview.addArrangedSubview(labels)
        replyPreview.addArrangedSubview(cancel)
        replyPreview.spacing = 8
        replyPreview.alignment = .fill
        replyPreview.isLayoutMarginsRelativeArrangement = true
        replyPreview.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 0, trailing: 4)
        replyPreview.isHidden = true
        // Tapping a reply or an edit scrolls to its message, which may be far back; a forward's is in another chat.
        labels.isUserInteractionEnabled = true
        labels.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(replyPreviewTapped)))
    }

    @objc private func replyPreviewTapped() {
        guard forwarding == nil, editingMessage != nil || replyingTo != nil else { return }
        Task { await viewModel.showComposerReference() }
    }

    private func presentReminderDatePicker(for message: ChatMessage, in reminders: any ChatReminders) {
        let picker = UIHostingController(rootView: ChatReminderDatePicker(
            onSet: { [weak self] date in
                self?.dismiss(animated: true)
                self?.remind(of: message, in: reminders, at: date, delay: nil)
            },
            onCancel: { [weak self] in self?.dismiss(animated: true) },
        ))
        picker.sheetPresentationController?.detents = [.large()]
        present(picker, animated: true)
    }

    private func remind(of message: ChatMessage, in reminders: any ChatReminders, at dueDate: Date, delay: ChatReminderDelay?) {
        Task {
            do {
                try await reminders.schedule(message, dueDate: dueDate, delay: delay)
            } catch {
                let alert = UIAlertController(title: "Reminder Not Set", message: error.localizedDescription, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                present(alert, animated: true)
            }
        }
    }

    private func beginReply(to id: String) {
        guard let message = messagesById[id] else { return }
        viewModel.startReply(to: message)
        textView.becomeFirstResponder()
    }

    private func beginEditing(_ id: String) {
        guard let message = messagesById[id] else { return }
        viewModel.startEditing(message)
        textView.becomeFirstResponder()
    }

    private func beginForking(_ id: String) {
        guard let message = messagesById[id] else { return }
        viewModel.startForking(message)
        textView.becomeFirstResponder()
    }

    private func confirmDelete(_ id: String) {
        // A message the adapter still shows as sending, such as one waiting for an assistant, never arrives.
        let waiting = messagesById[id]?.isSending == true
        let alert = UIAlertController(title: "Delete Message?", message: waiting ? "It won't be sent." : "This deletes the message for everyone in the chat.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete Message", style: .destructive) { [weak self] _ in
            guard let self, let message = messagesById[id] else { return }
            Task { await self.viewModel.delete(message) }
        })
        present(alert, animated: true)
    }

    /// Reconfigures messages whose reminder changed, and those with one, whose "Due in" moves on.
    private func reloadReminders() {
        guard let reminders = viewModel.reminders else { return }
        let old = reminderDates
        reminderDates = reminders.dueDates()
        reconfigure(Set(Set(old.keys).union(reminderDates.keys).map(rowId(for:)).filter(list.contains)))
    }

    private func revealSpoilers(of id: String) {
        guard revealedSpoilers.insert(id).inserted else { return }
        reconfigure([rowId(for: id)])
    }

    private func transcription(of previewId: String, in messageId: String) -> ChatVoiceView.Transcription? {
        guard viewModel.canTranscribeVoice else { return nil }
        let state: ChatVoiceView.Transcription.State = if transcribingVoices.contains(messageId) {
            .transcribing
        } else if let transcript = viewModel.transcript(ofMessage: messageId) {
            hiddenTranscripts.contains(messageId) ? .hidden(transcript) : .shown(transcript)
        } else if let reason = failedTranscripts[messageId] {
            .failed(reason)
        } else {
            .none
        }
        return ChatVoiceView.Transcription(
            state: state,
            transcribe: { [weak self] language in self?.transcribe(previewId, in: messageId, language: language) },
            toggle: { [weak self] in
                guard let self else { return }
                if hiddenTranscripts.remove(messageId) == nil {
                    hiddenTranscripts.insert(messageId)
                }
                reconfigureTranscript(of: messageId)
            },
        )
    }

    /// "Transcribe In" the languages of the app's own transcriber, while it has any, for a voice message.
    private func transcriptionMenu(for message: ChatMessage) -> ChatMessageMenu.Item? {
        guard viewModel.canTranscribeVoice, !message.isDeleted, !transcribingVoices.contains(message.id),
              let languages = ChatKit.voiceTranscriber?.languages, !languages.isEmpty,
              let previewId = message.embeds.lazy.compactMap({ embed -> String? in
                  if case let .voice(previewId, _, _) = embed { previewId } else { nil }
              }).first
        else { return nil }
        let current = viewModel.transcript(ofMessage: message.id)?.locale
        return .submenu(title: "Transcribe In", image: UIImage(systemName: "text.bubble"), children: languages.map { language in
            ChatMessageMenu.Action(title: ChatTranscript.languageName(language), isOn: language.identifier == current) { [weak self] in
                self?.transcribe(previewId, in: message.id, language: language)
            }
        })
    }

    private func transcribe(_ previewId: String, in messageId: String, language: Locale?) {
        guard transcribingVoices.insert(messageId).inserted else { return }
        failedTranscripts[messageId] = nil
        hiddenTranscripts.remove(messageId)
        reconfigureTranscript(of: messageId)
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await viewModel.transcribeVoice(previewId, ofMessage: messageId, language: language)
            } catch {
                failedTranscripts[messageId] = switch error as? ChatTranscriptionError {
                case .noSpeech: "No speech heard"
                case .notUnderstood: "Couldn't make it out in your languages"
                case .unsupportedLanguage: "None of your languages can be transcribed"
                case .audioUnavailable: "The voice message couldn't be loaded"
                case .unavailable: "This device can't transcribe"
                case nil: "Couldn't transcribe"
                }
            }
            transcribingVoices.remove(messageId)
            reconfigureTranscript(of: messageId)
        }
    }

    /// Draws a voice message again as its transcript comes or goes: the bubble grows or shrinks in place and the
    /// messages around it move with it.
    private func reconfigureTranscript(of id: String) {
        reconfigure([rowId(for: id)], animated: view.window != nil)
    }

    private func toggleEmbed(_ index: Int, of id: String) {
        let key = "\(id)|\(index)"
        let isExpanding = expandedEmbeds.remove(key) == nil
        if isExpanding {
            expandedEmbeds.insert(key)
        }
        let row = rowId(for: id)
        guard list.contains(row) else { return }
        reconfigure([row], animated: true)
        // An opened message near the bottom grows under the composer; bring its end into view.
        if isExpanding, let frame = list.frame(of: row), frame.maxY > list.visibleBottom {
            list.scroll(to: .item(row, .bottom), animated: true)
        }
    }

    private func toggleReaction(_ emoji: String, on id: String) {
        guard viewModel.canReact, !viewModel.isQuickLook, let message = messagesById[id], !message.isNotice, !message.isDeleted else { return }
        reactionHaptic.selectionChanged()
        if !viewModel.yourEmojis(on: id).contains(emoji) {
            recentReactions.use(emoji)
        }
        Task { await viewModel.toggleReaction(emoji, on: id) }
    }

    private func presentReactionPicker(for id: String) {
        let picker = ChatReactionPickerViewController(
            selected: Set(viewModel.yourEmojis(on: id)),
            emojis: viewModel.reactionChoices ?? ChatReactionPickerViewController.commonEmojis,
            customEmojis: viewModel.customEmojis.values.filter { !$0.isHidden },
        ) { [weak self] emoji in
            self?.toggleReaction(emoji, on: id)
        }
        if let sheet = picker.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(picker, animated: true)
    }

    private static let reactionTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    /// Long press or right-click on a reaction chip: who reacted with that emoji, oldest first, each with when.
    private func reactionMenu(pressed emoji: String, on id: String) -> UIMenu? {
        guard messagesById[id]?.isNotice == false else { return nil }
        let rows = viewModel.reactors(of: emoji, on: id).map { reactor in
            let action = UIAction(title: reactor.isYou ? "You" : ChatRedaction.name(reactor.user.name), image: reactorImage(for: reactor.user)) { _ in }
            action.subtitle = reactor.date.map(Self.reactionTimeFormatter.string(from:))
            return action
        }
        return rows.isEmpty ? nil : UIMenu(children: rows)
    }

    /// Loads the avatars of a shown message's reactors, so the chip's long-press list has them. The chat itself
    /// only loads avatars beside incoming bubbles, which never includes your own.
    private func prefetchReactorAvatars(on message: ChatMessage) {
        guard let totals = reactionTotals[message.id] else { return }
        let urls = totals.flatMap { viewModel.reactors(of: $0.emoji, on: message.id) }.compactMap { viewModel.avatarURL(for: $0.user) }
        for url in urls where ImageCache.shared.image(for: url) == nil && avatarPrefetches.insert(url).inserted {
            Task {
                guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) else {
                    avatarPrefetches.remove(url)
                    return
                }
                ImageCache.shared.setImage(image, for: url)
            }
        }
    }

    /// The reactor's avatar when it is already loaded, otherwise initials on their color, like the chat's avatars.
    private func reactorImage(for user: ChatUser) -> UIImage {
        let size = CGSize(width: 28, height: 28)
        let photo = viewModel.avatarURL(for: user).flatMap { ImageCache.shared.image(for: $0) }
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            let rect = CGRect(origin: .zero, size: size)
            UIBezierPath(ovalIn: rect).addClip()
            if let photo {
                let scale = max(size.width / photo.size.width, size.height / photo.size.height)
                let drawn = CGSize(width: photo.size.width * scale, height: photo.size.height * scale)
                photo.draw(in: CGRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2, width: drawn.width, height: drawn.height))
                return
            }
            ChatUserColor.color(for: user.id).setFill()
            UIRectFill(rect)
            let initials = ChatRedaction.name(user.name).split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased() as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: UIColor.white]
            let textSize = initials.size(withAttributes: attributes)
            initials.draw(at: CGPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2), withAttributes: attributes)
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    /// Reconfigures only the messages whose totals changed.
    /// The user's messages show sending, then sent, then seen where the network reports it: the clock turns into a
    /// check in place, so the bubble keeps its size once the network confirms it.
    private func status(of message: ChatMessage) -> ChatMessageStatus? {
        guard message.isOwn, message.isUserMessage, !message.isDeleted else { return nil }
        if message.isSending { return .sending }
        return viewModel.receipt(for: message) == .seen ? .seen : .sent
    }

    /// Re-renders the messages whose receipt changed; their size stays, since the time keeps room for the checks.
    private func applyReceipts(_ receipts: [String: ChatReceipt]) {
        let changedIds = Set(receipts.keys).union(shownReceipts.keys).filter { receipts[$0] != shownReceipts[$0] }
        shownReceipts = receipts
        guard !changedIds.isEmpty else { return }
        // Emitted in willSet, so the cells read the view model's new receipts a turn later.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            reconfigure(Set(changedIds.map(rowId(for:)).filter(list.contains)))
        }
    }

    private func applyReactionTotals(_ totals: [String: [ChatReaction]]) {
        if isShowingContextMenu {
            pendingReactionTotals = totals
            return
        }
        let changedIds = Set(totals.keys).union(reactionTotals.keys).filter { totals[$0] != reactionTotals[$0] }
        reactionTotals = totals
        guard !changedIds.isEmpty else { return }
        reconfigure(Set(changedIds.map(rowId(for:)).filter(list.contains)), animated: true)
    }
}

/// Floating glass backgrounds: Liquid Glass on iOS 26, a thin material before it.
enum ChatGlass {
    static func make(cornerRadius: CGFloat) -> UIVisualEffectView {
        let view: UIVisualEffectView
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect()
            effect.isInteractive = true
            view = UIVisualEffectView(effect: effect)
            view.cornerConfiguration = .uniformCorners(radius: .fixed(cornerRadius))
        } else {
            view = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
            view.layer.cornerRadius = cornerRadius
            view.layer.cornerCurve = .continuous
            view.clipsToBounds = true
        }
        return view
    }
}

enum ChatImageEncoding {
    /// Downscales to at most 2048pt on the long edge and encodes as JPEG, which every upload server accepts.
    static func jpeg(from image: UIImage, maxDimension: CGFloat = 2048) -> Data? {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxDimension else { return image.jpegData(compressionQuality: 0.85) }
        let scale = maxDimension / longest
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: 0.85)
    }
}

extension UIView {
    func pinToEdges(of container: UIView) {
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: container.topAnchor),
            bottomAnchor.constraint(equalTo: container.bottomAnchor),
            leadingAnchor.constraint(equalTo: container.leadingAnchor),
            trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
    }
}

extension UIFont {
    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard let descriptor = fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(traits)) else { return self }
        return UIFont(descriptor: descriptor, size: 0)
    }

    func monospacedDigits() -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([.featureSettings: [[
            UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
            UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector,
        ]]])
        return UIFont(descriptor: descriptor, size: 0)
    }

    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFont(descriptor: descriptor, size: 0)
    }
}

extension ChatViewController: ChatListViewDelegate {
    private func configure(_ cell: ChatMessageCell, for id: String) {
        guard let message = messagesById[id], let index = indexById[id] else { return }
        let layout = bubbleLayout(at: index)
        let reply = message.replyToId.map(replyQuote(for:))
        prefetchReactorAvatars(on: message)
        // The flight is keyed by item, which stays the sending copy's id once the network confirms the message: a
        // confirmation arriving mid-flight must keep the cell hidden under the flying bubble.
        cell.bubbleView.alpha = id == focusedMessageId || itemKey(for: id) == flyingKey ? 0 : 1
        let availableWidth = cell.bounds.width > 0 ? cell.bounds.width : view.bounds.width
        cell.configure(
            message: message,
            layout: layout,
            reply: reply,
            avatarURL: layout.showsAvatar ? viewModel.avatarURL(for: message.sender) : nil,
            body: attributedBody(for: message, isOwn: layout.isOwn),
            embeds: message.isDeleted ? [] : message.embeds,
            reactions: message.isDeleted ? [] : reactionTotals[id] ?? [],
            actions: ChatMessageCell.Actions(
                canReply: viewModel.canReply && !viewModel.isQuickLook && message.isUserMessage && !message.isDeleted,
                reply: { [weak self] in self?.beginReply(to: id) },
                toggleReaction: { [weak self] emoji in self?.toggleReaction(emoji, on: id) },
                showReplyTarget: { [weak self] in
                    // A quote whose original the server no longer keeps has nowhere to go.
                    guard let self, let target = message.replyToId, !viewModel.isUnavailableReference(target) else { return }
                    Task { await self.viewModel.jump(to: target) }
                },
                reactionMenu: { [weak self] emoji in self?.reactionMenu(pressed: emoji, on: id) },
                showProfile: { [weak self] in self?.showProfile(message.sender) },
                showImage: { [weak self] url, alt, image in
                    guard let self, !openInAppViewer(url, of: id) else { return }
                    present(ChatImageViewerController(url: url, image: image, alt: alt, onAttach: attachEditedImage(named: url)), animated: true)
                },
                playVideo: { [weak self] url in
                    guard let self, !openInAppViewer(url, of: id) else { return }
                    playVideo(url)
                },
                openFile: { [weak self] url, filename in await self?.openFile(url, filename: filename) },
                audioPlayer: audioPlayer,
                previewURL: { [weak self] id in await self?.viewModel.audioPreviewURL(for: id) },
                transcription: { [weak self] previewId in self?.transcription(of: previewId, in: id) },
                showMentionedUser: { [weak self] userId in
                    // The profile fills in what the network knows about the user.
                    self?.showProfile(ChatUser(id: userId, name: nil, avatarURL: nil))
                },
                openLink: { [weak self] url in self?.openLink(url) },
                revealSpoilers: { [weak self] in self?.revealSpoilers(of: id) },
                isEmbedExpanded: { [weak self] index in self?.expandedEmbeds.contains("\(id)|\(index)") ?? false },
                toggleEmbed: { [weak self] index in self?.toggleEmbed(index, of: id) },
                customEmoji: { [weak self] key in self?.viewModel.customEmojis[key] },
                customEmojiImageDidLoad: { [weak self] in self?.customEmojiImagesDidLoad() },
                canUseButton: { [weak self] button in self?.viewModel.canUse(button, on: message) ?? false },
                useButton: { [weak self] button in await self?.use(button, on: id) },
            ),
            status: status(of: message),
            statusKey: itemKey(for: id),
            reminderDue: message.isDeleted ? nil : reminderDates[id],
            availableWidth: availableWidth,
        )
    }

    func chatList(_: ChatListView, kindOf id: String) -> String {
        switch id {
        case Self.dividerRow: RowKind.divider
        case Self.typingRow: RowKind.typing
        default: id.hasPrefix("m:") ? RowKind.message : RowKind.day
        }
    }

    func chatList(_: ChatListView, makeViewOfKind kind: String) -> UIView {
        switch kind {
        case RowKind.divider: ChatUnreadDividerCell(frame: .zero)
        case RowKind.typing: ChatTypingCell(frame: .zero)
        case RowKind.day: ChatDateHeaderView(frame: .zero)
        default: ChatMessageCell(frame: .zero)
        }
    }

    func chatList(_: ChatListView, configure view: UIView, for id: String) {
        if let cell = view as? ChatMessageCell, let messageId = messageId(ofRow: id) {
            configure(cell, for: messageId)
        } else if let cell = view as? ChatTypingCell {
            let user = typingNames.first.flatMap { viewModel.typingUser(named: $0) }
            cell.configure(names: typingNames, user: user, avatarURL: user.flatMap { viewModel.avatarURL(for: $0) }, showsNames: viewModel.showsSenderNames)
        } else if let header = view as? ChatDateHeaderView, let day = days[id] {
            header.configure(day: day)
        }
    }

    func chatList(_: ChatListView, willReuse view: UIView) {
        (view as? ChatListRowView)?.prepareForReuse()
    }

    func chatListAnchorForLayout(_: ChatListView) -> ChatListView.Anchor? {
        guard hasScrolledInitially else { return nil }
        return holdsListThroughLayout ? .visible(.top) : anchor()
    }

    func chatListWillBeginDragging(_: ChatListView) {
        userHasScrolled = true
        isAnchoredToDivider = false
        viewModel.holdSummaryWhileScrolling(true)
    }

    func chatListDidEndScrolling(_: ChatListView) {
        viewModel.holdSummaryWhileScrolling(false)
    }

    func chatListDidScroll(_ list: ChatListView) {
        // Only the user's own scrolling changes whether the list follows new messages.
        if list.scrollView.isDragging || list.scrollView.isDecelerating {
            isPinnedToBottom = isNearBottom
        }
        updateJumpToLatestButton()
        loadMoreIfNeeded()
        reportVisibleRead()
        updateFloatingDateHeader()
        showDateHeaders()
    }
}

extension ChatViewController: UIGestureRecognizerDelegate {
    /// Holding to record starts only on the microphone button while it shows.
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture === holdToRecordGesture else { return true }
        let button = voiceButton
        return !button.isHidden && button.isEnabled && !textRow.isHidden && !voiceRecorder.isRecording
            && button.bounds.insetBy(dx: -6, dy: -6).contains(gesture.location(in: button))
    }

    /// The tap that brings the keyboard back alongside the text view's own.
    func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool {
        true
    }
}

/// Picks when a message goes, for a send action that `asksForDate`: a date and time from a minute from now.
private final class ChatSendDatePicker: UIViewController {
    private let picker = UIDatePicker()
    private let onPick: (Date) -> Void

    init(title: String, onPick: @escaping (Date) -> Void) {
        self.onPick = onPick
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        picker.datePickerMode = .dateAndTime
        picker.preferredDatePickerStyle = .inline
        picker.minimumDate = Date().addingTimeInterval(60)
        picker.date = Date().addingTimeInterval(60 * 60)
        picker.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(picker)
        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            picker.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            picker.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
        ])
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Send", primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            let date = picker.date
            dismiss(animated: true) { [onPick] in onPick(date) }
        })
    }
}
