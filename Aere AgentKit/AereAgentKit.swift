//
//  AereAgentKit.swift
//  AereAgentKit
//
//  (M18 Phase 0) The framework that talks to models and agent programs: the ACP client, the `codex app-server`
//  client, provider sign-ins and `AgentCredentialStore` (Phases 4–5). It holds no app types (no `Workspace`, no
//  `WebKitTab`); the app hands it protocols. Provider names live here, never under "Aere Browser/", so
//  tools/ai-guard.sh keeps protecting the on-device AI code (docs/features/m18-agents-groundwork.md).
//
//  Also linked by the `aere` helper (Contents/Helpers/aere), so anything both sides of the socket need (the socket
//  path rule, later the wire format) lives here.
//

import Foundation

public enum AereAgentKit {
    /// Bumped when the app ↔ helper wire format changes incompatibly (the bridge checks it on connect).
    public nonisolated static let version = 1
}
