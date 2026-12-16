import Foundation
import UIKit

/// One conversation in the Chats list. `Destination` is the app's id for a chat across its networks, which it
/// turns into the chat when the row is opened.
public struct ChatSummary<Destination: Hashable & Codable & Sendable>: Identifiable, Hashable, Codable, Sendable {
    /// Prefixed with the account's id, as two accounts can share a chat.
    public internal(set) var id: String
    /// The account the chat belongs to (`Account.id`).
    public internal(set) var accountId: String
    public let network: ChatNetwork
    public let title: String
    /// Shown muted before the title, as "<prefix> / <title>", such as the Apron server a room is on.
    public let titlePrefix: String?
    /// Shown under the title when there is no message yet.
    public let subtitle: String?
    public let avatarURL: URL?
    /// Colors the initials that stand in for a missing picture, as in Telegram: the other person's id in a DM
    /// (the id their messages carry, so it matches their bubbles), else the chat's own.
    public let avatarColorKey: String?
    /// The latest message, prefixed with "You: " or the sender in a group.
    public var preview: String?
    /// A small picture of the latest message's photo or video, shown before the preview, as in Telegram.
    public var previewThumbnailURL: URL?
    public var timestamp: Date?
    public var unreadCount: Int
    public let destination: Destination
    /// Whether previews of others' messages start with the sender's name: in rooms and groups, not in DMs.
    public let namesSenderInPreview: Bool
    /// Whether the title is a person's name or a list of members' names, which "Redact names" hides.
    public let titleNamesPeople: Bool
    /// Optional so chat lists cached before it existed still decode.
    private var muted: Bool?
    /// Optional so chat lists cached before it existed still decode.
    private var unseenReactions: Int?
    /// The other person's presence in a one-to-one chat, so the chat opens showing it.
    public let presence: ChatPresence?
    /// The network's id for the latest message, the `ChatRecord.id` it is stored under; when the store holds it,
    /// the chat's stored messages are current and opening it fetches nothing.
    public var latestMessageId: String?

    /// Whether the user muted the chat on its network, so its unread count is shown quietly.
    public internal(set) var isMuted: Bool {
        get { muted == true }
        set { muted = newValue }
    }

    /// Messages of the user's that others reacted to since the user last saw them.
    public internal(set) var unseenReactionCount: Int {
        get { unseenReactions ?? 0 }
        set { unseenReactions = newValue }
    }

    /// The chat as one account's; `nil` keeps the account a provider already set, such as an Apron server's.
    public func scoped(to accountId: String?) -> ChatSummary {
        var chat = self
        guard let owner = accountId, chat.accountId != owner else { return chat }
        chat.accountId = owner
        chat.id = "\(owner)|\(id)"
        return chat
    }

    public init(
        id: String,
        network: ChatNetwork,
        title: String,
        titlePrefix: String? = nil,
        subtitle: String? = nil,
        avatarURL: URL?,
        avatarColorKey: String? = nil,
        preview: String?,
        previewThumbnailURL: URL? = nil,
        timestamp: Date?,
        unreadCount: Int,
        unseenReactionCount: Int = 0,
        destination: Destination,
        namesSenderInPreview: Bool = true,
        titleNamesPeople: Bool = false,
        isMuted: Bool = false,
        presence: ChatPresence? = nil,
        latestMessageId: String? = nil,
    ) {
        self.id = id
        accountId = ""
        self.network = network
        self.title = title
        self.titlePrefix = titlePrefix
        self.subtitle = subtitle
        self.avatarURL = avatarURL
        self.avatarColorKey = avatarColorKey
        self.preview = preview
        self.previewThumbnailURL = previewThumbnailURL
        self.timestamp = timestamp
        self.unreadCount = unreadCount
        unseenReactions = unseenReactionCount
        self.destination = destination
        self.namesSenderInPreview = namesSenderInPreview
        self.titleNamesPeople = titleNamesPeople
        muted = isMuted
        self.presence = presence
        self.latestMessageId = latestMessageId
    }
}

/// One network's rows for the Chats list.
public struct ChatListPage<Destination: Hashable & Codable & Sendable>: Sendable {
    public let chats: [ChatSummary<Destination>]
    /// The chats the user archived on the network; `nil` when the archive didn't load, so the rows already
    /// listed stay. Networks without an archive return none.
    public let archived: [ChatSummary<Destination>]?
    /// The accounts a provider without one lists apart, such as each Apron server, with how each one's load
    /// went; `nil` when the page is all one account's.
    public let accounts: [AccountResult]?

    public struct AccountResult: Sendable {
        public let accountId: String
        public let label: String
        /// Why the account's rows didn't load; `nil` when they did.
        public let error: Error?
        /// Whether the rows already listed for the account are current, kept so by a live connection; the page
        /// then has none of them and the list keeps them, so a reload doesn't read them again.
        public let isCurrent: Bool

        public init(accountId: String, label: String, error: Error?, isCurrent: Bool = false) {
            self.accountId = accountId
            self.label = label
            self.error = error
            self.isCurrent = isCurrent
        }
    }

    public init(chats: [ChatSummary<Destination>], archived: [ChatSummary<Destination>]?, accounts: [AccountResult]? = nil) {
        self.chats = chats
        self.archived = archived
        self.accounts = accounts
    }
}

/// A chat network's part of the Chats list. Each network conforms its client or source; the list knows networks
/// only through this.
public protocol ChatListProvider<Destination>: Sendable {
    associatedtype Destination: Hashable & Codable & Sendable

    var chatNetwork: ChatNetwork { get }
    /// The network's rows. Throws a `ChatNotConnectedError` when the network isn't connected, which lists none.
    func chatList() async throws -> ChatListPage<Destination>
}

/// A provider that finds the chat a notification or link names when it isn't listed under exactly that
/// destination, or stands in for one the list doesn't have yet.
public protocol ChatListResolving<Destination>: ChatListProvider {
    /// The chat among `chats` (this provider's rows) that `destination` names, or a row standing in for it;
    /// `nil` when the destination isn't this provider's.
    @MainActor func chat(for destination: Destination, in chats: [ChatSummary<Destination>]) -> ChatSummary<Destination>?
}

/// One account's provider, as the Chats list loads it.
public struct ChatListSource<Destination: Hashable & Codable & Sendable> {
    public let provider: any ChatListProvider<Destination>
    /// The account the rows belong to; `nil` when the provider names each row's account itself, as Apron's
    /// does for its servers.
    public let accountId: String?
    /// Names the account in errors, such as "Telegram" or, with several, "Telegram Alice".
    public let label: String

    public init(provider: any ChatListProvider<Destination>, accountId: String?, label: String) {
        self.provider = provider
        self.accountId = accountId
        self.label = label
    }

    /// Whether the row is this source's. Without an account, the source's rows are those of its network, such
    /// as every Apron server's.
    func owns(_ chat: ChatSummary<Destination>) -> Bool {
        accountId.map { chat.accountId == $0 } ?? (chat.network == provider.chatNetwork)
    }
}

/// How one connection's chats last loaded, for the Chats list's status indicator.
public struct ChatConnectionStatus: Identifiable, Equatable, Sendable {
    /// The account id, or the network's name for a provider that lists no accounts apart.
    public let id: String
    public let network: ChatNetwork
    public let label: String
    /// Why the last load failed; `nil` when it loaded.
    public let error: String?
}

enum ChatListPrefetch {
    /// A busy chat loads ahead at most this often, so a group's every message isn't a fetch; opening it fetches
    /// what's newer. Tests shorten it.
    nonisolated(unsafe) static var interval: TimeInterval = 20
}

/// Every chat across every account's chat networks, newest first.
@MainActor
public final class ChatListViewModel<Destination: Hashable & Codable & Sendable>: ObservableObject {
    public typealias Summary = ChatSummary<Destination>

    @Published public private(set) var chats: [Summary] = []
    /// Chats the user archived on their network (Telegram's Archive folder, archived X chats), or in the app's
    /// archive (`localArchive`) for a network without one, shown apart from `chats`.
    @Published public private(set) var archivedChats: [Summary] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var hasLoaded = false
    /// Every connected account as of the last load, in source order, with the reason for any failure.
    /// Accounts that aren't connected aren't listed.
    @Published public private(set) var connections: [ChatConnectionStatus] = []

    /// Each open chat's latest row state, numbered by `followedUpdateCount` when it came. A load that began
    /// before an update keeps it, rather than putting back what it fetched earlier: at launch from a notification,
    /// the first load can finish after the opened chat was read.
    private var followedRows: [String: FollowedRow] = [:]
    private var followedUpdateCount = 0
    /// The open chats, told when a rebuilt row names a latest message they may not hold.
    private var followedChats: [String: WeakChat] = [:]

    private struct WeakChat {
        weak var viewModel: ChatViewModel?
    }

    /// Rows that may be behind their networks: listed from the cache at launch, or from before the app was last in
    /// the background, where live connections stop. Until the network rebuilds one, a chat opened from it (such as
    /// from a notification) doesn't take its latest message as the network's, which would let the chat skip loading
    /// the messages the notification is about.
    private(set) var staleRows: Set<String> = []
    private var staleCount = 0
    private let store: () -> ChatStore
    private nonisolated(unsafe) var backgroundObserver: (any NSObjectProtocol)?

    private struct FollowedRow {
        let update: Int
        let latest: ChatMessage?
        let body: String?
        let unreadCount: Int
        let unseenReactionCount: Int?
    }

    /// Builds the chat for a row so its newest messages can load into the store ahead of opening it
    /// (`ChatViewModel.prefetch()`); nil for a chat that can't. Whenever the list changes, the first
    /// `prefetchLimit` rows (unmuted before muted, unread before read, then newest) load unless the store already
    /// holds their latest message, so a chat opens on its messages rather than waiting for them.
    public var prefetcher: ((Summary) -> ChatViewModel?)? {
        didSet { schedulePrefetch() }
    }

    /// How many rows are kept loaded ahead, after Telegram's preloading.
    public static var prefetchLimit: Int {
        30
    }

    /// How many load at once.
    static var prefetchConcurrency: Int {
        3
    }

    static var prefetchInterval: TimeInterval {
        ChatListPrefetch.interval
    }

    /// When each row last loaded ahead.
    private var prefetchedAt: [String: Date] = [:]

    /// The rows to keep loaded, in the order they load.
    static func prefetchOrder(_ chats: [Summary]) -> [Summary] {
        let ranked = chats.enumerated().sorted { lhs, rhs in
            if lhs.element.isMuted != rhs.element.isMuted {
                return !lhs.element.isMuted
            }
            let lhsUnread = lhs.element.unreadCount > 0, rhsUnread = rhs.element.unreadCount > 0
            if lhsUnread != rhsUnread {
                return lhsUnread
            }
            return lhs.offset < rhs.offset
        }
        return Array(ranked.prefix(prefetchLimit).map(\.element))
    }

    /// A load ahead that hasn't finished in this time is given up, so one slow network doesn't hold the rest.
    static var prefetchTimeout: Duration {
        .seconds(20)
    }

    /// Each prefetched row's id and state, so a row loads again only once it has changed.
    private var prefetched: Set<String> = []
    /// Each row's preview when its links were last asked for.
    private var linkPreviews: [String: String] = [:]
    private var prefetchTask: Task<Void, Never>?
    private var prefetchesAgain = false

    /// The accounts' providers as of each load, since accounts come and go.
    private let sources: () -> [ChatListSource<Destination>]
    /// The last loaded list, shown at launch while it refreshes, so only the very first load waits.
    private let cacheURL: URL
    private let archiveCacheURL: URL
    /// The app's archive, for chats whose network has none: their rows are filed under `archivedChats`.
    private let localArchive: (any ChatLocalArchive)?
    /// Rows in `archivedChats` because of `localArchive`, which go back to `chats` once it no longer has them,
    /// such as when the user unarchives one on another device.
    private var locallyArchivedRows: Set<String> = []
    private nonisolated(unsafe) var localArchiveObserver: (any NSObjectProtocol)?

    public init(
        sources: @escaping () -> [ChatListSource<Destination>],
        caches: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0],
        store: @escaping () -> ChatStore = { ChatKit.store },
        localArchive: (any ChatLocalArchive)? = nil,
    ) {
        self.sources = sources
        self.store = store
        self.localArchive = localArchive
        cacheURL = caches.appending(path: "chat-list.json")
        archiveCacheURL = caches.appending(path: "chat-list-archived.json")
        if let data = try? Data(contentsOf: cacheURL), let cached = try? JSONDecoder().decode([Summary].self, from: data) {
            chats = cached
            hasLoaded = true
        }
        if let data = try? Data(contentsOf: archiveCacheURL), let cached = try? JSONDecoder().decode([Summary].self, from: data) {
            archivedChats = cached
        }
        if let localArchive {
            locallyArchivedRows = Set(archivedChats.map(\.id).filter { localArchive.isArchived($0) })
            localArchiveObserver = NotificationCenter.default.addObserver(forName: localArchive.didChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setLists() }
            }
        }
        staleRows = Set((chats + archivedChats).map(\.id))
        backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appDidEnterBackground() }
        }
    }

    deinit {
        backgroundObserver.map(NotificationCenter.default.removeObserver)
        localArchiveObserver.map(NotificationCenter.default.removeObserver)
    }

    /// Live connections stop in the background, so every account may miss messages from here: stored chats stop
    /// counting as current and the rows as the networks' latest.
    func appDidEnterBackground() {
        staleRows = Set((chats + archivedChats).map(\.id))
        staleCount += 1
        store().raiseEpochs()
    }

    /// The chat a notification or link names: the listed one, else what its provider finds or stands in for.
    public func chat(for destination: Destination) -> Summary? {
        let all = chats + archivedChats
        if let listed = all.first(where: { $0.destination == destination }) {
            return listed
        }
        for source in sources() {
            guard let provider = source.provider as? any ChatListResolving<Destination>,
                  let chat = provider.chat(for: destination, in: all.filter(source.owns)) else { continue }
            return chat.scoped(to: source.accountId)
        }
        return nil
    }

    /// Reloads every account at once; each keeps its previous chats when it fails.
    public func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let startedAfter = followedUpdateCount
        let staleCountAtStart = staleCount
        let sources = sources()
        let providers = sources.map(\.provider)
        let results = await withTaskGroup(of: (Int, Result<ChatListPage<Destination>, Error>).self) { group in
            for (index, provider) in providers.enumerated() {
                group.addTask { await (index, Self.result { try await provider.chatList() }) }
            }
            var results: [Result<ChatListPage<Destination>, Error>?] = Array(repeating: nil, count: providers.count)
            for await (index, result) in group {
                results[index] = result
            }
            return results.compactMap(\.self)
        }

        var merged: [Summary] = []
        var archived: [Summary] = []
        var statuses: [ChatConnectionStatus] = []
        let previous = Dictionary(connections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func status(id: String, network: ChatNetwork, label: String, error: Error?) -> ChatConnectionStatus {
            // A reload cut short (such as by opening a chat) isn't a failure worth showing; the last status stays.
            if let error, Self.isCancellation(error) {
                return previous[id] ?? ChatConnectionStatus(id: id, network: network, label: label, error: nil)
            }
            return ChatConnectionStatus(id: id, network: network, label: label, error: error?.localizedDescription)
        }
        var rebuilt: [Summary] = []
        for (source, result) in zip(sources, results) {
            let network = source.provider.chatNetwork
            let sourceId = source.accountId ?? network.rawValue
            switch result {
            case let .success(page):
                let pageChats = page.chats.map { $0.scoped(to: source.accountId) }
                merged += pageChats
                rebuilt += pageChats
                if let pageArchived = page.archived {
                    let pageArchived = pageArchived.map { $0.scoped(to: source.accountId) }
                    archived += pageArchived
                    rebuilt += pageArchived
                } else {
                    archived += archivedChats.filter(source.owns)
                }
                guard let accounts = page.accounts else {
                    statuses.append(status(id: sourceId, network: network, label: source.label, error: nil))
                    continue
                }
                for account in accounts {
                    statuses.append(status(id: account.accountId, network: network, label: account.label, error: account.error))
                    // An account that failed, or whose rows are kept current, keeps the rows it had.
                    if account.error != nil || account.isCurrent {
                        merged += chats.filter { $0.accountId == account.accountId }
                        archived += archivedChats.filter { $0.accountId == account.accountId }
                    }
                }
            case let .failure(error):
                merged += chats.filter(source.owns)
                archived += archivedChats.filter(source.owns)
                statuses.append(status(id: sourceId, network: network, label: source.label, error: error))
            }
        }
        connections = statuses
        followedRows = followedRows.filter { $0.value.update > startedAfter }
        setLists(chats: merged.map(keepingFollowedState), archived: archived.map(keepingFollowedState))
        if staleCount == staleCountAtStart {
            rowsRebuilt(rebuilt)
        }
    }

    /// Rows the network just built: they're its latest, and each open chat whose row now names a different latest
    /// message fetches it unless it holds it.
    private func rowsRebuilt(_ rows: [Summary]) {
        staleRows.subtract(rows.map(\.id))
        followedChats = followedChats.filter { $0.value.viewModel != nil }
        for row in rows {
            guard let viewModel = followedChats[row.id]?.viewModel else { continue }
            viewModel.rowWasRebuilt(unreadCount: row.unreadCount, latestMessageId: row.latestMessageId)
            guard let latest = row.latestMessageId, latest != viewModel.latestMessageId else { continue }
            viewModel.rowDidChange(latestMessageId: latest)
        }
    }

    /// The row as its open chat last reported it, for updates the finishing load doesn't include. Naming the same
    /// latest message, the lower count is the newer one (see `keepingFollowedReadState`).
    private func keepingFollowedState(_ chat: Summary) -> Summary {
        guard let row = followedRows[chat.id] else { return chat }
        let unreadCount = row.latest.map { $0.id == chat.latestMessageId } == true ? min(row.unreadCount, chat.unreadCount) : row.unreadCount
        return Self.updated(chat, latest: row.latest, body: row.body, unreadCount: unreadCount, unseenReactionCount: row.unseenReactionCount)
    }

    /// Keeps the chat's row current while it is open, so returning to the list shows its latest message and
    /// read state without waiting for the reload.
    public func follow<ViewModel: ChatViewModel>(_ viewModel: ViewModel, chatId: String) -> ViewModel {
        if !staleRows.contains(chatId) {
            viewModel.latestMessageId = viewModel.latestMessageId ?? (chats + archivedChats).first { $0.id == chatId }?.latestMessageId
        }
        followedChats[chatId] = WeakChat(viewModel: viewModel)
        viewModel.listedUnreadCount = (chats + archivedChats).first { $0.id == chatId }?.unreadCount
        if let chat = chats.first(where: { $0.id == chatId }) {
            viewModel.isMuted = chat.isMuted
            viewModel.isArchived = false
        } else if let chat = archivedChats.first(where: { $0.id == chatId }) {
            viewModel.isMuted = chat.isMuted
            viewModel.isArchived = true
        }
        viewModel.rowSettingsDidChange = { [weak self] muted, archived in
            self?.updateChat(id: chatId, muted: muted, archived: archived)
        }
        if let localArchive {
            viewModel.archivesLocally = { [weak localArchive] archived in
                localArchive?.setArchived(archived, chatId: chatId)
            }
        }
        viewModel.summaryDidChange = { [weak self] latest, body, unreadCount, unseenReactionCount in
            guard let self else { return }
            followedUpdateCount += 1
            followedRows[chatId] = FollowedRow(update: followedUpdateCount, latest: latest, body: body, unreadCount: unreadCount, unseenReactionCount: unseenReactionCount)
            updateChat(id: chatId, latest: latest, body: body, unreadCount: unreadCount, unseenReactionCount: unseenReactionCount)
        }
        return viewModel
    }

    private func updateChat(id: String, latest: ChatMessage?, body: String?, unreadCount: Int, unseenReactionCount: Int?) {
        if let index = chats.firstIndex(where: { $0.id == id }) {
            let chat = Self.updated(chats[index], latest: latest, body: body, unreadCount: unreadCount, unseenReactionCount: unseenReactionCount)
            guard chat != chats[index] else { return }
            var updated = chats
            updated[index] = chat
            setChats(updated)
        } else if let index = archivedChats.firstIndex(where: { $0.id == id }) {
            let chat = Self.updated(archivedChats[index], latest: latest, body: body, unreadCount: unreadCount, unseenReactionCount: unseenReactionCount)
            guard chat != archivedChats[index] else { return }
            var updated = archivedChats
            updated[index] = chat
            setArchivedChats(updated)
        }
    }

    /// A row the user muted or archived from its chat, changed at once rather than on the next load, which the
    /// network's own answer then confirms.
    private func updateChat(id: String, muted: Bool?, archived: Bool?) {
        // A chat unarchived on its network leaves the app's archive too, which may still hold it from before its
        // network had one.
        if archived == false, let localArchive, localArchive.isArchived(id) {
            localArchive.setArchived(false, chatId: id)
        }
        let isArchived = archivedChats.contains { $0.id == id }
        guard var chat = (isArchived ? archivedChats : chats).first(where: { $0.id == id }) else { return }
        if let muted {
            chat.isMuted = muted
        }
        let remaining = (isArchived ? archivedChats : chats).filter { $0.id != id }
        if archived ?? isArchived == isArchived {
            isArchived ? setArchivedChats(remaining + [chat]) : setChats(remaining + [chat])
        } else if isArchived {
            locallyArchivedRows.remove(id)
            setLists(chats: chats + [chat], archived: remaining)
        } else {
            setLists(chats: remaining, archived: archivedChats + [chat])
        }
    }

    /// `unseenReactionCount` is `nil` for chats that don't track unseen reactions, which keep the row's.
    private static func updated(_ chat: Summary, latest: ChatMessage?, body: String?, unreadCount: Int, unseenReactionCount: Int?) -> Summary {
        var chat = chat
        if let latest, let body {
            chat.preview = if latest.isOwn {
                "You: \(body)"
            } else if chat.namesSenderInPreview {
                "\(latest.sender.name): \(body)"
            } else {
                body
            }
            chat.previewThumbnailURL = latest.embeds.lazy.compactMap(\.previewThumbnailURL).first
            chat.timestamp = latest.timestamp ?? chat.timestamp
            if !latest.isSending {
                chat.latestMessageId = latest.id
            }
        }
        chat.unreadCount = unreadCount
        if let unseenReactionCount {
            chat.unseenReactionCount = unseenReactionCount
        }
        return chat
    }

    /// Whether the chat is listed, such as an Apron room the user has joined.
    public func contains(_ destination: Destination) -> Bool {
        (chats + archivedChats).contains { $0.destination == destination }
    }

    /// Replaces a set of rows that a live connection rebuilt, such as one Apron server's rooms. The rows name
    /// their account.
    public func replaceChats(where isReplaced: (Summary) -> Bool, with summaries: [Summary]) {
        setChats(chats.filter { !isReplaced($0) } + summaries.map(keepingFollowedReadState))
        rowsRebuilt(summaries)
    }

    /// A rebuilt row of a followed chat whose latest message the chat has already shown keeps the chat's counts
    /// where they're lower: the network may have built it from what it knew before the user read in the chat, such as
    /// a reload after the message arrived that finished before the read mark did. Without a newer message the count
    /// only falls, so a lower count from the network is newer than the chat's: the user read it elsewhere (in another
    /// app, or after the chat closed), and keeping the chat's put the read chat back unread. A row with a newer latest
    /// message is the network's.
    private func keepingFollowedReadState(_ chat: Summary) -> Summary {
        guard let row = followedRows[chat.id], let latest = row.latest, latest.id == chat.latestMessageId else { return chat }
        return Self.updated(chat, latest: latest, body: row.body, unreadCount: min(row.unreadCount, chat.unreadCount), unseenReactionCount: row.unseenReactionCount)
    }

    /// Rows rebuilt for chats with new messages, replacing those chats' rows. `accountId` names the account
    /// they came from, unless the rows already do.
    public func updateChats(_ summaries: [Summary], accountId: String? = nil) {
        let summaries = summaries.map { $0.scoped(to: accountId) }
        let ids = Set(summaries.map(\.id))
        replaceChats(where: { ids.contains($0.id) }, with: summaries)
    }

    private func setChats(_ summaries: [Summary]) {
        setLists(chats: summaries)
    }

    private func setArchivedChats(_ summaries: [Summary]) {
        setLists(archived: summaries)
    }

    /// Sets either list or both (`nil` keeps it), filing the rows `localArchive` holds under the archive and
    /// moving back those it no longer does. A row in both lists is the main list's: a network whose archive didn't
    /// load keeps its previous archived rows, one of which may be back in the list.
    private func setLists(chats newChats: [Summary]? = nil, archived newArchived: [Summary]? = nil) {
        var main = newChats ?? chats
        var archived = newArchived ?? archivedChats
        if let localArchive {
            let unarchived = archived.filter { locallyArchivedRows.contains($0.id) && !localArchive.isArchived($0.id) }
            let mainIds = Set(main.map(\.id))
            main += unarchived.filter { !mainIds.contains($0.id) }
            let filed = main.filter { localArchive.isArchived($0.id) }
            let filedIds = Set(filed.map(\.id))
            main.removeAll { filedIds.contains($0.id) }
            let unarchivedIds = Set(unarchived.map(\.id))
            archived = archived.filter { !filedIds.contains($0.id) && !unarchivedIds.contains($0.id) } + filed
            locallyArchivedRows = Set(archived.map(\.id).filter { localArchive.isArchived($0) })
        }
        let mainIds = Set(main.map(\.id))
        archived.removeAll { mainIds.contains($0.id) }
        let byNewest = { (lhs: Summary, rhs: Summary) in (lhs.timestamp ?? .distantPast) > (rhs.timestamp ?? .distantPast) }
        main.sort(by: byNewest)
        archived.sort(by: byNewest)
        if newChats != nil || main != chats {
            chats = main
            hasLoaded = true
            schedulePrefetch()
            preloadLinks(in: chats)
            if let data = try? JSONEncoder().encode(chats) {
                try? data.write(to: cacheURL, options: .atomic)
            }
        }
        if newArchived != nil || archived != archivedChats {
            archivedChats = archived
            if let data = try? JSONEncoder().encode(archivedChats) {
                try? data.write(to: archiveCacheURL, options: .atomic)
            }
        }
    }

    /// Asks `ChatKit.resolveLink` for the links in each changed row's latest message, so what it draws for them
    /// (such as a post) has loaded before the chat opens, rather than growing the message once it has. Loading ahead
    /// stores messages without rendering them, so this is what reaches links in messages that arrive while away.
    private func preloadLinks(in rows: [Summary]) {
        guard let resolve = ChatKit.resolveLink else { return }
        for row in rows {
            guard let preview = row.preview, linkPreviews[row.id] != preview else { continue }
            linkPreviews[row.id] = preview
            for url in ChatViewModel.webLinks(in: preview) {
                _ = resolve(url)
            }
        }
    }

    /// Loads ahead now and returns once the rows due have loaded, such as in a background refresh.
    public func loadAhead() async {
        schedulePrefetch()
        await prefetchTask?.value
    }

    private func schedulePrefetch() {
        guard prefetcher != nil else { return }
        guard prefetchTask == nil else {
            prefetchesAgain = true
            return
        }
        prefetchTask = Task { [weak self] in
            repeat {
                self?.prefetchesAgain = false
                await self?.prefetchUnread()
            } while self?.prefetchesAgain == true
            self?.prefetchTask = nil
        }
    }

    /// A few chats at a time; each is tried once per latest message and unread count, so a failure waits for the
    /// row to change rather than retrying.
    private func prefetchUnread() async {
        var due: [(key: String, viewModel: ChatViewModel)] = []
        for chat in Self.prefetchOrder(chats) {
            let key = "\(chat.id)|\(chat.latestMessageId ?? "")|\(chat.timestamp?.timeIntervalSince1970 ?? 0)|\(chat.unreadCount)"
            // A stale row's latest message would count the stored chat as current again.
            guard !prefetched.contains(key), !staleRows.contains(chat.id) else { continue }
            if let last = prefetchedAt[chat.id], Date().timeIntervalSince(last) < Self.prefetchInterval {
                retryPrefetch(after: Self.prefetchInterval - Date().timeIntervalSince(last))
                continue
            }
            guard let viewModel = prefetcher?(chat) else { continue }
            prefetched.insert(key)
            viewModel.latestMessageId = chat.latestMessageId
            guard !viewModel.isCurrent else { continue }
            prefetchedAt[chat.id] = Date()
            due.append((key, viewModel))
        }
        let models = due.map(\.viewModel)
        var index = 0
        while index < models.count {
            let batch = models[index ..< min(index + Self.prefetchConcurrency, models.count)]
            index += batch.count
            let loads = batch.map { viewModel in Task { await Self.prefetch(viewModel) } }
            for load in loads {
                await load.value
            }
        }
    }

    private var retryTask: Task<Void, Never>?

    /// Loads ahead again once rows held back by `prefetchInterval` may go.
    private func retryPrefetch(after delay: TimeInterval) {
        guard retryTask == nil else { return }
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(delay, 1)))
            self?.retryTask = nil
            self?.schedulePrefetch()
        }
    }

    private static func prefetch(_ viewModel: ChatViewModel) async {
        let load = Task { try await viewModel.prefetch() }
        let timeout = Task {
            try await Task.sleep(for: prefetchTimeout)
            load.cancel()
        }
        _ = await load.result
        timeout.cancel()
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private nonisolated static func result(_ load: () async throws -> ChatListPage<Destination>) async -> Result<ChatListPage<Destination>, Error> {
        do {
            return try await .success(load())
        } catch let error as any ChatNotConnectedError where error.isNotConnected {
            return .success(ChatListPage(chats: [], archived: [], accounts: []))
        } catch {
            return .failure(error)
        }
    }
}

public extension ChatEmbed {
    /// The picture a Chats row shows for a message with this embed: a photo, a video's poster, or a link
    /// preview's first one.
    var previewThumbnailURL: URL? {
        switch self {
        case let .image(url, _, _, _, opensViewer): opensViewer ? url : nil
        case let .video(_, posterURL, _, _, _): posterURL
        case let .linkPreview(_, _, _, media): media.lazy.compactMap(\.previewThumbnailURL).first
        default: nil
        }
    }
}
