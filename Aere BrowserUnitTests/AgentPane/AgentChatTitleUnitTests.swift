@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (2026-12-25) What a chat is called: the person's name for it, its agent's, the on-device model's, else the first words of
/// its first message; and where a chat without a folder works (docs/features/agent-chats-and-folders.md).
@MainActor
final class AgentChatTitleUnitTests: AereUnitTestCase {
    private let claude = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])

    override func setUp() async throws {
        try await super.setUp()
        AgentPaneRecentChats.clear()
        AgentPaneLastChat.clear()
        AgentChatTitles.resetForTests()
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentChatTitles.resetForTests()
                UnitTestDefaults.remove([AgentPaneRecentChats.defaultsKey, AgentPaneLastChat.defaultsKey, AgentChatNames.defaultsKey])
            }
        }
    }

    func testTheFirstWordsSayWhatTheMessageIsAbout() {
        let titles = [
            "hello": "hello",
            "fix the export button": "fix the export button",
            "Can you please find me the best deal on a mechanical keyboard under $100?": "The best deal on a mechanical keyboard under $100",
            "i want you to fix the login page. it shows an error when I sign in": "Fix the login page",
            "With the shell, copy the bell sound into this folder": "With the shell, copy the bell sound",
            "With the shell tool, copy the bell sound into this folder": "With the shell tool, copy the bell sound",
            "Fix the header, it is broken on phones since yesterday": "Fix the header",
            "On mobile fix the header, it is broken since yesterday": "On mobile fix the header",
            "npm test fails on the new branch since yesterday": "npm test fails on the new branch since yesterday",
        ]
        for (message, title) in titles { XCTAssertEqual(AgentChatTitle.words(of: message), title, message) }
        XCTAssertTrue(AgentChatTitle.words(of: "summarize https://www.example.com/news/2026/12/long-story-name in three short points")
            .hasPrefix("Summarize example.com"), "an address is its site")
        XCTAssertLessThanOrEqual(AgentChatTitle.words(of: String(repeating: "wonderful ", count: 80)).count, 60)
    }

    /// (Play-test) Earlier chats: Codex lists the whole first message, OpenCode a placeholder with the time.
    func testAChatTheAgentListsIsCalledAsInTheSidebar() {
        func name(_ title: String, isMessage: Bool = false) -> String? {
            var session = AgentChatSessionSummary(id: "listed", title: title, cwd: nil, updatedAt: nil)
            session.titleIsMessage = isMessage
            return AgentPaneChat.reopenedTitle(AgentPaneResume(session), kind: .codex, agentName: "Codex")
        }
        XCTAssertEqual(name("Can you please write a haiku about rain into rain.txt", isMessage: true), "Write a haiku about rain into rain.txt")
        for title in ["Write Rain Haiku To File", "Fix login page: handle errors when the session token expires", "New chat button does nothing",
                      "Let's Encrypt certificate renewal fails on staging"] {
            XCTAssertEqual(name(title), title, "a title the agent made stays as it is")
        }
        // Aere's own name for it comes first, looked up here or by the menu for its whole list.
        let record = AgentPaneLastChat(kind: .codex, sessionID: "listed", cwd: nil, title: "Rain haiku")
        let session = AgentChatSessionSummary(id: "listed", title: "Can you please write a haiku", cwd: nil, updatedAt: nil)
        XCTAssertEqual(AgentPaneChat.reopenedTitle(AgentPaneResume(session), kind: .codex, agentName: "Codex", saved: ["listed": record]), "Rain haiku")
        for title in ["New session - 2026-12-25T08:50:01.910Z", "New chat", "Untitled thread 3", ""] { XCTAssertNil(name(title), title) }
    }

    func testAnAgentsPlaceholderOrAnEchoOfTheMessageIsNoTitle() {
        func title(_ text: String, _ message: String? = nil) -> String? { AgentChatTitle.fromAgent(text, agentName: "Claude Code", message: message) }
        XCTAssertEqual(title("Export button fix"), "Export button fix")
        XCTAssertEqual(title("New login page"), "New login page")
        XCTAssertNil(title("New session - 2026-12-25T06:00:00.000Z"), "OpenCode, before it has one")
        XCTAssertNil(title("Untitled chat"))
        XCTAssertNil(title("  "))
        let message = "please fix the export button on the settings page, it does nothing"
        XCTAssertNil(title("please fix the export button on the", message), "only the message, cut")
        XCTAssertEqual(title("Fix export button", message), "Fix export button")
    }

    func testTheModelsAnswerMustBeATitleOfTheMessage() {
        let message = "Can you look at the login page? It shows an error since the update to Safari 27"
        func title(_ answer: String) -> String? { AgentChatTitle.fromModel(answer, message: message) }
        XCTAssertEqual(title("\"Login page error.\""), "Login page error")
        XCTAssertEqual(title("Fix The Login Page"), "Fix the login page")
        XCTAssertNil(title("Login"), "one word")
        XCTAssertNil(title("Weather in the morning"), "nothing of the message")
        XCTAssertNil(title("Login error in Chrome 140"), "names what the message doesn't")
        XCTAssertNil(title("Sure! I can help. Let me look at the login page for you right now"), "an answer")
    }

    /// The best name wins, whatever order they come in.
    func testABetterNameReplacesAWorseOneOnly() {
        let chat = AgentPaneChat(choice: claude, resume: AgentPaneResume(id: "s1", cwd: "/tmp/site", title: "please fix the export"))
        defer { chat.close() }
        XCTAssertEqual(chat.titleSource, .words)
        chat.handle(.title("Export button fix"))
        XCTAssertEqual(chat.title, "Export button fix")
        XCTAssertEqual(chat.titleSource, .agent)
        XCTAssertTrue(AgentChatTitles.namesChats(.claude), "the next chat waits a little for its title")
        XCTAssertFalse(AgentChatTitles.namesChats(.codex))
        chat.handle(.title("New session"))
        XCTAssertEqual(chat.title, "Export button fix")
        chat.handle(.title("Export and print fixes"))
        XCTAssertEqual(chat.title, "Export and print fixes", "the agent names it anew")
        chat.rename("My export chat")
        chat.handle(.title("Something else"))
        XCTAssertEqual(chat.title, "My export chat", "the person's own name stays")
    }

    /// A chat opened again knows its first message from what it shows.
    func testAnEchoOfTheFirstMessageDoesNotNameAChatOpenedAgain() {
        let chat = AgentPaneChat(choice: claude, resume: AgentPaneResume(id: "s1", cwd: "/tmp/site", title: "Login page error"))
        defer { chat.close() }
        let message = "please have a look at the login page, it shows an error"
        chat.restoredEntries = [(kind: .user(text: message, context: nil), from: nil, note: nil, typed: nil, folds: false, replyTo: nil)]
        chat.showSavedEntries(drawn: false)
        chat.handle(.title(message))
        XCTAssertEqual(chat.title, "Login page error")
    }

    // MARK: Folders

    /// Everything here stays inside a temporary folder of the test's own.
    private func chatsRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aere-chats-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        AgentChatFolders.rootOverride = root
        addTeardownBlock {
            MainActor.assumeIsolated { AgentChatFolders.rootOverride = nil }
            try? FileManager.default.removeItem(at: root)
        }
        return root
    }

    private func isThere(_ folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.path) }

    func testTheFilesOfAChatWithoutAFolderStayUntilItIsDeleted() throws {
        _ = try chatsRoot()
        let folder = try XCTUnwrap(AgentChatFolders.folder(for: nil))
        XCTAssertTrue(isThere(folder) && AgentChatFolders.isOurs(folder))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int, 0o700)
        // Closed with nothing in it: gone, and made again where it was when the chat is opened again.
        AgentChatFolders.closed(folder)
        XCTAssertFalse(isThere(folder))
        XCTAssertEqual(AgentChatFolders.folder(for: folder.path)?.lastPathComponent, folder.lastPathComponent)
        XCTAssertNil(AgentChatFolders.withFiles(folder.path), "nothing to show in Finder yet")
        // With a file in it: it stays, until the chat is deleted.
        try "notes".write(to: folder.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
        AgentChatFolders.closed(folder)
        XCTAssertTrue(isThere(folder.appendingPathComponent("notes.md")))
        XCTAssertEqual(AgentChatFolders.withFiles(folder.path)?.lastPathComponent, folder.lastPathComponent)
        XCTAssertNil(AgentChatFolders.withFiles(folder.deletingLastPathComponent().path), "only a chat's own folder")
        AgentChatFolders.deleted([folder.path])
        XCTAssertFalse(isThere(folder))
    }

    /// Only a folder Aere made for a chat counts as one: the person's own never does.
    func testOnlyAChatsOwnFolderIsAeres() throws {
        let root = try chatsRoot(), id = "aere-agent-chat-\(UUID().uuidString.lowercased())"
        XCTAssertTrue(AgentChatFolders.isOurs(root.appendingPathComponent(id)))
        XCTAssertFalse(AgentChatFolders.isOurs(root))
        XCTAssertFalse(AgentChatFolders.isOurs(root.appendingPathComponent("my-site")))
        XCTAssertFalse(AgentChatFolders.isOurs(root.appendingPathComponent("aere-agent-chat-notes")))
        XCTAssertFalse(AgentChatFolders.isOurs(root.appendingPathComponent(id).appendingPathComponent("my-site")))
        XCTAssertFalse(AgentChatFolders.isOurs(URL(fileURLWithPath: "/Users/x/\(id)")))
        XCTAssertFalse(AgentChatFolders.isOurs(URL(fileURLWithPath: NSHomeDirectory())))
        let made = try XCTUnwrap(AgentChatFolders.folder(for: "/Users/x/my-site"))
        XCTAssertTrue(AgentChatFolders.isOurs(made), "a chat of another folder gets one of its own here")
    }

    /// Claude Code keeps a folder for every folder it was started in: the chats nobody sees share one, and nobody else gets it.
    func testChatsNobodySeesShareAFolderThatStays() throws {
        _ = try chatsRoot()
        let one = try XCTUnwrap(AgentChatFolders.folder(for: nil, isUnseen: true)), other = try XCTUnwrap(AgentChatFolders.folder(for: nil, isUnseen: true))
        XCTAssertEqual(one.path, other.path)
        XCTAssertTrue(isThere(one) && AgentChatFolders.isOurs(one))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: one.path)[.posixPermissions] as? Int, 0o700)
        // The first closes while the other still works there.
        AgentChatFolders.closed(one)
        AgentChatFolders.deleted([one.path])
        XCTAssertTrue(isThere(one))
        for cwd in [nil, one.path] {
            let own = try XCTUnwrap(AgentChatFolders.folder(for: cwd))
            XCTAssertNotEqual(own.lastPathComponent, one.lastPathComponent, "a chat somebody talks in has one of its own")
            AgentChatFolders.closed(own)
            XCTAssertFalse(isThere(own))
        }
    }

    func testAPickedFolderIsListedAsRecent() throws {
        AgentWorkplaceMemory.resetForTests()
        addTeardownBlock { MainActor.assumeIsolated { AgentWorkplaceMemory.resetForTests() } }
        let site = try chatsRoot().appendingPathComponent("site", isDirectory: true)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        AgentWorkplaceMemory.remember(folder: site, mode: nil)
        XCTAssertEqual(AgentWorkplaceMemory.recentFolders.map(\.lastPathComponent), ["site"])
    }

    /// (Hand check of beta 51: Spotlight's answer left out everything in Documents.)
    func testTheFolderSearchKnowsTheFoldersItHasSeen() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-seen-\(UUID().uuidString)", isDirectory: true).standardizedFileURL
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let site = home.appendingPathComponent("Documents/GitHub/aere-site", isDirectory: true)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        let gone = home.appendingPathComponent("Documents/GitHub/aere-gone", isDirectory: true)
        let book = home.appendingPathComponent("Library/Mobile Documents/novel", isDirectory: true)
        let hidden = home.appendingPathComponent(".aere/worktrees/aere-copy", isDirectory: true)
        for folder in [book, hidden] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let drafts = book.appendingPathComponent("drafts", isDirectory: true)
        let seen = [site, gone, site, drafts, book, hidden, URL(fileURLWithPath: "/Applications/aere", isDirectory: true)]
        func names(_ words: String) -> [String] {
            AgentFolderFinder.known(seen, for: words, home: home.path).map { ($0 as NSString).lastPathComponent }
        }
        XCTAssertEqual(names("AERE"), ["aere-site"], "once, still there, in the home folder")
        XCTAssertEqual(names("github"), ["GitHub"], "also the folder it is in")
        XCTAssertEqual(names("novel"), ["novel"], "one in iCloud Drive that was worked in")
        XCTAssertEqual(names("library"), [], "but not the Library it is in")
        XCTAssertEqual(names("nowhere"), [])
        let known = AgentFolderFinder.known(seen, for: "novel", home: home.path)
        XCTAssertEqual(AgentFolderFinder.joined(known, known + [home.path + "/novels", home.path + "/Library/novel"], for: "novel", home: home.path),
                       known + [home.path + "/novels"], "each once, and Spotlight's without what programs keep")
        XCTAssertEqual(names(""), [])
    }

    func testTheFolderSearchPutsTheLikeliestFirst() {
        let home = "/Users/x"
        let found = AgentFolderFinder.best([
            "/Users/x/Documents/Old/my-site-backup", "/Users/x/Documents/site", "/Users/x/Library/site", "/Users/x/code/a/node_modules/site",
            "/Users/x/.cache/site", "/Users/x/code/site-tools", "/Applications/Site", "/Users/x/Site.app/site",
        ], for: "Site", home: home)
        XCTAssertEqual(found, ["/Users/x/Documents/site", "/Users/x/code/site-tools", "/Users/x/Documents/Old/my-site-backup"])
        XCTAssertEqual(AgentFolderFinder.best(["/Users/x/aere-worktrees/one/two/Aere", "/Users/x/aere-worktrees", "/Users/x/code/aere"], for: "aere", home: home),
                       ["/Users/x/code/aere", "/Users/x/aere-worktrees", "/Users/x/aere-worktrees/one/two/Aere"], "a near one before a deep one")
        XCTAssertEqual(AgentFolderFinder.best((0..<8).map { "/Users/x/aere-\($0)" } + ["/Users/x/Documents/Work/aere"], for: "aere", home: home).first,
                       "/Users/x/Documents/Work/aere", "the exact name always has a place")
        XCTAssertEqual(AgentFolderFinder.best((0..<30).map { "/Users/x/site-\($0)" }, for: "site", home: home).count, AgentFolderFinder.maxFound)
    }
}
