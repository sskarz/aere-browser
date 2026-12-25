//
//  FilterListSources.swift
//  Aere Browser
//
//  (2026-12-25) What `FilterListManager` knows without a tab or a window: which filter lists there are, how one is fetched,
//  checked and kept on the disk, and the plan cache. Split off so that the iPhone app uses this file too
//  (docs/features/iphone-browser.md): only Foundation in here, and nothing of the Mac app that isn't linked there.
//

import Foundation

extension FilterListManager {
    nonisolated struct Source: Sendable, Equatable {
        var id: String
        var name: String
        var url: URL
        var updateInterval: TimeInterval?
        var enabledByDefault: Bool
        var isCustom: Bool

        init(id: String? = nil, name: String, url: URL, updateInterval: TimeInterval? = nil,
             enabledByDefault: Bool = true, isCustom: Bool = false) {
            self.id = id ?? url.absoluteString
            self.name = name
            self.url = url
            self.updateInterval = updateInterval
            self.enabledByDefault = enabledByDefault
            self.isCustom = isCustom
        }
    }

    nonisolated static let defaultSources = [
        Source(id: "ublock-filters", name: "uBlock filters",
               url: URL(string: "https://ublockorigin.github.io/uAssetsCDN/filters/filters.min.txt")!),
        Source(id: "ublock-quick-fixes", name: "uBlock Quick Fixes",
               url: URL(string: "https://ublockorigin.github.io/uAssetsCDN/filters/quick-fixes.min.txt")!,
               updateInterval: 24 * 60 * 60),
        Source(id: "easylist", name: "EasyList", url: URL(string: "https://easylist.to/easylist/easylist.txt")!),
        Source(id: "easyprivacy", name: "EasyPrivacy", url: URL(string: "https://easylist.to/easylist/easyprivacy.txt")!),
        Source(id: "peter-lowe", name: "Peter Lowe's List",
               url: URL(string: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=1&mimetype=plaintext")!),
        Source(id: "adguard-base", name: "AdGuard Base",
               url: URL(string: "https://filters.adtidy.org/extension/safari/filters/2_optimized.txt")!,
               enabledByDefault: false),
        Source(id: "fanboy-annoyances", name: "Fanboy Annoyances",
               url: URL(string: "https://secure.fanboy.co.nz/fanboy-annoyance.txt")!, enabledByDefault: false),
    ]
    nonisolated static let defaultUpdateInterval: TimeInterval = 7 * 24 * 60 * 60
    /// Largest list accepted (EasyList is ~1.5 MB).
    nonisolated static let maxBytes = 24 * 1024 * 1024
    nonisolated static let maxLines = 400_000

    /// What's known about one list (persisted in `state.json`).
    nonisolated struct ListState: Codable, Equatable, Sendable {
        var url: String
        var etag: String?
        var lastModified: String?
        /// When the text on disk was downloaded (200).
        var fetchedAt: Date?
        /// When the server was last asked (200 or 304).
        var checkedAt: Date?
        var filters = 0
        var skipped = 0
        var error: String?
    }

    /// The stored text of `sources` converted (off the main actor; lists never downloaded or unreadable are left out).
    nonisolated static func convertStored(_ sources: [Source], states: [String: ListState],
                                          directory: URL) -> [String: FilterListConverter.Output] {
        var outputs: [String: FilterListConverter.Output] = [:]
        for source in sources {
            let key = source.url.absoluteString
            guard states[key]?.fetchedAt != nil,
                  let data = try? Data(contentsOf: textURL(for: source, in: directory)),
                  let text = validatedText(data).text else { continue }
            outputs[key] = FilterListConverter.convert(text, trusted: !source.isCustom)
        }
        return outputs
    }

    // MARK: Plan cache

    /// What survives a launch: shard hashes (the compiled shards live in WebKit's rule store under them) and the advanced
    /// rules, keyed by the lists they were built from.
    nonisolated struct PlanCache: Codable, Sendable {
        var key: String
        var hashes: [String]
        var filters: Int
        var skipped: Int
        var scriptlets: [ScriptletRule]
        var extendedCss: [ExtendedCssRule]
        var documentExceptions: [FilterListConverter.AdvancedExceptionRule]
        var removeParamRules: [RemoveParamRule]
        /// (Page speed) `ShardPlan.siteHidingDomains`: known from the first page after a launch, not only once every list
        /// has been converted again.
        var siteHidingDomains: [String: Set<String>]

        init(key: String, plan: FilterListConverter.ShardPlan) {
            self.key = key
            hashes = plan.hashes
            filters = plan.filters
            skipped = plan.skipped
            scriptlets = plan.scriptlets
            extendedCss = plan.extendedCss
            documentExceptions = plan.documentExceptions
            removeParamRules = plan.removeParamRules
            siteHidingDomains = plan.siteHidingDomains
        }

        /// The plan this cache stands for, without the shards' text (it is in WebKit's store under the hashes).
        var placeholderPlan: FilterListConverter.ShardPlan {
            FilterListConverter.ShardPlan(
                shards: Array(repeating: [], count: hashes.count), hashes: hashes,
                filters: filters, skipped: skipped, scriptlets: scriptlets,
                extendedCss: extendedCss, documentExceptions: documentExceptions,
                removeParamRules: removeParamRules, siteHidingDomains: siteHidingDomains)
        }
    }

    /// Bump when the converter, shard cutting or any rule type changes meaning.
    /// 3: top-level allowance in network shards (#1761); 4: custom lists untrusted; 5: the site-hiding shards' domains.
    nonisolated static let planCacheFormat = 5

    nonisolated static func planCacheURL(in directory: URL) -> URL {
        directory.appendingPathComponent("plan-cache.json", isDirectory: false)
    }

    /// Hash of the active lists' identity (url, download time, size on disk) and the cache format; nil if any list
    /// has no text on disk.
    nonisolated static func planCacheKey(active: [Source], states: [String: ListState], directory: URL,
                                         genericHiding: Bool) -> String? {
        var parts = ["format \(planCacheFormat)", "cap \(FilterListConverter.maxRulesPerShard)/\(FilterListConverter.maxExceptions)",
                     "generic hiding \(genericHiding)"]
        for source in active.sorted(by: { $0.url.absoluteString < $1.url.absoluteString }) {
            let key = source.url.absoluteString
            guard let fetched = states[key]?.fetchedAt,
                  let attributes = try? FileManager.default.attributesOfItem(atPath: textURL(for: source, in: directory).path),
                  let size = attributes[.size] as? NSNumber else { return nil }
            parts.append("\(key) \(fetched.timeIntervalSince1970) \(size)")
        }
        return FilterListConverter.hash(parts.joined(separator: "\n"))
    }

    nonisolated static func readPlanCache(directory: URL, active: [Source], genericHiding: Bool = true) -> PlanCache? {
        guard !active.isEmpty,
              let data = try? Data(contentsOf: planCacheURL(in: directory)),
              let cache = try? JSONDecoder().decode(PlanCache.self, from: data),
              !cache.hashes.isEmpty, isPlausible(cache),
              let key = planCacheKey(active: active, states: readState(in: directory), directory: directory,
                                     genericHiding: genericHiding),
              key == cache.key else { return nil }
        return cache
    }

    /// (Engine audit QA) A cache edited by hand or damaged must not become a plan: shard hashes are the converter's own
    /// 24 hex digits (they name rule lists in WebKit's store), and a scriptlet the catalog doesn't vet is never in a real one.
    nonisolated static func isPlausible(_ cache: PlanCache) -> Bool {
        cache.hashes.count <= 512
            && cache.hashes.allSatisfy { !$0.isEmpty && $0.count <= 64 && $0.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) } }
            && cache.scriptlets.allSatisfy { ScriptletCatalog.vettedNames.contains($0.name) }
            && Set(cache.siteHidingDomains.keys).isSubset(of: cache.hashes)
    }

    /// Same hashes, filters and advanced rules (the shard text is implied by the hashes).
    nonisolated static func sameRules(_ a: FilterListConverter.ShardPlan, _ b: FilterListConverter.ShardPlan) -> Bool {
        a.hashes == b.hashes && a.filters == b.filters && a.skipped == b.skipped && a.scriptlets == b.scriptlets
            && a.extendedCss == b.extendedCss && a.documentExceptions == b.documentExceptions
            && a.removeParamRules == b.removeParamRules
    }

    // MARK: Files (nonisolated)

    nonisolated static func textURL(for source: Source, in directory: URL) -> URL {
        directory.appendingPathComponent(FilterListConverter.hash(source.url.absoluteString) + ".txt", isDirectory: false)
    }

    nonisolated static func pruneRemovedFiles(in directory: URL, keepingFilenames keep: Set<String>,
                                              states: [String: ListState]) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return }
        if let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for entry in entries where entry.pathExtension == "txt" && !keep.contains(entry.lastPathComponent) {
                try? fm.removeItem(at: entry)
            }
        }
        writeState(states, in: directory)
    }

    nonisolated static func readState(in directory: URL) -> [String: ListState] {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("state.json")),
              let states = try? JSONDecoder().decode([String: ListState].self, from: data) else { return [:] }
        return states
    }

    nonisolated static func writeState(_ states: [String: ListState], in directory: URL) {
        guard let data = try? JSONEncoder().encode(states) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appendingPathComponent("state.json"), options: .atomic)
    }

    /// Downloaded bytes as list text: UTF-8, no NULs, a bounded number of lines.
    nonisolated static func validatedText(_ data: Data) -> (text: String?, error: String?) {
        guard !data.isEmpty, data.count <= maxBytes else { return (nil, "too large") }
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { return (nil, "not text") }
        var lines = 0
        for byte in data where byte == 0x0A {
            lines += 1
            if lines > maxLines { return (nil, "too many lines") }
        }
        return (text, nil)
    }

    // MARK: Network (nonisolated)

    nonisolated enum FetchResult: Sendable {
        case success(Data, etag: String?, lastModified: String?)
        case notModified
        case failure(String)
    }

    nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.statelessEphemeral()
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        return URLSession(configuration: configuration)
    }()

    /// Allows `https://` everywhere and `http://` only for loopback hosts when `allowLoopbackHTTP` is true.
    /// Rejects embedded credentials unconditionally.
    nonisolated static func isAllowedURL(_ url: URL, allowLoopbackHTTP: Bool = AereLaunchOptions.current.isXCTestHost) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil, url.user == nil, url.password == nil,
              let scheme = components.scheme?.lowercased(), let host = components.host, !host.isEmpty else {
            return false
        }
        if scheme == "https" { return true }
        guard allowLoopbackHTTP, scheme == "http" else { return false }
        return ContentBlockingSettings.isLoopbackHost(host)
    }

    /// GET with conditional headers; the body is cut off past `maxBytes`. HTTPS (or loopback HTTP under tests) only, also after redirects.
    nonisolated static func fetch(_ url: URL, etag: String?, lastModified: String?,
                                  allowLoopbackHTTP: Bool = AereLaunchOptions.current.isXCTestHost) async -> FetchResult {
        guard isAllowedURL(url, allowLoopbackHTTP: allowLoopbackHTTP) else { return .failure("refused") }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue("text/plain", forHTTPHeaderField: "Accept")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let lastModified { request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }
        let fetcher = CappedFetcher(limit: maxBytes, allowLoopbackHTTP: allowLoopbackHTTP)
        return await fetcher.run(request, session: session)
    }
}

/// One capped GET through a data delegate (the body is dropped as soon as it passes `limit`).
nonisolated final class CappedFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit: Int
    private let allowLoopbackHTTP: Bool
    private let lock = NSLock()
    private var data = Data()
    private var response: HTTPURLResponse?
    private var failure: String?
    private var continuation: CheckedContinuation<FilterListManager.FetchResult, Never>?
    private var dataTask: URLSessionDataTask?
    private var cancelled = false

    init(limit: Int, allowLoopbackHTTP: Bool = AereLaunchOptions.current.isXCTestHost) {
        self.limit = limit
        self.allowLoopbackHTTP = allowLoopbackHTTP
    }

    func cancel() {
        let task = lock.withLock { () -> URLSessionDataTask? in
            cancelled = true
            return dataTask
        }
        task?.cancel()
    }

    func run(_ request: URLRequest, session: URLSession) async -> FilterListManager.FetchResult {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let taskToStart = lock.withLock { () -> URLSessionDataTask? in
                    if cancelled {
                        continuation.resume(returning: .failure("cancelled"))
                        return nil
                    }
                    self.continuation = continuation
                    let task = session.dataTask(with: request)
                    task.delegate = self
                    self.dataTask = task
                    return task
                }
                taskToStart?.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let target = request.url,
              FilterListManager.isAllowedURL(target, allowLoopbackHTTP: allowLoopbackHTTP) else {
            lock.withLock { failure = "refused" }
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse,
              let url = http.url,
              FilterListManager.isAllowedURL(url, allowLoopbackHTTP: allowLoopbackHTTP) else {
            lock.withLock { failure = "refused" }
            return completionHandler(.cancel)
        }
        if http.expectedContentLength > Int64(limit) {
            lock.withLock { failure = "too large" }
            return completionHandler(.cancel)
        }
        lock.withLock { self.response = http }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let over = lock.withLock { () -> Bool in
            data.append(chunk)
            if data.count > limit {
                failure = "too large"
                data = Data()
                return true
            }
            return false
        }
        if over { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result: FilterListManager.FetchResult = lock.withLock {
            if let failure { return .failure(failure) }
            guard error == nil, let response else { return .failure("network error") }
            switch response.statusCode {
            case 304: return .notModified
            case 200..<300:
                return .success(data, etag: response.value(forHTTPHeaderField: "ETag"),
                                lastModified: response.value(forHTTPHeaderField: "Last-Modified"))
            default: return .failure("HTTP \(response.statusCode)")
            }
        }
        let continuation = lock.withLock { () -> CheckedContinuation<FilterListManager.FetchResult, Never>? in
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(returning: result)
    }
}
