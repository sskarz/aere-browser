import AereAgentKit
import Foundation
import XCTest

/// (Decision cards, 2026-12-14) An agent's own questions to the person: Claude Code's AskUserQuestion (an ACP form
/// elicitation, offered once Aere advertises `elicitation.form`) and Codex's request_user_input, against the fake
/// agent's real child process; plus the form parsing on its own.
extension AgentPaneUnitTests {
    private func resultJSON(_ text: String, after marker: String) throws -> [String: Any] {
        let json = try XCTUnwrap(text.components(separatedBy: marker).last).components(separatedBy: "\n").first ?? ""
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], json)
    }

    func testACPOffersFormsAndAsksAskUserQuestionOneCardAtATime() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)
        try await ask(client, "caps")
        _ = await waitUntil { log.text.contains("caps:") }
        let caps = try resultJSON(log.text, after: "caps: ")
        XCTAssertNotNil((caps["elicitation"] as? [String: Any])?["form"], "forms are offered: \(caps)")
        XCTAssertNil((caps["elicitation"] as? [String: Any])?["url"], "URL elicitations aren't")

        let turn = Task { try await client.prompt([.text("askuser")]) }
        _ = await waitUntil { log.permissions.count == 1 }
        let first = try XCTUnwrap(log.permissions.first)
        let q1 = try XCTUnwrap(first.question, "a question, not a permission")
        XCTAssertEqual(q1.header, "Library")
        XCTAssertEqual(q1.text, "Which date library?")
        XCTAssertEqual(q1.options.map(\.label), ["date-fns", "Luxon"])
        XCTAssertEqual(q1.options.map(\.detail), ["Small", "Time zones"])
        XCTAssertFalse(q1.multiSelect)
        XCTAssertTrue(q1.allowsOther, "its Other field")
        XCTAssertEqual(q1.position?.index, 0)
        XCTAssertEqual(q1.position?.count, 2)
        XCTAssertEqual(first.options.map(\.id), ["choice.0", "choice.1", "skip"])
        XCTAssertEqual(first.toolCall.kind, "question", "never a kind a project rule could allow")
        await client.respond(to: first.id, with: .selected(optionID: "choice.1"))

        _ = await waitUntil { log.permissions.count == 2 }
        let second = try XCTUnwrap(log.permissions.last)
        let q2 = try XCTUnwrap(second.question)
        XCTAssertTrue(q2.multiSelect)
        XCTAssertEqual(q2.options.map(\.label), ["macOS", "iOS", "Web"])
        XCTAssertEqual(q2.position?.index, 1)
        await client.respond(to: second.id, with: .answered(["macOS", "Web", "Linux too"]))
        _ = try await turn.value
        _ = await waitUntil { log.text.contains("elicitation: ") }
        let result = try resultJSON(log.text, after: "elicitation: ")
        XCTAssertEqual(result["action"] as? String, "accept")
        let content = try XCTUnwrap(result["content"] as? [String: Any])
        XCTAssertEqual(content["question_0"] as? String, "luxon", "the choice's value, not its title")
        XCTAssertEqual(content["question_1"] as? [String], ["mac", "web"])
        XCTAssertEqual(content["question_1_custom"] as? String, "Linux too", "the person's own words go to Other")
        XCTAssertNil(content["question_0_custom"])

        // Stopped while asking: the form is cancelled. Every question skipped: declined.
        let stopped = Task { try await client.prompt([.text("askuser again")]) }
        _ = await waitUntil { log.permissions.count == 3 }
        await client.respond(to: try XCTUnwrap(log.permissions.last).id, with: .cancelled)
        _ = try await stopped.value
        _ = await waitUntil { log.text.components(separatedBy: "elicitation: ").count == 3 }
        XCTAssertEqual(try resultJSON(log.text, after: "elicitation: ")["action"] as? String, "cancel")
        let skipped = Task { try await client.prompt([.text("askuser once more")]) }
        _ = await waitUntil { log.permissions.count == 4 }
        await client.respond(to: try XCTUnwrap(log.permissions.last).id, with: .selected(optionID: "skip"))
        _ = await waitUntil { log.permissions.count == 5 }
        await client.respond(to: try XCTUnwrap(log.permissions.last).id, with: .selected(optionID: "skip"))
        _ = try await skipped.value
        _ = await waitUntil { log.text.components(separatedBy: "elicitation: ").count == 4 }
        XCTAssertEqual(try resultJSON(log.text, after: "elicitation: ")["action"] as? String, "decline")
        await client.close()
    }

    /// (Question card) ‹ asks the question before again, with the answer it had; the agent only gets the last answers.
    func testGoingBackAsksTheEarlierQuestionAgainAndTheAgentGetsTheChangedAnswer() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)
        let turn = Task { try await client.prompt([.text("askuser")]) }
        _ = await waitUntil { log.permissions.count == 1 }
        let first = try XCTUnwrap(log.permissions.first)
        XCTAssertNotNil(first.form)
        XCTAssertEqual(first.question?.canGoBack, false)
        await client.respond(to: first.id, with: .selected(optionID: "choice.0"))
        _ = await waitUntil { log.permissions.count == 2 }
        let second = try XCTUnwrap(log.permissions.last)
        XCTAssertEqual(second.form, first.form, "the same form")
        XCTAssertEqual(second.question?.canGoBack, true)
        await client.respond(to: second.id, with: .back)
        _ = await waitUntil { log.permissions.count == 3 }
        let again = try XCTUnwrap(log.permissions.last)
        XCTAssertNotEqual(again.id, first.id, "a card of its own: the first one can't answer it")
        XCTAssertEqual(again.question?.text, "Which date library?")
        XCTAssertEqual(again.question?.earlierAnswer, ["date-fns"])
        XCTAssertFalse(log.text.contains("elicitation: "), "the agent has heard nothing yet")
        await client.respond(to: again.id, with: .selected(optionID: "choice.1"))
        _ = await waitUntil { log.permissions.count == 4 }
        let last = try XCTUnwrap(log.permissions.last)
        XCTAssertEqual(last.question?.wasAnswered, false, "it was only looked at")
        await client.respond(to: last.id, with: .answered(["iOS"]))
        _ = try await turn.value
        _ = await waitUntil { log.text.contains("elicitation: ") }
        let content = try XCTUnwrap(try resultJSON(log.text, after: "elicitation: ")["content"] as? [String: Any])
        XCTAssertEqual(content["question_0"] as? String, "luxon")
        XCTAssertEqual(content["question_1"] as? [String], ["ios"])
        await client.close()
    }

    func testAQuestionRunKeepsAnswersAndNeverShowsASecretOne() throws {
        func question(_ text: String, isSecret: Bool = false) -> AgentChatQuestion {
            AgentChatQuestion(text: text, options: isSecret ? [] : [.init(label: "A (Recommended)"), .init(label: "B")], isSecret: isSecret)
        }
        var asked = [question("One"), question("Two", isSecret: true), question("Three")]
        asked[2].source = "acme"
        for index in asked.indices { asked[index].position = (index, 3) }
        var run = AgentChatQuestionRun(asked)
        XCTAssertEqual(run.take(.keep), .ask, "nothing to keep yet")
        XCTAssertEqual(run.index, 0)
        XCTAssertEqual(run.take(.selected(optionID: "choice.0")), .ask)
        XCTAssertEqual(run.take(.answered(["hunter2"])), .ask)
        XCTAssertEqual(run.take(.back), .ask)
        XCTAssertTrue(run.current.wasAnswered)
        XCTAssertNil(run.current.earlierAnswer, "a secret is never shown again")
        XCTAssertEqual(run.take(.back), .ask)
        XCTAssertEqual(run.current.earlierAnswer, ["A (Recommended)"])
        XCTAssertEqual(run.current.shown(["A (Recommended)", "mine"]), ["A", "mine"])
        XCTAssertEqual(run.take(.keep), .ask)
        XCTAssertEqual(run.take(.keep), .ask)
        XCTAssertTrue(run.current.isLast)
        XCTAssertEqual(run.take(.selected(optionID: AgentChatQuestion.skipID)), .finished)
        XCTAssertEqual(run.answers, [["A (Recommended)"], ["hunter2"], nil], "the exact label goes to the agent")
        var stopped = AgentChatQuestionRun(asked)
        XCTAssertEqual(stopped.take(.cancelled), .cancelled)

        XCTAssertTrue(AgentChatQuestion.Choice(label: "Postgres (recommended)").isRecommended)
        XCTAssertEqual(AgentChatQuestion.Choice(label: "Postgres (recommended)").shownLabel, "Postgres")
        XCTAssertEqual(AgentChatQuestion.Choice(label: "(Recommended)").shownLabel, "(Recommended)")
        // A card saved before going back was possible still opens.
        let old = #"{"text":"T","options":[{"label":"A"}],"multiSelect":false,"allowsOther":false,"isSecret":false,"positionIndex":0,"positionCount":1}"#
        XCTAssertFalse(try JSONDecoder().decode(AgentChatQuestion.self, from: Data(old.utf8)).wasAnswered)
    }

    func testCodexRequestUserInputBecomesQuestionCards() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        let turn = Task { try await client.prompt([.text("userinput")]) }
        _ = await waitUntil { log.permissions.count == 1 }
        let first = try XCTUnwrap(log.permissions.first)
        XCTAssertEqual(first.question?.header, "Database")
        XCTAssertEqual(first.question?.options.map(\.label), ["Postgres", "SQLite"])
        XCTAssertEqual(first.question?.allowsOther, true)
        await client.respond(to: first.id, with: .selected(optionID: "choice.0"))
        _ = await waitUntil { log.permissions.count == 2 }
        let second = try XCTUnwrap(log.permissions.last)
        XCTAssertEqual(second.question?.options.isEmpty, true, "an open question")
        XCTAssertEqual(second.question?.allowsOther, true)
        await client.respond(to: second.id, with: .answered(["Aere"]))
        _ = try await turn.value
        _ = await waitUntil { log.text.contains("userinput: ") }
        let result = try resultJSON(log.text, after: "userinput: ")
        let answers = try XCTUnwrap(result["answers"] as? [String: [String: [String]]])
        XCTAssertEqual(answers["db"]?["answers"], ["Postgres"])
        XCTAssertEqual(answers["name"]?["answers"], ["Aere"])
        await client.close()
    }

    // MARK: Codex's questions outside Plan mode (request_user_input_async, 2026-12-22)

    private static let codexItem: [String: Any] = [
        "type": "agentMessage", "id": "call_1", "text": "Which channel?\n- #releases (Recommended)\n- #general\n\nWhat should it say?",
        "phase": "final_answer", "delivery": "async",
        "questions": [["title": "Which channel?", "options": ["#releases (Recommended)", "#general"]],
                      ["title": "What should it say?", "options": NSNull()]],
    ]

    /// Word for word what Codex's own app sends (0.179.0) for the second question alone.
    private static let codexReply = """
        <send_user_message_question_reply>
        [{"answer":"hello words","question":"What should it say?","questionItemId":"[\\"request_user_input_async\\",\\"call_1\\",1]"}]
        </send_user_message_question_reply>
        """

    func testCodexQuestionsItDoesNotWaitForAreReadAndAnsweredInItsOwnForm() throws {
        let asked = try XCTUnwrap(AgentChatAsked(codexItem: Self.codexItem))
        XCTAssertEqual(asked.id, "call_1")
        XCTAssertEqual(asked.questions.map(\.text), ["Which channel?", "What should it say?"])
        XCTAssertEqual(asked.questions[0].options.map(\.label), ["#releases (Recommended)", "#general"])
        XCTAssertEqual(asked.questions[1].options, [])
        XCTAssertTrue(asked.questions.allSatisfy(\.allowsOther), "Codex always takes the person's own words")
        XCTAssertEqual(asked.questions[1].position?.index, 1)

        XCTAssertEqual(asked.reply([nil, ["hello words"]]), Self.codexReply)
        XCTAssertNil(asked.reply([nil, nil]), "every one skipped: nothing to say")
        let both = try XCTUnwrap(asked.reply([["#general"], ["a \"b\" c/d"]]))
        XCTAssertEqual(AgentChatAsked.readable(both), "Re: Which channel?\n#general\n\nRe: What should it say?\na \"b\" c/d")
        XCTAssertNil(AgentChatAsked.readable("Which channel?"))
        XCTAssertNil(AgentChatAsked.readable("<send_user_message_question_reply>"))

        // Ordinary messages, and questions that can't be asked as they are, stay messages.
        for change: [String: Any] in [["questions": NSNull()], ["questions": [] as [Any]], ["questions": [["title": " "]]],
                                      ["questions": [["title": "Fine?"], ["title": "Send\u{202E}it?"]]], ["type": "userMessage"]] {
            XCTAssertNil(AgentChatAsked(codexItem: Self.codexItem.merging(change) { $1 }), "\(change)")
        }
    }

    /// Over the real client: the questions come as an event, not as text; the answer goes into the turn and isn't taken for
    /// one of the person's queued messages; and a reopened thread shows it as people read it.
    func testCodexTakesAnswersToThoseQuestionsIntoTheTurn() async throws {
        let scratch = try makeScratch()
        let extra = ["--sessions", scratch.path("threads.json")]
        let (client, log, _) = try await startFake(codex: true, extra, scratch: scratch)
        func asked() -> [AgentChatAsked] { log.events.compactMap { if case .asked(let asked) = $0 { asked } else { nil } } }
        let turn = Task { try await client.prompt([.text("laterask")]) }
        _ = await waitUntil { asked().count == 1 }
        let form = try XCTUnwrap(asked().first)
        XCTAssertEqual(log.text, "", "the card says it")
        XCTAssertTrue(log.permissions.isEmpty, "Codex waits for no answer")
        let reply = try XCTUnwrap(form.reply([nil, ["hello words"]]))
        let outcome = await client.steer([.text(reply)])
        XCTAssertEqual(outcome, .joinedTurn)
        _ = try await turn.value
        _ = await waitUntil { log.text.contains("steered: ") }
        XCTAssertEqual(log.text, "steered: " + Self.codexReply)
        XCTAssertFalse(log.events.contains(.steerRead))

        // The turn is over: the answer starts the next one.
        try await ask(client, "laterask idle")
        _ = await waitUntil { asked().count == 2 }
        let late = await client.steer([.text(reply)])
        XCTAssertEqual(late, .noTurnRunning)
        try await ask(client, reply)
        await client.close()

        let again = CodexAppServerClient(launch: try fakeLaunch(codex: true, extra, scratch: scratch))
        let replayed = AgentChatLog(again)
        _ = try await again.start()
        let sessions = try await again.listSessions(cursor: nil).sessions
        _ = try await again.loadSession(try XCTUnwrap(sessions.first).id, cwd: nil, options: AgentChatSessionOptions(
            mcpServer: AgentChatMCPServer(command: "/usr/bin/true", environment: [:])))
        _ = await waitUntil { replayed.events.contains(.historyLoaded) }
        let person = replayed.events.compactMap { if case .userMessageChunk(let text) = $0 { text } else { nil } }
        XCTAssertEqual(person, ["laterask", "laterask idle", "Re: What should it say?\nhello words"])
        XCTAssertTrue(replayed.text.contains("Which channel?"), "in a replay the questions are text")
        await again.close()
    }

    func testQuestionFormsParseEveryFieldKind() throws {
        let params: [String: Any] = ["mode": "form", "message": "Set it up", "requestedSchema": ["type": "object", "properties": [
            "b_enum": ["type": "string", "title": "Colour", "enum": ["r", "g"], "enumNames": ["Red", "Green"]],
            "c_bool": ["type": "boolean", "title": "Dark mode?"],
            "d_num": ["type": "integer", "title": "Port"],
            "e_text": ["type": "string", "title": "Name"],
        ]]]
        let fields = try XCTUnwrap(AgentChatQuestionForms.fields(fromElicitation: params))
        XCTAssertEqual(fields.map(\.key), ["b_enum", "c_bool", "d_num", "e_text"])
        XCTAssertEqual(fields[0].question.options.map(\.label), ["Red", "Green"])
        XCTAssertEqual(fields[1].question.options.map(\.label), ["Yes", "No"])
        XCTAssertTrue(fields[2].question.allowsOther)
        XCTAssertTrue(fields[3].question.options.isEmpty)
        let result = AgentChatQuestionForms.elicitationResult(fields, answers: [["Green"], ["No"], ["8080"], nil], cancelled: false)
        let content = try XCTUnwrap(result["content"] as? [String: Any])
        XCTAssertEqual(content["b_enum"] as? String, "g")
        XCTAssertEqual(content["c_bool"] as? Bool, false)
        XCTAssertEqual(content["d_num"] as? Int, 8080)
        XCTAssertNil(content["e_text"], "a skipped question is left out")
        // (Review) A field the form requires, left out or not a number, declines the form instead of a broken accept.
        var strict = params
        strict["requestedSchema"] = ["type": "object", "required": ["d_num"], "properties": [
            "d_num": ["type": "integer", "title": "Port"], "e_text": ["type": "string", "title": "Name"]]]
        let strictFields = try XCTUnwrap(AgentChatQuestionForms.fields(fromElicitation: strict))
        XCTAssertEqual(strictFields.map(\.isRequired), [true, false])
        XCTAssertEqual(AgentChatQuestionForms.elicitationResult(strictFields, answers: [["eighty"], ["x"]], cancelled: false)["action"] as? String, "decline")
        XCTAssertEqual(AgentChatQuestionForms.elicitationResult(strictFields, answers: [["80"], nil], cancelled: false)["action"] as? String, "accept")
        XCTAssertNil(AgentChatQuestionForms.fields(fromElicitation: ["mode": "url", "url": "https://example.com", "message": "Sign in"]),
                     "a URL elicitation isn't asked")
        // A question's answer as labels; the person's own words pass as they are.
        let question = AgentChatQuestion(text: "Pick", options: [.init(label: "A"), .init(label: "B")])
        XCTAssertEqual(question.labels(for: .selected(optionID: "choice.1")), ["B"])
        XCTAssertNil(question.labels(for: .selected(optionID: AgentChatQuestion.skipID)))
        XCTAssertEqual(question.labels(for: .answered([" mine ", ""])), ["mine"])
        let request = AgentChatPermissionRequest.asking(question, id: "q-1")
        XCTAssertEqual(request.options.map(\.name), ["A", "B", "Skip"])
    }

    /// (Review R3-4 / SEC-B2) A Codex MCP server's form names the server, and its password field is a secret.
    func testCodexMCPServerFormNamesItsServerAndKeepsItsSecret() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        let turn = Task { try await client.prompt([.text("serverform")]) }
        _ = await waitUntil { log.permissions.count == 1 }
        let request = try XCTUnwrap(log.permissions.first)
        let question = try XCTUnwrap(request.question)
        XCTAssertEqual(question.source, "acme")
        XCTAssertTrue(question.isSecret, "a password field")
        XCTAssertEqual(request.toolCall.title, "acme asks: Paste your token")
        await client.respond(to: request.id, with: .answered(["s3cret"]))
        _ = try await turn.value
        _ = await waitUntil { log.text.contains("serverform: ") }
        let result = try resultJSON(log.text, after: "serverform: ")
        XCTAssertEqual((result["content"] as? [String: Any])?["token"] as? String, "s3cret")
        await client.close()
    }

    /// (SEC-B2) The same hidden-character rule as ask_person: a form with words that don't show is
    /// never asked; a writeOnly field is a secret too.
    func testQuestionsWithHiddenCharactersAreNotAsked() throws {
        func form(_ description: String, _ extra: [String: Any] = [:]) -> [String: Any] {
            ["mode": "form", "message": "m", "requestedSchema": ["type": "object", "properties": [
                "a": (["type": "string", "description": description] as [String: Any]).merging(extra) { $1 }]]]
        }
        XCTAssertNotNil(AgentChatQuestionForms.fields(fromElicitation: form("Your name")))
        XCTAssertNil(AgentChatQuestionForms.fields(fromElicitation: form("Paste\u{202E}nekot")), "a bidi override")
        // Inside a word: at the ends it counts as whitespace and is trimmed off before the question is made.
        XCTAssertNil(AgentChatQuestionForms.fields(fromElicitation: form("Na\u{200B}me")), "a zero-width space")
        XCTAssertNil(AgentChatQuestionForms.fields(fromElicitation: form("Name\u{E0041}")), "a tag character")
        let writeOnly = try XCTUnwrap(AgentChatQuestionForms.fields(fromElicitation: form("Key", ["writeOnly": true])))
        XCTAssertTrue(writeOnly[0].question.isSecret)
        XCTAssertFalse(try XCTUnwrap(AgentChatQuestionForms.fields(fromElicitation: form("Name")))[0].question.isSecret)
        let entry: [String: Any] = ["id": "q", "question": "Which?", "options": [["label": "A\u{2066}B"]]]
        let codex: [String: Any] = ["questions": [entry]]
        // Codex's own questions are its own words (not a server's): they are asked as they are.
        XCTAssertEqual(AgentChatQuestionForms.codexQuestions(codex).count, 1)
        XCTAssertFalse(AgentChatQuestion.hidesText("Fix it.\nThen test.\t👩‍💻"))
        XCTAssertFalse(AgentChatQuestion.hidesText("\u{200F}שלום and co\u{00AD}operate"), "marks and soft hyphens are ordinary text")
    }
}
