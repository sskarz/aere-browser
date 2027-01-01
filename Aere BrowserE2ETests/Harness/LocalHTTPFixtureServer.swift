import AVFoundation
import CoreAudioTypes
import CoreMedia
import CoreVideo
import Darwin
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
    }

    nonisolated struct HTTPResponse: Sendable {
        let statusCode: Int
        let statusText: String
        let contentType: String
        let headers: [String: String]
        let body: Data
        /// Seconds to hold the response before sending it (`/hang` stalls for 60 s).
        let delay: TimeInterval
        /// Send the body in `chunks` pieces spread over `trickle` seconds (download progress / cancel).
        let trickle: TimeInterval
        let chunks: Int
        /// (M12b QA) A Content-Length larger than the body: the connection closes early (a download that fails
        /// mid-stream). Nil = the body's length.
        let declaredLength: Int?
        /// (M15b QA) No Content-Length at all: the body ends when the connection closes (a streamed download whose
        /// size isn't known up front).
        let omitsContentLength: Bool

        nonisolated init(
            statusCode: Int = 200,
            statusText: String = "OK",
            contentType: String = "text/html; charset=utf-8",
            headers: [String: String] = [:],
            body: Data,
            delay: TimeInterval = 0,
            trickle: TimeInterval = 0,
            chunks: Int = 1,
            declaredLength: Int? = nil,
            omitsContentLength: Bool = false
        ) {
            self.statusCode = statusCode
            self.statusText = statusText
            self.contentType = contentType
            self.headers = headers
            self.body = body
            self.delay = delay
            self.trickle = trickle
            self.chunks = max(1, chunks)
            self.declaredLength = declaredLength
            self.omitsContentLength = omitsContentLength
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
        var customHandlers: [String: @Sendable (RecordedRequest) -> HTTPResponse] = [:]
        var delayedConnections: [NWConnection] = []
    }

    enum ServerError: Error {
        case failedToBind(String)
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "com.sanskarthapa.AereBrowser.LocalHTTPFixtureServer", qos: .userInitiated)

    nonisolated init() {}

    nonisolated var primaryBaseURL: URL {
        let port = state.withLock { $0.primaryPort } ?? 0
        return URL(string: "http://127.0.0.1:\(port)")!
    }

    nonisolated var secondaryBaseURL: URL {
        let port = state.withLock { $0.secondaryPort } ?? 0
        return URL(string: "http://localhost:\(port)")!
    }

    nonisolated var recordedRequests: [RecordedRequest] {
        state.withLock { $0.requests }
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
        let delayed = state.withLock { state -> [NWConnection] in
            let connections = state.delayedConnections
            state.delayedConnections.removeAll()
            return connections
        }
        delayed.forEach { $0.cancel() }
    }

    nonisolated func clearRequests() {
        state.withLock { $0.requests.removeAll() }
    }

    nonisolated func registerRoute(_ path: String, handler: @escaping @Sendable (RecordedRequest) -> HTTPResponse) {
        state.withLock { $0.customHandlers[path] = handler }
    }

    nonisolated func requestCount(matchingPath path: String, origin: Origin? = nil) -> Int {
        state.withLock { state in
            state.requests.filter { req in
                req.path == path && (origin == nil || req.origin == origin)
            }.count
        }
    }

    nonisolated func waitForRequest(
        matchingPath path: String,
        origin: Origin? = nil,
        minimumCount: Int = 1,
        timeout: TimeInterval = 5.0
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if requestCount(matchingPath: path, origin: origin) >= minimumCount {
                return true
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return requestCount(matchingPath: path, origin: origin) >= minimumCount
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
        let waitResult = readySemaphore.wait(timeout: .now() + 5.0)
        guard waitResult == .success else {
            listener.cancel()
            throw ServerError.failedToBind("Timed out starting \(origin.rawValue) NWListener")
        }

        let outcome = startupLock.withLock { $0 }
        if let error = outcome.error {
            listener.cancel()
            throw error
        }
        guard let port = outcome.port, port > 0 else {
            listener.cancel()
            throw ServerError.failedToBind("Bound ephemeral port was 0 for \(origin.rawValue)")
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
            if let error {
                _ = error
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
                        body: bodyData
                    )
                    self.state.withLock { $0.requests.append(request) }

                    let response = self.routeResponse(for: request)
                    if response.trickle > 0 {
                        self.sendTrickled(response, on: connection)
                        return
                    }
                    let wireData = self.serialize(response: response)
                    let send = {
                        connection.send(content: wireData, completion: .contentProcessed { _ in
                            connection.cancel()
                        })
                    }
                    if response.delay > 0 {
                        self.state.withLock { $0.delayedConnections.append(connection) }
                        self.queue.asyncAfter(deadline: .now() + response.delay, execute: send)
                    } else {
                        send()
                    }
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

    /// Headers + first chunk now, the rest of the body in `chunks` pieces over `trickle` seconds.
    private nonisolated func sendTrickled(_ response: HTTPResponse, on connection: NWConnection) {
        state.withLock { $0.delayedConnections.append(connection) }
        let header = serialize(response: HTTPResponse(statusCode: response.statusCode, statusText: response.statusText,
                                                      contentType: response.contentType, headers: response.headers,
                                                      body: Data(), omitsContentLength: response.omitsContentLength),
                                 contentLength: response.declaredLength ?? response.body.count)
        connection.send(content: header, completion: .contentProcessed { _ in })
        let body = response.body
        let size = max(1, body.count / response.chunks + 1)
        let interval = response.trickle / Double(response.chunks)
        func sendChunk(_ offset: Int) {
            guard offset < body.count else {
                connection.cancel()
                return
            }
            let end = min(body.count, offset + size)
            connection.send(content: body.subdata(in: offset..<end), completion: .contentProcessed { error in
                if error != nil {
                    connection.cancel()
                    return
                }
                self.queue.asyncAfter(deadline: .now() + interval) { sendChunk(end) }
            })
        }
        sendChunk(0)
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

    /// Two seconds of a 440 Hz tone for media-playback tests, 16-bit mono PCM at 8 kHz with an amplitude of one
    /// step (about −90 dBFS): WebKit treats it as playing audio, but it can't be heard while the suite runs on
    /// the owner's Mac (it used to be an audible 8-bit beep that looped).
    nonisolated static let toneWAV: Data = {
        let sampleRate = 8000, seconds = 2
        let count = sampleRate * seconds
        var data = Data()
        func append32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func append16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append32(UInt32(36 + count * 2))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append32(16); append16(1); append16(1)
        append32(UInt32(sampleRate)); append32(UInt32(sampleRate * 2)); append16(2); append16(16)
        data.append(contentsOf: Array("data".utf8)); append32(UInt32(count * 2))
        for i in 0..<count {
            let value = Int16((sin(Double(i) * 2 * .pi * 440 / Double(sampleRate))).rounded())
            append16(UInt16(bitPattern: value))
        }
        return data
    }()

    /// A 3 s, 10 fps, 160×120 H.264 MP4 with a moving bar and an inaudible AAC audio track, written once per
    /// process with AVAssetWriter (no binary fixture checked in). Empty if encoding fails — the video tests then
    /// skip. The audio track matters: WebKit pauses a video with no audio once its page is hidden (a background
    /// tab), and the tests need a video that keeps playing there, like a real lecture or music video.
    nonisolated static let sampleMP4: Data = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("aere-sample-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return Data() }
        let width = 160, height = 120
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { return Data() }
        writer.add(input)
        let sampleRate = 44_100
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ])
        audioInput.expectsMediaDataInRealTime = false
        var pcm = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
                                              mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                              mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
                                              mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var audioFormat: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &pcm, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &audioFormat)
        let hasAudio = audioFormat != nil && writer.canAdd(audioInput)
        if hasAudio { writer.add(audioInput) }
        /// 0.1 s of a 440 Hz tone two steps high (about −84 dBFS: silent to the ear) starting at sample `start`.
        func audioChunk(start: Int, count: Int) -> CMSampleBuffer? {
            guard let audioFormat else { return nil }
            var samples = (0..<count).map { i in
                Int16((sin(Double(start + i) * 2 * .pi * 440 / Double(sampleRate)) * 2).rounded())
            }
            var block: CMBlockBuffer?
            let bytes = count * 2
            guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes,
                                                     blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                     dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                     blockBufferOut: &block) == noErr, let block else { return nil }
            let copied = samples.withUnsafeMutableBytes { raw in
                CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                              dataLength: bytes)
            }
            guard copied == noErr else { return nil }
            var buffer: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: block, formatDescription: audioFormat, sampleCount: count,
                presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(sampleRate)),
                packetDescriptions: nil, sampleBufferOut: &buffer)
            return buffer
        }
        guard writer.startWriting() else { return Data() }
        writer.startSession(atSourceTime: .zero)
        let frames = 30
        /// One 0.1 s video frame (the bar has moved to `frame`'s position).
        func videoFrame(_ frame: Int) -> CVPixelBuffer? {
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return nil }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let stride = CVPixelBufferGetBytesPerRow(buffer)
                let pixels = base.assumingMemoryBound(to: UInt8.self)
                let bar = frame * width / frames
                for y in 0..<height {
                    for x in 0..<width {
                        let p = pixels + y * stride + x * 4
                        let ink: UInt8 = abs(x - bar) < 8 ? 40 : 235
                        p[0] = ink; p[1] = ink; p[2] = abs(x - bar) < 8 ? 200 : ink; p[3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            return buffer
        }
        // Each track is fed from its own queue as the writer asks for data: feeding both from one loop
        // deadlocks when the writer waits for the other track to catch up.
        let group = DispatchGroup()
        let videoQueue = DispatchQueue(label: "aere.fixture.video")
        nonisolated(unsafe) var nextFrame = 0
        group.enter()
        input.requestMediaDataWhenReady(on: videoQueue) {
            while input.isReadyForMoreMediaData {
                guard nextFrame < frames, let buffer = videoFrame(nextFrame) else {
                    input.markAsFinished()
                    group.leave()
                    return
                }
                adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(nextFrame), timescale: 10))
                nextFrame += 1
            }
        }
        if hasAudio {
            let audioQueue = DispatchQueue(label: "aere.fixture.audio")
            let chunk = sampleRate / 10
            nonisolated(unsafe) var nextChunk = 0
            group.enter()
            audioInput.requestMediaDataWhenReady(on: audioQueue) {
                while audioInput.isReadyForMoreMediaData {
                    guard nextChunk < frames, let samples = audioChunk(start: nextChunk * chunk, count: chunk) else {
                        audioInput.markAsFinished()
                        group.leave()
                        return
                    }
                    audioInput.append(samples)
                    nextChunk += 1
                }
            }
        }
        guard group.wait(timeout: .now() + 10) == .success else {
            writer.cancelWriting()
            return Data()
        }
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        _ = done.wait(timeout: .now() + 10)
        return (try? Data(contentsOf: url)) ?? Data()
    }()

    /// Answers `Range: bytes=a-b` with 206 + Content-Range (WebKit's media loader asks for byte ranges).
    nonisolated static func ranged(_ response: HTTPResponse, for request: RecordedRequest) -> HTTPResponse {
        var headers = response.headers
        headers["Accept-Ranges"] = "bytes"
        let total = response.body.count
        guard let header = request.headers["range"], header.hasPrefix("bytes="), total > 0 else {
            return HTTPResponse(contentType: response.contentType, headers: headers, body: response.body)
        }
        let spec = header.dropFirst("bytes=".count).split(separator: ",").first ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map { String($0) }
        var start = Int(parts.first ?? "") ?? 0
        var end = parts.count > 1 ? (Int(parts[1]) ?? total - 1) : total - 1
        if parts.first?.isEmpty == true, let suffix = Int(parts.count > 1 ? parts[1] : "") {
            start = max(0, total - suffix)
            end = total - 1
        }
        end = min(end, total - 1)
        guard start <= end else {
            headers["Content-Range"] = "bytes */\(total)"
            return HTTPResponse(statusCode: 416, statusText: "Range Not Satisfiable", contentType: response.contentType,
                                headers: headers, body: Data())
        }
        headers["Content-Range"] = "bytes \(start)-\(end)/\(total)"
        return HTTPResponse(statusCode: 206, statusText: "Partial Content", contentType: response.contentType,
                            headers: headers, body: response.body.subdata(in: start..<(end + 1)))
    }

    /// Deterministic bytes for the slow download (2 MB).
    nonisolated static let slowDownloadBody = Data((0..<(2 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 31) })

    nonisolated static func mediaPage(title: String, element: String) -> String {
        """
        <!doctype html>
        <html><head><meta charset="utf-8"><title>\(title)</title></head>
        <body>
          \(element)
          <button id="play-audio" onclick="document.querySelector('audio,video').play()">Play audio</button>
          <button id="play-video" onclick="document.querySelector('video,audio').play()">Play video</button>
          <button id="pip-btn" onclick="var v = document.querySelector('video'); if (v) v.requestPictureInPicture().catch(function (e) { document.getElementById('pip-error').textContent = 'PIP-REJECTED:' + e.name; });">PiP</button>
          <div id="media-status">MEDIA-IDLE</div>
          <div id="pip-status">PIP-INACTIVE</div>
          <div id="pip-error"></div>
          <script>
            var m = document.querySelector('audio,video');
            var mediaStatus = document.getElementById('media-status');
            m.addEventListener('playing', function () { mediaStatus.textContent = 'MEDIA-PLAYING'; });
            m.addEventListener('pause', function () { mediaStatus.textContent = 'MEDIA-PAUSED'; });
            m.addEventListener('enterpictureinpicture', function () { document.getElementById('pip-status').textContent = 'PIP-ACTIVE'; });
            m.addEventListener('leavepictureinpicture', function () { document.getElementById('pip-status').textContent = 'PIP-INACTIVE'; });
          </script>
        </body></html>
        """
    }

    private nonisolated func routeResponse(for request: RecordedRequest) -> HTTPResponse {
        if let customHandler = state.withLock({ $0.customHandlers[request.path] }) {
            return customHandler(request)
        }

        let queryItems = parseQuery(request.query)
        let token = Int(Date().timeIntervalSince1970 * 1000)
        if let response = m6Response(for: request, token: token) { return response }

        switch request.path {
        case "/favicon.ico":
            return HTTPResponse(statusCode: 204, statusText: "No Content", contentType: "image/x-icon", body: Data())

        case "/":
            return .html("""
            <!doctype html>
            <html>
            <head><meta charset="utf-8"><title>Aere Fixture Home</title></head>
            <body>
              <h1>Aere Fixture Home</h1>
              <a id="to-page-a" href="/page-a">Page A</a>
              <a id="to-peek" href="/peek-target" target="_blank">Fold Target</a>
            </body>
            </html>
            """)

        case "/page-a":
            let title = htmlEscaped(queryItems["title"] ?? "Page A")
            return .html("""
            <!doctype html>
            <html>
            <head><meta charset="utf-8"><title>\(title)</title></head>
            <body>
              <h1>Page A Heading</h1>
              <div id="load-token">\(token)</div>
              <a id="to-b" href="/page-b">Go to Page B</a>
            </body>
            </html>
            """)

        case "/page-b":
            return .html("""
            <!doctype html>
            <html>
            <head><meta charset="utf-8"><title>Page B</title></head>
            <body>
              <h1>Page B Heading</h1>
              <div id="load-token">\(token)</div>
              <a id="to-c" href="/page-c">Go to Page C</a>
            </body>
            </html>
            """)

        case "/page-c":
            return .html("""
            <!doctype html>
            <html>
            <head><meta charset="utf-8"><title>Page C</title></head>
            <body>
              <h1>Page C Heading</h1>
              <div id="load-token">\(token)</div>
            </body>
            </html>
            """)

        case "/long-scroll":
            return .html("""
            <!doctype html>
            <html>
            <head>
              <meta charset="utf-8">
              <title>Long Scroll</title>
              <style>body { height: 4000px; margin: 0; font-family: sans-serif; }</style>
            </head>
            <body>
              <button id="scroll-to-bottom" onclick="window.scrollTo(0, 2200); document.getElementById('scroll-y-badge').textContent = 'scrollY=' + Math.round(window.scrollY);">Scroll</button>
              <div id="scroll-y-badge">scrollY=0</div>
              <div id="scroll-bottom" style="margin-top: 3600px;">Bottom Marker</div>
            </body>
            </html>
            """)

        case "/form":
            return .html("""
            <!doctype html>
            <html>
            <head><meta charset="utf-8"><title>Fixture Form</title></head>
            <body>
              <div id="load-token">\(token)</div>
              <form onsubmit="event.preventDefault(); document.getElementById('form-status').textContent = 'submitted';">
                <input id="name-input" type="text" value="">
                <textarea id="notes-input"></textarea>
                <input id="agree-check" type="checkbox">
                <button id="submit-btn" type="submit">Submit</button>
              </form>
              <div id="form-status">pending</div>
            </body>
            </html>
            """)

        case "/user-agent":
            let httpUA = htmlEscaped(request.headers["user-agent"] ?? "")
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>User Agent</title></head>
            <body>
              <div id="http-ua">\(httpUA)</div>
              <div id="js-ua"></div>
              <script>document.getElementById('js-ua').textContent = navigator.userAgent;</script>
            </body></html>
            """)

        case "/status/404":
            return .html("<!doctype html><html><head><title>Status 404</title></head><body><h1>STATUS-404</h1></body></html>",
                         statusCode: 404, statusText: "Not Found")

        case "/status/500":
            return .html("<!doctype html><html><head><title>Status 500</title></head><body><h1>STATUS-500</h1></body></html>",
                         statusCode: 500, statusText: "Internal Server Error")

        case "/hang":
            return HTTPResponse(body: Data("<!doctype html><title>Hang</title><h1>HANG-DONE</h1>".utf8), delay: 60)

        case "/crash-oom":
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Crash Target</title></head>
            <body><h1>CRASH-TARGET</h1><div id="load-token">\(token)</div></body></html>
            """)

        case "/search":
            let q = htmlEscaped(queryItems["q"] ?? "")
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Search: \(q)</title></head>
            <body><h1>Search Results</h1><div id="search-query">\(q)</div></body></html>
            """)

        case "/dialogs":
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Dialogs</title></head>
            <body>
              <button id="btn-alert" onclick="alert('Hello from Aere'); document.getElementById('dialog-result').textContent = 'alert-ok';">Alert</button>
              <button id="btn-confirm" onclick="document.getElementById('dialog-result').textContent = confirm('Proceed?') ? 'confirm-true' : 'confirm-false';">Confirm</button>
              <button id="btn-prompt" onclick="var v = prompt('Your name?', 'Ada'); document.getElementById('dialog-result').textContent = v === null ? 'prompt-cancelled' : 'prompt-' + v;">Prompt</button>
              <div id="dialog-result">none</div>
            </body></html>
            """)

        case "/upload":
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Upload</title></head>
            <body>
              <input id="file-input" type="file">
              <div id="file-name">none</div>
              <script>
                document.getElementById('file-input').addEventListener('change', function (e) {
                  var f = e.target.files[0];
                  document.getElementById('file-name').textContent = f ? f.name : 'none';
                });
              </script>
            </body></html>
            """)

        case "/oauth-start":
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>OAuth Start</title></head>
            <body>
              <button id="open-popup" onclick="window.open('/oauth-popup', 'oauth', 'width=480,height=600')">Sign in</button>
              <div id="oauth-status">waiting</div>
              <script>
                window.addEventListener('message', function (e) {
                  if (e.data && e.data.token) { document.getElementById('oauth-status').textContent = 'authed:' + e.data.token; }
                });
              </script>
            </body></html>
            """, headers: ["Set-Cookie": "aere_session=pre_oauth; Path=/"])

        case "/oauth-popup":
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>OAuth Popup</title></head>
            <body>
              <div id="opener-status"></div>
              <button id="approve-oauth" onclick="window.opener.postMessage({token: 'tok_123'}, '*'); window.close();">Approve</button>
              <script>
                document.getElementById('opener-status').textContent =
                  (window.opener ? 'OPENER_OK' : 'NO_OPENER') + (document.cookie.indexOf('aere_session=pre_oauth') >= 0 ? ';COOKIE_OK' : ';NO_COOKIE');
              </script>
            </body></html>
            """, headers: ["Set-Cookie": "aere_oauth=verified_user; Path=/"])

        case "/peek-target":
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Fold Target</title></head>
            <body><h1>PEEK-TARGET-LOADED</h1><div id="load-token">\(token)</div>
              <input id="peek-input" type="text">
              <div id="peek-cookie"></div>
              <a id="to-step2" href="/peek-step2">Step 2</a>
              <a id="blank-step2" href="/peek-step2" target="_blank">Step 2 (new window)</a>
              <script>document.getElementById('peek-cookie').textContent = document.cookie;</script>
            </body></html>
            """)

        case "/peek-step2":
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Fold Step 2</title></head>
            <body><h1>PEEK-STEP-2</h1><div id="load-token">\(token)</div></body></html>
            """)

        case "/peek-source":
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Fold Source</title></head>
            <body>
              <h1>PEEK-SOURCE</h1>
              <div id="load-token">\(token)</div>
              <p><a id="peek-link" href="/peek-target" target="_blank" style="display:inline-block;padding:20px;font-size:24px">Fold this link</a></p>
              <p><a id="peek-same" href="/peek-target" style="display:inline-block;padding:20px;font-size:24px">Same-window link</a></p>
              <p><a id="peek-cookie-link" href="/storage-test">Storage</a></p>
            </body></html>
            """)

        case "/cookie-set":
            let name = queryItems["name"] ?? "aere_cookie"
            let value = queryItems["val"] ?? "1"
            let safeName = name.filter { $0.isLetter || $0.isNumber || $0 == "_" }
            let safeValue = value.filter { $0.isLetter || $0.isNumber || $0 == "_" }
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Cookie Set</title></head>
            <body><div id="cookie-set">\(htmlEscaped(safeName))=\(htmlEscaped(safeValue))</div></body></html>
            """, headers: ["Set-Cookie": "\(safeName)=\(safeValue); Path=/; Max-Age=3600"])

        case let path where path.hasPrefix("/split/pane-"):
            let letter = String(path.dropFirst("/split/pane-".count)).uppercased()
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Pane \(htmlEscaped(letter))</title></head>
            <body>
              <h1>PANE-\(htmlEscaped(letter))-READY</h1>
              <div id="load-token">\(token)</div>
              <input id="pane-input" type="text">
            </body></html>
            """)

        case "/article":
            let paragraph = "READER-BODY-TEXT Aere keeps every tab as a live WebKit view and moves it between panes, "
                + "cards and windows instead of reloading it. This paragraph is long enough to look like an article. "
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Aere Architecture Deep Dive</title></head>
            <body>
              <nav id="site-nav"><a href="/">Home</a> · <a href="/page-a">Blog</a> · NAV-CLUTTER</nav>
              <aside id="sidebar-clutter">AD-CLUTTER Buy now!</aside>
              <article>
                <h1>Aere Architecture Deep Dive</h1>
                <p class="byline">By the Aere team</p>
                <p>\(String(repeating: paragraph, count: 3))</p>
                <h2>Reparenting</h2>
                <p>\(String(repeating: "Panes, Fold and Paper Plane all reuse the same web view. ", count: 8))</p>
                <ul><li>Split View</li><li>Fold</li><li>Paper Plane</li></ul>
              </article>
              <footer>FOOTER-CLUTTER</footer>
            </body></html>
            """)

        case "/zoom/measure":
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Zoom Measure</title></head>
            <body>
              <div id="zoom-width"></div>
              <script>
                function update() { document.getElementById('zoom-width').textContent = String(window.innerWidth); }
                window.addEventListener('resize', update); update();
              </script>
            </body></html>
            """)

        case "/find-target":
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Find Target</title></head>
            <body><p id="find-text">Aere alpha needle one. Needle two uppercase. aere alpha needle three.</p></body></html>
            """)

        case "/find/pane0", "/find/pane1":
            let words = request.path == "/find/pane0" ? "alpha-match alpha-match" : "beta-match"
            return .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Find \(request.path.suffix(5))</title></head><body><p>\(words)</p></body></html>")

        case "/permissions-cam-mic":
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Permissions</title></head>
            <body>
              <button id="request-mic" onclick="navigator.mediaDevices.getUserMedia({audio: true}).then(function () { document.getElementById('perm-status').textContent = 'CAPTURING-MIC'; }, function () { document.getElementById('perm-status').textContent = 'PERM-DENIED'; })">Mic</button>
              <div id="perm-status">PERM-IDLE</div>
            </body></html>
            """)

        case "/permissions-geo":
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Geolocation</title></head>
            <body>
              <button id="request-geo" onclick="navigator.geolocation.getCurrentPosition(function () { document.getElementById('perm-status').textContent = 'GEO-GRANTED'; }, function () { document.getElementById('perm-status').textContent = 'PERM-DENIED'; })">Locate</button>
              <div id="perm-status">PERM-IDLE</div>
            </body></html>
            """)

        case "/media/audio":
            return .html(Self.mediaPage(title: "Audio Fixture", element: "<audio id=\"audio\" src=\"/media/tone.wav\" loop></audio>"))

        case "/media/video":
            return .html(Self.mediaPage(title: "Video Fixture",
                                        element: "<video id=\"video\" src=\"/media/sample.mp4\" loop playsinline width=\"320\" height=\"240\"></video>"))

        case "/media/pip-disabled":
            return .html(Self.mediaPage(title: "PiP Disabled",
                                        element: "<video id=\"video\" src=\"/media/sample.mp4\" loop playsinline disablepictureinpicture width=\"320\" height=\"240\"></video>"))

        case "/media/sample.mp4":
            return Self.ranged(HTTPResponse(contentType: "video/mp4", body: Self.sampleMP4), for: request)

        case "/download/slow-large.bin":
            return HTTPResponse(contentType: "application/octet-stream",
                                headers: ["Content-Disposition": "attachment; filename=\"slow-large.bin\""],
                                body: Self.slowDownloadBody, trickle: 12, chunks: 120)

        case "/atc/unmatched", "/atc/little/quick":
            let label = request.path == "/atc/unmatched" ? "ATC Default" : "ATC Little"
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(label)</title></head>
            <body><h1>\(label)</h1><div id="load-token">\(token)</div></body></html>
            """)

        case "/download/sample.txt":
            let line = "aere-sample-line\n"
            var text = String(repeating: line, count: 1024 / line.utf8.count + 1)
            text = String(text.utf8.prefix(1024))!
            return HTTPResponse(contentType: "text/plain; charset=utf-8",
                                headers: ["Content-Disposition": "attachment; filename=\"aere-sample.txt\""],
                                body: Data(text.utf8))

        case "/redirect-1":
            return HTTPResponse(statusCode: 302, statusText: "Found", headers: ["Location": "/redirect-2"], body: Data())

        case "/redirect-2":
            return HTTPResponse(statusCode: 302, statusText: "Found", headers: ["Location": "/redirect-final"], body: Data())

        case "/storage-test":
            // Profile isolation: `?set=<name>` stores a cookie (server side) and a localStorage value (page
            // side); every visit reports what the server received and what the page can see.
            let name = queryItems["set"].map(htmlEscaped)
            let serverCookie = htmlEscaped(request.headers["cookie"] ?? "")
            let setScript = name.map { "localStorage.setItem('aere_profile', '\($0)');" } ?? ""
            return .html("""
            <!doctype html>
            <html>
            <head><meta charset="utf-8"><title>Storage</title></head>
            <body>
              <div id="server-cookie">\(serverCookie)</div>
              <div id="doc-cookie"></div>
              <div id="local-storage"></div>
              <script>
                \(setScript)
                document.getElementById('doc-cookie').textContent = document.cookie;
                document.getElementById('local-storage').textContent = localStorage.getItem('aere_profile') || '';
              </script>
            </body>
            </html>
            """, headers: name.map { ["Set-Cookie": "aere_profile=\($0); Path=/; Max-Age=3600"] } ?? [:])

        case "/media":
            return .html("""
            <!doctype html>
            <html>
            <head><meta charset="utf-8"><title>Media</title></head>
            <body>
              <audio id="player" src="/media/tone.wav" loop></audio>
              <div id="state">idle</div>
              <script>
                const player = document.getElementById('player');
                player.addEventListener('playing', () => { document.getElementById('state').textContent = 'playing'; });
              </script>
            </body>
            </html>
            """)

        case "/media/tone.wav":
            return Self.ranged(HTTPResponse(statusCode: 200, statusText: "OK", contentType: "audio/wav", body: Self.toneWAV),
                               for: request)

        case "/redirect-final":
            return .html("<!doctype html><html><head><title>Redirect Final</title></head><body><h1>Arrived via 302 Chain</h1></body></html>")

        default:
            return .html(
                "<!doctype html><html><head><title>404 Not Found</title></head><body><h1>Not Found: \(htmlEscaped(request.path))</h1></body></html>",
                statusCode: 404,
                statusText: "Not Found"
            )
        }
    }

    private nonisolated func serialize(response: HTTPResponse, contentLength: Int? = nil) -> Data {
        var headerString = "HTTP/1.1 \(response.statusCode) \(response.statusText)\r\n"
        headerString += "Content-Type: \(response.contentType)\r\n"
        if !response.omitsContentLength {
            headerString += "Content-Length: \(contentLength ?? response.declaredLength ?? response.body.count)\r\n"
        }
        headerString += "Connection: close\r\n"
        headerString += "Cache-Control: no-store\r\n"
        for (key, value) in response.headers {
            headerString += "\(key): \(value)\r\n"
        }
        headerString += "\r\n"

        var data = Data(headerString.utf8)
        data.append(response.body)
        return data
    }

    private nonisolated func parseQuery(_ query: String) -> [String: String] {
        guard !query.isEmpty else { return [:] }
        var result: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            let rawValue = parts.indices.contains(1) ? String(parts[1]) : ""
            let decodedValue = rawValue.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? rawValue
            result[key] = decodedValue
        }
        return result
    }

    private nonisolated func htmlEscaped(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// A loopback port with nothing listening on it, held by bound sockets on both 127.0.0.1 and ::1 until released.
/// Another worker's fixture server can't take the port, and a connection to it is refused at once.
nonisolated final class ReservedClosedPort {
    private(set) var port = 0
    private var sockets: [Int32] = []

    init?() {
        for _ in 0..<8 {
            let v4 = socket(AF_INET, SOCK_STREAM, 0)
            guard v4 >= 0 else { continue }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = 0
            address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(v4, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0 else { close(v4); continue }
            var got = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let named = withUnsafeMutablePointer(to: &got) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getsockname(v4, $0, &length)
                }
            }
            let chosen = named == 0 ? Int(UInt16(bigEndian: got.sin_port)) : 0
            guard chosen > 0 else { close(v4); continue }

            let v6 = socket(AF_INET6, SOCK_STREAM, 0)
            guard v6 >= 0 else { close(v4); continue }
            var onlyV6: Int32 = 1
            _ = setsockopt(v6, IPPROTO_IPV6, IPV6_V6ONLY, &onlyV6, socklen_t(MemoryLayout<Int32>.size))
            var address6 = sockaddr_in6()
            address6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address6.sin6_family = sa_family_t(AF_INET6)
            address6.sin6_port = UInt16(chosen).bigEndian
            guard inet_pton(AF_INET6, "::1", &address6.sin6_addr) == 1 else {
                close(v4)
                close(v6)
                continue
            }
            let bound6 = withUnsafePointer(to: &address6) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(v6, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
            guard bound6 == 0 else {
                close(v4)
                close(v6)
                continue
            }
            port = chosen
            sockets = [v4, v6]
            return
        }
        return nil
    }

    deinit { for fd in sockets { close(fd) } }
}
