import SwiftUI

/// What an app sets once at launch for the chat framework: its network icons and where its usage events go.
@MainActor
public enum ChatKit {
    /// Each thing the user does in a chat, for usage metrics.
    public static var onEvent: (ChatEvent) -> Void = { _ in }
    /// A network's icon at a size in points, beside a chat's title; `nil` (the default) shows none, as in an app
    /// with one network.
    public static var networkIcon: ((ChatNetwork, CGFloat) -> AnyView)?
    /// Opens a link the app handles itself, such as its own universal links, and returns whether it did; others
    /// open in the browser. The second URL is what relative links in the message resolve against
    /// (`ChatViewModel.linkBaseURL`).
    public static var openAppLink: (URL, URL?) -> Bool = { _, _ in false }
    /// What to draw in place of a link, in every chat: such as the post a link points at, drawn as `.post`. Chats
    /// ask for each link a message's cards and link previews open (the embed takes the card's place) and each web
    /// link in its text (added after its embeds). Return nil when there is nothing, or nothing yet: start loading it
    /// then, and call `linksDidResolve()` once it has loaded. Asked often, so answer from memory.
    public static var resolveLink: ((URL) -> ChatEmbed?)?
    /// Opens a post's photos and videos (`.post` embeds) in the app's own full-screen viewer, at the one tapped by its
    /// index in `media`. Unset (the default), they open in the chat's image viewer and video player like any other.
    public static var openPostMedia: ((ChatPost, Int) -> Void)?
    /// Opens a chat's photos and videos in the app's own full-screen viewer, at the one tapped, paging through every
    /// one the chat has loaded and older ones as they load. Unset (the default), each opens alone in the chat's image
    /// viewer or video player.
    public static var openChatMedia: ((ChatMediaGallery) -> Void)?
    /// The languages voice messages are transcribed in, most likely first; each is tried until one is clearly
    /// right. The default is the user's preferred languages.
    public static var transcriptionLanguages: () -> [Locale] = { Locale.preferredLanguages.map(Locale.init(identifier:)) }
    /// The app's own transcriber for voice messages, tried before the system's. `nil` (the default) leaves them to the
    /// system, which needs iOS 26.
    public static var voiceTranscriber: (any ChatVoiceTranscribing)?
    /// Where every chat's history is kept. The default is in Application Support; an app whose notification
    /// extension writes messages too sets one in its App Group container before any chat is made.
    public static var store: ChatStore = {
        do {
            return try ChatStore()
        } catch {
            fatalError("Chat store failed to open: \(error)")
        }
    }()

    /// Draws open chats' links again with what `resolveLink` returns now.
    public static func linksDidResolve() {
        NotificationCenter.default.post(name: linksDidResolveNotification, object: nil)
    }

    nonisolated static let linksDidResolveNotification = Notification.Name("StupidChatKit.linksDidResolve")
}

/// A chat network, named by its id (such as "telegram"). The framework only compares networks; an app adds its
/// networks as static members (`static let telegram = ChatNetwork(rawValue: "telegram")`).
public struct ChatNetwork: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

/// Something the user did in a chat, reported through `ChatKit.onEvent`. An `error` is set when it failed.
public enum ChatEvent {
    case opened(network: ChatNetwork)
    case searched(network: ChatNetwork)
    case messageSent(network: ChatNetwork, hasAttachment: Bool, isVoice: Bool, isReply: Bool, error: (any Error)?)
    case messageEdited(network: ChatNetwork, error: (any Error)?)
    case messageDeleted(network: ChatNetwork, error: (any Error)?)
    case messageForwarded(network: ChatNetwork, from: ChatNetwork, isNative: Bool, error: (any Error)?)
    case messageButtonPressed(network: ChatNetwork, error: (any Error)?)
    /// A voice message was transcribed, in a language the user chose (`isLanguageChosen`) or the best of theirs.
    /// A `ChatTranscriptionError` says why there is no transcript.
    case voiceTranscribed(network: ChatNetwork, isLanguageChosen: Bool, error: (any Error)?)
}

/// An error a `ChatListProvider` throws when its network isn't connected: when `isNotConnected`, the provider
/// lists no chats and shows no error.
public protocol ChatNotConnectedError: Error {
    var isNotConnected: Bool { get }
}

/// An error a send throws when the network couldn't be reached, so the message didn't go: when `isOffline`, the
/// framework keeps the message in the outbox, shown as sending, and sends it again once the chat can (it
/// reconnects, the device comes back online, or a retry goes through). `URLError`s that mean the same (no
/// internet, the host couldn't be found or reached) count without it.
public protocol ChatOfflineError: Error {
    var isOffline: Bool { get }
}

enum ChatOffline {
    /// Whether `error` says the message never reached the network, so sending it again can't make it twice.
    static func isOffline(_ error: any Error) -> Bool {
        if let error = error as? any ChatOfflineError {
            return error.isOffline
        }
        guard let error = error as? URLError else { return false }
        return switch error.code {
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed,
             .internationalRoamingOff, .callIsActive:
            true
        default:
            false
        }
    }
}

/// Reminders of messages in one chat, offered in a message's long-press menu when the chat's view model has
/// them (`ChatViewModel.reminders`). The app keeps and delivers them.
@MainActor
public protocol ChatReminders {
    /// Posted when the chat's reminders change.
    var didChange: Notification.Name { get }
    /// Message id → when its reminder is due, the earliest when it has several.
    func dueDates() -> [String: Date]
    /// Drops the message's reminders.
    func markDone(messageId: String)
    /// `delay` is the preset `dueDate` came from; `nil` for a date the user picked.
    func schedule(_ message: ChatMessage, dueDate: Date, delay: ChatReminderDelay?) async throws
}

/// The app's own archive, for chats whose network has none (adapters without `ChatArchiving`), such as one kept
/// in sync across the user's devices. Given to `ChatListViewModel`, which files the chats it holds under the
/// archive and offers Archive in those chats (`ChatViewModel.canArchive`).
@MainActor
public protocol ChatLocalArchive: AnyObject {
    /// Posted when which chats are archived changes, such as from another device.
    var didChange: Notification.Name { get }
    /// Whether the user archived the chat, by its row's id (`ChatSummary.id`).
    func isArchived(_ chatId: String) -> Bool
    func setArchived(_ archived: Bool, chatId: String)
}

/// The presets a message's "Remind Me" offers.
public enum ChatReminderDelay: CaseIterable, Sendable {
    case fiveMinutes, thirtyMinutes, oneHour, threeHours, tomorrow

    public var title: String {
        switch self {
        case .fiveMinutes: "In 5 Minutes"
        case .thirtyMinutes: "In 30 Minutes"
        case .oneHour: "In 1 Hour"
        case .threeHours: "In 3 Hours"
        case .tomorrow: "Tomorrow"
        }
    }

    /// Tomorrow is 9 AM local time.
    public func dueDate(from now: Date = Date(), calendar: Calendar = .current) -> Date {
        switch self {
        case .fiveMinutes: now.addingTimeInterval(5 * 60)
        case .thirtyMinutes: now.addingTimeInterval(30 * 60)
        case .oneHour: now.addingTimeInterval(60 * 60)
        case .threeHours: now.addingTimeInterval(3 * 60 * 60)
        case .tomorrow:
            calendar.date(bySettingHour: 9, minute: 0, second: 0, of: calendar.date(byAdding: .day, value: 1, to: now) ?? now) ?? now
        }
    }
}

/// "Redact names": people's names in chats show as "Redacted", such as for screenshots. On while the bool in
/// `UserDefaults.standard` at `defaultsKey` is true.
public enum ChatRedaction {
    public static let defaultsKey = "redactionEnabled"

    /// For UIKit code that can't use `@AppStorage(ChatRedaction.defaultsKey)`.
    public static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: defaultsKey)
    }

    /// A chat participant's name.
    public static func name(_ value: String, enabled: Bool = isEnabled) -> String {
        enabled ? "Redacted" : value
    }

    /// Text with each `@` mention shown as `@Redacted`.
    public static func mentions(in text: String, pattern: NSRegularExpression?, enabled: Bool = isEnabled) -> String {
        guard enabled, let pattern else { return text }
        return pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "@Redacted")
    }
}
