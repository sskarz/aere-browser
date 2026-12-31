//
//  ExtensionUpdater.swift
//  Aere Browser
//
//  Background & manual auto-updater for installed extensions:
//    • Chrome Web Store: Omaha XML (`response=updatecheck`), parsed with XMLParser (external entities disabled),
//      CRX3 signature verified against the installed `crxID`, SafeZip unpacked, WebKit-validated, and
//      atomically swapped in place at `record.directory` so `webkit-extension://<uuid>` & storage persist.
//    • Firefox Add-ons (AMO): JSON API v5 metadata check, SafeZip `.xpi` unpack, WebKit-validated, and
//      atomically swapped in place.
//

import Foundation

nonisolated enum OmahaUpdateParser {
    struct UpdateCheck: Sendable, Equatable {
        var appID: String?
        var status: String
        var codebase: URL?
        var version: String?
    }

    enum Failure: LocalizedError, Equatable {
        case invalidXML
        case appIDMismatch(expected: String, found: String)
        case invalidCodebase

        var errorDescription: String? {
            switch self {
            case .invalidXML:
                "The update server returned an unreadable XML response."
            case .appIDMismatch(let expected, let found):
                "The update response was for extension \(found), not \(expected)."
            case .invalidCodebase:
                "The update response didn't contain a valid package address."
            }
        }
    }

    static func parse(_ data: Data, expectedAppID: String? = nil) throws -> UpdateCheck? {
        let delegate = ParserDelegate()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.delegate = delegate
        guard parser.parse(), !delegate.failed else {
            throw Failure.invalidXML
        }
        guard !delegate.results.isEmpty else { return nil }
        if let expectedAppID {
            let expectedLower = expectedAppID.lowercased()
            if let matched = delegate.results.first(where: { $0.appID?.lowercased() == expectedLower }) {
                return matched
            }
            if let unattributed = delegate.results.first(where: { $0.appID?.isEmpty ?? true }) {
                return unattributed
            }
            if let first = delegate.results.first, let found = first.appID, !found.isEmpty {
                throw Failure.appIDMismatch(expected: expectedAppID, found: found)
            }
            return nil
        }
        return delegate.results.first
    }

    private final class ParserDelegate: NSObject, XMLParserDelegate {
        private var currentAppID: String?
        var results: [UpdateCheck] = []
        var failed = false

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let name = elementName.lowercased()
            if name == "app" {
                currentAppID = attributeDict["appid"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if name == "updatecheck" {
                let status = (attributeDict["status"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let version = attributeDict["version"]?.trimmingCharacters(in: .whitespacesAndNewlines)
                let codebase = attributeDict["codebase"].flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                results.append(UpdateCheck(appID: currentAppID, status: status, codebase: codebase, version: version))
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            if elementName.lowercased() == "app" {
                currentAppID = nil
            }
        }

        func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String,
                    publicID: String?, systemID: String?) {
            failed = true
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
            failed = true
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, foundUnparsedEntityDeclarationWithName name: String,
                    publicID: String?, systemID: String?, notationName: String?) {
            failed = true
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
            failed = true
        }
    }
}

@MainActor
final class ExtensionUpdater {
    struct UpdateCheckResult: Sendable, Equatable {
        var checkedCount: Int = 0
        var updatedCount: Int = 0
        var failedCount: Int = 0
    }

    struct ProfileCheckOutcome: Sendable, Equatable {
        var result = UpdateCheckResult()
        var firstError: String?
    }

    /// Coordinates in-flight update checks per profile: concurrent requests for the same profile coalesce onto one
    /// task, while a request for a different profile runs its own check and gets its own result. `checkAll` reuses any
    /// profile check already in flight and runs the rest, aggregating counts and the first error.
    @MainActor
    final class ProfileCheckCoordinator {
        private struct ActiveCheck {
            let token: UUID
            let task: Task<ProfileCheckOutcome, Never>
        }

        private var activeProfileChecks: [UUID: ActiveCheck] = [:]
        private var activeAllCheckCount = 0
        private var generation = 0
        private let onCheckingChanged: (@MainActor (Bool) -> Void)?
        private let onBeginOperation: (@MainActor () -> Void)?
        private let onEndOperation: (@MainActor () -> Void)?

        private(set) var isChecking = false

        init(onCheckingChanged: (@MainActor (Bool) -> Void)? = nil,
             onBeginOperation: (@MainActor () -> Void)? = nil,
             onEndOperation: (@MainActor () -> Void)? = nil) {
            self.onCheckingChanged = onCheckingChanged
            self.onBeginOperation = onBeginOperation
            self.onEndOperation = onEndOperation
        }

        func check(profileID: UUID, run: @escaping @MainActor () async -> ProfileCheckOutcome) async -> ProfileCheckOutcome {
            if let existing = activeProfileChecks[profileID] {
                return await existing.task.value
            }
            let token = UUID()
            onBeginOperation?()
            let task = Task<ProfileCheckOutcome, Never> { [weak self] in
                let outcome = await run()
                if let self {
                    if self.activeProfileChecks[profileID]?.token == token {
                        self.activeProfileChecks.removeValue(forKey: profileID)
                    }
                    self.syncCheckingState()
                    self.onEndOperation?()
                }
                return outcome
            }
            activeProfileChecks[profileID] = ActiveCheck(token: token, task: task)
            syncCheckingState()
            return await task.value
        }

        func checkAll(profileIDs: [UUID],
                      run: @escaping @MainActor (UUID) async -> ProfileCheckOutcome,
                      onFinish: (@MainActor (ProfileCheckOutcome) -> Void)? = nil) async -> ProfileCheckOutcome {
            let generation = self.generation
            let begin = onBeginOperation
            let end = onEndOperation
            activeAllCheckCount += 1
            syncCheckingState()
            begin?()
            var total = ProfileCheckOutcome()
            for profileID in profileIDs {
                if Task.isCancelled { break }
                let outcome = await check(profileID: profileID) {
                    await run(profileID)
                }
                total.result.checkedCount += outcome.result.checkedCount
                total.result.updatedCount += outcome.result.updatedCount
                total.result.failedCount += outcome.result.failedCount
                if total.firstError == nil {
                    total.firstError = outcome.firstError
                }
            }
            if self.generation == generation {
                activeAllCheckCount = max(0, activeAllCheckCount - 1)
                // Record the combined outcome and clear `isChecking` before `end()` posts the UI reload notification.
                onFinish?(total)
                syncCheckingState()
            }
            end?()
            return total
        }

        func cancelAll() {
            generation &+= 1
            let tasks = activeProfileChecks.values.map(\.task)
            activeProfileChecks.removeAll()
            activeAllCheckCount = 0
            syncCheckingState()
            for task in tasks { task.cancel() }
        }

        private func syncCheckingState() {
            let next = activeAllCheckCount > 0 || !activeProfileChecks.isEmpty
            guard next != isChecking else { return }
            isChecking = next
            onCheckingChanged?(next)
        }
    }

    static let defaultCheckInterval: TimeInterval = 6 * 60 * 60
    static let initialCheckDelay: TimeInterval = 60

    private weak var manager: ExtensionManager?
    private let isTesting: Bool
    private var schedulerTask: Task<Void, Never>?
    private var checkCoordinator: ProfileCheckCoordinator!

    private(set) var isCheckingForUpdates = false
    private(set) var lastUpdateCheckSummary: String?
    private(set) var lastError: String?

    init(manager: ExtensionManager, isTesting: Bool) {
        self.manager = manager
        self.isTesting = isTesting
        self.checkCoordinator = ProfileCheckCoordinator(
            onCheckingChanged: { [weak self] checking in
                self?.isCheckingForUpdates = checking
            },
            onBeginOperation: { [weak manager] in
                manager?.beginExternalOperation()
            },
            onEndOperation: { [weak manager] in
                manager?.endExternalOperation()
            }
        )
        startSchedulerIfNeeded()
    }

    func shutDown() {
        schedulerTask?.cancel()
        schedulerTask = nil
        checkCoordinator.cancelAll()
        isCheckingForUpdates = false
    }

    private func startSchedulerIfNeeded() {
        guard !isTesting, schedulerTask == nil else { return }
        schedulerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.initialCheckDelay))
            while !Task.isCancelled {
                await self?.checkForUpdatesAll()
                try? await Task.sleep(for: .seconds(Self.defaultCheckInterval))
            }
        }
    }

    @discardableResult
    func checkForUpdates(profileID: UUID) async -> UpdateCheckResult {
        guard let manager else { return UpdateCheckResult() }
        if !checkCoordinator.isChecking { lastError = nil }
        let outcome = await checkCoordinator.check(profileID: profileID) { [weak self, weak manager] in
            guard let self, let manager else { return ProfileCheckOutcome() }
            let outcome = await self.performProfileCheck(profileID: profileID, manager: manager)
            // Record before the coordinator clears checking state and calls `endExternalOperation()` (which posts
            // the UI reload notification), so listeners always see the final summary as soon as the check finishes.
            self.recordOutcome(outcome)
            return outcome
        }
        return outcome.result
    }

    @discardableResult
    func checkForUpdatesAll() async -> UpdateCheckResult {
        guard let manager else { return UpdateCheckResult() }
        if !checkCoordinator.isChecking { lastError = nil }
        var seen = Set<UUID>()
        let profileIDs = (manager.workspace?.extensions.records ?? []).compactMap { record -> UUID? in
            seen.insert(record.profileID).inserted ? record.profileID : nil
        }
        let outcome = await checkCoordinator.checkAll(profileIDs: profileIDs, run: { [weak self, weak manager] profileID in
            guard let self, let manager else { return ProfileCheckOutcome() }
            return await self.performProfileCheck(profileID: profileID, manager: manager)
        }, onFinish: { [weak self] outcome in
            self?.recordOutcome(outcome)
        })
        return outcome.result
    }

    private func recordOutcome(_ outcome: ProfileCheckOutcome) {
        lastError = outcome.firstError
        lastUpdateCheckSummary = Self.formatSummary(outcome.result, error: outcome.firstError)
    }

    private func performProfileCheck(profileID: UUID, manager: ExtensionManager) async -> ProfileCheckOutcome {
        let records = manager.workspace?.extensions.records(for: profileID) ?? []
        var outcome = ProfileCheckOutcome()
        for record in records {
            if Task.isCancelled { break }
            guard Self.isUpdatable(record) else { continue }
            outcome.result.checkedCount += 1
            do {
                if try await checkAndUpgrade(record, via: manager) {
                    outcome.result.updatedCount += 1
                }
            } catch {
                outcome.result.failedCount += 1
                if outcome.firstError == nil {
                    outcome.firstError = "\(record.name): \(error.localizedDescription)"
                }
            }
        }
        return outcome
    }

    /// Which records the store updater may touch. A record's `crxID` is only a store id when the store installed it:
    /// records made by an older build could hold a self-declared Gecko id shaped like a Chrome id (a local folder or
    /// .xpi, no CRX proof), and looking that up in the Web Store would replace the extension with a different item.
    /// A local install is updated only from the update address its own manifest names (https, or loopback under tests).
    static func isUpdatable(_ record: ExtensionRecord) -> Bool {
        guard let id = record.crxID, !id.isEmpty else { return false }
        switch record.sourceStore {
        case "amo":
            return FirefoxAMOStore.isValidSlug(id)
        case "cws":
            return ChromeWebStore.isExtensionID(id)
        default:
            guard ChromeWebStore.isExtensionID(id), let address = record.updateURL,
                  let url = URL(string: address) else { return false }
            return ChromeWebStore.isAllowedDownloadURL(url)
        }
    }

    private static func formatSummary(_ result: UpdateCheckResult, error: String?) -> String {
        if let error, result.updatedCount == 0 {
            return "Update check failed: \(error)"
        }
        if result.checkedCount == 0 {
            return "No store-managed extensions to update."
        }
        if result.updatedCount == 0 {
            return "All extensions are up to date."
        }
        let noun = result.updatedCount == 1 ? "extension" : "extensions"
        if let error {
            return "Updated \(result.updatedCount) \(noun) (some checks failed: \(error))."
        }
        return "Updated \(result.updatedCount) \(noun)."
    }

    private func checkAndUpgrade(_ record: ExtensionRecord, via manager: ExtensionManager) async throws -> Bool {
        if record.sourceStore == "amo" {
            return try await checkAndUpgradeAMO(record, via: manager)
        }
        return try await checkAndUpgradeCWS(record, via: manager)
    }

    private func checkAndUpgradeCWS(_ record: ExtensionRecord, via manager: ExtensionManager) async throws -> Bool {
        guard let crxID = record.crxID, ChromeWebStore.isExtensionID(crxID),
              let checkURL = omahaCheckURL(for: record, crxID: crxID, manager: manager) else {
            return false
        }
        let xmlData = try await ExtensionStoreDownload.fetch(checkURL)
        guard let update = try OmahaUpdateParser.parse(xmlData, expectedAppID: crxID),
              update.status == "ok",
              let remoteVersion = update.version, !remoteVersion.isEmpty,
              Self.isNewerVersion(remoteVersion, than: record.version) else {
            return false
        }
        guard let codebase = update.codebase,
              ChromeWebStore.isAllowedRedirect(to: codebase, from: checkURL) else {
            throw OmahaUpdateParser.Failure.invalidCodebase
        }
        guard manager.workspace?.extensions.record(record.id) != nil else { return false }
        let crxData = try await ExtensionStoreDownload.fetch(codebase)
        return try await manager.applyInPlaceUpgrade(
            recordID: record.id,
            packageData: crxData,
            fileExtension: "crx",
            expectedCRXID: crxID
        )
    }

    private func checkAndUpgradeAMO(_ record: ExtensionRecord, via manager: ExtensionManager) async throws -> Bool {
        guard let slug = record.crxID, FirefoxAMOStore.isValidSlug(slug),
              let template = manager.amoMetadataTemplate,
              let metadataURL = FirefoxAMOStore.metadataURL(for: slug, template: template) else {
            return false
        }
        let metadataData = try await ExtensionStoreDownload.fetch(metadataURL)
        let metadata = try FirefoxAMOStore.parseAddonMetadata(metadataData, relativeTo: metadataURL)
        guard !metadata.version.isEmpty, Self.isNewerVersion(metadata.version, than: record.version) else {
            return false
        }
        guard manager.workspace?.extensions.record(record.id) != nil else { return false }
        let xpiData = try await ExtensionStoreDownload.fetch(metadata.xpiURL,
                                                             allowedHost: FirefoxAMOStore.packageHostFilter(for: metadataURL))
        return try await manager.applyInPlaceUpgrade(
            recordID: record.id,
            packageData: xpiData,
            fileExtension: "xpi",
            expectedCRXID: nil
        )
    }

    func omahaCheckURL(for record: ExtensionRecord, crxID: String, manager: ExtensionManager) -> URL? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let encodedVersion = record.version.addingPercentEncoding(withAllowedCharacters: allowed) ?? record.version
        if let manifestUpdate = record.updateURL, let parsed = URL(string: manifestUpdate),
           ChromeWebStore.isAllowedDownloadURL(parsed) {
            let isLoopback = parsed.host().map(ChromeWebStore.isLoopback) ?? false
            let isDefaultGoogleHost = parsed.host()?.lowercased() == "clients2.google.com"
            let allowManifestURL = isTesting
                ? isLoopback
                : (!isLoopback && !isDefaultGoogleHost && parsed.scheme?.lowercased() == "https")
            if allowManifestURL {
                let base = manifestUpdate.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)
                    ?? manifestUpdate
                let separator = base.contains("?") ? "&" : "?"
                let query = "response=updatecheck&prodversion=\(ChromeWebStore.prodVersion)&acceptformat=crx3&x=id%3D\(crxID)%26v%3D\(encodedVersion)%26uc"
                if let url = URL(string: base + separator + query),
                   ChromeWebStore.isAllowedDownloadURL(url) {
                    return url
                }
            }
        }
        // The Web Store's own address is only a fallback for store installs and for manifests that name the Web Store.
        let namesWebStore = URL(string: record.updateURL ?? "")?.host()?.lowercased() == "clients2.google.com"
        guard record.sourceStore == "cws" || namesWebStore else { return nil }
        guard let template = manager.omahaUpdateTemplate else { return nil }
        let formatted = template
            .replacingOccurrences(of: "%s", with: crxID)
            .replacingOccurrences(of: "%v", with: encodedVersion)
        let finalString: String
        if template.contains("%s") {
            finalString = formatted
        } else {
            let separator = formatted.contains("?") ? "&" : "?"
            finalString = formatted
                + "\(separator)response=updatecheck&prodversion=\(ChromeWebStore.prodVersion)&acceptformat=crx3&x=id%3D\(crxID)%26v%3D\(encodedVersion)%26uc"
        }
        guard let url = URL(string: finalString), ChromeWebStore.isAllowedDownloadURL(url) else { return nil }
        return url
    }

    /// Compares dot-separated version strings (`"1.2.10"` > `"1.2.2"`, `"1.0.0"` == `"1.0"`).
    nonisolated static func isNewerVersion(_ remote: String, than current: String) -> Bool {
        let rParts = parseComponents(remote)
        let cParts = parseComponents(current)
        let count = max(rParts.count, cParts.count)
        guard count > 0 else { return false }
        for index in 0..<count {
            let r = index < rParts.count ? rParts[index] : VersionComponent(number: 0, suffix: "")
            let c = index < cParts.count ? cParts[index] : VersionComponent(number: 0, suffix: "")
            if r.number != c.number {
                return r.number > c.number
            }
            if r.suffix != c.suffix {
                if r.suffix.isEmpty != c.suffix.isEmpty {
                    return r.suffix.isEmpty
                }
                return r.suffix.localizedStandardCompare(c.suffix) == .orderedDescending
            }
        }
        return false
    }

    private nonisolated struct VersionComponent {
        var number: Int
        var suffix: String
    }

    private nonisolated static func parseComponents(_ version: String) -> [VersionComponent] {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return trimmed.split(separator: ".", omittingEmptySubsequences: false).map { segment in
            let str = String(segment)
            let digits = str.prefix(while: { $0.isASCII && $0.isNumber })
            let number = digits.isEmpty ? 0 : (Int(digits) ?? Int.max)
            let suffix = String(str.dropFirst(digits.count))
            return VersionComponent(number: number, suffix: suffix)
        }
    }
}
