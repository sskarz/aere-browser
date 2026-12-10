import Foundation
import Network
import os

final class LocalHTTPFixtureServer: @unchecked Sendable {
    nonisolated enum Origin: String, Sendable {
        case primary
        case secondary
    }

    nonisolated struct RecordedRequest: Sendable {
        let origin: Origin
        let method: String
        let path: String
        let query: String
        let headers: [String: String]
        let body: Data
        let timestamp: Date
    }

    nonisolated struct HTTPResponse: Sendable {
        let statusCode: Int
        let statusText: String
        let contentType: String
        let headers: [String: String]
        let body: Data

        nonisolated init(
            statusCode: Int = 200,
            statusText: String = "OK",
            contentType: String = "text/html; charset=utf-8",
            headers: [String: String] = [:],
            body: Data
        ) {
            self.statusCode = statusCode
            self.statusText = statusText
            self.contentType = contentType
            self.headers = headers
            self.body = body
        }

        nonisolated static func html(_ html: String, statusCode: Int = 200, statusText: String = "OK", headers: [String: String] = [:]) -> HTTPResponse {
            HTTPResponse(
                statusCode: statusCode,
                statusText: statusText,
                contentType: "text/html; charset=utf-8",
                headers: headers,
                body: Data(html.utf8)
            )
        }
    }

    private struct State: @unchecked Sendable {
        var primaryListener: NWListener?
        var secondaryListener: NWListener?
        var primaryPort: UInt16?
        var secondaryPort: UInt16?
        var requests: [RecordedRequest] = []
    }

    enum ServerError: Error {
        case failedToBind(String)
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "com.sanskarthapa.AereBrowserUITests.LocalHTTPFixtureServer", qos: .userInitiated)

    nonisolated init() {}

    nonisolated var primaryBaseURL: URL {
        let port = state.withLock { $0.primaryPort } ?? 0
        return URL(string: "http://127.0.0.1:\(port)")!
    }

    nonisolated var secondaryBaseURL: URL {
        let port = state.withLock { $0.secondaryPort } ?? 0
        return URL(string: "http://localhost:\(port)")!
    }

    private enum LoopbackAddressFamily {
        case ipv4
        case ipv6
    }

    nonisolated func start() throws {
        let primary = try startListener(origin: .primary, addressFamily: .ipv4)
        let secondary = try startListener(origin: .secondary, addressFamily: .ipv6)
        state.withLock {
            $0.primaryListener = primary.listener
            $0.primaryPort = primary.port
            $0.secondaryListener = secondary.listener
            $0.secondaryPort = secondary.port
        }
    }

    nonisolated func stop() {
        let (primary, secondary) = state.withLock { state -> (NWListener?, NWListener?) in
            let p = state.primaryListener
            let s = state.secondaryListener
            state.primaryListener = nil
            state.secondaryListener = nil
            state.primaryPort = nil
            state.secondaryPort = nil
            return (p, s)
        }
        primary?.cancel()
        secondary?.cancel()
    }

    private nonisolated func startListener(origin: Origin, addressFamily: LoopbackAddressFamily) throws -> (listener: NWListener, port: UInt16) {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        switch addressFamily {
        case .ipv4:
            parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        case .ipv6:
            parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv6(.loopback), port: .any)
        }

        let listener = try NWListener(using: parameters, on: .any)
        let readySemaphore = DispatchSemaphore(value: 0)
        let startupLock = OSAllocatedUnfairLock<(port: UInt16?, error: Error?)>(initialState: (nil, nil))

        listener.stateUpdateHandler = { newState in
            switch newState {
            case .ready:
                let port = listener.port?.rawValue
                startupLock.withLock { $0.port = port }
                readySemaphore.signal()
            case .failed(let error):
                startupLock.withLock { $0.error = error }
                readySemaphore.signal()
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection, origin: origin)
        }

        listener.start(queue: queue)
        guard readySemaphore.wait(timeout: .now() + 5.0) == .success else {
            listener.cancel()
            throw ServerError.failedToBind("Timed out starting \(origin.rawValue) listener")
        }

        let outcome = startupLock.withLock { $0 }
        if let error = outcome.error {
            listener.cancel()
            throw error
        }
        guard let port = outcome.port, port > 0 else {
            listener.cancel()
            throw ServerError.failedToBind("Bound port was 0 for \(origin.rawValue)")
        }
        return (listener, port)
    }

    private nonisolated func handleConnection(_ connection: NWConnection, origin: Origin) {
        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data(), origin: origin)
    }

    private nonisolated func receiveHTTPRequest(on connection: NWConnection, buffer: Data, origin: Origin) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data {
                accumulated.append(data)
            }

            let headerDelimiter = Data("\r\n\r\n".utf8)
            if let range = accumulated.range(of: headerDelimiter) {
                let headerData = accumulated[accumulated.startIndex..<range.lowerBound]
                let requestText = String(decoding: headerData, as: UTF8.self)
                let headerInfo = self.parseRequestHeaders(headerText: requestText)
                let contentLength = max(0, Int(headerInfo.headers["content-length"] ?? "0") ?? 0)
                let headerEndOffset = accumulated.distance(from: accumulated.startIndex, to: range.upperBound)
                let expectedTotalLength = headerEndOffset + contentLength

                if accumulated.count >= expectedTotalLength {
                    let bodyStart = accumulated.index(accumulated.startIndex, offsetBy: headerEndOffset)
                    let bodyEnd = accumulated.index(accumulated.startIndex, offsetBy: expectedTotalLength)
                    let bodyData = Data(accumulated[bodyStart..<bodyEnd])
                    let request = RecordedRequest(
                        origin: origin,
                        method: headerInfo.method,
                        path: headerInfo.path,
                        query: headerInfo.query,
                        headers: headerInfo.headers,
                        body: bodyData,
                        timestamp: Date()
                    )
                    self.state.withLock { $0.requests.append(request) }

                    let body = Data("<!doctype html><html><head><title>Aere Fixture Home</title></head><body><h1>OK</h1></body></html>".utf8)
                    let header = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    var wire = Data(header.utf8)
                    wire.append(body)
                    connection.send(content: wire, completion: .contentProcessed { _ in
                        connection.cancel()
                    })
                    return
                }
            }

            if isComplete {
                connection.cancel()
            } else {
                self.receiveHTTPRequest(on: connection, buffer: accumulated, origin: origin)
            }
        }
    }

    private nonisolated func parseRequestHeaders(headerText: String) -> (method: String, path: String, query: String, headers: [String: String]) {
        let lines = headerText.components(separatedBy: "\r\n")
        let requestLineParts = (lines.first ?? "GET / HTTP/1.1").split(separator: " ", maxSplits: 2)
        let method = requestLineParts.indices.contains(0) ? String(requestLineParts[0]) : "GET"
        let rawTarget = requestLineParts.indices.contains(1) ? String(requestLineParts[1]) : "/"

        let targetParts = rawTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = targetParts.indices.contains(0) ? String(targetParts[0]) : "/"
        let query = targetParts.indices.contains(1) ? String(targetParts[1]) : ""

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colonIndex = line.firstIndex(of: ":") {
                let key = line[..<colonIndex].trimmingCharacters(in: .whitespaces).lowercased()
                let val = line[line.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)
                headers[key] = val
            }
        }

        return (method: method, path: path, query: query, headers: headers)
    }
}
