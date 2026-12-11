//
//  AereStore+Agents.swift
//  Aere Browser
//
//  (M18) SQL of the agent area: `agent_grants` (per-site grants, `folder` scope only) and `agent_audit` (30 days), both
//  schema v29 (created in AereStore.swift's migrations). Owned by Agents/Sessions (safety team) from Phase 2; uses the
//  store's internal `write` / `read` helpers like the other `AereStore+<Area>.swift` files.
//
//  The Agent profile's id is a `meta` value (`AereStore.agentProfileMetaKey`, helpers in AereStore.swift).
//
//  Typed text never reaches this file: `AgentAuditEntry.action` is built by `AgentAuditText` (lengths and field kinds
//  only).
//

import Foundation

extension AereStore {
    // MARK: Grants

    /// Every stored folder grant (one profile's, or all), expired ones included (the caller drops them).
    func agentGrants(profileID: UUID? = nil) async -> [AgentStoredGrant] {
        await read([]) { db in
            try db.rows("""
                SELECT profile_id, origin, level, created_at, expires_at FROM agent_grants
                \(profileID == nil ? "" : "WHERE profile_id = ?") ORDER BY origin
                """, profileID.map { [.uuid($0)] } ?? []) { row -> AgentStoredGrant? in
                guard let profile = row.uuid(0), let origin = row.string(1),
                      let level = row.string(2).flatMap(AgentGrantLevel.init(rawValue:)) else { return nil }
                return AgentStoredGrant(profileID: profile, origin: origin, level: level, createdAt: row.date(3),
                                              expiresAt: row.optionalDate(4))
            }
        }
    }

    /// Adds or replaces the grant of `origin` for the profile (one per profile + origin). A profile that doesn't exist
    /// is refused by the foreign key.
    func saveAgentGrant(_ grant: AgentStoredGrant) {
        write("saveAgentGrant") { db in
            try db.run("""
                INSERT INTO agent_grants(profile_id, origin, level, scope, expires_at, created_at)
                VALUES (?, ?, ?, 'folder', ?, ?)
                ON CONFLICT(profile_id, origin) DO UPDATE SET level = excluded.level, expires_at = excluded.expires_at,
                    created_at = excluded.created_at
                """, [.uuid(grant.profileID), .text(grant.origin), .text(grant.level.rawValue),
                      .optionalDate(grant.expiresAt), .date(grant.createdAt)])
        }
    }

    func deleteAgentGrant(origin: String, profileID: UUID) {
        write("deleteAgentGrant") { db in
            try db.run("DELETE FROM agent_grants WHERE profile_id = ? AND origin = ?", [.uuid(profileID), .text(origin)])
        }
    }

    // MARK: Audit

    func insertAgentAudit(_ entry: AgentAuditEntry) {
        write("insertAgentAudit") { db in
            try db.run("""
                INSERT INTO agent_audit(profile_id, session_id, agent, at, tool, origin, action, decision, grant_scope)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [.uuid(entry.profileID), .text(entry.sessionID.rawValue), .text(entry.agent), .date(entry.at),
                      .text(entry.tool.rawValue), .optionalText(entry.origin), .text(entry.action), .text(entry.decision),
                      .optionalText(entry.grantScope?.rawValue)])
        }
    }

    private nonisolated static func auditEntry(_ row: SQLiteRow) -> AgentAuditEntry? {
        guard let profile = row.uuid(1), let session = row.string(2), let agent = row.string(3),
              let tool = row.string(5).flatMap(AgentTool.init(rawValue:)), let action = row.string(7),
              let decision = row.string(8) else { return nil }
        return AgentAuditEntry(id: row.int64(0), profileID: profile, sessionID: AgentSessionID(rawValue: session),
                               agent: agent, at: row.date(4), tool: tool, origin: row.string(6), action: action,
                               decision: decision, grantScope: row.string(9).flatMap(AgentGrantScope.init(rawValue:)))
    }

    private nonisolated static let auditColumns = "id, profile_id, session_id, agent, at, tool, origin, action, decision, grant_scope"

    /// Newest first; `before` pages backwards (strictly older rows).
    func agentAuditEntries(profileID: UUID?, before: Date?, limit: Int) async -> [AgentAuditEntry] {
        await read([]) { db in
            var clauses: [String] = []
            var values: [SQLiteValue] = []
            if let profileID { clauses.append("profile_id = ?"); values.append(.uuid(profileID)) }
            if let before { clauses.append("at < ?"); values.append(.date(before)) }
            let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
            values.append(.int(max(1, min(limit, 5_000))))
            return try db.rows("SELECT \(Self.auditColumns) FROM agent_audit \(whereClause) ORDER BY at DESC, id DESC LIMIT ?",
                               values, Self.auditEntry)
        }
    }

    /// Every row (or one profile's), oldest first, for the JSON Lines export.
    func agentAuditAll(profileID: UUID?) async -> [AgentAuditEntry] {
        await read([]) { db in
            try db.rows("SELECT \(Self.auditColumns) FROM agent_audit \(profileID == nil ? "" : "WHERE profile_id = ?") ORDER BY at, id",
                        profileID.map { [.uuid($0)] } ?? [], Self.auditEntry)
        }
    }

    /// Deletes rows at or after `since` (nil = all).
    func deleteAgentAudit(since: Date?) {
        write("deleteAgentAudit") { db in
            if let since {
                try db.run("DELETE FROM agent_audit WHERE at >= ?", [.date(since)])
            } else {
                try db.run("DELETE FROM agent_audit")
            }
        }
    }

    /// Deletes rows older than `cutoff` (the 30-day retention).
    func pruneAgentAudit(before cutoff: Date) {
        write("pruneAgentAudit") { db in
            try db.run("DELETE FROM agent_audit WHERE at < ?", [.date(cutoff)])
        }
    }

    func agentAuditCount() async -> Int {
        await read(0) { db in try db.scalarInt("SELECT count(*) FROM agent_audit") }
    }
}
