import Foundation
@testable import StupidChatKit
import XCTest

/// An app's destinations, as the tests need them.
private enum TestDestination: Hashable, Codable {
    case spotify(chatId: String)
    case apron(serverURL: URL, roomId: String)
}

private typealias ChatSummary = StupidChatKit.ChatSummary<TestDestination>
private typealias ChatListPage = StupidChatKit.ChatListPage<TestDestination>
private typealias ChatListSource = StupidChatKit.ChatListSource<TestDestination>
private typealias ChatListViewModel = StupidChatKit.ChatListViewModel<TestDestination>

@MainActor
final class ChatListViewModelTests: XCTestCase {
    private var caches: URL!

    override func setUp() {
        caches = FileManager.default.temporaryDirectory.appending(path: "ChatListViewModelTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: caches)
    }

    func testMergesEveryAccountNewestFirst() async {
        let list = makeList([
            (FakeProvider(network: .spotify, page: .init(chats: [row("s", .spotify, minutesAgo: 5)], archived: [])), "spotify"),
            (FakeProvider(network: .telegram, page: .init(chats: [row("t", .telegram, minutesAgo: 1)], archived: [row("ta", .telegram, minutesAgo: 9)])), "telegram"),
        ])
        await list.load()
        XCTAssertEqual(list.chats.map(\.id), ["telegram|t", "spotify|s"])
        XCTAssertEqual(list.chats.map(\.accountId), ["telegram", "spotify"])
        XCTAssertEqual(list.archivedChats.map(\.id), ["telegram|ta"])
        XCTAssertEqual(list.connections.map(\.id), ["spotify", "telegram"])
        XCTAssertTrue(list.connections.allSatisfy { $0.error == nil })
    }

    func testChatsLoadAheadUnmutedAndUnreadFirstOnceUntilTheyChange() async throws {
        func unread(_ id: String, _ count: Int, minutesAgo: Double, muted: Bool = false, latest: String? = nil) -> ChatSummary {
            ChatSummary(id: id, network: .spotify, title: id, avatarURL: nil, preview: nil, timestamp: Date(timeIntervalSinceNow: -minutesAgo * 60),
                        unreadCount: count, destination: .spotify(chatId: id), isMuted: muted, latestMessageId: latest)
        }
        let provider = FakeProvider(network: .spotify, page: .init(chats: [
            unread("read", 0, minutesAgo: 1), unread("new", 2, minutesAgo: 2), unread("muted", 3, minutesAgo: 3, muted: true),
            unread("current", 1, minutesAgo: 4, latest: "stored"),
        ], archived: []))
        let list = makeList([(provider, "spotify")])
        ChatListPrefetch.interval = 0
        defer { ChatListPrefetch.interval = 20 }
        var prefetched: [String] = []
        list.prefetcher = { chat in PrefetchingChat(isCurrent: chat.latestMessageId == "stored") { prefetched.append(chat.id) } }
        await list.load()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(prefetched, ["spotify|new", "spotify|read", "spotify|muted"], "unmuted before muted, unread before read; current chats skip")

        await list.load()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(prefetched.count, 3, "an unchanged row doesn't load again")

        provider.page = .init(chats: [unread("new", 3, minutesAgo: 0)], archived: [])
        await list.load()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(prefetched.last, "spotify|new", "a new message loads it again")
        XCTAssertEqual(prefetched.count, 4)
    }

    func testTwoAccountsListTheSameChatApart() async {
        let shared = row("group", .telegram, minutesAgo: 1)
        let list = makeList([
            (FakeProvider(network: .telegram, page: .init(chats: [shared], archived: [])), "telegram-1"),
            (FakeProvider(network: .telegram, page: .init(chats: [shared], archived: [])), "telegram-2"),
        ])
        await list.load()
        XCTAssertEqual(Set(list.chats.map(\.id)), ["telegram-1|group", "telegram-2|group"])
    }

    func testAFailingAccountKeepsItsRowsAndIsReported() async {
        let first = FakeProvider(network: .telegram, page: .init(chats: [row("t1", .telegram, minutesAgo: 1)], archived: [row("ta", .telegram, minutesAgo: 2)]))
        let second = FakeProvider(network: .telegram, page: .init(chats: [row("t2", .telegram, minutesAgo: 3)], archived: []))
        let list = ChatListViewModel(sources: {
            [ChatListSource(provider: first, accountId: "telegram-1", label: "Telegram Alice"), ChatListSource(provider: second, accountId: "telegram-2", label: "Telegram Bob")]
        }, caches: caches)
        await list.load()
        first.error = URLError(.notConnectedToInternet)
        second.page = .init(chats: [], archived: [])
        await list.load()
        XCTAssertEqual(list.chats.map(\.id), ["telegram-1|t1"], "the other Telegram account's rows go, the failing one's stay")
        XCTAssertEqual(list.archivedChats.map(\.id), ["telegram-1|ta"])
        XCTAssertEqual(list.connections.map(\.label), ["Telegram Alice", "Telegram Bob"])
        XCTAssertNotNil(list.connections[0].error)
        XCTAssertNil(list.connections[1].error)
    }

    func testAnArchiveThatDidNotLoadKeepsItsRows() async {
        let telegram = FakeProvider(network: .telegram, page: .init(chats: [], archived: [row("ta", .telegram, minutesAgo: 2)]))
        let list = makeList([(telegram, "telegram")])
        await list.load()
        telegram.page = .init(chats: [row("t", .telegram, minutesAgo: 1)], archived: nil)
        await list.load()
        XCTAssertEqual(list.chats.map(\.id), ["telegram|t"])
        XCTAssertEqual(list.archivedChats.map(\.id), ["telegram|ta"])
    }

    func testAnAccountThatIsNotConnectedListsNothing() async {
        let x = FakeProvider(network: .x, page: .init(chats: [row("x", .x, minutesAgo: 1)], archived: [row("xa", .x, minutesAgo: 2)]))
        let list = makeList([(x, "x")])
        await list.load()
        x.error = NotConnected()
        await list.load()
        XCTAssertTrue(list.chats.isEmpty)
        XCTAssertTrue(list.archivedChats.isEmpty)
        XCTAssertTrue(list.connections.isEmpty, "an account that isn't connected has no status")
    }

    func testRowsThatNameTheirAccountKeepItAndAFailureKeepsThemByNetwork() async throws {
        let one = try XCTUnwrap(URL(string: "wss://one.example"))
        let two = try XCTUnwrap(URL(string: "wss://two.example"))
        let apron = FakeProvider(network: .apron, page: .init(chats: [
            row("a", .apron, minutesAgo: 1, destination: .apron(serverURL: one, roomId: "a")).scoped(to: one.absoluteString),
            row("b", .apron, minutesAgo: 2, destination: .apron(serverURL: two, roomId: "b")).scoped(to: two.absoluteString),
        ], archived: []))
        let list = makeList([(apron, nil)])
        await list.load()
        XCTAssertEqual(list.chats.map(\.accountId), [one.absoluteString, two.absoluteString])
        apron.error = URLError(.timedOut)
        await list.load()
        XCTAssertEqual(list.chats.count, 2)
        list.replaceChats(where: { $0.destination == .apron(serverURL: one, roomId: "a") }, with: [])
        XCTAssertEqual(list.chats.map(\.accountId), [two.absoluteString])
    }

    func testAFailingAccountInAPageKeepsItsRowsAndIsReported() async throws {
        let one = try XCTUnwrap(URL(string: "wss://one.example"))
        let two = try XCTUnwrap(URL(string: "wss://two.example"))
        let oneId = one.absoluteString
        let twoId = two.absoluteString
        let rowOne = row("a", .apron, minutesAgo: 1, destination: .apron(serverURL: one, roomId: "a")).scoped(to: oneId)
        let rowTwo = row("b", .apron, minutesAgo: 2, destination: .apron(serverURL: two, roomId: "b")).scoped(to: twoId)
        let apron = FakeProvider(network: .apron, page: .init(chats: [rowOne, rowTwo], archived: [], accounts: [
            .init(accountId: oneId, label: "one", error: nil),
            .init(accountId: twoId, label: "two", error: nil),
        ]))
        let list = makeList([(apron, nil)])
        await list.load()
        apron.page = .init(chats: [rowOne], archived: [], accounts: [
            .init(accountId: oneId, label: "one", error: nil),
            .init(accountId: twoId, label: "two", error: URLError(.badServerResponse)),
        ])
        await list.load()
        XCTAssertEqual(list.chats.map(\.accountId), [oneId, twoId], "the failing server's rows stay")
        XCTAssertEqual(list.connections.map(\.id), [oneId, twoId])
        XCTAssertNil(list.connections[0].error)
        XCTAssertEqual(list.connections[1].error, URLError(.badServerResponse).localizedDescription)
    }

    func testACurrentAccountInAPageKeepsTheRowsItHas() async throws {
        let server = try XCTUnwrap(URL(string: "wss://one.example"))
        let accountId = server.absoluteString
        let first = row("a", .apron, minutesAgo: 5, destination: .apron(serverURL: server, roomId: "a")).scoped(to: accountId)
        let apron = FakeProvider(network: .apron, page: .init(chats: [first], archived: [], accounts: [
            .init(accountId: accountId, label: "one", error: nil),
        ]))
        let list = makeList([(apron, nil)])
        await list.load()
        // A live connection updates the row, then a reload finds its rows current.
        var live = first
        live.preview = "live"
        list.updateChats([live])
        apron.page = .init(chats: [], archived: [], accounts: [
            .init(accountId: accountId, label: "one", error: nil, isCurrent: true),
        ])
        await list.load()
        XCTAssertEqual(list.chats.map(\.preview), ["live"])
        XCTAssertEqual(list.connections.map(\.id), [accountId])
        XCTAssertNil(list.connections[0].error)
    }

    func testTheLastListShowsAtLaunch() async {
        let first = makeList([(FakeProvider(network: .spotify, page: .init(chats: [row("s", .spotify, minutesAgo: 1)], archived: [])), "spotify")])
        await first.load()
        let relaunched = makeList([])
        XCTAssertTrue(relaunched.hasLoaded)
        XCTAssertEqual(relaunched.chats.map(\.id), ["spotify|s"])
    }

    func testAListedChatOpensByItsDestination() async {
        let list = makeList([(FakeProvider(network: .spotify, page: .init(chats: [row("s", .spotify, minutesAgo: 1)], archived: [])), "spotify")])
        await list.load()
        XCTAssertEqual(list.chat(for: .spotify(chatId: "s"))?.id, "spotify|s")
        XCTAssertNil(list.chat(for: .spotify(chatId: "other")))
    }

    func testAProviderResolvesADestinationAmongItsOwnRows() async {
        let first = ResolvingFakeProvider(network: .spotify, page: .init(chats: [row("a", .spotify, minutesAgo: 1)], archived: []))
        let second = ResolvingFakeProvider(network: .spotify, page: .init(chats: [row("b", .spotify, minutesAgo: 2)], archived: []))
        let list = ChatListViewModel(sources: {
            [ChatListSource(provider: first, accountId: "spotify-1", label: "Spotify"), ChatListSource(provider: second, accountId: "spotify-2", label: "Spotify")]
        }, caches: caches)
        await list.load()
        XCTAssertEqual(list.chat(for: .spotify(chatId: "B"))?.id, "spotify-2|b", "each provider sees only its own rows")
        XCTAssertEqual(first.offered.map(\.id), ["spotify-1|a"])
    }

    /// At launch from a notification, the first load can finish after the opened chat was read; its counts,
    /// fetched before reading, mustn't put the unread count back.
    func testALoadThatStartedBeforeAnOpenChatUpdatedItKeepsTheChatsState() async throws {
        var unread = row("t", .telegram, minutesAgo: 1)
        unread.unreadCount = 3
        let provider = FakeProvider(network: .telegram, page: .init(chats: [unread], archived: []))
        let list = makeList([(provider, "telegram")])
        await list.load()
        XCTAssertEqual(list.chats.first?.unreadCount, 3)

        provider.isHeld = true
        let loading = Task { await list.load() }
        while !provider.isWaiting {
            await Task.yield()
        }
        let chat = try ChatViewModel(network: .telegram, chatKey: "telegram|t", title: "t", subtitle: "", canReply: true, draftStore: ChatDraftStore(defaults: XCTUnwrap(UserDefaults(suiteName: "ChatListViewModelTests-\(UUID().uuidString)"))))
        _ = list.follow(chat, chatId: "telegram|t")
        chat.summaryDidChange?(nil, nil, 0, nil)
        XCTAssertEqual(list.chats.first?.unreadCount, 0)

        provider.release()
        await loading.value
        XCTAssertEqual(list.chats.first?.unreadCount, 0, "the load's stale count overwrote the read chat")

        await list.load()
        XCTAssertEqual(list.chats.first?.unreadCount, 3, "a load started after the update is the network's latest")
    }

    /// A live reload of the rows can finish after the open chat was read, with the count from before the read mark.
    func testARebuiltRowOfAnOpenChatKeepsItsReadStateUntilANewerMessage() async throws {
        var stale = row("t", .telegram, minutesAgo: 1)
        stale.latestMessageId = "2"
        stale.unreadCount = 1
        let list = makeList([(FakeProvider(network: .telegram, page: .init(chats: [stale], archived: [])), "telegram")])
        await list.load()
        let chat = try ChatViewModel(network: .telegram, chatKey: "telegram|t", title: "t", subtitle: "", canReply: true, draftStore: ChatDraftStore(defaults: XCTUnwrap(UserDefaults(suiteName: "ChatListViewModelTests-\(UUID().uuidString)"))))
        _ = list.follow(chat, chatId: "telegram|t")
        let latest = ChatMessage(id: "2", sender: ChatUser(id: "u", name: "U", avatarURL: nil), timestamp: Date(), text: "hi", isOwn: false)
        chat.summaryDidChange?(latest, "hi", 0, nil)

        list.updateChats([stale], accountId: "telegram")
        XCTAssertEqual(list.chats.first?.unreadCount, 0, "the stale rebuilt row put the read chat's count back")

        var newer = stale
        newer.latestMessageId = "3"
        newer.unreadCount = 2
        newer.preview = "newer"
        list.updateChats([newer], accountId: "telegram")
        XCTAssertEqual(list.chats.first?.unreadCount, 2, "a row with a newer message is the network's")
        XCTAssertEqual(list.chats.first?.preview, "newer")
        XCTAssertEqual(list.chats.first?.latestMessageId, "3")
    }

    /// Read elsewhere (in another app, or after the chat closed), the rebuilt row names the same latest message with
    /// fewer unread: it's newer than what the chat reported, so the chat's count mustn't put it back.
    func testARowReadElsewhereTakesTheNetworksLowerCount() async throws {
        var listed = row("t", .telegram, minutesAgo: 1)
        listed.latestMessageId = "2"
        listed.unreadCount = 2
        let provider = FakeProvider(network: .telegram, page: .init(chats: [listed], archived: []))
        let list = makeList([(provider, "telegram")])
        await list.load()
        let chat = try ChatViewModel(network: .telegram, chatKey: "telegram|t", title: "t", subtitle: "", canReply: true, draftStore: ChatDraftStore(defaults: XCTUnwrap(UserDefaults(suiteName: "ChatListViewModelTests-\(UUID().uuidString)"))))
        _ = list.follow(chat, chatId: "telegram|t")
        XCTAssertEqual(chat.listedUnreadCount, 2)
        let latest = ChatMessage(id: "2", sender: ChatUser(id: "u", name: "U", avatarURL: nil), timestamp: Date(), text: "hi", isOwn: false)
        chat.summaryDidChange?(latest, "hi", 2, nil)

        var read = listed
        read.unreadCount = 0
        list.updateChats([read], accountId: "telegram")
        XCTAssertEqual(list.chats.first?.unreadCount, 0, "the open chat's count put the chat read elsewhere back unread")
        XCTAssertEqual(chat.listedUnreadCount, 0, "the chat hears the network's count")

        provider.isHeld = true
        let loading = Task { await list.load() }
        while !provider.isWaiting {
            await Task.yield()
        }
        chat.summaryDidChange?(latest, "hi", 2, nil)
        provider.page = .init(chats: [read], archived: [])
        provider.release()
        await loading.value
        XCTAssertEqual(list.chats.first?.unreadCount, 0, "a load naming the same message with fewer unread is newer")
    }

    /// An open chat's latest photo shows as the row's thumbnail, and text after it takes the thumbnail away.
    func testAnOpenChatsLatestPhotoBecomesTheRowsThumbnail() async throws {
        let list = makeList([(FakeProvider(network: .telegram, page: .init(chats: [row("t", .telegram, minutesAgo: 1)], archived: [])), "telegram")])
        await list.load()
        let chat = try ChatViewModel(network: .telegram, chatKey: "telegram|t", title: "t", subtitle: "", canReply: true, draftStore: ChatDraftStore(defaults: XCTUnwrap(UserDefaults(suiteName: "ChatListViewModelTests-\(UUID().uuidString)"))))
        _ = list.follow(chat, chatId: "telegram|t")
        let photoURL = try XCTUnwrap(URL(string: "https://example.com/photo.jpg"))
        let photo = ChatMessage(id: "2", sender: ChatUser(id: "u", name: "U", avatarURL: nil), timestamp: Date(), text: "clean", embeds: [.image(url: photoURL, aspectRatio: 1, alt: nil, link: nil, opensViewer: true)], isOwn: false)
        chat.summaryDidChange?(photo, "clean", 0, nil)
        XCTAssertEqual(list.chats.first?.previewThumbnailURL, photoURL)

        let text = ChatMessage(id: "3", sender: ChatUser(id: "u", name: "U", avatarURL: nil), timestamp: Date(), text: "hi", isOwn: false)
        chat.summaryDidChange?(text, "hi", 0, nil)
        XCTAssertNil(list.chats.first?.previewThumbnailURL)
    }

    /// Rows from before the app was in the background (or from the cache at launch) may be behind: a chat opened from
    /// one, such as from a notification, mustn't take its latest message as the network's and skip loading.
    func testAChatOpenedFromAStaleRowDoesntTakeItsLatestMessage() async throws {
        var listed = row("t", .telegram, minutesAgo: 1)
        listed.latestMessageId = "5"
        let provider = FakeProvider(network: .telegram, page: .init(chats: [listed], archived: []))
        let store = try ChatStore(url: caches.appending(path: "store.sqlite"))
        let list = ChatListViewModel(sources: { [ChatListSource(provider: provider, accountId: "telegram", label: "Telegram")] }, caches: caches, store: { store })
        XCTAssertNil(list.follow(chat(), chatId: "telegram|t").latestMessageId, "no load yet")
        await list.load()
        XCTAssertEqual(list.follow(chat(), chatId: "telegram|t").latestMessageId, "5")

        list.appDidEnterBackground()
        XCTAssertNil(list.follow(chat(), chatId: "telegram|t").latestMessageId, "the row is from before the background")
        list.updateChats([listed], accountId: "telegram")
        XCTAssertEqual(list.follow(chat(), chatId: "telegram|t").latestMessageId, "5", "the network rebuilt the row")

        let relaunched = ChatListViewModel(sources: { [ChatListSource(provider: provider, accountId: "telegram", label: "Telegram")] }, caches: caches, store: { store })
        XCTAssertEqual(relaunched.chats.map(\.id), ["telegram|t"])
        XCTAssertNil(relaunched.follow(chat(), chatId: "telegram|t").latestMessageId, "cached rows may be behind")
    }

    func testAnOpenChatHearsWhenItsRebuiltRowNamesANewerMessage() async {
        var listed = row("t", .telegram, minutesAgo: 1)
        listed.latestMessageId = "5"
        let provider = FakeProvider(network: .telegram, page: .init(chats: [listed], archived: []))
        let list = makeList([(provider, "telegram")])
        await list.load()
        let open = RowWatchingChat()
        _ = list.follow(open, chatId: "telegram|t")

        list.updateChats([listed], accountId: "telegram")
        await list.load()
        XCTAssertEqual(open.rowLatest, [], "the same latest message")

        listed.latestMessageId = "6"
        list.updateChats([listed], accountId: "telegram")
        XCTAssertEqual(open.rowLatest, ["6"])
        listed.latestMessageId = "7"
        provider.page = .init(chats: [listed], archived: [])
        await list.load()
        XCTAssertEqual(open.rowLatest, ["6", "7"])
    }

    func testStaleRowsDontLoadAhead() async {
        var listed = row("t", .telegram, minutesAgo: 1)
        listed.latestMessageId = "5"
        let list = makeList([(FakeProvider(network: .telegram, page: .init(chats: [listed], archived: [])), "telegram")])
        await list.load()
        list.appDidEnterBackground()
        var asked: [String] = []
        list.prefetcher = { chat in
            asked.append(chat.id)
            return nil
        }
        await list.loadAhead()
        XCTAssertEqual(asked, [], "asking whether it's stored would count the stored chat as current again")
        list.updateChats([listed], accountId: "telegram")
        await list.loadAhead()
        XCTAssertEqual(asked, ["telegram|t"])
    }

    func testLinksInRowsAreAskedForBeforeTheChatOpens() async throws {
        var asked: [URL] = []
        ChatKit.resolveLink = { url in
            asked.append(url)
            return nil
        }
        defer { ChatKit.resolveLink = nil }
        var linked = row("t", .telegram, minutesAgo: 1)
        linked.preview = "Ada: look https://x.com/ada/status/1"
        let list = makeList([(FakeProvider(network: .telegram, page: .init(chats: [linked, row("s", .spotify, minutesAgo: 2)], archived: [])), "telegram")])
        await list.load()
        XCTAssertEqual(asked, try [XCTUnwrap(URL(string: "https://x.com/ada/status/1"))])
        list.updateChats([linked], accountId: "telegram")
        XCTAssertEqual(asked.count, 1, "an unchanged preview isn't asked again")
        linked.preview = "Ada: and https://x.com/ada/status/2"
        list.updateChats([linked], accountId: "telegram")
        XCTAssertEqual(asked.last, URL(string: "https://x.com/ada/status/2"))
    }

    private func chat() -> ChatViewModel {
        ChatViewModel(network: .telegram, chatKey: "telegram|t", title: "t", subtitle: "", canReply: true, draftStore: ChatDraftStore(defaults: UserDefaults(suiteName: "ChatListViewModelTests-\(UUID().uuidString)")!))
    }

    func testTheAppsArchiveFilesItsChatsUnderTheArchiveAcrossLoads() async {
        let archive = FakeLocalArchive()
        archive.archived = ["spotify|s1"]
        let spotify = FakeProvider(network: .spotify, page: .init(chats: [row("s1", .spotify, minutesAgo: 1), row("s2", .spotify, minutesAgo: 2)], archived: []))
        let telegram = FakeProvider(network: .telegram, page: .init(chats: [row("t", .telegram, minutesAgo: 3)], archived: [row("ta", .telegram, minutesAgo: 4)]))
        let list = makeList([(spotify, "spotify"), (telegram, "telegram")], localArchive: archive)
        await list.load()
        XCTAssertEqual(list.chats.map(\.id), ["spotify|s2", "telegram|t"])
        XCTAssertEqual(list.archivedChats.map(\.id), ["spotify|s1", "telegram|ta"], "beside the network's own archive")

        list.updateChats([row("s1", .spotify, minutesAgo: 0)], accountId: "spotify")
        XCTAssertEqual(list.chats.map(\.id), ["spotify|s2", "telegram|t"], "a new message keeps the chat archived")
        XCTAssertEqual(list.archivedChats.map(\.id), ["spotify|s1", "telegram|ta"])

        let relaunched = makeList([(spotify, "spotify"), (telegram, "telegram")], localArchive: archive)
        XCTAssertEqual(relaunched.archivedChats.map(\.id), ["spotify|s1", "telegram|ta"], "the cached list keeps it archived")

        archive.changeRemotely(archived: true, chatId: "spotify|s2")
        archive.changeRemotely(archived: false, chatId: "spotify|s1")
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(list.chats.map(\.id), ["spotify|s1", "telegram|t"], "another device's changes move rows both ways")
        XCTAssertEqual(list.archivedChats.map(\.id), ["spotify|s2", "telegram|ta"])

        await list.load()
        XCTAssertEqual(list.chats.map(\.id), ["spotify|s1", "telegram|t"])
        XCTAssertEqual(list.archivedChats.map(\.id), ["spotify|s2", "telegram|ta"])
    }

    private func makeList(_ providers: [(FakeProvider, String?)], localArchive: (any ChatLocalArchive)? = nil) -> ChatListViewModel {
        ChatListViewModel(sources: {
            providers.map { ChatListSource(provider: $0.0, accountId: $0.1, label: $0.0.chatNetwork.rawValue) }
        }, caches: caches, localArchive: localArchive)
    }

    private func row(_ id: String, _ network: ChatNetwork, minutesAgo: Double, destination: TestDestination? = nil) -> ChatSummary {
        ChatSummary(
            id: id,
            network: network,
            title: id,
            avatarURL: nil,
            preview: nil,
            timestamp: Date(timeIntervalSinceNow: -minutesAgo * 60),
            unreadCount: 0,
            destination: destination ?? .spotify(chatId: id),
        )
    }
}

@MainActor
private final class RowWatchingChat: ChatViewModel {
    private(set) var rowLatest: [String] = []

    init() {
        super.init(network: .telegram, chatKey: "telegram|t", title: "t", subtitle: "", canReply: true, draftStore: ChatDraftStore(defaults: UserDefaults(suiteName: "RowWatchingChat-\(UUID().uuidString)")!))
    }

    override func rowDidChange(latestMessageId: String) {
        super.rowDidChange(latestMessageId: latestMessageId)
        rowLatest.append(latestMessageId)
    }
}

@MainActor
private final class PrefetchingChat: ChatViewModel {
    private let onPrefetch: () -> Void
    private let current: Bool

    init(isCurrent: Bool = false, onPrefetch: @escaping () -> Void) {
        self.onPrefetch = onPrefetch
        current = isCurrent
        super.init(network: .spotify, chatKey: "test", title: "Chat", subtitle: "", canReply: false, draftStore: ChatDraftStore(defaults: UserDefaults(suiteName: "PrefetchingChat-\(UUID().uuidString)")!))
    }

    override func prefetch() async throws {
        onPrefetch()
    }

    override var isCurrent: Bool {
        current
    }
}

@MainActor
private final class FakeProvider: ChatListProvider {
    let chatNetwork: ChatNetwork
    var page: ChatListPage
    var error: Error?

    init(network: ChatNetwork, page: ChatListPage) {
        chatNetwork = network
        self.page = page
    }

    /// While set, `chatList` waits for `release()`, as a slow network does.
    var isHeld = false
    private(set) var isWaiting = false
    private var waiter: CheckedContinuation<Void, Never>?

    func chatList() async throws -> ChatListPage {
        if isHeld {
            await withCheckedContinuation { waiter = $0; isWaiting = true }
        }
        if let error {
            throw error
        }
        return page
    }

    func release() {
        isHeld = false
        isWaiting = false
        waiter?.resume()
        waiter = nil
    }
}

@MainActor
private final class ResolvingFakeProvider: ChatListResolving {
    let chatNetwork: ChatNetwork
    let page: ChatListPage
    private(set) var offered: [ChatSummary] = []

    init(network: ChatNetwork, page: ChatListPage) {
        chatNetwork = network
        self.page = page
    }

    func chatList() async throws -> ChatListPage {
        page
    }

    /// Matches a Spotify chat id regardless of case.
    func chat(for destination: TestDestination, in chats: [ChatSummary]) -> ChatSummary? {
        offered = chats
        guard case let .spotify(chatId) = destination else { return nil }
        return chats.first { chat in
            guard case let .spotify(listed) = chat.destination else { return false }
            return listed.lowercased() == chatId.lowercased()
        }
    }
}

private struct NotConnected: ChatNotConnectedError {
    let isNotConnected = true
}
