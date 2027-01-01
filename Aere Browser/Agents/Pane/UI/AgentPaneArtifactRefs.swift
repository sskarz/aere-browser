//
//  AgentPaneArtifactRefs.swift
//  Aere Browser
//
//  Resolves and decorates inline artifact handle links ("[Title](artifact:a23)" and bare "a23")
//  as calm, wrapping Aere ink links that open the artifact viewer.
//

import AppKit
import Foundation

@MainActor
enum AgentPaneArtifactRefs {
    struct Artifact: Equatable {
        var id: UUID
        var handle: String
        var title: String
    }

    /// (Tests) The artifacts of a context instead of the live ones.
    static var testArtifacts: ((AgentPaneLinkContext) -> [Artifact])?
    private static var observer: NSObjectProtocol?

    /// Observes artifact changes so open answers redraw inline links when artifacts are created, renamed, or deleted.
    static func installObserver() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: AereArtifacts.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AgentPaneInlineLinks.changed() }
        }
    }

    /// Artifacts by normalized handle ("a23") in `context`'s scope.
    static func artifacts(in context: AgentPaneLinkContext) -> [String: Artifact] {
        if let testArtifacts {
            return Dictionary(testArtifacts(context).map { ($0.handle.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        }
        guard let profileID = context.profileID ?? context.projectID.flatMap(AereProjects.project)?.profileID else { return [:] }
        var out: [String: Artifact] = [:]
        for item in AereArtifacts.list(projectID: context.projectID, profileID: profileID) {
            out[item.handle.lowercased()] = Artifact(id: item.id, handle: item.handle.lowercased(), title: item.title)
        }
        return out
    }

    /// The artifact handle a link opens ("aere-artifact-ref:a23").
    static func handle(in url: URL) -> String? {
        AereInlineRefs.artifactRef(inPress: url)
    }

    static func hasCandidate(in text: NSAttributedString, key: NSAttributedString.Key) -> Bool {
        if text.string.range(of: #"\ba\d"#, options: .regularExpression) != nil { return true }
        var found = false
        text.enumerateAttribute(key, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil { found = true; stop.pointee = true }
        }
        return found
    }

    static func apply(to out: NSMutableAttributedString, from text: NSAttributedString, key: NSAttributedString.Key,
                      artifacts: [String: Artifact], count: inout Int) {
        let whole = NSRange(location: 0, length: text.length)
        text.enumerateAttribute(key, in: whole) { value, range, _ in
            guard let handle = value as? String, let artifact = artifacts[handle],
                  count < AereInlineRefs.maxPerBlock,
                  let url = AereInlineRefs.address(ofArtifact: artifact.handle) else { return }
            var linkedAny = false
            text.enumerateAttribute(AgentPaneInlineLinks.codeKey, in: range) { code, subrange, _ in
                out.removeAttribute(key, range: subrange)
                guard code == nil else { return }
                linkedAny = true
                applyAttributes(for: artifact, url: url, to: out, range: subrange)
            }
            if linkedAny { count += 1 }
        }
    }

    // simplicity:allow any_bag — AppKit NSAttributedString attributes dictionary
    static func link(_ artifact: Artifact, words: String, base: [NSAttributedString.Key: Any]) -> NSAttributedString {
        guard let url = AereInlineRefs.address(ofArtifact: artifact.handle) else {
            return NSAttributedString(string: words, attributes: base)
        }
        let out = NSMutableAttributedString(string: words, attributes: base)
        applyAttributes(for: artifact, url: url, to: out, range: NSRange(location: 0, length: out.length))
        return out
    }

    private static func applyAttributes(for artifact: Artifact, url: URL, to out: NSMutableAttributedString, range: NSRange) {
        out.addAttributes([
            .link: url,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .underlineColor: AereTheme.Swatch.inkFaint.nsColor,
            .foregroundColor: AereTheme.Swatch.ink.nsColor,
            .toolTip: "\(artifact.handle) · \(artifact.title)",
            AgentPaneInlineLinks.drawnKey: "artifact-ref:\(artifact.handle)",
        ], range: range)
    }
}
