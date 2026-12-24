//
//  SyncTransport.swift
//  Aere Browser
//
//  (Sync) The part that carries records to iCloud and back, behind a small protocol: CloudKit in the app
//  (`CloudKitSyncTransport`), a pretend iCloud in tests and play-tests (`PracticeSyncTransport`). Everything that decides what
//  a change means is on this side of it, in `SyncCenter` and `SyncLedger`.
//

import Foundation

/// A record as iCloud has it.
nonisolated struct SyncCloudRecord: Sendable {
    var name: String
    /// Nil: it can't be read.
    var payload: SyncPayload?
    /// CloudKit's own fields, to send a change of it later.
    var server: Data?
}

/// Why sync waits. The words the person reads are in `SyncText`.
nonisolated enum SyncProblem: Equatable, Sendable {
    case offline
    case storageFull
    case signedOut
    /// iCloud is off for Aere, or this Mac isn't allowed to use it.
    case notAllowed
    case otherAccount
    case failed(String)
}

nonisolated enum SyncCloudGone: Sendable {
    /// Someone deleted the copy, here or in the Mac's iCloud settings: it isn't wanted any more.
    case deleted
    /// The person reset their encrypted iCloud data. What the Macs have goes there again.
    case reset
}

@MainActor
protocol SyncTransport: AnyObject {
    var owner: (any SyncTransportOwner)? { get set }
    /// Who is signed in, as an id that means nothing elsewhere.
    func account() async -> Result<String, SyncAccountError>
    /// Everything in iCloud, without starting anything. Empty when Aere never put anything there.
    func everything() async throws -> [SyncCloudRecord]
    /// Begins to listen and to send, from where `state` left off (nil: from the start), as long as `account` is signed in.
    func start(state: Data?, account: String)
    func stop()
    /// Something waits to be sent (`SyncTransportOwner.recordsToSend`).
    func changesAreWaiting()
    /// Asks and sends now instead of when macOS finds it convenient.
    func syncNow() async
    /// Deletes Aere's copy in iCloud, for every Mac.
    func deleteEverything() async throws
}

nonisolated struct SyncAccountError: Error { var problem: SyncProblem }

@MainActor
protocol SyncTransportOwner: AnyObject {
    /// The next batch is about to be put together.
    func transportWillSend()
    /// What waits, in the order it should go. When `SyncTurn`'s record is in a batch, iCloud takes all of the batch or nothing.
    func recordsToSend() -> [SyncCloudRecord]
    func transportReceived(_ records: [SyncCloudRecord])
    /// Everything there was has been received.
    func transportIsUpToDate()
    func transportSaved(_ records: [SyncCloudRecord])
    /// iCloud has a newer version of these.
    func transportFoundNewer(_ records: [SyncCloudRecord])
    /// iCloud doesn't have these any more.
    func transportMissing(_ names: [String])
    /// What is in iCloud as far as this Mac knows.
    var savedNames: Set<String> { get }
    /// The record that puts this Mac on the list of Macs.
    var macRecord: String { get }
    /// To keep with the records received so far, for the next `start`.
    func transportState(_ state: Data)
    func transportProblem(_ problem: SyncProblem?)
    /// Someone signed in or out, or it isn't sure who is there. Nothing more may come or go until the owner starts it again.
    func transportAccountChanged()
    func transportCloudIsGone(_ how: SyncCloudGone)
}

extension SyncTransportOwner {
    /// An iPhone never takes a turn: it joins only what a Mac has put there.
    func transportWillSend() {}

    /// All of iCloud was read and there are only `names`, but before that this Mac took `saved` for saved: the copy was deleted
    /// and another Mac made a new one. Its records can be the same things under other names, so this Mac has to join it
    /// (`SyncJoin`) and not go on.
    func isAnotherCopy(_ names: Set<String>, saved: Set<String>) -> Bool {
        saved.contains(macRecord) ? !names.contains(macRecord) : !saved.isEmpty && saved.isDisjoint(with: names)
    }
}
