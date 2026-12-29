//
//  AgentPaneApprovalPlan.swift
//  Aere Browser
//
//  (Plan card) An agent's plan in the card that asks to approve it (`AgentPanePermissionCard`): the whole plan, drawn like
//  the agent's answers. It scrolls when the pane is too short for all of it, and then has a line above and below, so that
//  it shows that there is more.
//

import AereAgentKit
import AppKit

final class AgentPaneApprovalPlanView: FlippedDrawnView {
    let markdown = AgentPaneMarkdownView(frame: .zero)
    let scroll = AgentPaneInnerScrollView()
    /// Room at the right for the scroll bar.
    private static let barRoom: CGFloat = 12
    /// Between the lines and the plan when it scrolls.
    private static let edge: CGFloat = 1

    /// `rest`: what is approved with the plan, above it.
    init(plan: String, rest: String) {
        super.init(frame: .zero)
        let also = rest.isEmpty ? "" : "Sent with the plan:\n\n~~~~~~~~\n\(rest)\n~~~~~~~~\n\n"
        markdown.showsAll = true
        markdown.show(AgentPaneChat.displayText(also + plan))
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .none
        scroll.documentView = markdown
        addSubview(scroll)
        ScribbleLabels.identify(self, "aere.agentPane.permission.plan", label: "The plan")
        setAccessibilityValue(markdown.plainText)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }

    /// The height of the whole plan at `width`.
    func height(forWidth width: CGFloat) -> CGFloat { markdown.height(forWidth: max(40, width - Self.barRoom)) + 2 * Self.edge }

    /// Not all of it shows at once.
    var isCut: Bool { markdown.frame.height > scroll.frame.height + 0.5 }

    override func layout() {
        super.layout()
        scroll.frame = bounds.insetBy(dx: 0, dy: Self.edge)
        let width = max(40, bounds.width - Self.barRoom)
        let size = NSSize(width: width, height: markdown.height(forWidth: width))
        if markdown.frame.size != size { markdown.setFrameSize(size) }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isCut, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        for y in [0, bounds.height - Self.edge] { ctx.fill(CGRect(x: 0, y: y, width: bounds.width, height: Self.edge)) }
    }
}

extension AgentChatToolCall {
    /// It failed, for the person to see. (Plan card) A plan that they sent back, what they didn't allow and what a stopped turn cut off
    /// failed for the agent only.
    var isFailure: Bool { status == .failed && plan == nil && !wasRefused && !wasStopped }
}

/// (Plan card) What Aere says about a call that asks to approve a plan.
enum AgentPanePlanText {
    /// The plan's own name: its first heading, or its first line ("Add a hello file"), nil when it has no words.
    static func title(_ plan: String, limit: Int = 80) -> String? {
        let lines = AgentPaneChat.displayText(plan).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let line = lines.first { $0.hasPrefix("#") } ?? lines.first { $0.contains(where: \.isLetter) }
        guard var words = line?.trimmingCharacters(in: CharacterSet(charactersIn: "#*_` ")), !words.isEmpty else { return nil }
        words = words.replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "")
        // A plan without a heading starts with its first step: "Create it", not "1. Create it".
        if line?.hasPrefix("#") == false { words = words.replacingOccurrences(of: #"^(\d+[.)]|[-+])\s+"#, with: "", options: .regularExpression) }
        if words.lowercased().hasPrefix("plan:") { words = words.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: "*_` ")) }
        return words.isEmpty || words.lowercased() == "plan" ? nil : AgentAttentionCaption.singleLine(words, limit: limit)
    }

    /// What the call asks, for a notification: its title, or the plan's.
    static func asked(_ call: AgentChatToolCall) -> String {
        guard let plan = call.plan else { return call.title }
        return title(plan).map { "Approve its plan: \($0)" } ?? "Approve its plan"
    }

    /// What the call sends besides its plan and the file the agent keeps it in: nothing else may be approved unread.
    static func rest(_ call: AgentChatToolCall) -> String {
        let detail = (call.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard var input = (try? JSONSerialization.jsonObject(with: Data(detail.utf8))) as? [String: Any] else {
            return AgentAttentionCaption.singleLine(detail)
        }
        input["planFilePath"] = nil
        return input.keys.sorted().map { AgentPanePermissionText.readable([$0: input[$0] ?? NSNull()], limit: AgentChatToolCall.maxPlanCharacters) }
            .joined(separator: "\n")
    }
}
