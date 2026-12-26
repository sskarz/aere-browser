//
//  SignInCard.swift
//  Aere Agents
//
//  An agent on a Mac has to be signed in again: here, in one card, wherever it is needed (docs/features/agent-sign-in-from-iphone.md). The
//  agent's own page opens in the system's browser, so the person sees whose it is, and this app sees nothing of what they do there.
//

import AereAgentKit
import AerePhoneKit
import AuthenticationServices
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SignInCard: View {
    let link: PhoneLink
    /// `RemoteAgent.kind`.
    let agent: String
    /// Where the person is: what they said there in vain is said again.
    var chat: UUID?
    /// In a card that says already which agent it is about.
    var isFlat = false
    /// They pressed Sign in in this card, so its page opens here as soon as that Mac names it.
    @State private var opensPage = false
    /// ChatGPT's page was closed, and that Mac still waits: it may not have taken the code.
    @State private var cameBack = false
    @State private var hasCopied = false
    @State private var problem: String?
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorScheme) private var scheme

    private var run: PhoneSignIn? { link.signIn(of: agent) }
    private var name: String { link.signInOffer(agent)?.name ?? app.name(of: .agent(mac: link.id, agent)) }
    /// It can be left while it isn't done.
    private var isOn: Bool { run.map { !$0.step.isOver } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if !isFlat {
                HStack(spacing: 9) {
                    AgentMark(kind: agent, side: 22).frame(minWidth: 28)
                    let row = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 9))
                    row {
                        Text(verbatim: name).font(.subheadline.weight(.heavy)).lineLimit(textSize.isAccessibilitySize ? 2 : 1)
                        Text(verbatim: link.name).font(.small).soft().lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if isOn { leave.transition(.opacity) }
                }
            }
            step.frame(maxWidth: .infinity, alignment: .leading)
            if isFlat, isOn { Button("Cancel") { link.stopSigningIn(agent) }.buttonStyle(.inkSmall).transition(.opacity) }
            if let problem { Text(verbatim: problem).font(.subheadline).foregroundStyle(Color.signal).transition(.opacity) }
        }
        .padding(isFlat ? EdgeInsets(top: 7, leading: 9, bottom: 9, trailing: 9) : EdgeInsets(top: 13, leading: 14, bottom: 14, trailing: 14))
        .geometryGroup()
        .background { if !isFlat { InkSurface(corner: 18, fill: .card, shadow: 5) } }
        .animation(Feel.quiet.moving(isCalm) ?? .fade, value: run)
        .animation(.fade, value: problem)
        .animation(.fade, value: cameBack)
        .onChange(of: run?.step) { _, now in
            guard case .page(let page)? = now else {
                if now?.isOver != false { opensPage = false }
                return SignInPage.shared.close(for: agent)
            }
            guard opensPage else { return }
            opensPage = false
            // Where there is a code to take along, the person sees that first.
            if page.code == nil { open(page) }
        }
        .sensoryFeedback(.success, trigger: isDone) { _, isDone in isDone }
    }

    private var isDone: Bool { if case .done? = run?.step { true } else { false } }

    private var leave: some View {
        Button { link.stopSigningIn(agent) } label: { PenMark(.close, side: 15, weight: 2.6).foregroundStyle(Color.inkSoft).frame(width: 44, height: 28).contentShape(.rect.inset(by: -8)) }
            .buttonStyle(.press)
            .padding(.trailing, -12)
            .accessibilityLabel("Cancel")
    }

    // MARK: Each step

    @ViewBuilder private var step: some View {
        switch run?.step {
        case nil:
            VStack(alignment: .leading, spacing: 11) {
                let endsAt = link.signInOffer(agent)?.endsAt
                if !isFlat { Text(verbatim: endsAt.map { Self.ends($0) } ?? "Signed out").font(.headline) }
                big(endsAt == nil ? "Sign In" : "Renew", .face) { begin() }
            }
            .disabled(!link.isOn)
            .transition(.inTurn)
        case .starting, .checking:
            HStack(spacing: 10) {
                LoopMark(side: 18)
                Text("Signing in").bold()
            }
            .frame(minHeight: 50)
            .accessibilityElement(children: .combine)
            .transition(.inTurn)
        case .choose(let all):
            VStack(spacing: 9) { ForEach(all) { one in small(one.name, .next) { link.pick(one, for: agent) } } }.transition(.inTurn)
        case .page(let page): turn(page).transition(.inTurn)
        case .done(let account):
            HStack(spacing: 10) {
                PenMark(.check, side: 19, weight: 2.8)
                Text("Signed in").bold()
                if let account { Text(verbatim: account).font(.small).soft().lineLimit(1).truncationMode(.middle) }
            }
            .frame(minHeight: 50)
            .accessibilityElement(children: .combine)
            .transition(.inTurn)
        case .otherAccount(let was, let now):
            VStack(alignment: .leading, spacing: 11) {
                Text("That\u{2019}s another account").font(.headline)
                Text(verbatim: (was.map { "\(link.name) used \($0) before. " } ?? "") + "\(now) was signed out again.").font(.subheadline).soft().fixedSize(horizontal: false, vertical: true)
                big("Try Again", .reload) { begin() }
            }
            .disabled(!link.isOn)
            .transition(.inTurn)
        case .failed(let why):
            VStack(alignment: .leading, spacing: 11) {
                Text(verbatim: why).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                big("Try Again", .reload) { begin() }
            }
            .disabled(!link.isOn)
            .transition(.inTurn)
        }
    }

    /// The person's: on the agent's page, and with what it gave them.
    private func turn(_ page: RemoteSignIn.Page) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let code = page.code {
                Button { copy(code) } label: {
                    HStack(spacing: 10) {
                        Text(verbatim: code).font(.system(.title2, design: .monospaced, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity)
                        PenMark(hasCopied ? .check : .copy, side: 19).contentTransition(.opacity)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 56)
                    .background(Color.ink.opacity(0.08), in: .rect(cornerRadius: 13, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(.press)
                .accessibilityLabel("Copy the code")
                .accessibilityValue(code.map(String.init).joined(separator: " "))
                big("Copy, and Open \(Self.place(of: page.address))", .key) {
                    copy(code)
                    open(page)
                }
                if cameBack, RemoteSignInPages.isChatGPT(page.address) {
                    Text("Didn\u{2019}t it take the code? Turn on \u{201C}Device code authorization\u{201D} there once.").font(.subheadline).soft().fixedSize(horizontal: false, vertical: true).transition(.opacity)
                    small("Open ChatGPT\u{2019}s Settings", .gear) { SignInPage.shared.open(RemoteSignInPages.chatGPTSettings, for: agent) {} }.transition(.opacity)
                }
            }
            if page.takesCode {
                if let said = page.said { Text(verbatim: said).font(.subheadline).foregroundStyle(Color.signal).fixedSize(horizontal: false, vertical: true) }
                // Apple's own button: iOS doesn't ask whether the app may look at the clipboard, and with nothing there it can't be pressed.
                PasteButton(payloadType: String.self) { texts in
                    Task { @MainActor in if let text = texts.first { problem = link.give(code: text, for: agent) ? nil : "That isn\u{2019}t a code." } }
                }
                .buttonBorderShape(.roundedRectangle(radius: 13))
                // Its words are always white.
                .tint(scheme == .dark ? Color(white: 0.34) : .ink)
                .controlSize(.large)
                .frame(maxWidth: .infinity, minHeight: 50)
                .accessibilityHint("Pastes the code")
                small("Open the Page Again", .reload) { open(page) }
            }
        }
    }

    private func big(_ words: String, _ icon: PenIcon, action: @escaping () -> Void) -> some View { button(words, icon, action).buttonStyle(AnswerButton(isPicked: true)).fixedSize(horizontal: false, vertical: true) }
    private func small(_ words: String, _ icon: PenIcon, action: @escaping () -> Void) -> some View { button(words, icon, action).buttonStyle(AnswerButton()).fixedSize(horizontal: false, vertical: true) }
    private func button(_ words: String, _ icon: PenIcon, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Text(verbatim: words)
                PenMark(icon, side: 18)
            }
        }
    }

    // MARK: What the presses do

    private func begin() {
        problem = nil
        Task {
            switch await Owner.confirm("Sign in to \(name) on \(link.name)") {
            case .yes: start()
            case .no: break
            // (Nothing real happens on the pretend Mac.)
            case .noPasscode where app.demo != nil: start()
            case .noPasscode: problem = "This iPhone has no passcode, so anyone holding it could sign in. Set one in Settings first."
            }
        }
    }

    private func start() {
        (opensPage, cameBack, hasCopied) = (true, false, false)
        link.signIn(agent, from: chat)
    }

    private func open(_ page: RemoteSignIn.Page) {
        SignInPage.shared.open(page.address, for: agent) { cameBack = true }
    }

    /// Gone from the clipboard once the code is, and it doesn't go to the person's other devices.
    private func copy(_ code: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: code]], options: [.localOnly: true, .expirationDate: Date.now + 900])
        withAnimation(.fade) { hasCopied = true }
    }

    // MARK: Words

    private static func place(of address: URL) -> String { address.host == "github.com" ? "GitHub" : RemoteSignInPages.isChatGPT(address) ? "ChatGPT" : address.host ?? "" }

    static func ends(_ date: Date, now: Date = .now) -> String {
        if date <= now { return "Sign-in may have ended" }
        return Calendar.current.isDate(date, inSameDayAs: now) ? "Sign-in ends today" : "Sign-in ends on \(date.formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "en_US"))))"
    }
}

/// The agent's own page, in the system's browser over the app: with the person's sign-ins from Safari, and an address nobody here can change.
@MainActor final class SignInPage {
    static let shared = SignInPage()
    private var open: (session: ASWebAuthenticationSession, over: Over, agent: String)?
    private var number = 0
    /// A page that was named while something of the system's was still in front.
    private var waiting: (agent: String, task: Task<Void, Never>)?

    private static var scene: UIWindowScene? { UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive } }

    /// `closed`: by the person.
    func open(_ url: URL, for agent: String, closed: @escaping @MainActor () -> Void) {
        close()
        // iOS refuses a page while the app isn't the active one: Face ID's own picture stays a moment longer than the question.
        guard let scene = Self.scene else {
            waiting = (agent, Task {
                while Self.scene == nil { guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return } }
                guard !Task.isCancelled else { return }
                open(url, for: agent, closed: closed)
            })
            return
        }
        let over = Over(scene.keyWindow ?? UIWindow(windowScene: scene))
        // (Nothing comes back by an address: that Mac's agent hears of it itself, or the person brings a code.)
        number += 1
        let mine = number
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: nil) { @Sendable _, _ in
            Task { @MainActor in
                // (Not of one that another took the place of.)
                guard self.number == mine, self.open != nil else { return }
                self.open = nil
                closed()
            }
        }
        session.presentationContextProvider = over
        open = (session, over, agent)
        if !session.start() { open = nil }
    }

    func close(for agent: String? = nil) {
        if let now = waiting, agent == nil || now.agent == agent {
            now.task.cancel()
            waiting = nil
        }
        guard let now = open, agent == nil || now.agent == agent else { return }
        open = nil
        now.session.cancel()
    }

    private final class Over: NSObject, ASWebAuthenticationPresentationContextProviding {
        let window: UIWindow
        init(_ window: UIWindow) { self.window = window }
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }
    }
}
