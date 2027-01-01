@testable import Aere_Browser
import AppKit
import XCTest

/// (2026-12-16, thread links and PR chips like Claude Projects) Threads and pull requests an agent names in its answer
/// are drawn as live links: only threads the project has, only PRs GitHub knows, with their real state.
@MainActor
final class AgentPaneInlineLinksUnitTests: AereUnitTestCase {
    private let project = UUID()
    private let threadKey = UUID()
    private let repo = AereInlineRefs.Repo(owner: "acme", name: "app")

    override func setUp() async throws {
        try await super.setUp()
        AgentPaneInlineLinks.resetForTests()
        AerePullRequests.resetForTests()
        AereFolderRepos.resetForTests()
        let key = threadKey
        AgentPaneThreadRefs.testThreads = { _ in [AgentPaneThreadRefs.Thread(key: key, id: "t3", title: "Fix export", state: .working)] }
        AereFolderRepos.testRepo = { [repo] _ in repo }
        AerePullRequests.testAnswer = { pull in
            switch pull.number {
            case 157: AerePullRequests.Info(state: .merged, title: "Ink trail", checkedAt: Date())
            case 158: AerePullRequests.Info(state: .draft, title: "Status", checkedAt: Date())
            default: AerePullRequests.Info(state: nil, title: nil, checkedAt: Date())  // an issue, or no such number
            }
        }
    }

    override func tearDown() async throws {
        AgentPaneInlineLinks.resetForTests()
        AerePullRequests.resetForTests()
        AereFolderRepos.resetForTests()
        try await super.tearDown()
    }

    private var context: AgentPaneLinkContext { AgentPaneLinkContext(projectID: project, folders: [URL(fileURLWithPath: "/tmp/app")]) }

    private func drawn(_ text: NSAttributedString) -> [String] {
        var out: [String] = []
        text.enumerateAttribute(AgentPaneInlineLinks.drawnKey, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let value = value as? String, out.last != value { out.append(value) }
        }
        return out
    }

    private func paragraph(_ markdown: String) -> NSAttributedString {
        AgentPaneMarkdownStyle.text(AgentPaneMarkdownParser.parse(markdown))
    }

    // MARK: Finding references

    func testScanFindsPullRequestsAndThreads() {
        let text = "See https://github.com/acme/app/pull/157, PR 158, PR #159, #160 and t3."
        let found = AereInlineRefs.scan(text, threads: true).map(\.found)
        XCTAssertEqual(found, [
            .pullLink(AereInlineRefs.Pull(repo: repo, number: 157)), .pullNumber(158), .pullNumber(159), .hashNumber(160), .thread("t3"),
        ])
    }

    func testScanLeavesLookalikesAlone() {
        for text in ["a t2.micro box", "abc#12", "path/t3/x", "t3/sub", "curl http://example.com/?id=t3",
                     "color #fff", "issue #12-b", "pt3", "email t3@x.io", "PRO 12", "t12345"] {
            XCTAssertEqual(AereInlineRefs.scan(text, threads: true).filter {
                if case .thread = $0.found { return true }
                if case .pullNumber = $0.found { return true }
                return false
            }, [], text)
        }
        XCTAssertEqual(AereInlineRefs.scan("See **t3** and *t3*.", threads: true).filter {
            if case .thread("t3") = $0.found { return true }
            return false
        }.count, 2, "markdown emphasis around bare t3 still links")
        XCTAssertEqual(AereInlineRefs.scan("t3 and t4", threads: false), [], "no threads outside a project")
    }

    func testRemotesNameTheirRepository() {
        for remote in ["https://github.com/acme/app.git", "git@github.com:acme/app.git", "ssh://git@github.com/acme/app",
                       "https://token@github.com/acme/app\n"] {
            XCTAssertEqual(AereInlineRefs.repo(fromRemote: remote), repo, remote)
        }
        XCTAssertNil(AereInlineRefs.repo(fromRemote: "https://gitlab.com/acme/app.git"))
        XCTAssertNil(AereInlineRefs.repo(fromRemote: "https://github.com/acme"))
    }

    func testThreadLinkAddresses() {
        XCTAssertEqual(AereInlineRefs.threadID(inLink: URL(string: "thread:t3")!), "t3")
        XCTAssertEqual(AereInlineRefs.threadID(inLink: URL(string: "aere-thread:T12")!), "t12")
        XCTAssertEqual(AereInlineRefs.threadID(inLink: URL(string: "#t3")!), "t3")
        XCTAssertNil(AereInlineRefs.threadID(inLink: URL(string: "https://example.com/#t3")!))
        XCTAssertNil(AereInlineRefs.threadID(inLink: URL(string: "thread:x3")!))
    }

    // MARK: Drawing

    func testAThreadLinkShowsItsTitleStateAndOpensIt() throws {
        let text = AgentPaneInlineLinks.decorate(paragraph("Started [Fix export](thread:t3) for you."), in: context)
        XCTAssertEqual(drawn(text), ["thread:t3:working"])
        let attachment = try XCTUnwrap(text.attribute(.attachment, at: 8, effectiveRange: nil) as? NSTextAttachment)
        XCTAssertEqual(attachment.image?.accessibilityDescription, "Fix export, Working thread")
        let titleAt = (text.string as NSString).range(of: "Fix export").location
        XCTAssertNotEqual(titleAt, NSNotFound)
        let tip = try XCTUnwrap(text.attribute(.toolTip, at: titleAt, effectiveRange: nil) as? String)
        XCTAssertTrue(tip.contains("Fix export"))
        XCTAssertTrue(tip.contains("t3"))
        let link = try XCTUnwrap(text.attribute(.link, at: titleAt, effectiveRange: nil) as? URL)
        XCTAssertEqual(AgentPaneThreadRefs.key(in: link), threadKey)
        XCTAssertEqual(text.attribute(.underlineStyle, at: titleAt, effectiveRange: nil) as? Int, 0)
        XCTAssertNotNil(text.attribute(.backgroundColor, at: titleAt, effectiveRange: nil))
    }

    func testABareThreadIDOfThisProjectIsLinkedAndOthersAreNot() throws {
        let decorated = AgentPaneInlineLinks.decorate(paragraph("Asked t3 and t9."), in: context)
        XCTAssertEqual(drawn(decorated), ["thread:t3:working"])
        let attachment = try XCTUnwrap(decorated.attribute(.attachment, at: 6, effectiveRange: nil) as? NSTextAttachment)
        XCTAssertEqual(attachment.image?.accessibilityDescription, "Fix export, Working thread", "never cryptic bare t3")
        XCTAssertTrue(decorated.string.contains("Fix export"))
        XCTAssertEqual(drawn(AgentPaneInlineLinks.decorate(paragraph("Run `t3` now."), in: context)), [], "never inside code")
        let plain = AgentPaneLinkContext(projectID: nil, folders: [])
        XCTAssertEqual(drawn(AgentPaneInlineLinks.decorate(paragraph("[Fix export](thread:t3)"), in: plain)), [], "not a project chat")
    }

    func testInlineThreadMentionHasSoftTintWrapsTitleWithoutTruncationAndHasNoUnderline() throws {
        let text = AgentPaneInlineLinks.decorate(paragraph("Started [Spaces editor and artifact palette](thread:t3)."), in: context)
        let ns = text.string as NSString
        let titleRange = ns.range(of: "Spaces editor and artifact palette")
        XCTAssertNotEqual(titleRange.location, NSNotFound)
        for offset in [0, 14, titleRange.length - 1] {
            let at = titleRange.location + offset
            XCTAssertEqual(text.attribute(.underlineStyle, at: at, effectiveRange: nil) as? Int, 0)
            XCTAssertNotNil(text.attribute(.backgroundColor, at: at, effectiveRange: nil), "tint covers every wrapped word")
            XCTAssertNotNil(text.attribute(.link, at: at, effectiveRange: nil))
        }
        let paragraphStyle = text.attribute(.paragraphStyle, at: titleRange.location, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(paragraphStyle?.lineBreakMode, .byWordWrapping, "long titles wrap instead of truncating")
        let attachment = try XCTUnwrap(text.attribute(.attachment, at: 8, effectiveRange: nil) as? NSTextAttachment)
        XCTAssertNotNil(attachment.image, "subtle leading mark sits inside the run")
    }

    func testThreadMentionAndArtifactLinkStayInlineTogether() throws {
        let artifactID = UUID()
        AgentPaneArtifactRefs.testArtifacts = { _ in
            [AgentPaneArtifactRefs.Artifact(id: artifactID, handle: "a23", title: "Quiet ink mockup")]
        }
        let text = AgentPaneInlineLinks.decorate(paragraph("See [Fix export](thread:t3) and [Homepage mockup](artifact:a23)."), in: context)
        XCTAssertEqual(drawn(text), ["thread:t3:working", "artifact-ref:a23"])
        let threadAt = (text.string as NSString).range(of: "Fix export").location
        let artifactAt = (text.string as NSString).range(of: "Homepage mockup").location
        XCTAssertNotNil(text.attribute(.backgroundColor, at: threadAt, effectiveRange: nil))
        XCTAssertEqual(text.attribute(.underlineStyle, at: threadAt, effectiveRange: nil) as? Int, 0)
        XCTAssertNotNil(text.attribute(.link, at: artifactAt, effectiveRange: nil))
        XCTAssertEqual(text.attribute(.underlineStyle, at: artifactAt, effectiveRange: nil) as? Int, NSUnderlineStyle.single.rawValue)
    }

    func testInlineCodeStylingSurvivesBoldItalicStrikethroughAndLinksInOneParagraph() throws {
        let artifactID = UUID()
        AgentPaneArtifactRefs.testArtifacts = { _ in
            [AgentPaneArtifactRefs.Artifact(id: artifactID, handle: "a23", title: "Quiet ink mockup")]
        }
        let text = AgentPaneInlineLinks.decorate(paragraph("**Bold** *italic* ~~gone~~ `aere-keyboard` [Homepage mockup](artifact:a23)"), in: context)
        let ns = text.string as NSString
        let codeAt = ns.range(of: "aere-keyboard").location
        let codeFont = try XCTUnwrap(text.attribute(.font, at: codeAt, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(codeFont.fontDescriptor.symbolicTraits.contains(.monoSpace), "inline code uses a monospaced font")
        XCTAssertNotNil(text.attribute(.backgroundColor, at: codeAt, effectiveRange: nil), "inline code has a soft background tint")
        XCTAssertNil(text.attribute(.link, at: codeAt, effectiveRange: nil), "inline code is not auto-linked")
        let boldAt = ns.range(of: "Bold").location
        let boldFont = try XCTUnwrap(text.attribute(.font, at: boldAt, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(boldFont.fontDescriptor.symbolicTraits.contains(.bold))
        let italicAt = ns.range(of: "italic").location
        let italicFont = try XCTUnwrap(text.attribute(.font, at: italicAt, effectiveRange: nil) as? NSFont)
        let italicSlant = (text.attribute(.obliqueness, at: italicAt, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0
        XCTAssertTrue(italicFont.fontDescriptor.symbolicTraits.contains(.italic) || italicSlant > 0)
        let strikeAt = ns.range(of: "gone").location
        XCTAssertEqual(text.attribute(.strikethroughStyle, at: strikeAt, effectiveRange: nil) as? Int, NSUnderlineStyle.single.rawValue)
        let linkAt = ns.range(of: "Homepage mockup").location
        XCTAssertEqual((text.attribute(.link, at: linkAt, effectiveRange: nil) as? URL)?.absoluteString, "aere-artifact-ref:a23")
    }

    func testFencedCodeBlockNeverAutoLinksBareThreadID() throws {
        let view = AgentPaneMarkdownView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.linkContext = context
        view.show("```text\nt3\n```")
        let textBlocks = view.blockViews.compactMap { $0 as? AgentPaneTextBlockView }
        for block in textBlocks {
            XCTAssertEqual(drawn(block.textStorage ?? NSAttributedString()), [], "fenced code must never link t3")
        }
    }

    func testPullRequestsGetTheirRealState() async throws {
        let source = paragraph("Merged in PR 157, draft https://github.com/acme/app/pull/158, issue #12, and #157.")
        _ = AgentPaneInlineLinks.decorate(source, in: context)  // asks
        let known = await waitUntil {
            [157, 158, 12].allSatisfy { AerePullRequests.info(AereInlineRefs.Pull(repo: self.repo, number: $0)) != nil }
        }
        XCTAssertTrue(known)
        let text = AgentPaneInlineLinks.decorate(source, in: context)
        XCTAssertEqual(drawn(text), ["pr:157:merged", "pr:158:draft", "pr:157:merged"], "#12 is no PR: it stays as written")
        XCTAssertTrue(text.string.contains("PR 158"), "a bare address reads PR 158")
        XCTAssertFalse(text.string.contains("github.com"))
        XCTAssertTrue(text.string.contains("#12"))
        let at = (text.string as NSString).range(of: "PR 157").location
        XCTAssertEqual(text.attribute(.link, at: at, effectiveRange: nil) as? URL, URL(string: "https://github.com/acme/app/pull/157"))
    }

    func testAHashNumberWaitsForGitHubAndNoGhLeavesAPlainLink() async {
        AerePullRequests.testAnswer = { _ in nil }  // no gh
        let first = AgentPaneInlineLinks.decorate(paragraph("See #157 and PR 158."), in: context)
        XCTAssertEqual(drawn(first), ["pr:158:unknown"], "PR 158 is a link with a grey mark; #157 waits for an answer")
    }

    func testAnotherRepositorysPullRequestNamesIt() async {
        _ = AgentPaneInlineLinks.decorate(paragraph("https://github.com/other/lib/pull/157"), in: context)
        _ = await waitUntil { AerePullRequests.info(AereInlineRefs.Pull(repo: .init(owner: "other", name: "lib"), number: 157)) != nil }
        let text = AgentPaneInlineLinks.decorate(paragraph("https://github.com/other/lib/pull/157"), in: context)
        XCTAssertTrue(text.string.contains("other/lib#157"), text.string)
    }

    func testTwoRepositoriesLinkNoBareNumber() {
        AereFolderRepos.testRepo = { url in AereInlineRefs.Repo(owner: "acme", name: url.lastPathComponent) }
        let both = AgentPaneLinkContext(projectID: project, folders: [URL(fileURLWithPath: "/tmp/a"), URL(fileURLWithPath: "/tmp/b")])
        XCTAssertNil(both.repo)
        XCTAssertEqual(drawn(AgentPaneInlineLinks.decorate(paragraph("PR 158"), in: both)), [])
    }

    func testTextWithNothingToLinkIsTheSameObject() {
        let source = paragraph("Nothing here but words.")
        XCTAssertTrue(AgentPaneInlineLinks.decorate(source, in: context) === source)
    }

    // MARK: Files

    func testAFilesLinkIsReadHoweverItIsWritten() throws {
        for (markdown, path) in [
            ("[notes](</Users/me/My Files/a (1).md>)", "/Users/me/My Files/a (1).md"),
            ("[notes](</Users/me/My Files/a.md> \"Notes\")", "/Users/me/My Files/a.md"),
            ("[notes](/Users/me/My%20Files/a.md:12)", "/Users/me/My Files/a.md"),
            ("[notes](/Users/me/a.md#L12)", "/Users/me/a.md"),
            ("[notes](<file:///Users/me/My Files/a.md>)", "/Users/me/My Files/a.md"),
            ("[notes](~/a.md)", "~/a.md"),
        ] {
            let text = AgentPaneInlineLinks.decorate(paragraph("Open \(markdown)."), in: context)
            XCTAssertEqual(text.string, "Open notes.", markdown)
            XCTAssertEqual(drawn(text), ["file:\(path)"], markdown)
            let link = try XCTUnwrap(text.attribute(.link, at: 5, effectiveRange: nil) as? URL, markdown)
            XCTAssertEqual(AereInlineRefs.file(inPress: link), path)
            XCTAssertNotEqual(link.scheme, "file", "nothing opens it but the chat")
        }
    }

    func testAWebAddressInAngleBracketsIsALink() {
        let text = paragraph("See [the site](<https://example.com/a b?q=1#top>).")
        XCTAssertEqual(text.string, "See the site.")
        XCTAssertEqual(text.attribute(.link, at: 5, effectiveRange: nil) as? URL, URL(string: "https://example.com/a%20b?q=1#top"))
        // Alone: without the brackets, and ">" isn't the address's.
        let bare = paragraph("See <https://example.com/docs>, <b>not</b> <https://example.com/a b> and `<https://a.example>`.")
        XCTAssertEqual(bare.string, "See https://example.com/docs, <b>not</b> <https://example.com/a b> and <https://a.example>.")
        XCTAssertEqual(bare.attribute(.link, at: 5, effectiveRange: nil) as? URL, URL(string: "https://example.com/docs"))
    }

    func testOtherAddressesAreNoLinks() {
        for address in ["<javascript:alert(1)>", "<file://server/share/a.md>", "<//server/a b>", "<aere-file:%2Fetc%2Fhosts>", "<relative path.md>"] {
            let text = AgentPaneInlineLinks.decorate(paragraph("Open [this](\(address))."), in: context)
            XCTAssertEqual(text.string, "Open this.", address)
            XCTAssertNil(text.attribute(.link, at: 5, effectiveRange: nil), address)
        }
        XCTAssertEqual(paragraph("Type `[a](<b c>)` so.").string, "Type [a](<b c>) so.", "code stays as typed")
    }

    func testOnlyThisAeresArtifactsAreArtifacts() {
        let id = UUID(), root = ArtifactFiles.root(storage: AereArtifacts.storage).standardizedFileURL.path
        XCTAssertEqual(AgentPaneFileLinks.artifact("\(root)/\(id)/v2/index.html")?.version, 2)
        XCTAssertEqual(AgentPaneFileLinks.artifact("\(root)/\(id)/v2/index.html")?.id, id)
        for path in ["/tmp/Artifacts/\(id)/v2/index.html", "\(root)/../Artifacts/\(id)/v2/index.html", "\(root)/notes/v2/a", "\(root)/\(id)/kit.js"] {
            XCTAssertNil(AgentPaneFileLinks.artifact(path), path)
        }
    }

    // MARK: In the answer

    func testAnAnswerDrawsItsLinksAgainWhenAStateChanges() async throws {
        let view = AgentPaneMarkdownView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.linkContext = context
        var redrawn = 0
        view.onRedrawn = { redrawn += 1 }
        view.show("Working on [Fix export](thread:t3).")
        let block = try XCTUnwrap(view.blockViews.first as? AgentPaneTextBlockView)
        XCTAssertEqual(drawn(try XCTUnwrap(block.textStorage)), ["thread:t3:working"])
        let key = threadKey
        AgentPaneInlineLinks.resetForTests()  // forget the threads seen (and the test's threads)
        AgentPaneThreadRefs.testThreads = { _ in [AgentPaneThreadRefs.Thread(key: key, id: "t3", title: "Fix export", state: .resolved)] }
        AgentPaneInlineLinks.changed()
        let moved = await waitUntil { self.drawn(block.textStorage ?? NSAttributedString()) == ["thread:t3:resolved"] }
        XCTAssertTrue(moved)
        XCTAssertGreaterThan(redrawn, 0)
    }

    func testAnAnswerWhoseLinksDidNotChangeIsLeftAlone() throws {
        let view = AgentPaneMarkdownView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.linkContext = context
        view.show("Working on [Fix export](thread:t3).")
        let block = try XCTUnwrap(view.blockViews.first as? AgentPaneTextBlockView)
        block.setSelectedRange(NSRange(location: 2, length: 5))
        XCTAssertFalse(block.redrawLinks(), "nothing a link shows changed")
        XCTAssertEqual(block.selectedRange(), NSRange(location: 2, length: 5), "the selection stays")
    }

    func testAnAnswerWithNoContextIsDrawnAsWritten() throws {
        let view = AgentPaneMarkdownView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.show("See PR 157 and [Fix export](thread:t3).")
        let block = try XCTUnwrap(view.blockViews.first as? AgentPaneTextBlockView)
        XCTAssertEqual(drawn(try XCTUnwrap(block.textStorage)), [])
        XCTAssertEqual(block.string, "See PR 157 and Fix export.")
    }

    // MARK: Artifact handle links

    func testArtifactLinkAddressesAndScan() throws {
        XCTAssertEqual(AereInlineRefs.artifactScheme, "aere-artifact-ref")
        XCTAssertEqual(AereInlineRefs.artifactID(inLink: try XCTUnwrap(URL(string: "artifact:a23"))), "a23")
        XCTAssertEqual(AereInlineRefs.artifactID(inLink: try XCTUnwrap(URL(string: "artifact:A23"))), "a23")
        XCTAssertEqual(AereInlineRefs.artifactID(inLink: try XCTUnwrap(URL(string: "aere-artifact-ref:a23"))), "a23")
        XCTAssertEqual(AereInlineRefs.artifactID(inLink: try XCTUnwrap(URL(string: "#a23"))), "a23")
        XCTAssertNil(AereInlineRefs.artifactID(inLink: try XCTUnwrap(URL(string: "aere-artifact://kit/notebook.css"))))
        XCTAssertNil(AereInlineRefs.artifactID(inLink: try XCTUnwrap(URL(string: "https://example.com/#a23"))))
        XCTAssertNil(AereInlineRefs.artifactID(inLink: try XCTUnwrap(URL(string: "artifact:a12345"))))
        XCTAssertEqual(AereInlineRefs.scan("See a23, #a23, and a999.", threads: false, artifacts: true).map(\.found),
                       [.artifact("a23"), .artifact("a23"), .artifact("a999")])
        for lookalike in ["abc#a23", "##a23", "path/#a23", "https://example.com/#a23", "#a23-draft", "#a23b"] {
            XCTAssertEqual(AereInlineRefs.scan(lookalike, threads: false, artifacts: true), [], lookalike)
        }
    }

    func testArtifactLinksDrawAsCalmInkAndClickForwardsHandle() throws {
        let artifactID = UUID()
        AgentPaneArtifactRefs.testArtifacts = { _ in
            [AgentPaneArtifactRefs.Artifact(id: artifactID, handle: "a23", title: "Homepage mockup")]
        }
        let view = AgentPaneMarkdownView(frame: NSRect(x: 0, y: 0, width: 420, height: 200))
        view.linkContext = context
        var clicked: URL?
        view.onOpenLink = { clicked = $0 }
        view.show("Open [Homepage mockup](artifact:a23), bare a23, hash #a23, [`a23`](artifact:a23), [Missing](artifact:a999), [Fake](aere-artifact-ref:a999), [Kit](aere-artifact://kit/notebook.css), `a23`, #a999, and a999.")

        let block = try XCTUnwrap(view.blockViews.first as? AgentPaneTextBlockView)
        let storage = try XCTUnwrap(block.textStorage)
        XCTAssertEqual(drawn(storage), ["artifact-ref:a23"], "only known a23 refs draw as links")

        let ns = storage.string as NSString
        let explicitAt = ns.range(of: "Homepage mockup").location
        let explicitLink = try XCTUnwrap(storage.attribute(.link, at: explicitAt, effectiveRange: nil) as? URL)
        XCTAssertEqual(explicitLink.absoluteString, "aere-artifact-ref:a23")
        XCTAssertEqual(AgentPaneArtifactRefs.handle(in: explicitLink), "a23")
        XCTAssertEqual(storage.attribute(.toolTip, at: explicitAt, effectiveRange: nil) as? String, "a23 · Homepage mockup")
        XCTAssertEqual(storage.attribute(.underlineStyle, at: explicitAt, effectiveRange: nil) as? Int, NSUnderlineStyle.single.rawValue)

        let bareRange = ns.range(of: "bare a23")
        XCTAssertEqual((storage.attribute(.link, at: bareRange.location + 5, effectiveRange: nil) as? URL)?.absoluteString, "aere-artifact-ref:a23")

        let hashRange = ns.range(of: "hash #a23")
        XCTAssertEqual((storage.attribute(.link, at: hashRange.location + 5, effectiveRange: nil) as? URL)?.absoluteString, "aere-artifact-ref:a23")

        let linkedCodeRange = ns.range(of: "#a23, a23, Missing")
        XCTAssertNotEqual(linkedCodeRange.location, NSNotFound)
        XCTAssertNil(storage.attribute(.link, at: linkedCodeRange.location + 6, effectiveRange: nil), "explicitly linked inline code stays plain")

        let codeRange = ns.range(of: "Kit, a23")
        XCTAssertNotEqual(codeRange.location, NSNotFound)
        XCTAssertNil(storage.attribute(.link, at: codeRange.location + 5, effectiveRange: nil), "inline code a23 stays plain")

        for plain in ["Missing", "Fake", "Kit", "#a999", "a999"] {
            let at = ns.range(of: plain).location
            XCTAssertNil(storage.attribute(.link, at: at, effectiveRange: nil), plain)
        }

        _ = block.delegate?.textView?(block, clickedOnLink: explicitLink, at: explicitAt)
        XCTAssertEqual(clicked, explicitLink)
        XCTAssertEqual(clicked.flatMap(AgentPaneArtifactRefs.handle(in:)), "a23")
    }

    func testLinkContextUsesFallbackProfileForStandaloneChatWithNilProfile() {
        let choice = AgentPaneAgentChoice(kind: .opencode, displayName: "OpenCode", isAvailable: true, unavailableReason: nil, models: [])
        let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(FileManager.default.temporaryDirectory))
        addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
        let windowProfile = UUID()
        let resolved = AgentPaneLinkContext.of(chat, fallbackProfileID: windowProfile)
        XCTAssertNil(resolved.projectID)
        XCTAssertEqual(resolved.profileID, windowProfile)
    }

    func testArtifactLinkRedrawsWhenArtifactChangesAndIgnoresFencedCode() async throws {
        let id = UUID()
        AgentPaneArtifactRefs.testArtifacts = { _ in
            [AgentPaneArtifactRefs.Artifact(id: id, handle: "a23", title: "Old title")]
        }
        let view = AgentPaneMarkdownView(frame: NSRect(x: 0, y: 0, width: 420, height: 200))
        view.linkContext = context
        view.show("See a23.\n\n```text\na23\n```")
        let textBlocks = view.blockViews.compactMap { $0 as? AgentPaneTextBlockView }
        let paragraphBlock = try XCTUnwrap(textBlocks.first)
        XCTAssertEqual(drawn(try XCTUnwrap(paragraphBlock.textStorage)), ["artifact-ref:a23"])
        for block in textBlocks.dropFirst() {
            XCTAssertEqual(drawn(block.textStorage ?? NSAttributedString()), [], "fenced code must never link a23")
        }
        AgentPaneArtifactRefs.testArtifacts = { _ in
            [AgentPaneArtifactRefs.Artifact(id: id, handle: "a23", title: "New title")]
        }
        AgentPaneInlineLinks.changed()
        let updated = await waitUntil {
            let text = paragraphBlock.textStorage ?? NSAttributedString()
            let at = (text.string as NSString).range(of: "a23").location
            return at != NSNotFound && (text.attribute(.toolTip, at: at, effectiveRange: nil) as? String) == "a23 · New title"
        }
        XCTAssertTrue(updated)
    }

    func testArtifactRefsResolveRealArtifactInMatchingScope() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("inline-art-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer {
            AereArtifacts.resetForTests()
            AereArtifacts.storageOverride = nil
            try? FileManager.default.removeItem(at: scratch)
        }
        AereArtifacts.resetForTests()
        AereArtifacts.storageOverride = scratch
        let profile = UUID(), otherProfile = UUID()
        let maker = ArtifactMaker(profileID: profile, projectID: nil, chatKey: UUID(), label: "t1", agent: "codex")
        let created = try await AereArtifacts.create(title: "Pricing page", kind: .page, summary: "",
                                                       payload: ArtifactFiles.payload(content: "<h1>Hi</h1>", kind: .page), by: maker)
        let matching = AgentPaneArtifactRefs.artifacts(in: AgentPaneLinkContext(projectID: nil, profileID: profile))
        XCTAssertEqual(matching[created.handle]?.id, created.id)
        XCTAssertEqual(matching[created.handle]?.title, "Pricing page")
        let other = AgentPaneArtifactRefs.artifacts(in: AgentPaneLinkContext(projectID: nil, profileID: otherProfile))
        XCTAssertTrue(other.isEmpty)
    }
}
