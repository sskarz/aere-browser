//
//  CRXVerifier.swift
//  Aere Browser
//
//  (M15b) Checks a .crx before anything in it is unpacked, the way Chromium's crx_verifier does for CRX3:
//
//    "Cr24" · uint32 LE version (3) · uint32 LE header length · CrxFileHeader (protobuf) · zip archive
//
//    CrxFileHeader { repeated AsymmetricKeyProof sha256_with_rsa = 2; repeated AsymmetricKeyProof
//                    sha256_with_ecdsa = 3; bytes signed_header_data = 10000 }   (other fields are skipped)
//    AsymmetricKeyProof { bytes public_key = 1 (DER SubjectPublicKeyInfo); bytes signature = 2 }
//    SignedData { bytes crx_id = 1 }   (signed_header_data; crx_id = first 16 bytes of SHA-256(developer key))
//
//  Every proof signs  "CRX3 SignedData\0" · uint32 LE len(signed_header_data) · signed_header_data · archive
//  (RSASSA-PKCS1-v1_5 / SHA-256, or ECDSA P-256 / SHA-256 with a DER signature). The file is accepted only when
//  it has at least one proof, every proof verifies, and one of them is made with the key whose hash is the
//  crx_id (the developer key) — so the extension id (crx_id as letters a–p) is bound to the archive. CRX2 is
//  refused (Chrome stopped accepting it too). Google's own publisher proof on Web Store files is verified like
//  any other proof, but not required (Aere doesn't pin Google's key).
//
//  Pure data work: `nonisolated`, run in the detached install task, never on the main actor.
//

import CryptoKit
import Foundation
import Security

nonisolated enum CRXVerifier {
    struct Verified: Sendable, Equatable {
        /// The 32-letter extension id (a–p) the developer key gives.
        var extensionID: String
        /// The zip archive after the header.
        var archive: Data
    }

    /// Larger headers are refused before parsing (real ones are a few KB).
    static let maxHeaderLength = 1 << 20
    static let signaturePrefix = Data("CRX3 SignedData".utf8) + Data([0])

    static func verify(_ data: Data, expectedID: String? = nil) throws -> Verified {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, bytes[0] == 0x43, bytes[1] == 0x72, bytes[2] == 0x32, bytes[3] == 0x34 else {
            throw ExtensionPackageError.notCRX
        }
        let version = uint32(bytes, at: 4)
        guard version == 3 else {
            throw version == 2 ? ExtensionPackageError.crx2NotAccepted : ExtensionPackageError.unsupportedCRXVersion(version)
        }
        let headerLength = Int(uint32(bytes, at: 8))
        guard headerLength <= maxHeaderLength, 12 + headerLength + 4 <= bytes.count else {
            throw ExtensionPackageError.truncatedCRX
        }
        let archiveStart = 12 + headerLength
        guard bytes[archiveStart] == 0x50, bytes[archiveStart + 1] == 0x4B, bytes[archiveStart + 2] == 0x03,
              bytes[archiveStart + 3] == 0x04 else {
            throw ExtensionPackageError.truncatedCRX
        }
        let header = try parseHeader(Array(bytes[12..<archiveStart]))
        let archive = data.subdata(in: data.startIndex + archiveStart..<data.endIndex)

        guard !header.rsa.isEmpty || !header.ecdsa.isEmpty else { throw ExtensionPackageError.unsignedCRX }
        guard let signedHeaderData = header.signedHeaderData,
              let crxID = try parseFields(signedHeaderData).first(where: { $0.number == 1 })?.bytes,
              crxID.count == 16 else {
            throw ExtensionPackageError.unsignedCRX
        }
        var message = signaturePrefix
        withUnsafeBytes(of: UInt32(signedHeaderData.count).littleEndian) { message.append(contentsOf: $0) }
        message.append(contentsOf: signedHeaderData)
        message.append(archive)

        var developerKeySigned = false
        for (proof, isRSA) in header.rsa.map({ ($0, true) }) + header.ecdsa.map({ ($0, false) }) {
            let valid = isRSA ? verifyRSA(key: proof.publicKey, signature: proof.signature, message: message)
                : verifyECDSA(key: proof.publicKey, signature: proof.signature, message: message)
            guard valid else { throw ExtensionPackageError.badCRXSignature }
            if Data(SHA256.hash(data: proof.publicKey).prefix(16)) == Data(crxID) { developerKeySigned = true }
        }
        guard developerKeySigned else { throw ExtensionPackageError.unsignedCRX }
        let id = letters(Data(crxID))
        if let expectedID, expectedID != id { throw ExtensionPackageError.crxIDMismatch(expected: expectedID, found: id) }
        return Verified(extensionID: id, archive: archive)
    }

    /// The extension id of a public key (DER SubjectPublicKeyInfo): its SHA-256's first 16 bytes, each nibble
    /// written as a letter a–p.
    static func extensionID(publicKey: Data) -> String {
        letters(Data(SHA256.hash(data: publicKey).prefix(16)))
    }

    static func letters(_ bytes: Data) -> String {
        let alphabet = Array("abcdefghijklmnop")
        return String(bytes.flatMap { [alphabet[Int($0 >> 4)], alphabet[Int($0 & 0x0F)]] })
    }

    // MARK: Protobuf (just enough: varints and length-delimited fields)

    struct Proof { var publicKey: Data; var signature: Data }
    struct Header { var rsa: [Proof] = []; var ecdsa: [Proof] = []; var signedHeaderData: [UInt8]? }
    struct Field { var number: Int; var bytes: [UInt8]? }

    static func parseHeader(_ bytes: [UInt8]) throws -> Header {
        var header = Header()
        for field in try parseFields(bytes) {
            switch field.number {
            case 2, 3:
                guard let body = field.bytes else { throw ExtensionPackageError.malformedCRXHeader }
                let parts = try parseFields(body)
                guard let key = parts.first(where: { $0.number == 1 })?.bytes,
                      let signature = parts.first(where: { $0.number == 2 })?.bytes else {
                    throw ExtensionPackageError.malformedCRXHeader
                }
                let proof = Proof(publicKey: Data(key), signature: Data(signature))
                if field.number == 2 { header.rsa.append(proof) } else { header.ecdsa.append(proof) }
            case 10000:
                header.signedHeaderData = field.bytes
            default:
                continue
            }
        }
        return header
    }

    /// The top-level fields of a message (varints are skipped; their `bytes` is nil). Malformed input throws.
    static func parseFields(_ bytes: [UInt8]) throws -> [Field] {
        var fields: [Field] = []
        var index = 0
        func varint() throws -> UInt64 {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while true {
                guard index < bytes.count, shift < 64 else { throw ExtensionPackageError.malformedCRXHeader }
                let byte = bytes[index]
                index += 1
                value |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
        }
        while index < bytes.count {
            let key = try varint()
            let number = Int(key >> 3)
            switch key & 7 {
            case 0:
                _ = try varint()
                fields.append(Field(number: number, bytes: nil))
            case 1:
                guard index + 8 <= bytes.count else { throw ExtensionPackageError.malformedCRXHeader }
                index += 8
            case 2:
                let length = try varint()
                guard length <= UInt64(bytes.count - index) else { throw ExtensionPackageError.malformedCRXHeader }
                fields.append(Field(number: number, bytes: Array(bytes[index..<index + Int(length)])))
                index += Int(length)
            case 5:
                guard index + 4 <= bytes.count else { throw ExtensionPackageError.malformedCRXHeader }
                index += 4
            default:
                throw ExtensionPackageError.malformedCRXHeader
            }
        }
        return fields
    }

    // MARK: Signatures

    static func verifyECDSA(key: Data, signature: Data, message: Data) -> Bool {
        guard let publicKey = try? P256.Signing.PublicKey(derRepresentation: key),
              let parsed = try? P256.Signing.ECDSASignature(derRepresentation: signature) else { return false }
        return publicKey.isValidSignature(parsed, for: message)
    }

    static func verifyRSA(key: Data, signature: Data, message: Data) -> Bool {
        guard let pkcs1 = rsaPublicKey(fromSPKI: key) else { return false }
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        guard let secKey = SecKeyCreateWithData(pkcs1 as CFData, attributes as CFDictionary, nil) else { return false }
        return SecKeyVerifySignature(secKey, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, signature as CFData, nil)
    }

    /// The PKCS#1 RSAPublicKey inside a DER SubjectPublicKeyInfo whose algorithm is rsaEncryption, else nil.
    static func rsaPublicKey(fromSPKI spki: Data) -> Data? {
        let bytes = [UInt8](spki)
        let rsaEncryption: [UInt8] = [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]
        guard let outer = derElement(bytes, at: 0), outer.tag == 0x30, outer.end == bytes.count,
              let algorithm = derElement(bytes, at: outer.contentStart), algorithm.tag == 0x30,
              algorithm.end - algorithm.contentStart >= rsaEncryption.count,
              Array(bytes[algorithm.contentStart..<algorithm.contentStart + rsaEncryption.count]) == rsaEncryption,
              let bitString = derElement(bytes, at: algorithm.end), bitString.tag == 0x03, bitString.end == outer.end,
              bitString.end > bitString.contentStart, bytes[bitString.contentStart] == 0 else { return nil }
        return Data(bytes[(bitString.contentStart + 1)..<bitString.end])
    }

    /// One DER TLV at `offset`: its tag, where its content starts and where it ends.
    static func derElement(_ bytes: [UInt8], at offset: Int) -> (tag: UInt8, contentStart: Int, end: Int)? {
        guard offset + 2 <= bytes.count else { return nil }
        let tag = bytes[offset]
        var length = Int(bytes[offset + 1])
        var start = offset + 2
        if length & 0x80 != 0 {
            let count = length & 0x7F
            guard (1...4).contains(count), start + count <= bytes.count else { return nil }
            length = bytes[start..<start + count].reduce(0) { $0 << 8 | Int($1) }
            start += count
        }
        guard length >= 0, start + length <= bytes.count else { return nil }
        return (tag, start, start + length)
    }

    private static func uint32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }
}

/// (M15b) Chrome Web Store addresses → extension ids, and the CRX download address for an id.
nonisolated enum ChromeWebStore {
    /// Reported Chrome version for store CRX downloads and Omaha update checks.
    nonisolated(unsafe) static var prodVersion = "136.0.0.0"

    /// The update service's documented "redirect to the CRX" form; `%s` is the extension id.
    static var downloadTemplate: String {
        "https://clients2.google.com/service/update2/crx?response=redirect&prodversion=\(prodVersion)"
            + "&acceptformat=crx3&x=id%3D%s%26uc"
    }

    /// Omaha XML updatecheck URL template (`%s` = extension id, `%v` = installed version).
    static var updateCheckTemplate: String {
        "https://clients2.google.com/service/update2/crx?response=updatecheck&prodversion=\(prodVersion)"
            + "&acceptformat=crx3&x=id%3D%s%26v%3D%v%26uc"
    }

    /// The 32-letter (a–p) id in a store address — chromewebstore.google.com/detail/<name>/<id>,
    /// chrome.google.com/webstore/detail/<name>/<id>, with or without a name, query or fragment — or a bare id.
    static func extensionID(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isExtensionID(trimmed) { return trimmed }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let components = URLComponents(string: candidate), let host = components.host?.lowercased(),
              ["http", "https"].contains(components.scheme?.lowercased() ?? "") else { return nil }
        let parts = components.path.split(separator: "/").map(String.init)
        let isStore: Bool
        switch host {
        case "chromewebstore.google.com": isStore = parts.first == "detail"
        case "chrome.google.com": isStore = parts.count >= 2 && parts[0] == "webstore" && parts[1] == "detail"
        default: isStore = false
        }
        guard isStore else { return nil }
        return parts.last(where: isExtensionID)
    }

    static func isExtensionID(_ text: String) -> Bool {
        text.utf8.count == 32 && text.utf8.allSatisfy { $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "p") }
    }

    /// The download address for `id` from `template` (`%s` = id). Nil unless it is https, or http to a loopback
    /// host (tests' fixture server).
    static func downloadURL(for id: String, template: String) -> URL? {
        guard isExtensionID(id), let url = URL(string: template.replacingOccurrences(of: "%s", with: id)),
              isAllowedDownloadURL(url) else { return nil }
        return url
    }

    /// https, or http to a loopback host.
    static func isAllowedDownloadURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased(), !host.isEmpty else { return false }
        if scheme == "https" { return true }
        return scheme == "http" && isLoopback(host)
    }

    static func isLoopback(_ host: String) -> Bool {
        ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host.lowercased())
    }

    /// (M15b QA) A redirect may go to https, or to loopback http only when the download itself started at loopback
    /// http (the tests' fixture store). The real store must never be able to point Aere at a service on this Mac
    /// (lesson #346).
    static func isAllowedRedirect(to url: URL, from original: URL?) -> Bool {
        guard isAllowedDownloadURL(url) else { return false }
        if url.scheme?.lowercased() == "https" { return true }
        guard let original, original.scheme?.lowercased() == "http", let host = original.host() else { return false }
        return isLoopback(host)
    }
}

/// (M15b) Fetches a store .crx: an ephemeral session with no cookies, cache or credentials, at most `maxBytes`,
/// redirects only to https (or loopback http), HTTP 200 only. Runs on URLSession's own queue; the caller awaits.
nonisolated final class ExtensionStoreDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Failure: LocalizedError, Equatable {
        case http(Int)
        case tooLarge
        case insecureRedirect
        case network(String)

        var errorDescription: String? {
            switch self {
            case .http(let status): "The store answered with HTTP \(status): the extension may not exist or isn't available."
            case .tooLarge: "The extension is larger than \(ExtensionStoreDownload.maxBytes / 1_048_576) MB, so it wasn't downloaded."
            case .insecureRedirect: "The download was redirected to an insecure address, so it was stopped."
            case .network(let reason): "The extension couldn't be downloaded: \(reason)"
            }
        }
    }

    /// At most this many bytes are downloaded (tests lower it; the response is streamed and cut, never buffered first).
    nonisolated(unsafe) static var maxBytes = 64 * 1_048_576
    /// (M15b QA) Seconds a stalled response may stay silent (tests lower it).
    nonisolated(unsafe) static var requestTimeout: TimeInterval = 30
    /// The size cap of this download, fixed when it starts.
    private let cap = ExtensionStoreDownload.maxBytes
    /// Where it started (redirect rule).
    private var originalURL: URL?
    /// (Real-store QA) When set, every redirect must also land on a host this accepts (AMO packages: Mozilla hosts).
    private var allowedHost: (@Sendable (String) -> Bool)?

    private let lock = NSLock()
    private var received = Data()
    private var failure: Failure?
    private var continuation: CheckedContinuation<Data, Error>?

    static func fetch(_ url: URL, allowedHost: (@Sendable (String) -> Bool)? = nil) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = max(120, requestTimeout)
        let download = ExtensionStoreDownload()
        download.originalURL = url
        download.allowedHost = allowedHost
        let session = URLSession(configuration: configuration, delegate: download, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { continuation in
            download.lock.withLock { download.continuation = continuation }
            session.dataTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            lock.withLock { failure = .http(http.statusCode) }
            completionHandler(.cancel)
        } else if response.expectedContentLength > Int64(cap) {
            lock.withLock { failure = .tooLarge }
            completionHandler(.cancel)
        } else {
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let tooLarge = lock.withLock {
            received.append(data)
            if received.count > cap {
                failure = .tooLarge
                received = Data()
            }
            return failure != nil
        }
        if tooLarge { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, ChromeWebStore.isAllowedRedirect(to: url, from: originalURL),
              allowedHost?(url.host() ?? "") ?? true else {
            lock.withLock { failure = .insecureRedirect }
            task.cancel()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (continuation, failure, data) = lock.withLock { () -> (CheckedContinuation<Data, Error>?, Failure?, Data) in
            let pending = self.continuation
            self.continuation = nil
            return (pending, self.failure, received)
        }
        if let failure {
            continuation?.resume(throwing: failure)
        } else if let error {
            continuation?.resume(throwing: Failure.network(error.localizedDescription))
        } else {
            continuation?.resume(returning: data)
        }
    }
}
