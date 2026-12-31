import Foundation
import ImageIO

/// Someone shown in a chat: a message sender, reactor, or mention suggestion.
public struct ChatUser: Hashable, Identifiable, Codable, Sendable {
    public let id: String
    public let name: String
    public let avatarURL: URL?
    /// System senders, such as server notices, render as centered captions instead of bubbles.
    public let isSystem: Bool

    public init(id: String, name: String?, avatarURL: URL?, isSystem: Bool = false) {
        self.id = id
        self.name = name.flatMap { $0.isEmpty ? nil : $0 } ?? id
        self.avatarURL = avatarURL
        self.isSystem = isSystem
    }
}

/// When someone was last online: exact for people who share it, otherwise only roughly (as Telegram reports it).
public enum ChatPresence: Codable, Hashable, Sendable {
    case online
    case lastSeen(Date)
    case recently
    case lastWeek
    case lastMonth
    case unknown

    /// "online", "last seen 5 minutes ago", or roughly when the exact time is private.
    public var text: String {
        switch self {
        case .online: "online"
        case let .lastSeen(date): "last seen \(Self.lastSeenTime(date))"
        case .recently: "last seen recently"
        case .lastWeek: "last seen within a week"
        case .lastMonth: "last seen within a month"
        case .unknown: "last seen a long time ago"
        }
    }

    /// "just now" within a minute (and for a time just ahead of this device's clock), else "5 minutes ago".
    public static func lastSeenTime(_ date: Date, now: Date = .now) -> String {
        now.timeIntervalSince(date) < 60 ? "just now" : date.formatted(.relative(presentation: .named))
    }
}

/// How a sticker's file is drawn.
public enum ChatStickerFormat: String, Codable, Hashable, Sendable {
    /// A still image, such as WebP.
    case image
    /// A gzipped Lottie animation (Telegram's TGS), drawn by `LottieAnimation`.
    case lottie
    /// A VP9 WebM video with an alpha channel.
    case video
}

/// A sticker: in a message (`ChatEmbed.sticker`) or offered to send (`ChatStickerSending`).
public struct ChatSticker: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    /// The whole file, loaded through `URLSession` (a network's own scheme, such as `tgfile:`, included).
    public let url: URL
    public let format: ChatStickerFormat
    /// A still shown while the file loads, and in its place when the format can't be drawn here.
    public let posterURL: URL?
    /// Width / height.
    public let aspectRatio: Double
    /// The emoji it stands for, read by VoiceOver and in previews.
    public let alt: String?

    public init(id: String, url: URL, format: ChatStickerFormat, posterURL: URL?, aspectRatio: Double, alt: String?) {
        self.id = id
        self.url = url
        self.format = format
        self.posterURL = posterURL
        self.aspectRatio = aspectRatio
        self.alt = alt
    }

    /// "😀 Sticker", for previews and the Chats list.
    public var label: String {
        [alt, "Sticker"].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// One of the user's sticker sets, offered in the sticker picker. `stickers` is `nil` until loaded
/// (`ChatStickerSending.stickers(inSet:)`).
public struct ChatStickerSet: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    /// The picker's tab for the set.
    public let cover: ChatSticker?
    /// How many stickers it has, so the picker can hold their place before they load.
    public let count: Int
    public let stickers: [ChatSticker]?

    public init(id: String, title: String, cover: ChatSticker?, count: Int, stickers: [ChatSticker]?) {
        self.id = id
        self.title = title
        self.cover = cover
        self.count = stickers?.count ?? count
        self.stickers = stickers
    }
}

/// Rich content shown in a message bubble.
public enum ChatEmbed: Hashable, Sendable {
    /// An image sized from `aspectRatio` (width / height). Media that `opensViewer` fills the bubble and opens
    /// full screen; a preview image sits inside the padding and opens `link`.
    case image(url: URL, aspectRatio: Double?, alt: String?, link: URL?, opensViewer: Bool)
    /// An attachment that is still uploading.
    case pending(title: String)
    /// A tappable card. `imageURL` shows a thumbnail, such as album artwork, in place of the symbol.
    case card(title: String, subtitle: String?, systemImage: String, imageURL: URL?, link: URL?)
    /// A song or other audio with artwork and an inline preview, which plays from `audioPreviewURL(for:)`;
    /// tapping elsewhere on the card opens `link`.
    case audio(previewId: String, title: String, subtitle: String?, detail: String?, imageURL: URL?, link: URL?)
    /// A message from elsewhere, such as one a link points at, drawn like a reply quote: who sent it where
    /// (`title`) and its text, a few lines until tapped open. Tapping the title opens `link`.
    case message(title: String, text: String, link: URL?)
    /// A video shown by its poster, which plays full screen when tapped. `url` loads the whole file through
    /// `URLSession` (a network's own scheme, such as `tgfile:`, included); a GIF plays muted and looped in the
    /// bubble. `duration` is preformatted, such as "1:05".
    case video(url: URL, posterURL: URL?, aspectRatio: Double?, duration: String?, isGIF: Bool)
    /// A file that opens in Quick Look when tapped; `url` loads it through `URLSession`, and `filename` names it
    /// so the preview knows its type.
    case file(url: URL, filename: String, subtitle: String?, thumbnailURL: URL?)
    /// A voice message: a play button by its waveform (levels from 0 to 1, empty when the network sends none) and
    /// its length in seconds. It plays from `audioPreviewURL(for:)`, like `.audio`.
    case voice(previewId: String, duration: Double?, waveform: [Double])
    /// A sticker, drawn without a bubble and animated when its format allows.
    case sticker(ChatSticker)
    /// A link's preview with large media, such as a post's photos or video: drawn like a `.card`, with the media
    /// across it to page through in place. `media` holds `.image` (with `opensViewer`) and `.video` embeds, in order;
    /// tapping one opens it as in a message, and tapping the title opens `link`.
    case linkPreview(title: String, subtitle: String?, link: URL?, media: [ChatEmbed])
    /// A post from a social network, drawn as a post rather than a link: its author, the text in full, its media and
    /// the post it quotes.
    case post(ChatPost)
    /// A step of work, such as an assistant's thinking or a tool it ran, drawn as a compact chip. A message whose
    /// only content is activities goes without a bubble or time: its chips stand in the chat on their own.
    case activity(ChatActivity)
}

/// A step of work (`ChatEmbed.activity`), drawn as a plain row: a symbol and a title on one line, glimmering while it
/// runs, a warning when it failed, and a chevron when it opens. Tapping opens `link`, or opens the row to show
/// `steps` (a group, such as "Read 2 files, ran a command") as rows of their own, or `detail` under the title.
public struct ChatActivity: Hashable, Sendable {
    public enum State: Hashable, Sendable {
        case running
        case done
        case failed
    }

    public let title: String
    public let systemImage: String
    public let detail: String?
    public let state: State
    public let link: URL?
    /// The steps a group summarizes, each opening on its own.
    public let steps: [ChatActivity]

    public init(title: String, systemImage: String, detail: String? = nil, state: State = .done, link: URL? = nil, steps: [ChatActivity] = []) {
        self.title = title
        self.systemImage = systemImage
        self.detail = detail
        self.state = state
        self.link = link
        self.steps = steps
    }

    var searchableParts: [String] {
        [title, detail ?? ""] + steps.flatMap(\.searchableParts)
    }
}

/// A social network post shared into a chat (`ChatEmbed.post`).
public struct ChatPost: Hashable, Sendable {
    public let authorName: String
    /// Shown after the name as written, such as "@alice".
    public let authorHandle: String?
    public let authorAvatarURL: URL?
    /// Draws the network's verified badge beside the name.
    public let isVerified: Bool
    public let date: Date?
    public let text: String
    /// `.image` (with `opensViewer`) and `.video` embeds, paged through in place.
    public let media: [ChatEmbed]
    /// What tapping the author opens: the post on its network.
    public let link: URL?
    /// The network the post is from, whose icon (`ChatKit.networkIcon`) sits in the card's top corner.
    public let network: ChatNetwork?
    /// Replies, reposts and likes, shown along the bottom of the card; nil when the network doesn't say.
    public let counts: Counts?
    /// Held in an array, since a struct can't contain itself.
    private let quotedPosts: [ChatPost]

    /// A post's engagement; a count the network leaves out isn't shown.
    public struct Counts: Hashable, Sendable {
        public let replies: Int?
        public let reposts: Int?
        public let likes: Int?

        public init(replies: Int?, reposts: Int?, likes: Int?) {
            self.replies = replies
            self.reposts = reposts
            self.likes = likes
        }
    }

    /// The post this one quotes, drawn inside it.
    public var quoted: ChatPost? {
        quotedPosts.first
    }

    public init(
        authorName: String,
        authorHandle: String? = nil,
        authorAvatarURL: URL? = nil,
        isVerified: Bool = false,
        date: Date? = nil,
        text: String,
        media: [ChatEmbed] = [],
        link: URL? = nil,
        network: ChatNetwork? = nil,
        counts: Counts? = nil,
        quoted: ChatPost? = nil,
    ) {
        self.network = network
        self.counts = counts
        self.authorName = authorName
        self.authorHandle = authorHandle
        self.authorAvatarURL = authorAvatarURL
        self.isVerified = isVerified
        self.date = date
        self.text = text
        self.media = media
        self.link = link
        quotedPosts = quoted.map { [$0] } ?? []
    }

    /// "Post by Ada", for one-line previews.
    var summary: String {
        "Post by \(authorName)"
    }

    var searchableParts: [String] {
        [authorName, authorHandle ?? "", text] + (quoted?.searchableParts ?? [])
    }
}

/// A custom emoji a network marks by position over fallback text, such as a Telegram custom emoji entity, rather
/// than writing as a `:name:` key. `key` names it in the adapter's `ChatCustomEmojis` catalog.
public struct ChatMessageCustomEmoji: Hashable, Sendable {
    /// UTF-16 range in the message's text.
    public let range: NSRange
    public let key: String

    public init(range: NSRange, key: String) {
        self.range = range
        self.key = key
    }
}

/// A mention a network marks by position rather than writing as `@user_id`, such as a Telegram name mention.
public struct ChatMessageMention: Hashable, Sendable {
    /// UTF-16 range in the message's text.
    public let range: NSRange
    /// What tapping it shows, as a profile: the network's user id, or one it still has to look up.
    public let userId: String

    public init(range: NSRange, userId: String) {
        self.range = range
        self.userId = userId
    }
}

/// One message as the chat shows it. Each network maps its own messages to this.
public struct ChatMessage: Hashable, Identifiable, Sendable {
    /// Stable across edits; replies and reactions refer to it.
    public let id: String
    public let sender: ChatUser
    public let timestamp: Date?
    public let text: String?
    /// Markdown, rendered without raw HTML.
    public let isMarkdown: Bool
    /// Settable here so links can be drawn as what `ChatKit.resolveLink` returns.
    public internal(set) var embeds: [ChatEmbed]
    public let replyToId: String?
    public let isDeleted: Bool
    public let isOwn: Bool
    /// A transient notice outside the history: it can't be replied to, reacted to, or marked read.
    public let isNotice: Bool
    /// Sent by the user and not yet confirmed by the network: shown at once, with a sending indicator.
    public let isSending: Bool
    /// Parts of `text` hidden until tapped (UTF-16 ranges); plain text only.
    public let spoilers: [NSRange]
    /// Mentions in `text` by position; plain text only.
    public let mentions: [ChatMessageMention]
    /// Custom emoji in `text` by position, drawn over the fallback emoji they cover; plain text only.
    public let customEmojis: [ChatMessageCustomEmoji]
    /// Changed since it was sent, where the network says so; shown as "edited" by the time.
    public let isEdited: Bool
    /// Rows of buttons under the message, such as a bot's inline keyboard.
    public let buttons: [[ChatMessageButton]]
    /// Set when the network marks the message as forwarded from another chat.
    public let forwardedFrom: ChatForwardOrigin?

    public init(
        id: String,
        sender: ChatUser,
        timestamp: Date?,
        text: String?,
        isMarkdown: Bool = false,
        embeds: [ChatEmbed] = [],
        replyToId: String? = nil,
        isDeleted: Bool = false,
        isOwn: Bool,
        isNotice: Bool = false,
        isSending: Bool = false,
        spoilers: [NSRange] = [],
        mentions: [ChatMessageMention] = [],
        customEmojis: [ChatMessageCustomEmoji] = [],
        isEdited: Bool = false,
        buttons: [[ChatMessageButton]] = [],
        forwardedFrom: ChatForwardOrigin? = nil,
    ) {
        self.id = id
        self.sender = sender
        self.timestamp = timestamp
        self.text = text
        self.isMarkdown = isMarkdown
        self.embeds = embeds
        self.replyToId = replyToId
        self.isDeleted = isDeleted
        self.isOwn = isOwn
        self.isNotice = isNotice
        self.isSending = isSending
        self.spoilers = spoilers
        self.mentions = mentions
        self.customEmojis = customEmojis
        self.isEdited = isEdited
        self.buttons = buttons
        self.forwardedFrom = forwardedFrom
    }

    /// The message with `image` in place of its first image or pending upload, such as the picked file for a
    /// message the user just sent.
    func showing(_ image: ChatEmbed) -> ChatMessage {
        var embeds = embeds
        if let index = embeds.firstIndex(where: {
            switch $0 {
            case .image, .pending: true
            default: false
            }
        }) {
            embeds[index] = image
        } else {
            return self
        }
        return ChatMessage(
            id: id, sender: sender, timestamp: timestamp, text: text, isMarkdown: isMarkdown, embeds: embeds,
            replyToId: replyToId, isDeleted: isDeleted, isOwn: isOwn, isNotice: isNotice, isSending: isSending,
            spoilers: spoilers, mentions: mentions, customEmojis: customEmojis, isEdited: isEdited, buttons: buttons,
            forwardedFrom: forwardedFrom,
        )
    }

    /// The message with the text of an edit that is still saving. Ranges into the old text no longer apply.
    func editing(to text: String) -> ChatMessage {
        ChatMessage(
            id: id, sender: sender, timestamp: timestamp, text: text, isMarkdown: isMarkdown, embeds: embeds,
            replyToId: replyToId, isDeleted: isDeleted, isOwn: isOwn, isNotice: isNotice, isSending: isSending,
            isEdited: true, buttons: buttons, forwardedFrom: forwardedFrom,
        )
    }

    /// Whether it is a real message someone sent, rather than a notice or system caption.
    public var isUserMessage: Bool {
        !isNotice && !sender.isSystem
    }

    /// One line describing the message, for reply quotes and the composer's reply preview.
    public var previewText: String {
        if isDeleted { return "Message deleted" }
        if let text, !text.isEmpty { return SpoilerText.mask(text, ranges: spoilers) }
        for embed in embeds {
            switch embed {
            case .image: return "Photo"
            case let .video(_, _, _, _, isGIF): return isGIF ? "GIF" : "Video"
            case let .file(_, filename, _, _): return filename
            case .voice: return "Voice message"
            case let .sticker(sticker): return sticker.label
            case let .card(title, _, _, _, _), let .message(title, _, _), let .linkPreview(title, _, _, _): return title
            case let .audio(_, title, _, _, _, _): return title
            case let .post(post): return post.summary
            case let .pending(title): return title
            case let .activity(activity): return activity.title
            }
        }
        return "Attachment"
    }
}

/// A button under a message, such as one of a bot's inline keyboard.
public struct ChatMessageButton: Hashable, Sendable {
    public enum Action: Hashable, Sendable {
        /// Opens the link, after showing where it goes.
        case link(URL)
        /// Copies the text.
        case copy(String)
        /// Asks the network to act (`ChatButtonPressing`), such as a bot's callback.
        case press
        /// One the app can't perform, such as paying or opening a mini app; shown dimmed.
        case unsupported
    }

    /// Unique within the message.
    public let id: String
    public let title: String
    public let action: Action

    public init(id: String, title: String, action: Action) {
        self.id = id
        self.title = title
        self.action = action
    }
}

/// What the network says after a button is pressed; any change to the message arrives as usual.
public struct ChatButtonAnswer: Hashable, Sendable {
    /// Shown briefly, or until dismissed when `isAlert`.
    public let text: String?
    public let isAlert: Bool
    /// A link to open, such as a game.
    public let url: URL?

    public init(text: String?, isAlert: Bool, url: URL?) {
        self.text = text
        self.isAlert = isAlert
        self.url = url
    }
}

/// A display total for one emoji on one message.
public struct ChatReaction: Hashable, Sendable {
    public let emoji: String
    public let count: Int
    public let includesYou: Bool

    public init(emoji: String, count: Int, includesYou: Bool) {
        self.emoji = emoji
        self.count = count
        self.includesYou = includesYou
    }
}

/// A picture a network defines for a `:name:` key, which reactions and message text use like an emoji.
public struct ChatCustomEmoji: Hashable, Codable, Sendable {
    public let key: String
    public let url: URL
    /// A still copy of an animated image.
    public let staticURL: URL?
    public let alt: String?
    /// Width / height; square when the network doesn't say.
    public let aspectRatio: Double
    /// Groups the picker.
    public let category: String?
    /// More words to find it by.
    public let tags: [String]
    /// Rendered, but not offered in the picker or suggestions.
    public let isHidden: Bool

    public init(key: String, url: URL, staticURL: URL? = nil, alt: String? = nil, aspectRatio: Double = 1, category: String? = nil, tags: [String] = [], isHidden: Bool = false) {
        self.key = key
        self.url = url
        self.staticURL = staticURL
        self.alt = alt
        self.aspectRatio = aspectRatio
        self.category = category
        self.tags = tags
        self.isHidden = isHidden
    }

    /// Chats show emoji as still images, so the still copy loads when there is one.
    public var imageURL: URL {
        staticURL ?? url
    }

    /// For VoiceOver and long presses.
    public var label: String {
        alt ?? key
    }

    /// The keys in text that the catalog has, left to right. At each `:`, the text up to the next `:` is a key
    /// when the catalog has it, and the scan continues after it; otherwise it continues at that next `:`. So
    /// `:a::b:` is two keys and `12:30:a:` is one.
    public static func ranges(in text: String, catalog: [String: ChatCustomEmoji]) -> [(range: NSRange, emoji: ChatCustomEmoji)] {
        guard !catalog.isEmpty else { return [] }
        let string = text as NSString
        var found: [(NSRange, ChatCustomEmoji)] = []
        var start = string.range(of: ":").location
        while start != NSNotFound {
            let rest = NSRange(location: start + 1, length: string.length - start - 1)
            let end = string.range(of: ":", range: rest).location
            guard end != NSNotFound else { break }
            let range = NSRange(location: start, length: end - start + 1)
            if let emoji = catalog[string.substring(with: range)] {
                found.append((range, emoji))
                let after = NSRange(location: end + 1, length: string.length - end - 1)
                start = string.range(of: ":", range: after).location
            } else {
                start = end
            }
        }
        return found
    }

    /// Emoji offered for a typed `:query`: every one for a bare `:`, else names starting with it first, then names
    /// and tags containing it.
    public static func suggestions(for query: String, in catalog: [String: ChatCustomEmoji], limit: Int = 40) -> [ChatCustomEmoji] {
        let offered = catalog.values.filter { !$0.isHidden }.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
        guard !query.isEmpty else { return Array(offered.prefix(limit)) }
        let prefix = offered.filter { $0.key.dropFirst().lowercased().hasPrefix(query.lowercased()) }
        let containing = offered.filter { emoji in
            !prefix.contains(emoji) && ([String(emoji.key.dropFirst().dropLast())] + emoji.tags).contains { $0.localizedCaseInsensitiveContains(query) }
        }
        return Array((prefix + containing).prefix(limit))
    }
}

/// Who reacted with an emoji, for a reaction chip's long-press list.
public struct ChatReactor: Hashable, Sendable {
    public let user: ChatUser
    public let date: Date?
    public let isYou: Bool

    public init(user: ChatUser, date: Date?, isYou: Bool) {
        self.user = user
        self.date = date
        self.isYou = isYou
    }
}

/// A file staged in the composer.
public struct ChatAttachment: Equatable, Sendable {
    public let data: Data
    public let mimeType: String
    public let filename: String
    public let isImage: Bool

    public init(data: Data, mimeType: String, filename: String, isImage: Bool) {
        self.data = data
        self.mimeType = mimeType
        self.filename = filename
        self.isImage = isImage
    }
}

/// How far one of the user's messages has got, for chats whose network reports it (`ChatReadReceipts`).
public enum ChatReceipt: Equatable, Sendable {
    /// The network has it; no one else has read it yet.
    case sent
    /// Someone else in the chat has read it.
    case seen
}

public enum ChatConnectionState: Equatable {
    case connecting
    case connected
    case disconnected(String?)
}

/// Where a link in a chat's messages points within that same chat.
/// How a place in a network reads where a message names it, such as a room's name for a link to the room or
/// for its `#room_id`. It's drawn like a mention.
public struct ChatPlaceLabel: Hashable, Sendable {
    public let text: String
    /// What a tap opens.
    public let url: URL

    public init(text: String, url: URL) {
        self.text = text
        self.url = url
    }
}

/// A place offered while typing a reference to one, such as a room after `#`.
public struct ChatReferenceSuggestion: Hashable, Sendable {
    /// What follows the prefix in the text, such as a `room_id`.
    public let reference: String
    public let title: String
    /// An SF Symbol for the kind of place.
    public let systemImage: String

    public init(reference: String, title: String, systemImage: String) {
        self.reference = reference
        self.title = title
        self.systemImage = systemImage
    }
}

public enum ChatLinkTarget: Equatable {
    /// The chat itself, which is already showing.
    case chat
    case message(String)
    case user(String)
}

/// What the shared chat screen shows and does: the screen's state and the behavior every chat shares (drafts,
/// polling, unread counting, the divider, read-marker debouncing, optimistic sending). `AdapterChatViewModel`,
/// its one subclass, drives it from a network's `ChatAdapter`; an action the adapter doesn't offer keeps the
/// no-op here, and the capability flags hide it from the UI.
@MainActor
public class ChatViewModel: ObservableObject {
    /// What the chat shows: the network's `history`, then the user's messages still sending.
    @Published public private(set) var messages: [ChatMessage] = [] {
        didSet {
            messagesById = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            reportSummary()
            if searchQuery != nil {
                refreshSearchMatches()
            }
        }
    }

    /// The network's messages, oldest first; each network sets this and `messages` follows.
    var history: [ChatMessage] = [] {
        didSet { composeMessages() }
    }

    @Published public internal(set) var state: ChatConnectionState = .connecting

    @Published public internal(set) var title: String
    @Published public internal(set) var subtitle: String
    /// The other person in a one-to-one chat, beside the title (`ChatInfo.avatarUserId`).
    @Published public internal(set) var avatarUserId: String?
    @Published public internal(set) var avatarURL: URL?
    /// The chat's picture from its Chats row, beside the title when no one person is named (`avatarUserId`),
    /// such as in groups and rooms.
    @Published public private(set) var rowAvatar: ChatTitleAvatar?
    @Published public internal(set) var hasEarlierMessages = false
    @Published public internal(set) var isLoadingEarlier = false
    /// True while showing a window of older history that doesn't reach the newest message.
    @Published public internal(set) var hasLaterMessages = false
    @Published public internal(set) var isLoadingLater = false
    @Published public internal(set) var isSending = false
    @Published public internal(set) var canAttach = false
    /// Whether the attachment sheet, the library, the camera and drops offer videos (`ChatVideoSending`).
    public internal(set) var attachesVideos = false
    @Published public internal(set) var canReact = false
    /// The only emoji the network takes as reactions; nil when it takes any.
    @Published public internal(set) var reactionChoices: [String]?
    /// The user can read this chat but not post to it, such as a guest on a read-only server.
    @Published public internal(set) var isReadOnly = false
    /// The adapter is doing work the user can stop (such as an assistant answering); the send button shows as stop.
    @Published public internal(set) var isBusy = false
    /// Per-message reaction totals, keyed by message id.
    @Published public internal(set) var reactions: [String: [ChatReaction]] = [:]
    /// Kept per chat across visits; an edit's text isn't kept.
    @Published public var draft = "" {
        didSet {
            if editingMessage == nil {
                draftStore.setDraft(draft, key: chatKey)
            }
        }
    }

    /// Files staged in the composer, in the order they were picked; each sends as its own message.
    @Published public var attachments: [ChatAttachment] = []
    /// How many files the composer stages at once.
    public static let maxAttachments = 10
    @Published public internal(set) var replyingTo: ChatMessage?
    /// A message from another chat waiting in the composer to be forwarded here; Send sends it after any text.
    @Published public internal(set) var forwarding: ChatForward?
    /// The user's message being edited (`startEditing(_:)`): the composer holds its text, and sending saves it.
    @Published public internal(set) var editingMessage: ChatMessage?
    /// The edit in the composer starts another chat (`startForking(_:)`) rather than changing the message. Set before
    /// `editingMessage`, which it means nothing without.
    @Published public internal(set) var isForking = false
    /// A message the view should scroll to and highlight, set by `jump(to:)`.
    @Published public internal(set) var jumpTarget: String?
    /// While set, the user is searching the chat (`beginSearch()`), and the composer gives way to the results.
    @Published public private(set) var searchQuery: String?
    /// Loaded messages that match `searchQuery`, oldest first.
    @Published public private(set) var searchMatchIds: [String] = []
    /// The match being shown, an index into `searchMatchIds`.
    @Published public private(set) var searchMatchIndex: Int?
    /// While earlier history loads to find older matches.
    @Published public private(set) var isSearchingEarlier = false
    /// Incremented when the view should scroll to the newest message.
    @Published public internal(set) var scrollToLatestRequest = 0
    /// Reply targets outside the loaded messages.
    @Published public internal(set) var referencedMessages: [String: ChatMessage] = [:]
    @Published public internal(set) var unavailableReferences: Set<String> = []
    /// The "New Messages" divider sits above this message for the whole visit.
    @Published public internal(set) var firstUnreadMessageId: String?
    /// Unread messages among those loaded, for the jump-to-latest badge.
    @Published public internal(set) var unreadCount = 0 {
        didSet { reportSummary() }
    }

    /// The user's messages with reactions from others the user hasn't seen, oldest first; they may include
    /// messages that aren't loaded. Empty for chats that don't track them (`tracksUnseenReactions`).
    @Published public internal(set) var unseenReactionMessageIds: [String] = [] {
        didSet { reportSummary() }
    }

    /// Sent or seen for the user's loaded messages, by message id, in chats whose network reports it
    /// (`ChatReadReceipts`); empty otherwise.
    @Published public internal(set) var receipts: [String: ChatReceipt] = [:]
    /// Whether the network reports receipts, so the user's messages keep room after the time for the clock and
    /// then the checks, and change state in place.
    public internal(set) var showsReadReceipts = false

    /// Names of the other users typing, in the order they started.
    @Published public internal(set) var typingNames: [String] = []
    /// The chat's composer menu (`ChatComposerMenus`), such as the model an assistant uses; `nil` shows none.
    @Published public internal(set) var composerMenu: ChatComposerMenu?
    /// User id → name, for showing `@` mentions by name.
    @Published public internal(set) var mentionNames: [String: String] = [:]
    /// The names links and references to places read by, by the id they hold.
    @Published public internal(set) var placeNames: [String: String] = [:]
    /// Key → the network's custom emoji, shown as images in text and reactions; empty when it has none.
    @Published public internal(set) var customEmojis: [String: ChatCustomEmoji] = [:]
    @Published public var errorMessage: String?

    /// Names head each sender's group of bubbles; one-to-one chats turn them off.
    public internal(set) var showsSenderNames = true
    /// Set when the title is made of member names, such as an untitled Apron private room.
    var titleIsMemberNames = false
    /// Whether the title names people (a one-to-one chat, or a room named for its members), so name
    /// redaction applies to it.
    public var titleNamesPeople: Bool {
        !showsSenderNames || titleIsMemberNames
    }

    /// The chat's network, whose icon leads the subtitle.
    public let network: ChatNetwork
    /// Identifies the chat across visits, such as for its draft: the network, a colon, and the network's id for it.
    public let chatKey: String
    /// Whether swipe-to-reply and the Reply action are offered.
    public let canReply: Bool
    /// Whether the composer has an attachments button; `canAttach` enables it once the network allows uploads.
    public let offersAttachments: Bool
    /// `@user_id` mentions in message text, highlighted and tappable; `nil` when the network has none.
    public let mentionPattern: NSRegularExpression?
    /// Reminders of this chat's messages; the Remind Me action is offered when set.
    public var reminders: (any ChatReminders)?
    /// A message to show once the chat loads, such as from a link or a reminder.
    public var focusMessageId: String?
    /// A quick look from the Chats list: the chat shows read-only and tells the network nothing it saw, so
    /// messages stay unread and reactions unseen. Set before the chat's screen appears.
    public var isQuickLook = false

    public static let quickReactions = ["👍", "❤️", "😂", "🔥", "😮", "🙏"]

    /// The quick reactions the network takes, written as it writes them (Telegram's ❤ has no variation selector),
    /// then its own first choices; just the quick ones when it takes any emoji.
    public var menuReactions: [String] {
        guard let choices = reactionChoices else { return Self.quickReactions }
        let bare = { (emoji: String) in emoji.replacingOccurrences(of: "\u{FE0F}", with: "") }
        let quick = Self.quickReactions.compactMap { quick in choices.first { bare($0) == bare(quick) } }
        var seen = Set<String>()
        return (quick + choices).filter { seen.insert($0).inserted }
    }

    /// The message menu's quick reactions: the user's recent reactions this chat takes, most recent first and
    /// written as it writes them, then `menuReactions`. Custom emoji stay in the grid's Recently Used row.
    func menuReactions(recent: [String]) -> [String] {
        let recents = ChatReactionGrid.recentItems(recent, customEmojis: [:], choices: reactionChoices).compactMap { item -> String? in
            if case let .emoji(emoji) = item { return emoji }
            return nil
        }
        let bare = { (emoji: String) in emoji.replacingOccurrences(of: "\u{FE0F}", with: "") }
        var seen = Set<String>()
        return (recents + menuReactions).filter { seen.insert(bare($0)).inserted }
    }

    public static let unreadBadgeCap = 50

    /// Messages the user sent that aren't in `history` yet, shown after it with a sending indicator.
    private var outgoing: [ChatMessage] = []
    /// Messages the user sent before the chat connected, which go once it does (`ChatStore`'s outbox).
    private var queued: [ChatMessage] = []
    /// Confirmed message id → its sending copy, which stays until the message is in `history`.
    private var awaitingHistory: [String: String] = [:]
    /// "Sending" ids → the history ids when they were sent, so the sent message is recognized if history brings it
    /// before the send returns its id.
    private var historyAtSend: [String: Set<String>] = [:]
    /// Sent messages' ids → the "sending" id they were shown under, so the chat keeps their cell once confirmed.
    public private(set) var sentLocalIds: [String: String] = [:]
    /// Confirmed message id → the image the user picked. The message keeps showing it, so the swap from the
    /// sending copy doesn't reload the image or change its size.
    private var pickedImages: [String: ChatEmbed] = [:]
    /// A sending voice message's id → its recording, which its bubble plays until the network's copy shows.
    var sendingVoiceFiles: [String: URL] = [:]
    /// What the composer held when an edit began, back once the edit is saved or cancelled.
    private var composerBeforeEdit: (draft: String, attachments: [ChatAttachment], replyingTo: ChatMessage?)?
    /// Message id → the text of an edit that is saving, shown in place of the message's own until `history`
    /// changes the message from `editBases` (or the save fails).
    private var pendingEdits: [String: String] = [:]
    /// Message id → the message in `history` when its edit began.
    private var editBases: [String: ChatMessage] = [:]
    /// Edits the network accepted, still shown until `history` brings the new version.
    private var confirmedEdits: Set<String> = []

    /// Whether the network reports which reactions the user hasn't seen.
    var tracksUnseenReactions = false
    /// The newest message with its one-line preview, the unread count, and the unseen reactions count (`nil`
    /// without `tracksUnseenReactions`), for the chat's row in the Chats list.
    var summaryDidChange: ((_ latest: ChatMessage?, _ body: String?, _ unreadCount: Int, _ unseenReactionCount: Int?) -> Void)?
    /// Whether the network has the chat muted, and archived, from its Chats row; `nil` until a row is followed
    /// (`ChatListViewModel.follow`).
    @Published public internal(set) var isMuted: Bool?
    @Published public internal(set) var isArchived: Bool?
    /// A mute or archive the network accepted, for the chat's row; `nil` for what didn't change.
    var rowSettingsDidChange: ((_ muted: Bool?, _ archived: Bool?) -> Void)?
    /// Archives or unarchives the chat in the app's archive (`ChatLocalArchive`), for a network without its own;
    /// `nil` when the Chats list has no such archive.
    var archivesLocally: ((_ archived: Bool) -> Void)?
    private var messagesById: [String: ChatMessage] = [:]
    private var renderedTextCache: [String: AttributedString] = [:]
    private let draftStore: ChatDraftStore
    private var pollTask: Task<Void, Never>?
    private var readSendTask: Task<Void, Never>?
    private var nextReadMarker: (@MainActor () async throws -> Void)?
    private var reactionsSeenSendTask: Task<Void, Never>?
    private var searchJumpTask: Task<Void, Never>?

    init(
        network: ChatNetwork,
        chatKey: String,
        title: String,
        subtitle: String,
        canReply: Bool,
        offersAttachments: Bool = false,
        mentionPattern: NSRegularExpression? = nil,
        draftStore: ChatDraftStore = ChatDraftStore(),
    ) {
        self.network = network
        self.chatKey = chatKey
        self.title = title
        self.subtitle = subtitle
        self.canReply = canReply
        self.offersAttachments = offersAttachments
        self.mentionPattern = mentionPattern
        self.draftStore = draftStore
        draft = draftStore.draft(key: chatKey)
        linkObserver = NotificationCenter.default.addObserver(forName: ChatKit.linksDidResolveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.redrawResolvedLinks() }
        }
    }

    deinit {
        linkObserver.map(NotificationCenter.default.removeObserver)
    }

    // MARK: Lifecycle and history

    /// Loads the conversation and starts following it; called again when the app becomes active.
    public func connect() async {
        preconditionFailure("\(type(of: self)) must override connect()")
    }

    /// Reads what the chat shows from where it's kept, before the screen's first render; `connect()` does it too.
    public func prepareToShow() {}

    /// Stops following the conversation when the chat closes.
    public func disconnect() {}

    /// Loads the newest messages into the store without opening the chat, so it opens on them: nothing is marked
    /// read, followed or polled. Does nothing when the stored messages are current.
    public func prefetch() async throws {}

    /// The network's latest message in the chat, as its Chats row says; when the store holds it, opening fetches
    /// nothing.
    public var latestMessageId: String?

    /// The unread count of the chat's Chats row as its network last built it (`ChatListViewModel.follow`), which
    /// counts messages the chat may not have loaded.
    var listedUnreadCount: Int?

    /// The network rebuilt the chat's Chats row. A new count is reported back as the chat sees it, unless the row
    /// names a message the chat doesn't hold yet: the chat is then the one behind, and its older message and count
    /// would replace the row's. It reports once that message loads.
    func rowWasRebuilt(unreadCount: Int, latestMessageId: String?) {
        guard unreadCount != listedUnreadCount else { return }
        listedUnreadCount = unreadCount
        if let latestMessageId, message(withId: latestMessageId) == nil { return }
        reportSummary()
    }

    /// The count the chat reports to its row: `unreadCount` counts only loaded history, so a chat that networks
    /// track a read position for reports its row's count while that position is below what's loaded
    /// (`AdapterChatViewModel`). Opening a chat with hundreds unread and leaving it otherwise dropped the row to
    /// the few dozen loaded.
    var reportedUnreadCount: Int {
        unreadCount
    }

    /// The chat's Chats row, rebuilt from the network, names a different latest message: an open chat that doesn't
    /// hold it loads the newest messages.
    func rowDidChange(latestMessageId: String) {
        self.latestMessageId = latestMessageId
    }

    /// Whether the stored messages are the chat's newest (`ChatStore.isCurrent`).
    public var isCurrent: Bool {
        false
    }

    public func loadEarlier() async {}

    public func loadLater() async {}

    /// Leaves an older window, if any, and scrolls to the newest message.
    public func jumpToLatest() async {
        scrollToLatestRequest += 1
    }

    /// Scrolls to a loaded message; networks that can load a window around older ones override this.
    public func jump(to messageId: String) async {
        if messagesById[messageId] != nil {
            jumpTarget = messageId
        }
    }

    public func clearJumpTarget() {
        jumpTarget = nil
    }

    /// The user has seen everything up to and including this message.
    public func markRead(upTo _: ChatMessage) {}

    /// The user saw these messages, and with them their reactions.
    public func reactionsSeen(on _: Set<String>) {}

    /// Sent or seen for one of the user's confirmed messages, where the network reports it.
    public func receipt(for message: ChatMessage) -> ChatReceipt? {
        guard message.isOwn, message.isUserMessage, !message.isSending, !message.isDeleted else { return nil }
        return receipts[message.id]
    }

    /// Scrolls to the oldest message with reactions the user hasn't seen.
    public func jumpToNextUnseenReaction() async {
        guard let messageId = unseenReactionMessageIds.first else { return }
        await jump(to: messageId)
    }

    // MARK: Polling

    /// Whether the chat is polling, which networks also read as "already connected".
    var isPolling: Bool {
        pollTask != nil
    }

    /// Calls `poll()` every `interval` until `stopPolling()`, for networks without pushed updates or as a
    /// fallback to them.
    func startPolling(every interval: Duration) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                await poll()
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// One poll, such as fetching the newest page; networks that call `startPolling(every:)` override it.
    func poll() async {}

    // MARK: Unread

    /// Whether the message is past the user's read position; networks that track one override this, and
    /// `isUnread`, `updateUnreadCount()` and `placeUnreadDivider()` build on it.
    func isAfterReadPosition(_: ChatMessage) -> Bool {
        false
    }

    func isUnread(_ message: ChatMessage) -> Bool {
        message.isUserMessage && !message.isOwn && !message.isDeleted && isAfterReadPosition(message)
    }

    /// Counts `history`, since `messages` may be held back while the chat opens.
    func updateUnreadCount() {
        let count = history.count(where: isUnread)
        if unreadCount != count {
            unreadCount = count
        }
    }

    /// Puts the "New Messages" divider above the first unread message, unless this visit already placed it.
    func placeUnreadDivider() {
        if firstUnreadMessageId == nil {
            firstUnreadMessageId = history.first(where: isUnread)?.id
        }
    }

    /// While the chat opens (from its stored messages until it has connected), the divider follows what history is
    /// about to show: placed when there is none or its message went, and moved up to an unread message before it,
    /// such as those a fetch brings under a message a push stored. Never down, so reading doesn't move it.
    var dividerFollowsHistory = false

    private func moveUnreadDivider(for newHistory: [ChatMessage]) {
        guard dividerFollowsHistory, let first = newHistory.firstIndex(where: isUnread) else { return }
        if let current = firstUnreadMessageId, let index = newHistory.firstIndex(where: { $0.id == current }), index <= first {
            return
        }
        firstUnreadMessageId = newHistory[first].id
    }

    /// After a failed mark, how long to wait before each retry; once they run out, the next read sends it again.
    var readMarkerRetryDelays: [Duration] = [.seconds(3), .seconds(15)]

    /// Tells the network the new read position at once. While a mark is on its way, newer ones wait and only the
    /// newest goes after it, so reading a burst of messages doesn't send one each; a newer mark also replaces the
    /// retries of a failed one, since it covers it.
    func scheduleReadMarker(_ send: @escaping @MainActor () async throws -> Void) {
        nextReadMarker = send
        guard readSendTask == nil else { return }
        let retryDelays = readMarkerRetryDelays
        readSendTask = Task { [weak self] in
            while let send = self?.nextReadMarker {
                self?.nextReadMarker = nil
                for retry in 0 ... retryDelays.count {
                    do {
                        try await send()
                        break
                    } catch {
                        guard retry < retryDelays.count else { break }
                        try? await Task.sleep(for: retryDelays[retry])
                        if self?.nextReadMarker != nil { break }
                    }
                }
            }
            self?.readSendTask = nil
        }
    }

    /// Waits for the read marker still waiting to go, such as before closing a chat that isn't on screen.
    public func sendPendingReadMarker() async {
        await readSendTask?.value
    }

    /// Tells the network which reactions the user saw, shortly after, like `scheduleReadMarker`. Each send
    /// covers every message seen since the last one that went through, so replacing a waiting one loses nothing.
    func scheduleReactionsSeen(_ send: @escaping @MainActor () async throws -> Void) {
        reactionsSeenSendTask?.cancel()
        reactionsSeenSendTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard self != nil, !Task.isCancelled else { return }
            try? await send()
        }
    }

    // MARK: Composing

    public func send() async {
        preconditionFailure("\(type(of: self)) must override send()")
    }

    /// Call as the user edits the draft, for typing indications.
    public func draftDidChange() {}

    // MARK: Stickers

    /// Whether the composer offers stickers; networks that send them override this.
    public var offersStickers: Bool {
        false
    }

    /// The user's sticker sets for the picker, recently used first.
    public func stickerSets() async throws -> [ChatStickerSet] {
        []
    }

    public func stickers(inSet _: String) async throws -> [ChatSticker] {
        []
    }

    /// Stickers the network offers for an emoji, the user's own first.
    public func stickers(forEmoji _: String) async throws -> [ChatSticker] {
        []
    }

    /// Sends a sticker optimistically, as a reply when one is being written.
    public func send(sticker _: ChatSticker) async {}

    /// Other ways to send, offered by holding the send button (`ChatSendActing`); networks that have some override this.
    public var sendActions: [ChatSendAction] {
        []
    }

    public func send(with _: ChatSendChoice) async {}

    /// Stops the work behind `isBusy`, from the composer's stop button; adapters that support stopping override this.
    public func stopBusyWork() {}

    // MARK: Voice messages

    /// Whether the composer offers recording a voice message; networks that send them override this.
    public var offersVoiceNotes: Bool {
        false
    }

    /// Sends a recorded voice message optimistically, as a reply when one is being written.
    public func send(voice _: ChatVoiceNote) async {}

    /// The optimistic send every network shares: the message shows at once as sending and the composer clears;
    /// `deliver` sends it and returns the network's id for it (nil when unknown). The sending copy stays until a
    /// message with that id is in `history`, so it never blinks out; without an id it goes when `deliver`
    /// returns, which should first load the sent message. A failure takes it away and puts the text and
    /// attachment back in the composer, if the user hasn't started another message. A sticker or voice message shows
    /// as itself and leaves the draft as it is; a voice message that fails is lost, like a sticker. With
    /// `waitsWhenOffline`, a failure because the network couldn't be reached (`ChatOffline`) only takes the copy away
    /// and returns `.offline(0)`, for the caller to keep the message waiting.
    @discardableResult
    func sendOptimistically(text: String, attachment: ChatAttachment?, restoring files: [ChatAttachment]? = nil, sticker: ChatSticker? = nil, voice: ChatVoiceNote? = nil, forward: ChatForward? = nil, replyToId: String?, clearsComposer: Bool = true, waitsWhenOffline: Bool = false, deliver: () async throws -> String?) async -> SendOutcome {
        errorMessage = nil
        let part = stageSending(text: text, attachment: attachment, sticker: sticker, voice: voice, forward: forward, replyToId: replyToId)
        let keepsDraft = sticker != nil || voice != nil || forward != nil
        if !keepsDraft, clearsComposer {
            draft = ""
            attachments = []
        }
        replyingTo = nil
        composeMessages()
        scrollToLatestRequest += 1
        do {
            try await finishSending(part, id: deliver())
            ChatKit.onEvent(.messageSent(network: network, hasAttachment: attachment != nil, isVoice: voice != nil, isReply: replyToId != nil, error: nil))
        } catch where waitsWhenOffline && ChatOffline.isOffline(error) {
            dropSending(part)
            composeMessages()
            return .offline(from: 0)
        } catch {
            ChatKit.onEvent(.messageSent(network: network, hasAttachment: attachment != nil, isVoice: voice != nil, isReply: replyToId != nil, error: error))
            dropSending(part)
            if !keepsDraft, draft.isEmpty, attachments.isEmpty {
                draft = text
                attachments = files ?? attachment.map { [$0] } ?? []
            }
            errorMessage = error.localizedDescription
            composeMessages()
            return .failed
        }
        composeMessages()
        return .sent
    }

    /// How an optimistic send ended.
    enum SendOutcome: Equatable {
        case sent
        /// The composer has the message back and `errorMessage` says why.
        case failed
        /// The network couldn't be reached: the parts from this index on didn't go.
        case offline(from: Int)
    }

    /// Several files sent together: one message each, in order, the first carrying the text and the reply. All of
    /// them show as sending at once and go one after another; a failure stops there, takes away the copies not yet
    /// sent and puts their files (and the text, if the first failed) back in an empty composer; with
    /// `waitsWhenOffline`, one the network couldn't be reached for only takes those copies away and returns
    /// `.offline(from:)` with its index. `together` sends them as one message instead (`ChatAlbumSending`), shown
    /// sending as the first file; a failure puts them all back.
    @discardableResult
    func sendOptimistically(text: String, attachments files: [ChatAttachment], together: Bool = false, replyToId: String?, clearsComposer: Bool = true, waitsWhenOffline: Bool = false, deliver: @MainActor (ChatOutgoing) async throws -> String?) async -> SendOutcome {
        if together, files.count > 1 {
            return await sendOptimistically(text: text, attachment: files.first, restoring: files, replyToId: replyToId, clearsComposer: clearsComposer, waitsWhenOffline: waitsWhenOffline) {
                try await deliver(ChatOutgoing(text: text, attachments: files, replyToId: replyToId))
            }
        }
        guard files.count > 1 else {
            let attachment = files.first
            return await sendOptimistically(text: text, attachment: attachment, replyToId: replyToId, clearsComposer: clearsComposer, waitsWhenOffline: waitsWhenOffline) {
                try await deliver(ChatOutgoing(text: text, attachment: attachment, replyToId: replyToId))
            }
        }
        errorMessage = nil
        let outgoing = files.enumerated().map { index, file in
            ChatOutgoing(text: index == 0 ? text : "", attachment: file, replyToId: index == 0 ? replyToId : nil)
        }
        let parts = outgoing.map { stageSending(text: $0.text, attachment: $0.attachment, replyToId: $0.replyToId) }
        if clearsComposer {
            draft = ""
            attachments = []
            replyingTo = nil
        }
        composeMessages()
        scrollToLatestRequest += 1
        for (index, message) in outgoing.enumerated() {
            do {
                try await finishSending(parts[index], id: deliver(message))
                ChatKit.onEvent(.messageSent(network: network, hasAttachment: true, isVoice: false, isReply: message.replyToId != nil, error: nil))
            } catch where waitsWhenOffline && ChatOffline.isOffline(error) {
                parts[index...].forEach(dropSending)
                composeMessages()
                return .offline(from: index)
            } catch {
                ChatKit.onEvent(.messageSent(network: network, hasAttachment: true, isVoice: false, isReply: message.replyToId != nil, error: error))
                parts[index...].forEach(dropSending)
                if draft.isEmpty, attachments.isEmpty {
                    if index == 0 {
                        draft = text
                    }
                    attachments = Array(files[index...])
                }
                errorMessage = error.localizedDescription
                composeMessages()
                return .failed
            }
        }
        composeMessages()
        return .sent
    }

    /// A message being sent: its "sending" id and the picked image it shows.
    private struct SendingPart {
        let localId: String
        let image: ChatEmbed?
    }

    /// Adds the sending copy to `outgoing`.
    private func stageSending(text: String, attachment: ChatAttachment?, sticker: ChatSticker? = nil, voice: ChatVoiceNote? = nil, forward: ChatForward? = nil, replyToId: String?) -> SendingPart {
        let localId = "sending-\(UUID().uuidString)"
        historyAtSend[localId] = Set(history.map(\.id))
        let (message, image) = sendingCopy(localId: localId, text: text, attachment: attachment, sticker: sticker, voice: voice, forward: forward, replyToId: replyToId)
        outgoing.append(message)
        return SendingPart(localId: localId, image: image)
    }

    /// Shows a message waiting for the chat to connect, as sending.
    func showQueued(id: String, text: String, attachment: ChatAttachment?, sticker: ChatSticker?, voice: ChatVoiceNote?, replyToId: String?) {
        let (message, _) = sendingCopy(localId: id, text: text, attachment: attachment, sticker: sticker, voice: voice, forward: nil, replyToId: replyToId)
        queued.append(message)
        composeMessages()
        scrollToLatestRequest += 1
    }

    func removeQueued(id: String) {
        queued.removeAll { $0.id == id }
        sendingVoiceFiles[id] = nil
        composeMessages()
    }

    private func sendingCopy(localId: String, text: String, attachment: ChatAttachment?, sticker: ChatSticker?, voice: ChatVoiceNote?, forward: ChatForward?, replyToId: String?) -> (ChatMessage, ChatEmbed?) {
        let image = attachment.flatMap { Self.localImage(attachment: $0, id: localId) }
        let voiceEmbed = voice.map { ChatEmbed.voice(previewId: localId, duration: $0.duration, waveform: $0.waveform) }
        sendingVoiceFiles[localId] = voice?.fileURL
        let message = ChatMessage(
            id: localId,
            sender: ChatUser(id: "you", name: "You", avatarURL: nil),
            timestamp: Date(),
            text: forward?.message.text ?? (text.isEmpty ? nil : text),
            embeds: forward?.message.embeds ?? sticker.map { [.sticker($0)] } ?? voiceEmbed.map { [$0] } ?? image.map { [$0] } ?? attachment.map { [.pending(title: $0.filename)] } ?? [],
            replyToId: replyToId,
            isOwn: true,
            isSending: true,
            forwardedFrom: forward.map { ChatForwardOrigin(name: $0.originName) },
        )
        return (message, image)
    }

    /// The copy waits for `id` in history; without an id it goes now.
    private func finishSending(_ part: SendingPart, id: String?) {
        if let id {
            pickedImages[id] = part.image
            awaitingHistory[id] = part.localId
        } else {
            dropSending(part)
        }
    }

    private func dropSending(_ part: SendingPart) {
        historyAtSend[part.localId] = nil
        sendingVoiceFiles[part.localId] = nil
        outgoing.removeAll { $0.id == part.localId }
    }

    // MARK: Editing

    /// The text the user's message can be edited from, or `nil` where the network doesn't allow editing it;
    /// networks that edit override this.
    public func editableText(of _: ChatMessage) -> String? {
        nil
    }

    /// The user's newest message when it can be edited, for Up in an empty composer; `nil` while a later window
    /// of the chat isn't loaded, since the newest one loaded wouldn't be their latest.
    public var lastEditableMessage: ChatMessage? {
        guard !hasLaterMessages, let message = messages.last(where: { $0.isOwn && $0.isUserMessage && !$0.isDeleted }),
              canEdit(message)
        else { return nil }
        return message
    }

    /// Whether the Edit action is offered for the message.
    public func canEdit(_ message: ChatMessage) -> Bool {
        message.isOwn && message.isUserMessage && !message.isSending && !message.isDeleted && !isReadOnly
            && pendingEdits[message.id] == nil && editableText(of: message) != nil
    }

    /// Puts the message's text in the composer to edit. What was being written, and the reply, wait until the edit
    /// is saved or cancelled.
    public func startEditing(_ message: ChatMessage) {
        guard canEdit(message), let text = editableText(of: message) else { return }
        edit(message, text: text, forking: false)
    }

    /// Puts a message's text in the composer, to save as an edit or to start another chat with.
    private func edit(_ message: ChatMessage, text: String, forking: Bool) {
        if editingMessage == nil {
            composerBeforeEdit = (draft, attachments, replyingTo)
        }
        isForking = forking
        editingMessage = message
        attachments = []
        replyingTo = nil
        draft = text
    }

    public func cancelEditing() {
        guard editingMessage != nil else { return }
        let before = composerBeforeEdit
        composerBeforeEdit = nil
        editingMessage = nil
        draft = before?.draft ?? ""
        attachments = before?.attachments ?? []
        replyingTo = before?.replyingTo
    }

    /// The text another chat can start from the user's message with, or `nil` where that isn't possible; networks
    /// that fork override this.
    public func forkableText(of _: ChatMessage) -> String? {
        nil
    }

    /// Whether the Fork action is offered for the message.
    public func canFork(_ message: ChatMessage) -> Bool {
        message.isOwn && message.isUserMessage && !message.isSending && !message.isDeleted && !isReadOnly
            && forkableText(of: message) != nil
    }

    /// Puts the message's text in the composer; sending starts another chat with it (`ChatForking`). What was being
    /// written waits as with an edit.
    public func startForking(_ message: ChatMessage) {
        guard canFork(message), let text = forkableText(of: message) else { return }
        edit(message, text: text, forking: true)
    }

    /// Starts the other chat. This one shows nothing new, and its composer goes back to what was being written. A
    /// failure puts the text back, if the user hasn't started another message.
    func fork(text: String, deliver: (_ messageId: String, _ text: String) async throws -> Void) async {
        guard let message = editingMessage else { return }
        errorMessage = nil
        cancelEditing()
        do {
            try await deliver(message.id, text)
        } catch {
            errorMessage = error.localizedDescription
            if editingMessage == nil, draft.isEmpty, attachments.isEmpty, replyingTo == nil {
                edit(message, text: text, forking: true)
            }
        }
    }

    /// The network's own actions for the message (`ChatMessageActing`); networks that have some override this.
    public func actions(on _: ChatMessage) -> [ChatMessageAction] {
        []
    }

    public func perform(_: ChatMessageAction, on _: ChatMessage) async {}

    /// The optimistic edit every network shares, like `sendOptimistically`: the message shows the new text at once
    /// and the composer goes back to what was being written, while `deliver` saves it. Unchanged text saves
    /// nothing, unless `savesUnchanged`. A failure shows the message as it was and puts the edit back in the composer, if the user hasn't
    /// started another message.
    func editOptimistically(text: String, savesUnchanged: Bool = false, deliver: (_ messageId: String, _ text: String) async throws -> Void) async {
        guard let editing = editingMessage else { return }
        let id = editing.id
        let current = message(withId: id) ?? editing
        guard savesUnchanged || text != editableText(of: current)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            cancelEditing()
            return
        }
        errorMessage = nil
        pendingEdits[id] = text
        editBases[id] = history.first { $0.id == id }
        cancelEditing()
        composeMessages()
        do {
            try await deliver(id, text)
            confirmedEdits.insert(id)
            ChatKit.onEvent(.messageEdited(network: network, error: nil))
        } catch {
            ChatKit.onEvent(.messageEdited(network: network, error: error))
            pendingEdits[id] = nil
            editBases[id] = nil
            composeMessages()
            errorMessage = error.localizedDescription
            if editingMessage == nil, draft.isEmpty, attachments.isEmpty, replyingTo == nil, let message = message(withId: id) {
                startEditing(message)
                draft = text
            }
        }
        composeMessages()
    }

    // MARK: Deleting

    /// Whether the network lets the user delete the message; networks that delete override this.
    public func networkAllowsDeleting(_: ChatMessage) -> Bool {
        false
    }

    /// Whether the Delete action is offered for the message: also one the adapter shows as sending, such as a message
    /// waiting for an assistant, but not the framework's own sending copies, whose ids the adapter doesn't know.
    public func canDelete(_ message: ChatMessage) -> Bool {
        message.isOwn && message.isUserMessage && (!message.isSending || history.contains { $0.id == message.id })
            && !message.isDeleted && !isReadOnly
            && state == .connected && pendingEdits[message.id] == nil && networkAllowsDeleting(message)
    }

    /// Deletes the message for everyone once the network confirms it.
    public func delete(_: ChatMessage) async {}

    /// Whether the chat can be muted and unmuted on its network (`ChatMuting`), once its row says which it is.
    public var canMute: Bool {
        false
    }

    /// Whether the chat can be archived and unarchived, once its row says which it is: on its network
    /// (`ChatArchiving`), else in the app's archive (`ChatLocalArchive`).
    public var canArchive: Bool {
        false
    }

    /// Mutes or unmutes the chat on its network, then its row; throws what the network answered.
    public func setMuted(_: Bool) async throws {}

    /// Archives or unarchives the chat on its network, or in the app's archive for a network without one, moving
    /// its row; throws what the network answered.
    public func setArchived(_: Bool) async throws {}

    // MARK: Buttons

    /// Whether the network takes `.press` buttons; networks that do override this.
    public var networkPressesButtons: Bool {
        false
    }

    /// Whether a button under the message can be used now: links and copies always, presses once connected.
    public func canUse(_ button: ChatMessageButton, on message: ChatMessage) -> Bool {
        switch button.action {
        case .link, .copy: true
        case .press: networkPressesButtons && state == .connected && !message.isSending && !message.isDeleted
        case .unsupported: false
        }
    }

    /// Chooses an item of the composer menu.
    public func selectComposerMenuItem(_: String) {}

    /// Presses a `.press` button and returns the network's answer; a failure shows as `errorMessage`.
    public func press(_: ChatMessageButton, on _: ChatMessage) async -> ChatButtonAnswer? {
        nil
    }

    /// Sets reactions before the messages they belong to, so new bubbles render with their reactions instead of
    /// growing a moment later, and the divider before the messages that move it, so the list moves once.
    func publish(history newHistory: [ChatMessage], reactions newReactions: [String: [ChatReaction]]) {
        publishedHistory = newHistory
        if reactions != newReactions {
            reactions = newReactions
        }
        let resolved = resolvingLinks(newHistory)
        if history != resolved {
            moveUnreadDivider(for: resolved)
            history = resolved
        }
    }

    // MARK: Resolved links

    /// The history as the network published it, before `ChatKit.resolveLink`.
    private var publishedHistory: [ChatMessage] = []
    /// Web links found in each text, kept since publishing runs often.
    private var textLinks: [String: [URL]] = [:]
    private nonisolated(unsafe) var linkObserver: (any NSObjectProtocol)?
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private func redrawResolvedLinks() {
        let resolved = resolvingLinks(publishedHistory)
        if history != resolved {
            history = resolved
        }
    }

    /// Each message with the embeds `ChatKit.resolveLink` has for its links: in place of the card or link preview a
    /// link opens, and after the embeds for links only in its text. One embed shows once per message.
    func resolvingLinks(_ messages: [ChatMessage]) -> [ChatMessage] {
        guard let resolve = ChatKit.resolveLink else { return messages }
        return messages.map { message in
            guard !message.isDeleted, !message.isNotice else { return message }
            var embeds: [ChatEmbed] = []
            var linked = Set<URL>()
            var changed = false
            for embed in message.embeds {
                let link: URL? = switch embed {
                case let .card(_, _, _, _, link), let .linkPreview(_, _, link, _): link
                default: nil
                }
                if let link {
                    linked.insert(link)
                    if let rich = resolve(link) {
                        changed = true
                        if !embeds.contains(rich) {
                            embeds.append(rich)
                        }
                        continue
                    }
                }
                embeds.append(embed)
            }
            for url in links(in: message.text) where !linked.contains(url) {
                guard let rich = resolve(url), !embeds.contains(rich) else { continue }
                embeds.append(rich)
                changed = true
            }
            guard changed else { return message }
            var resolved = message
            resolved.embeds = embeds
            return resolved
        }
    }

    private func links(in text: String?) -> [URL] {
        guard let text, text.contains("http") else { return [] }
        if let found = textLinks[text] { return found }
        let found = Self.webLinks(in: text)
        textLinks[text] = found
        return found
    }

    /// The web links in a text, as `resolveLink` is asked for them.
    static func webLinks(in text: String) -> [URL] {
        guard text.contains("http") else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return (linkDetector?.matches(in: text, range: range) ?? [])
            .compactMap(\.url)
            .filter { ["http", "https"].contains($0.scheme?.lowercased()) }
    }

    /// The picture beside the title: the other person in a one-to-one chat, else the chat's own from its row.
    public var titleAvatar: ChatTitleAvatar? {
        avatarUserId.map { ChatTitleAvatar(url: avatarURL, colorKey: $0) } ?? rowAvatar
    }

    /// Shows the chat's Chats row picture beside the title, as the row does.
    public func showRowAvatar(url: URL?, colorKey: String?) {
        rowAvatar = ChatTitleAvatar(url: url, colorKey: colorKey)
    }

    private func composeMessages() {
        // A pushed update can bring the sent message before the send returns its id; showing both copies until then
        // would add a row and take it away again.
        for local in outgoing {
            guard let before = historyAtSend[local.id], !awaitingHistory.values.contains(local.id) else { continue }
            let claimed = Set(awaitingHistory.keys).union(sentLocalIds.keys)
            if let sent = history.last(where: { $0.isOwn && !before.contains($0.id) && !claimed.contains($0.id) && $0.text == local.text }) {
                awaitingHistory[sent.id] = local.id
            }
        }
        let ids = Set(history.map(\.id))
        for (id, localId) in awaitingHistory where ids.contains(id) {
            awaitingHistory[id] = nil
            sentLocalIds[id] = localId
            historyAtSend[localId] = nil
            sendingVoiceFiles[localId] = nil
            outgoing.removeAll { $0.id == localId }
        }
        // A saved edit shows until history has the new version, which may read differently, such as with mentions.
        for id in confirmedEdits where history.first(where: { $0.id == id }) != editBases[id] {
            confirmedEdits.remove(id)
            pendingEdits[id] = nil
            editBases[id] = nil
        }
        let shown = history.map { message in
            let message = pickedImages[message.id].map(message.showing) ?? message
            return pendingEdits[message.id].map(message.editing(to:)) ?? message
        } + outgoing + queued
        if messages != shown {
            messages = shown
        }
    }

    /// The picked image, written to a local file the chat's image views load like any URL.
    private static func localImage(attachment: ChatAttachment, id: String) -> ChatEmbed? {
        guard attachment.isImage else { return nil }
        let file = FileManager.default.temporaryDirectory.appending(path: "\(id)-\(attachment.filename)")
        guard (try? attachment.data.write(to: file)) != nil else { return nil }
        return .image(url: file, aspectRatio: aspectRatio(of: attachment.data), alt: nil, link: nil, opensViewer: true)
    }

    private static func aspectRatio(of data: Data) -> Double? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double, let height = properties[kCGImagePropertyPixelHeight] as? Double, height > 0
        else { return nil }
        // EXIF orientations 5–8 are rotated a quarter turn.
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? height / width : width / height
    }

    // MARK: Forwarding

    /// Set by the screen that opened the chat to pick where a message goes; while unset nothing offers Forward.
    public var forwardHandler: ((ChatForward) -> Void)?

    public func canForward(_ message: ChatMessage) -> Bool {
        forwardHandler != nil && message.isUserMessage && !message.isDeleted && !message.isSending
    }

    /// Describes the message for forwarding (networks that forward natively add their reference) and hands it to
    /// `forwardHandler`.
    public func startForward(_ message: ChatMessage) async {
        guard canForward(message), let forward = await forward(of: message), forward.isCopyable || forward.reference != nil else {
            errorMessage = "This message can't be forwarded."
            return
        }
        forwardHandler?(forward)
    }

    func forward(of _: ChatMessage) async -> ChatForward? {
        nil
    }

    /// Puts a forward in the composer, in place of a reply or an edit.
    public func stage(_ forward: ChatForward) {
        cancelEditing()
        replyingTo = nil
        forwarding = forward
    }

    public func cancelForward() {
        forwarding = nil
    }

    public func startReply(to message: ChatMessage) {
        guard canReply, message.isUserMessage, !message.isDeleted, !message.isSending else { return }
        cancelEditing()
        replyingTo = message
    }

    public func cancelReply() {
        replyingTo = nil
    }

    /// Scrolls to the message the composer is replying to or editing, however far back it is.
    public func showComposerReference() async {
        guard let id = (editingMessage ?? replyingTo)?.id else { return }
        await jump(to: id)
    }

    public func mentionSuggestions(for _: String) -> [ChatUser] {
        []
    }

    /// Emoji for a typed `:query`: the network's custom emoji first, then Unicode emoji by name once the query
    /// has two characters, so a bare `:` offers only custom emoji.
    public func emojiSuggestions(for query: String) -> [ChatEmojiSuggestion] {
        let limit = 40
        let custom = ChatCustomEmoji.suggestions(for: query, in: customEmojis, limit: limit).map(ChatEmojiSuggestion.custom)
        guard query.count >= 2 else { return custom }
        return custom + UnicodeEmojiSearch.matches(for: query, limit: limit - custom.count)
    }

    // MARK: Reactions

    public func yourEmojis(on _: String) -> [String] {
        []
    }

    /// Adds the emoji, or removes it when you already reacted with it.
    public func toggleReaction(_: String, on _: String) async {}

    public func reactors(of _: String, on _: String) -> [ChatReactor] {
        []
    }

    // MARK: Display

    /// Whether the chat reports its row yet. A chat that loads from a network reports only once it has connected:
    /// before then it shows stored messages, whose latest may be older than the row's and whose unread count goes by
    /// the read position as last stored.
    var reportsSummary = true
    private var summaryHolds = 0
    private var summaryIsPending = false
    private var isSummaryHeldForScrolling = false

    /// Reports the row once for changes made together (new messages, then their unread count), rather than once
    /// with each.
    func holdSummary() {
        summaryHolds += 1
    }

    func releaseSummary() {
        summaryHolds -= 1
        if summaryHolds == 0, summaryIsPending {
            summaryIsPending = false
            reportSummary()
        }
    }

    /// Holds the row while the user scrolls the chat, and reports it once the list comes to rest. Reading while
    /// scrolling drops the unread count a message at a time, and each report rebuilds the Chats list (sorting it,
    /// caching it to disk, loading ahead and redrawing it off screen), which took longer than a frame and made the
    /// chat stutter through unread messages (observed 2026-11-22).
    func holdSummaryWhileScrolling(_ isScrolling: Bool) {
        guard isScrolling != isSummaryHeldForScrolling else { return }
        isSummaryHeldForScrolling = isScrolling
        isScrolling ? holdSummary() : releaseSummary()
    }

    /// An older window doesn't reach the newest message, so it has nothing to report about the latest one.
    func reportSummary() {
        guard let summaryDidChange, reportsSummary else { return }
        guard summaryHolds == 0 else {
            summaryIsPending = true
            return
        }
        let latest = hasLaterMessages ? nil : messages.last { $0.isUserMessage && !$0.isDeleted }
        summaryDidChange(latest, latest.map(summaryBody), reportedUnreadCount, tracksUnseenReactions ? unseenReactionMessageIds.count : nil)
    }

    /// One line for the Chats list: the text with mentions by name, or what was shared.
    private func summaryBody(for message: ChatMessage) -> String {
        if let text = message.text, !text.isEmpty {
            return showingMentionNames(SpoilerText.mask(text, ranges: message.spoilers)).replacingOccurrences(of: "\n", with: " ")
        }
        switch message.embeds.first {
        case let .audio(_, title, _, _, _, _), let .card(title, _, _, _, _), let .message(title, _, _), let .linkPreview(title, _, _, _):
            return "Shared “\(title)”"
        case let .post(post):
            return "Shared a post by \(post.authorName)"
        case .image:
            return "Photo"
        case let .video(_, _, _, _, isGIF):
            return isGIF ? "GIF" : "Video"
        case let .file(_, filename, _, _):
            return filename
        case .voice:
            return "Voice message"
        case let .sticker(sticker):
            return sticker.label
        case let .pending(title):
            return title
        case let .activity(activity):
            return activity.title
        case nil:
            return "Message"
        }
    }

    /// The clip an `.audio` embed plays, resolved when the user first presses play.
    public func audioPreviewURL(for _: String) async -> URL? {
        nil
    }

    /// Whether `.voice` messages can be transcribed (on iOS 26 or later, or by the app's
    /// `ChatKit.voiceTranscriber`).
    public var canTranscribeVoice: Bool {
        false
    }

    /// A voice message's transcript, if it has one.
    public func transcript(ofMessage _: String) -> ChatTranscript? {
        nil
    }

    /// Transcribes the message's voice embed (by its preview id) and keeps the transcript: in `language`, or in
    /// whichever of `ChatKit.transcriptionLanguages` fits best.
    public func transcribeVoice(_: String, ofMessage _: String, language _: Locale?) async throws -> ChatTranscript {
        throw ChatTranscriptionError.unavailable
    }

    public func avatarURL(for user: ChatUser) -> URL? {
        user.avatarURL
    }

    /// Who a typing name is, for the typing row's avatar: the network's answer (`ChatTyping.typingUser(named:)`), else
    /// the newest loaded message from someone else by that name, or the other person in a one-to-one chat; `nil`
    /// leaves the initials.
    func typingUser(named name: String) -> ChatUser? {
        if let sender = messages.last(where: { !$0.isOwn && $0.sender.name == name })?.sender { return sender }
        guard let avatarUserId else { return nil }
        return ChatUser(id: avatarUserId, name: name, avatarURL: avatarURL)
    }

    // MARK: Links

    /// A link to the message to share, offered as Copy Link; `nil` when the network has none.
    public func link(toMessage _: String) -> URL? {
        nil
    }

    /// What a link in this chat's messages points at in this same chat, which the chat then shows; `nil` opens
    /// it as usual.
    public func linkTarget(for _: URL) -> ChatLinkTarget? {
        nil
    }

    /// The base for relative links in this chat's messages, such as an Apron room's server.
    public var linkBaseURL: URL? {
        nil
    }

    /// How a link written as its URL reads instead; `nil` keeps the URL.
    public func placeLabel(forLink _: URL) -> ChatPlaceLabel? {
        nil
    }

    /// Finds references to places written in text, such as `#room_id`; the first capture group is the reference.
    public var referencePattern: NSRegularExpression? {
        nil
    }

    /// How a reference reads; `nil` keeps it as written, such as for a room that isn't known.
    public func placeLabel(forReference _: String) -> ChatPlaceLabel? {
        nil
    }

    /// What starts a reference the composer completes, such as `#`; `nil` when the chat has none.
    public var referencePrefix: String? {
        nil
    }

    /// Places to offer for a typed reference; an empty query lists them to browse.
    public func referenceSuggestions(for _: String) -> [ChatReferenceSuggestion] {
        []
    }

    public func message(withId id: String) -> ChatMessage? {
        messagesById[id] ?? referencedMessages[id]
    }

    public func isUnavailableReference(_ messageId: String) -> Bool {
        unavailableReferences.contains(messageId)
    }

    /// Plain text with mentions shown by name, for previews such as reply quotes.
    public func showingMentionNames(_ text: String) -> String {
        guard let mentionPattern else { return text }
        var result = text
        for match in mentionPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: text), let name = mentionNames[String(text[range].dropFirst())] else { continue }
            result.replaceSubrange(range, with: "@\(name)")
        }
        return result
    }

    /// Markdown messages are rendered (`ChatMarkdown`), cached per text; raw HTML is never rendered.
    public func renderedText(for message: ChatMessage) -> AttributedString {
        let text = message.text ?? ""
        guard message.isMarkdown else { return AttributedString(text) }
        if let cached = renderedTextCache[text] {
            return cached
        }
        let rendered = ChatMarkdown.parse(text)
        renderedTextCache[text] = rendered
        return rendered
    }

    // MARK: Search

    /// Earlier pages loaded per search for older matches, so a rare word doesn't page in the whole chat at once.
    static let searchPageLimit = 10

    /// Starts searching the loaded messages; older matches load earlier history as the user goes back to them.
    public func beginSearch() {
        guard searchQuery == nil else { return }
        searchQuery = ""
        ChatKit.onEvent(.searched(network: network))
    }

    public func endSearch() {
        searchJumpTask?.cancel()
        searchQuery = nil
        searchMatchIds = []
        searchMatchIndex = nil
    }

    /// Shows the newest match as the user types, once they pause.
    public func updateSearch(_ query: String) {
        guard searchQuery != nil, query != searchQuery else { return }
        searchQuery = query
        searchMatchIndex = nil
        refreshSearchMatches()
        searchJumpTask?.cancel()
        guard !searchMatchIds.isEmpty else { return }
        searchJumpTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            await showSearchMatch(at: searchMatchIds.count - 1)
        }
    }

    /// The search field's Return: shows the newest match, or looks further back when none is loaded.
    public func submitSearch() async {
        searchJumpTask?.cancel()
        if searchMatchIds.isEmpty {
            await searchEarlier()
        }
        if searchMatchIndex == nil, !searchMatchIds.isEmpty {
            await showSearchMatch(at: searchMatchIds.count - 1)
        }
    }

    public var canShowOlderMatch: Bool {
        guard let query = searchQuery, !ChatSearch.normalized(query).isEmpty else { return false }
        return (searchMatchIndex ?? searchMatchIds.count) > 0 || hasEarlierMessages
    }

    public var canShowNewerMatch: Bool {
        guard let index = searchMatchIndex else { return false }
        return index < searchMatchIds.count - 1
    }

    public func showOlderMatch() async {
        searchJumpTask?.cancel()
        let index = searchMatchIndex ?? searchMatchIds.count
        if index > 0 {
            await showSearchMatch(at: index - 1)
            return
        }
        let shown = searchMatchIndex.map { searchMatchIds[$0] }
        await searchEarlier()
        // Earlier history puts its matches before the one shown.
        let position = shown.flatMap { searchMatchIds.firstIndex(of: $0) } ?? searchMatchIds.count
        if position > 0 {
            await showSearchMatch(at: position - 1)
        }
    }

    public func showNewerMatch() async {
        searchJumpTask?.cancel()
        guard let index = searchMatchIndex, index + 1 < searchMatchIds.count else { return }
        await showSearchMatch(at: index + 1)
    }

    private func showSearchMatch(at index: Int) async {
        guard searchMatchIds.indices.contains(index) else { return }
        searchMatchIndex = index
        await jump(to: searchMatchIds[index])
    }

    /// Loads earlier pages until one brings an older match, up to `searchPageLimit` of them.
    private func searchEarlier() async {
        guard !isSearchingEarlier else { return }
        isSearchingEarlier = true
        defer { isSearchingEarlier = false }
        let oldest = searchMatchIds.first
        for _ in 0 ..< Self.searchPageLimit where hasEarlierMessages && searchQuery != nil && searchMatchIds.first == oldest {
            // Scrolling may already be loading a page; wait for it rather than skipping the turn.
            while isLoadingEarlier {
                try? await Task.sleep(for: .milliseconds(50))
            }
            await loadEarlier()
        }
    }

    /// Matches follow the messages as pages load and messages arrive; the one shown stays selected.
    private func refreshSearchMatches() {
        let shown = searchMatchIndex.flatMap { searchMatchIds.indices.contains($0) ? searchMatchIds[$0] : nil }
        let ids = ChatSearch.matchingIds(of: searchQuery ?? "", in: messages, text: searchableText(of:))
        if ids != searchMatchIds {
            searchMatchIds = ids
        }
        let index = shown.flatMap { ids.firstIndex(of: $0) }
        if index != searchMatchIndex {
            searchMatchIndex = index
        }
    }

    /// What a message is found by: its text as shown (Markdown rendered, mentions by name), and the titles and text
    /// of what it shares.
    public func searchableText(of message: ChatMessage) -> String {
        guard !message.isDeleted, !message.isNotice else { return "" }
        var parts = [showingMentionNames(String(renderedText(for: message).characters))]
        for embed in message.embeds {
            switch embed {
            case let .card(title, subtitle, _, _, _), let .linkPreview(title, subtitle, _, _): parts += [title, subtitle ?? ""]
            case let .audio(_, title, subtitle, _, _, _): parts += [title, subtitle ?? ""]
            case let .message(title, text, _): parts += [title, text]
            case let .post(post): parts += post.searchableParts
            case let .image(_, _, alt, _, _): parts.append(alt ?? "")
            case let .file(_, filename, subtitle, _): parts += [filename, subtitle ?? ""]
            case let .sticker(sticker): parts.append(sticker.alt ?? "")
            case let .activity(activity): parts += activity.searchableParts
            case .pending, .video, .voice: break
            }
        }
        return parts.joined(separator: "\n")
    }
}

/// A picture beside a chat's title; without a URL, initials on the color of `colorKey`, or a gray initial.
public struct ChatTitleAvatar: Equatable, Sendable {
    public let url: URL?
    public let colorKey: String?
}

/// Finding text in chat messages, ignoring case and accents.
public enum ChatSearch {
    static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    public static func normalized(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Ids of the messages whose text contains the query, oldest first; none for an empty query.
    public static func matchingIds(of query: String, in messages: [ChatMessage], text: (ChatMessage) -> String) -> [String] {
        let query = normalized(query)
        guard !query.isEmpty else { return [] }
        return messages.filter { text($0).range(of: query, options: options) != nil }.map(\.id)
    }

    /// Where the query occurs in the text, for highlighting.
    public static func ranges(of query: String, in text: String) -> [NSRange] {
        let query = normalized(query)
        guard !query.isEmpty else { return [] }
        var ranges: [NSRange] = []
        var searchRange = text.startIndex ..< text.endIndex
        while let found = text.range(of: query, options: options, range: searchRange) {
            ranges.append(NSRange(found, in: text))
            searchRange = found.upperBound ..< text.endIndex
        }
        return ranges
    }
}
