//
//  AddressManager.swift
//  Aere Browser
//
//  (M12f) Address autofill: save, suggest, fill, manage. One `AddressManager` per session (AereAppController),
//  reached by tabs through the engine, shared by every window, Peek and Little Arc.
//
//  • Saving: AerePageScript (AddressPageScript, "aere" world, main frame only) reports a submitted form with an
//    address. The manager checks the setting, incognito and the origin, builds the address (a name, a street and a
//    city or postal code are required), compares it with the profile's saved ones (same name + same first street
//    line = the same address) and puts an `AddressSaveOffer` on the tab: Save (new) or Update (it adds or changes
//    something), else nothing ("already saved"). The offer belongs to the tab, so it survives the navigation after
//    the submit.
//  • Filling: a focused address field gets `AddressSuggestions` (≤ 6 addresses that have a value for that field),
//    shown under it by the tab's pane. Nothing reaches the page until one is chosen; the script then fills the
//    field's group.
//  • Storage: SQLite (`addresses`, schema v13) through AereStore, mirrored in memory per profile. Never in
//    incognito; Clear Browsing Data doesn't touch them; a deleted profile's addresses go with it.
//

import AppKit
import Foundation
import WebKit

/// "Save address?" / "Update address?" on a tab. Prints no personal data.
@MainActor
final class AddressSaveOffer: Identifiable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    enum Kind: String { case save, update }
    enum Answer: String { case save, notNow, dismissed }

    let id = UUID()
    let kind: Kind
    let origin: String
    let profileID: UUID
    /// What is saved on Save / Update (for an update: the saved address with the new values written over it).
    let address: SavedAddress
    private var handler: ((AddressSaveOffer, Answer) -> Void)?

    fileprivate init(kind: Kind, origin: String, address: SavedAddress, handler: @escaping (AddressSaveOffer, Answer) -> Void) {
        self.kind = kind
        self.origin = origin
        self.profileID = address.profileID
        self.address = address
        self.handler = handler
    }

    var title: String { kind == .save ? "Save this address?" : "Update this address?" }
    /// What the banner says: the address the user just typed into this page, and where Aere keeps it.
    var message: String {
        let what = [address.title, address.summary].filter { !$0.isEmpty }.joined(separator: " — ")
        return kind == .save
            ? "\(what). Aere can fill it into forms for you. It stays on this Mac, in this profile."
            : "\(what). It differs from the address Aere saved with this name and street."
    }

    func respond(_ answer: Answer) {
        guard let handler else { return }
        self.handler = nil
        handler(self, answer)
    }

    var description: String { "AddressSaveOffer(\(kind.rawValue), \(origin), address: <redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror {
        Mirror(self, children: ["kind": kind, "origin": origin, "address": "<redacted>"], displayStyle: .class)
    }
}

/// The addresses offered for a focused address field (`TabWebState.addressSuggestions`).
nonisolated struct AddressSuggestions: Equatable, Sendable, CustomStringConvertible {
    var origin: String
    var field: AddressFieldKind
    var addresses: [SavedAddress]
    /// The field's box in CSS pixels of the page's viewport.
    var fieldRect: CGRect
    var focusSequence: Int
    /// (M12f QA, #174) The page script's name for the document the field is in; a choice fills only that document.
    var documentID: String = ""

    /// (#174) Both describe the same focused field of the same document (the card may move, not change owner).
    func isSameFocus(as other: AddressSuggestions) -> Bool {
        origin == other.origin && documentID == other.documentID && focusSequence == other.focusSequence
    }

    var description: String { "AddressSuggestions(\(field.rawValue), \(addresses.count) addresses)" }
}

@MainActor
final class AddressManager {
    static let didChangeNotification = Notification.Name("AereAddressesDidChange")
    static let maxSuggestions = 6

    private let store: AereStore?
    /// Saved addresses by profile, in the order they were added.
    private var addressesByProfile: [UUID: [SavedAddress]] = [:]

    /// What happened, in order (tests wait on it). Never holds an address value.
    private(set) var events: [String] = []
    private(set) var lastFillResult: String?
    private(set) var fillCount = 0

    init(store: AereStore?, addresses: [SavedAddress]) {
        self.store = store
        for address in addresses { addressesByProfile[address.profileID, default: []].append(address) }
    }

    /// "Offer to save and fill addresses" (Settings). Off: no suggestions, no save prompts; the card still works.
    var isEnabled: Bool { AereSettings.shared.offersAddresses }

    private func record(_ event: String) {
        events.append(event)
        if events.count > 200 { events.removeFirst(events.count - 200) }
    }

    private func notifyChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    // MARK: Saved addresses

    /// The profile's addresses, most recently used (or changed) first.
    func addresses(profileID: UUID) -> [SavedAddress] {
        (addressesByProfile[profileID] ?? []).sorted {
            ($0.lastUsed ?? $0.modified, $0.created) > ($1.lastUsed ?? $1.modified, $1.created)
        }
    }

    func address(id: UUID, profileID: UUID) -> SavedAddress? {
        addressesByProfile[profileID]?.first { $0.id == id }
    }

    /// Adds `address`, or replaces the saved one with its id. Every value is cleaned; an empty address is refused.
    @discardableResult
    func save(_ address: SavedAddress) -> SavedAddress? {
        var cleaned = address
        for part in AddressPart.allCases {
            // (M12f QA, #173) A value over the limit is cut and then cleaned, never kept raw.
            let raw = address[part]
            let limit = part == .email ? AddressPolicy.maxEmailLength : AddressPolicy.maxValueLength
            cleaned[part] = AddressPolicy.clean(raw, part: part) ?? AddressPolicy.clean(String(raw.prefix(limit)), part: part) ?? ""
        }
        guard !cleaned.isEmpty else { return nil }
        // (M12f QA, #175) Never card data: an address holding a card number is refused.
        guard !AddressPolicy.holdsCardNumber(cleaned) else {
            record("refused card number")
            return nil
        }
        var list = addressesByProfile[cleaned.profileID] ?? []
        if let index = list.firstIndex(where: { $0.id == cleaned.id }) {
            cleaned.created = list[index].created
            cleaned.modified = Date()
            list[index] = cleaned
            record("updated")
        } else {
            list.append(cleaned)
            record("added")
        }
        addressesByProfile[cleaned.profileID] = list
        store?.upsertAddress(cleaned)
        notifyChange()
        return cleaned
    }

    func delete(id: UUID, profileID: UUID) {
        guard addressesByProfile[profileID]?.contains(where: { $0.id == id }) == true else { return }
        addressesByProfile[profileID]?.removeAll { $0.id == id }
        store?.deleteAddress(id)
        record("deleted")
        notifyChange()
    }

    /// Undo of `delete`: the very same address (id, dates, so its place in the list too). Nothing when it is there already.
    func putBack(_ address: SavedAddress) {
        guard self.address(id: address.id, profileID: address.profileID) == nil else { return }
        addressesByProfile[address.profileID, default: []].append(address)
        store?.upsertAddress(address)
        record("put back")
        notifyChange()
    }

    private func markUsed(_ id: UUID, profileID: UUID) {
        guard var list = addressesByProfile[profileID], let index = list.firstIndex(where: { $0.id == id }) else { return }
        list[index].lastUsed = Date()
        addressesByProfile[profileID] = list
        store?.upsertAddress(list[index])
    }

    /// A profile was deleted: its addresses go (the store cascades its rows).
    func profileWasDeleted(_ profileID: UUID) {
        addressesByProfile[profileID] = nil
        record("profile deleted")
        notifyChange()
    }

    // MARK: Saving from a page

    /// The page script saw a form with an address submitted in `tab`'s main frame (`origin` from WebKit's frame
    /// info). `fields` are untrusted page values, already bounded by the tab.
    func tab(_ tab: WebKitTab, didSubmitAddress fields: [AddressFieldKind: String], optOut: Bool, origin: String) {
        guard isEnabled else { return record("refused off") }
        guard !tab.profile.isIncognito else { return record("refused incognito") }
        guard !tab.isAgentControlled else { return record("refused agent tab") }  // (M18) no autofill in agent tabs
        guard AddressPolicy.allows(origin: origin) else { return record("refused origin") }
        guard !optOut else { return record("refused autocomplete-off") }
        let profileID = tab.profile.id
        guard let submitted = AddressPolicy.address(fromSubmitted: fields, profileID: profileID) else {
            return record("refused incomplete")
        }
        let kind: AddressSaveOffer.Kind
        let address: SavedAddress
        if let saved = AddressPolicy.match(submitted, in: addresses(profileID: profileID)) {
            guard let merged = AddressPolicy.merged(saved, with: submitted) else {
                markUsed(saved.id, profileID: profileID)
                return record("already saved")
            }
            kind = .update
            address = merged
        } else {
            kind = .save
            address = submitted
        }
        if let current = tab.state.addressOffer, current.kind == kind, current.address.parts == address.parts { return }
        let offer = AddressSaveOffer(kind: kind, origin: origin, address: address) { [weak self, weak tab] offer, answer in
            self?.answer(offer, answer, in: tab)
        }
        tab.state.addressOffer?.respond(.dismissed)
        tab.state.addressOffer = offer
        record("offered \(kind.rawValue)")
    }

    private func answer(_ offer: AddressSaveOffer, _ answer: AddressSaveOffer.Answer, in tab: WebKitTab?) {
        if let tab, tab.state.addressOffer === offer { tab.state.addressOffer = nil }
        switch answer {
        case .save:
            var address = offer.address
            address.lastUsed = Date()
            if offer.kind == .update, self.address(id: address.id, profileID: address.profileID) == nil {
                // Deleted meanwhile: saved as a new address.
                address.id = UUID()
                address.created = Date()
            }
            save(address)
            record(offer.kind == .save ? "saved" : "updated from page")
        case .notNow:
            record("not now")
        case .dismissed:
            record("dismissed")
        }
    }

    // MARK: Filling

    /// An address field of `kind` got focus in `tab`'s main frame. Shows the profile's addresses that have a value
    /// for it — never in incognito, never when the setting is off, never for a page without keyboard focus.
    func tab(_ tab: WebKitTab, didFocusAddressField kind: AddressFieldKind, at rect: CGRect, origin: String, sequence: Int,
             document: String) {
        guard isEnabled, !tab.profile.isIncognito, !tab.isAgentControlled, AddressPolicy.allows(origin: origin),
              PasswordPolicy.origin(of: tab.webView?.url) == origin, PasswordManager.pageHasKeyboardFocus(tab) else {
            tab.state.addressSuggestions = nil
            return
        }
        let offered = addresses(profileID: tab.profile.id).filter { $0.hasValue(for: kind) }
            .prefix(Self.maxSuggestions)
        guard !offered.isEmpty else {
            tab.state.addressSuggestions = nil
            return
        }
        tab.state.addressSuggestions = AddressSuggestions(origin: origin, field: kind, addresses: Array(offered),
                                                          fieldRect: rect, focusSequence: sequence, documentID: document)
        record("suggested \(offered.count)")
    }

    /// Fills `address` into the focused field's group of `tab`: a suggestion of `suggestions` (the card the user
    /// chose from) was chosen. The origin is checked here and again by the page script, which also fills only the
    /// document and the focused field the card was made for (#174).
    func fill(_ address: SavedAddress, for suggestions: AddressSuggestions, in tab: WebKitTab) {
        tab.state.addressSuggestions = nil
        let origin = suggestions.origin
        guard isEnabled, !tab.profile.isIncognito, !tab.isAgentControlled, address.profileID == tab.profile.id,
              PasswordPolicy.origin(of: tab.webView?.url) == origin else {
            record("fill refused")
            return
        }
        let id = address.id, profileID = address.profileID
        tab.callInAereWorld("return window.__aereAddresses ? window.__aereAddresses.fill(values, origin, seq, doc) : 'no-script';",
                            arguments: ["values": AddressPolicy.fillValues(for: address), "origin": origin,
                                        "seq": suggestions.focusSequence, "doc": suggestions.documentID]) { [weak self] value in
            guard let self else { return }
            let result = value as? String ?? "failed"
            self.lastFillResult = result
            self.fillCount += 1
            self.record("filled \(result)")
            if !["failed", "no-script", "no-field", "hidden-field", "origin-mismatch", "stale-document", "stale-field",
                 "nothing"].contains(result) {
                self.markUsed(id, profileID: profileID)
            }
        }
    }
}
