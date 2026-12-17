@testable import Aere_Browser
import Foundation
import XCTest

/// (Unit tier) The strong-password generator's shape, alphabet and site rules. From `PasswordsE2ETests+StrongPassword`,
/// whose tests on real forms stay in the E2E tier.
@MainActor
final class PasswordsUnitTests: AereUnitTestCase {
    private static let groupedShape = "^[a-km-z A-HJ-NP-Z2-9]{6}-[a-km-zA-HJ-NP-Z2-9]{6}-[a-km-zA-HJ-NP-Z2-9]{6}$"

    func testStrongPasswordGeneratorShapeAlphabetAndRules() throws {
        var seen = Set<String>()
        for _ in 0..<300 {
            let password = try XCTUnwrap(StrongPasswordGenerator.generate(length: 20, rules: PasswordRules(), grouped: true))
            XCTAssertNotNil(password.range(of: Self.groupedShape, options: .regularExpression), "Shape")
            XCTAssertNotNil(password.range(of: "[a-z]", options: .regularExpression))
            XCTAssertNotNil(password.range(of: "[A-Z]", options: .regularExpression))
            XCTAssertNotNil(password.range(of: "[0-9]", options: .regularExpression))
            XCTAssertNil(password.range(of: "[lIoO01]", options: .regularExpression), "No look-alikes")
            seen.insert(password)
        }
        XCTAssertEqual(seen.count, 300, "Every password differs")
        XCTAssertEqual(StrongPasswordGenerator.candidates(maxLength: 8, minLength: 0, rulesText: "").first?.count, 8)
        XCTAssertEqual(StrongPasswordGenerator.candidates(maxLength: -1, minLength: 24, rulesText: "").first?.count, 24)
        XCTAssertTrue(StrongPasswordGenerator.candidates(maxLength: 0, minLength: 0, rulesText: "").isEmpty)

        let rules = PasswordRules.parse("required: upper; required: [!@]; allowed: lower, digit; minlength: 10; maxlength: 12; max-consecutive: 1")
        XCTAssertEqual(rules.required.count, 2)
        XCTAssertEqual(rules.minLength, 10)
        XCTAssertEqual(rules.maxLength, 12)
        XCTAssertEqual(rules.maxConsecutive, 1)
        for password in StrongPasswordGenerator.candidates(maxLength: -1, minLength: 0,
            rulesText: "required: upper; required: [!@]; allowed: lower, digit; minlength: 10; maxlength: 12; max-consecutive: 1") {
            XCTAssertTrue((10...12).contains(password.count))
            XCTAssertNotNil(password.range(of: "[A-Z]", options: .regularExpression))
            XCTAssertNotNil(password.range(of: "[!@]", options: .regularExpression))
            XCTAssertNil(password.range(of: "(.)\\1", options: .regularExpression))
        }
        XCTAssertTrue(PasswordRules.parse("garbage ; : ; required:").isEmpty)
    }

    // MARK: Editing and Undo (Managing things)

    private let profile = UUID()

    private func makeManager() -> (PasswordManager, InMemoryPasswordStore) {
        let backend = InMemoryPasswordStore()
        return (PasswordManager(backend: backend, store: nil, exceptions: [], isTesting: true, pasteboardName: "aere.unit.\(UUID().uuidString)"), backend)
    }

    private func login(_ backend: InMemoryPasswordStore, _ origin: String) async throws -> SavedLogin {
        let found = await backend.logins(profileID: profile).first { $0.origin == origin }
        return try XCTUnwrap(found)
    }

    private func problem(_ result: Result<SavedLogin, PasswordManager.EditFailure>) -> String? {
        if case .failure(let failure) = result { failure.problem.message } else { nil }
    }

    func testADeletedPasswordIsOnlyHeldByItsUndo() async throws {
        let (manager, backend) = makeManager()
        _ = await backend.save(profileID: profile, origin: "https://a.example", username: "me", password: "fixture-one")
        let saved = try await login(backend, "https://a.example")
        let taken = await manager.take(saved, profileID: profile)
        let removed = try XCTUnwrap(taken)
        let left = await backend.logins(profileID: profile)
        XCTAssertEqual(left, [])
        XCTAssertFalse("\(removed) \(String(reflecting: removed))".contains("fixture-one"), "Never printed")
        var dumped = ""
        dump(removed, to: &dumped)
        XCTAssertFalse(dumped.contains("fixture-one"))

        let isBack = await manager.putBack(removed, profileID: profile)
        XCTAssertEqual(isBack, .done)
        let back = try await login(backend, "https://a.example")
        XCTAssertEqual(back, saved, "with its dates")
        let password = await backend.password(profileID: profile, origin: "https://a.example", username: "me")
        XCTAssertEqual(password, "fixture-one")
        XCTAssertNil(removed.password, "Not held any longer than needed")
        let twice = await manager.putBack(removed, profileID: profile)
        XCTAssertNotEqual(twice, .done)
    }

    func testUndoNeverReplacesANewerPassword() async throws {
        let (manager, backend) = makeManager()
        _ = await backend.save(profileID: profile, origin: "https://a.example", username: "me", password: "fixture-old")
        let taken = await manager.take(try await login(backend, "https://a.example"), profileID: profile)
        _ = await backend.save(profileID: profile, origin: "https://a.example", username: "me", password: "fixture-new")
        let isBack = await manager.putBack(try XCTUnwrap(taken), profileID: profile)
        XCTAssertEqual(isBack, .taken)
        XCTAssertNil(taken?.password, "Let go: there is nothing to try again")
        let password = await backend.password(profileID: profile, origin: "https://a.example", username: "me")
        XCTAssertEqual(password, "fixture-new")
    }

    /// A Keychain that refuses (locked, say) must not cost the person the password.
    func testAFailedUndoKeepsThePasswordForAnotherTry() async throws {
        let (manager, backend) = makeManager()
        _ = await backend.save(profileID: profile, origin: "https://a.example", username: "me", password: "fixture-one")
        let saved = try await login(backend, "https://a.example")
        let taken = await manager.take(saved, profileID: profile)
        let removed = try XCTUnwrap(taken)
        backend.refusesWrites = true
        for _ in 0..<2 {
            let refused = await manager.putBack(removed, profileID: profile)
            XCTAssertEqual(refused, .failed)
        }
        let none = await backend.logins(profileID: profile)
        XCTAssertEqual(none, [])
        backend.refusesWrites = false
        let isBack = await manager.putBack(removed, profileID: profile)
        XCTAssertEqual(isBack, .done)
        XCTAssertNil(removed.password)
        let password = await backend.password(profileID: profile, origin: "https://a.example", username: "me")
        XCTAssertEqual(password, "fixture-one")
        let back = try await login(backend, "https://a.example")
        XCTAssertEqual(back, saved)
    }

    func testAKeychainThatRefusesChangesNothingAndSaysSo() async throws {
        let (manager, backend) = makeManager()
        _ = await backend.save(profileID: profile, origin: "https://a.example", username: "me", password: "fixture-one")
        let saved = try await login(backend, "https://a.example")
        backend.refusesWrites = true
        for (site, username, typed) in [("b.example", "me", ""), ("a.example", "you", "fixture-two"), ("a.example", "me", "fixture-two")] {
            let result = await manager.save(site: site, username: username, password: typed, editing: saved, profileID: profile)
            XCTAssertEqual(problem(result), PasswordManager.EditProblem.failed.message)
        }
        let added = await manager.save(site: "c.example", username: "me", password: "fixture-three", editing: nil, profileID: profile)
        XCTAssertEqual(problem(added), PasswordManager.EditProblem.failed.message)
        let taken = await manager.take(saved, profileID: profile)
        XCTAssertNil(taken)
        let isDeleted = await manager.delete(saved, profileID: profile)
        XCTAssertFalse(isDeleted)
        let logins = await backend.logins(profileID: profile)
        XCTAssertEqual(logins, [saved])
        let password = await backend.password(profileID: profile, origin: "https://a.example", username: "me")
        XCTAssertEqual(password, "fixture-one")
    }

    /// The editor may stay open for longer than "confirm it's you" lasts.
    func testSavingAsksAgainAfterFiveMinutes() async throws {
        let (manager, backend) = makeManager()
        _ = await backend.save(profileID: profile, origin: "https://a.example", username: "me", password: "fixture-one")
        let saved = try await login(backend, "https://a.example")
        let card = PasswordsCard()
        var answer = true, asked = 0
        manager.authenticationResponder = { _ in asked += 1; return answer }
        func save(_ typed: String, _ login: SavedLogin?, site: String = "a.example") async -> String? {
            problem(await card.save(site: site, username: "me", password: typed, editing: login, profileID: profile, with: manager))
        }
        let mayEdit = await card.confirmUser(to: "edit", reason: "edit", refusal: "nothing was opened", with: manager)
        XCTAssertTrue(mayEdit)
        var failure = await save("fixture-two", saved)
        XCTAssertNil(failure)
        XCTAssertEqual(asked, 1, "Confirmed a moment ago")

        card.unlockedUntil = Date().addingTimeInterval(-1)
        answer = false
        failure = await save("fixture-three", saved)
        XCTAssertEqual(failure, PasswordManager.EditProblem.notConfirmed.message)
        XCTAssertEqual(asked, 2)
        var password = await backend.password(profileID: profile, origin: "https://a.example", username: "me")
        XCTAssertEqual(password, "fixture-two", "Refused: nothing saved")
        failure = await save("fixture-new", nil, site: "b.example")
        XCTAssertNil(failure)
        XCTAssertEqual(asked, 2, "A new one shows nothing that was saved, so it doesn't ask")

        answer = true
        failure = await save("fixture-three", saved)
        XCTAssertNil(failure)
        XCTAssertEqual(asked, 3)
        password = await backend.password(profileID: profile, origin: "https://a.example", username: "me")
        XCTAssertEqual(password, "fixture-three")
    }

    func testEditingChangesOnlyWhatWasTyped() async throws {
        let (manager, backend) = makeManager()
        _ = await backend.save(profileID: profile, origin: "https://a.example", username: "me", password: "fixture-one")
        _ = await backend.save(profileID: profile, origin: "https://b.example", username: "you", password: "fixture-two")
        let first = try await login(backend, "https://a.example")
        var result = await manager.save(site: "c.example/login", username: "myself", password: "", editing: first, profileID: profile)
        XCTAssertNil(problem(result))
        var password = await backend.password(profileID: profile, origin: "https://c.example", username: "myself")
        XCTAssertEqual(password, "fixture-one", "An empty field keeps the password")
        let moved = try await login(backend, "https://c.example")
        XCTAssertEqual(moved.modified, first.modified, "The password is as old as it was")

        result = await manager.save(site: "https://b.example", username: "you", password: "", editing: moved, profileID: profile)
        XCTAssertNotNil(problem(result), "It would replace another one")
        password = await backend.password(profileID: profile, origin: "https://b.example", username: "you")
        XCTAssertEqual(password, "fixture-two")
        result = await manager.save(site: "c.example", username: "myself", password: "fixture-three", editing: moved, profileID: profile)
        XCTAssertNil(problem(result))
        password = await backend.password(profileID: profile, origin: "https://c.example", username: "myself")
        XCTAssertEqual(password, "fixture-three")
        result = await manager.save(site: "c.example", username: "x", password: "", editing: first, profileID: profile)
        XCTAssertEqual(problem(result), PasswordManager.EditProblem.gone.message)
        let count = await backend.logins(profileID: profile).count
        XCTAssertEqual(count, 2)
    }

    func testAddingAsksForWhatIsMissing() async throws {
        let (manager, backend) = makeManager()
        for (site, password) in [("", "p"), ("two words.com", "p"), ("http://plain.example", "p"), ("https://user:x@a.example", "p"), ("a.example", "")] {
            let result = await manager.save(site: site, username: "me", password: password, editing: nil, profileID: profile)
            XCTAssertNotNil(problem(result), site)
        }
        let none = await backend.logins(profileID: profile)
        XCTAssertEqual(none, [])
        let added = await manager.save(site: "a.example", username: "me", password: "fixture-one", editing: nil, profileID: profile)
        XCTAssertNil(problem(added))
        let again = await manager.save(site: "a.example", username: "me", password: "fixture-two", editing: nil, profileID: profile)
        XCTAssertNotNil(problem(again), "Adding never replaces a saved one")
        let password = await backend.password(profileID: profile, origin: "https://a.example", username: "me")
        XCTAssertEqual(password, "fixture-one")
    }

    func testANeverSavedSiteComesBackWithItsDate() throws {
        let (manager, _) = makeManager()
        manager.addException(profileID: profile, origin: "https://a.example")
        let before = manager.exceptions(profileID: profile)
        let removed = try XCTUnwrap(manager.removeException(profileID: profile, origin: "https://a.example"))
        XCTAssertNil(manager.removeException(profileID: profile, origin: "https://a.example"))
        let mark = manager.cleared.mark
        XCTAssertTrue(manager.putBackException(removed, removedAt: mark))
        XCTAssertEqual(manager.exceptions(profileID: profile), before)
        // Clearing beats Undo: forgotten since, it stays removed.
        manager.removeException(profileID: profile, origin: "https://a.example")
        manager.forgetExceptions(of: "b.example", profileID: profile)
        XCTAssertTrue(manager.putBackException(removed, removedAt: mark), "Another site was forgotten")
        manager.removeException(profileID: profile, origin: "https://a.example")
        manager.forgetExceptions(of: "a.example", profileID: profile)
        XCTAssertFalse(manager.putBackException(removed, removedAt: mark))
        XCTAssertEqual(manager.exceptions(profileID: profile), [])
        // Also with a port, which the row shows as part of the name.
        for (origin, site) in [("https://example.com:8443", "example.com"), ("http://localhost:8080", "localhost"), ("http://[::1]:8080", "::1")] {
            let mark = manager.cleared.mark
            manager.addException(profileID: profile, origin: origin)
            let gone = try XCTUnwrap(manager.exceptions(profileID: profile).first)
            manager.forgetExceptions(of: site, profileID: profile)
            XCTAssertEqual(manager.exceptions(profileID: profile), [], origin)
            XCTAssertFalse(manager.putBackException(gone, removedAt: mark), origin)
        }
    }
}
