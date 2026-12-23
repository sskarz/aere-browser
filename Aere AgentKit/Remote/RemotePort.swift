//
//  RemotePort.swift
//  AereAgentKit
//
//  (Your Machines, step 4, 2026-12-23) A site that runs on another Mac ("localhost:3000" there), opened on this one: the bytes
//  between the page here and the server there travel as lines beside the chats, so nothing is opened to the network and only a
//  device that was allowed gets any. One `stream` is one connection of the page's.
//

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

/// What either side says about one stream.
nonisolated public enum RemotePortMessage: Codable, Equatable, Sendable {
    /// Only from the client, first: connect to this port of the host's own loopback address.
    case open(port: Int)
    case bytes(Data)
    /// This many of the bytes it was sent are through, so as many more may come.
    case took(Int)
    /// Nothing more comes from this side. `problem`: the stream broke, and nothing more is taken either.
    case shut(problem: RemotePortProblem?)
}

nonisolated public enum RemotePortProblem: String, Codable, Equatable, Sendable {
    /// No server answers on that port.
    case nothingThere
    /// Not a port that is opened for other Macs, or too many at once.
    case refused
    case lost

    /// One a newer Aere may say.
    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .lost
    }
}

nonisolated public enum RemotePort {
    /// The ports below are the system's own (SSH, file sharing, printers).
    public static let allowed = 1_024...65_535
    /// Where Aere puts the sites of other Macs on this one (`RemotePages`).
    public static let pages = 43_000...43_999

    /// Whether a device may be let to this port. Not to the sites of a third Mac, which said yes to this one only.
    public static func isOpenToOthers(_ port: Int) -> Bool { allowed.contains(port) && !pages.contains(port) }

    /// Connections one device may have open together. A page uses six per server.
    public static let maxStreams = 96
    /// What travels in one line, and how much of a stream may be under way: a big file neither holds up the chats nor piles
    /// up where its reader is slow.
    public static let maxPiece = 64 * 1_024
    public static let window = 512 * 1_024
    /// For all streams of a connection together, so a chat's next words don't wait behind many files.
    public static let lineWindow = 1_024 * 1_024

    /// The port of an address that means "the Mac this was written on", as agents and dev servers print them. Nil: any other
    /// address.
    public static func local(_ url: URL) -> Int? {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              var host = url.host(percentEncoded: false)?.lowercased() else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.hasSuffix(".") { host.removeLast() }
        guard ["localhost", "127.0.0.1", "::1", "0.0.0.0", "::"].contains(host) else { return nil }
        return url.port ?? (scheme == "https" ? 443 : 80)
    }

    /// Whether `url` leads to the Mac that opens it by any spelling: "127.1", "2130706433", "app.localhost".
    public static func isLoopback(_ url: URL) -> Bool {
        guard let host = host(of: url) else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") { return true }
        guard let bytes = address(host) else { return false }
        if bytes.count == 4 { return bytes[0] == 127 || bytes[0] == 0 }
        return bytes[..<15].allSatisfy { $0 == 0 } && bytes[15] <= 1
    }

    /// Whether `url` leads to something in the network this Mac is in (a router, a printer, a Mac of the same Tailscale), as far
    /// as its spelling says.
    public static func isNearby(_ url: URL) -> Bool {
        guard let host = host(of: url) else { return false }
        guard let bytes = address(host) else { return host.hasSuffix(".local") || !host.contains(".") }
        if bytes.count == 4 {
            return switch (bytes[0], bytes[1]) {
            case (10, _), (192, 168), (169, 254), (172, 16...31), (100, 64...127): true
            default: false
            }
        }
        return bytes[0] & 0xfe == 0xfc || (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80)
    }

    private static func host(of url: URL) -> String? {
        guard var host = url.host(percentEncoded: false)?.lowercased() else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty ? nil : host
    }

    /// The four or sixteen bytes of an address in any spelling; an IPv4 address written as IPv6 has four. Nil: a name.
    private static func address(_ host: String) -> [UInt8]? {
        var four = in_addr(), six = in6_addr()
        if inet_aton(host, &four) != 0 { return withUnsafeBytes(of: &four) { Array($0) } }
        // "fe80::1%en0": the part after the sign only says by which way.
        guard inet_pton(AF_INET6, host.split(separator: "%").first.map(String.init) ?? host, &six) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: &six) { Array($0) }
        return bytes[..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xff && bytes[11] == 0xff ? Array(bytes[12...]) : bytes
    }

    /// `url` with this Mac's `port` in the place of the other one's. The name becomes "localhost", which servers for
    /// development take from any port.
    public static func moved(_ url: URL, to port: Int) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        parts.host = "localhost"
        parts.port = port
        parts.user = nil
        parts.password = nil
        return parts.url
    }
}

/// How much of what one side sent is still under way.
nonisolated public struct RemotePortFlow: Equatable, Sendable {
    public private(set) var underWay = 0
    public init() {}

    public var hasRoom: Bool { underWay < RemotePort.window }
    public mutating func sent(_ count: Int) { underWay += count }
    /// A count the other side can't have taken changes nothing for the worse.
    public mutating func took(_ count: Int) { underWay = max(0, underWay - max(0, count)) }
}
