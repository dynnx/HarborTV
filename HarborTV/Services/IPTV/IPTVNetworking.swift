import Foundation
import zlib

/// Streaming downloads for playlists and guides. Core's `HTTP` buffers whole responses, which is the wrong
/// shape for a 200 MB XMLTV file, so this hands the body over chunk by chunk as it arrives.
enum IPTVNet {
    /// IPTV panels commonly refuse generic clients; upstream identifies as VLC for playlists and guides.
    static let playlistUserAgent = "VLC/3.0.20 LibVLC/3.0.20"
    static let playlistAccept = "audio/x-mpegurl, application/x-mpegURL, application/octet-stream, */*"
    static let xmltvAccept = "application/xml, text/xml, application/octet-stream, */*"
    /// Seconds without a byte before a download is abandoned.
    static let stallTimeout: TimeInterval = 30

    /// GET `url` and yield body chunks. Throws an `IPTVError` with a provider-oriented message on HTTP or network failure.
    /// Cancelling the consuming task cancels the request.
    static func chunks(_ url: URL, userAgent: String?, accept: String, totalTimeout: TimeInterval,
                       maxBytes: Int = .max, what: String = "Playlist") -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = stallTimeout
            config.timeoutIntervalForResource = totalTimeout
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = nil
            let delegate = StreamDelegate(continuation: continuation, maxBytes: maxBytes, what: what)
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            var request = URLRequest(url: url)
            request.setValue(userAgent?.nilIfEmpty ?? playlistUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue(accept, forHTTPHeaderField: "Accept")
            let task = session.dataTask(with: request)
            continuation.onTermination = { _ in
                task.cancel()
                session.finishTasksAndInvalidate()
            }
            task.resume()
        }
    }

    private final class StreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let continuation: AsyncThrowingStream<Data, Error>.Continuation
        let maxBytes: Int
        let what: String
        // Only touched on the session's serial delegate queue.
        var received = 0

        init(continuation: AsyncThrowingStream<Data, Error>.Continuation, maxBytes: Int, what: String) {
            self.continuation = continuation; self.maxBytes = maxBytes; self.what = what
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                continuation.finish(throwing: IPTVError(IPTVNet.httpMessage(http.statusCode)))
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            received += data.count
            if received > maxBytes {
                continuation.finish(throwing: IPTVError("\(what) exceeds the \(maxBytes / 1024 / 1024) MB limit."))
                dataTask.cancel()
                return
            }
            continuation.yield(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { continuation.finish(throwing: IPTVError(IPTVNet.networkMessage(error))) }
            else { continuation.finish() }
            session.finishTasksAndInvalidate()
        }
    }

    static func httpMessage(_ status: Int) -> String {
        switch status {
        case 401: return "HTTP 401: bad username or password. Check the URL credentials with your provider."
        case 403: return "HTTP 403: your IP or device is blocked from this playlist. Some providers geo-restrict or device-limit accounts."
        case 404: return "HTTP 404: playlist URL not found on this server. Check the URL for typos."
        case 429: return "HTTP 429: provider is rate-limiting your account. Wait a minute and try again."
        case 503: return "HTTP 503: provider is refusing service right now. Most common cause: account is at its max-connections limit (other devices/players still logged in). Close other sessions, or contact your provider if the credentials are valid."
        default: return "HTTP \(status) \(HTTPURLResponse.localizedString(forStatusCode: status))"
        }
    }

    static func networkMessage(_ error: Error) -> String {
        if let known = error as? IPTVError { return known.message }
        switch (error as? URLError)?.code {
        case .timedOut?:
            return "Server did not respond (gave up after \(Int(stallTimeout))s). The provider may be rate-limiting your IP or down."
        case .cannotFindHost?, .dnsLookupFailed?:
            return "Could not resolve playlist hostname. Check the URL for typos."
        case .cannotConnectToHost?:
            return "Playlist server refused the connection."
        case .networkConnectionLost?:
            return "Playlist server reset the connection. Some providers reject generic clients; try with their official app to confirm credentials work."
        default:
            return "Network error: \(error.localizedDescription)"
        }
    }

    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}

/// Streaming gzip decoder (zlib from the SDK). Guides are usually served as `.xml.gz` files, which URLSession
/// does not decode because the compression is the payload, not a transfer encoding.
final class IPTVGunzip {
    private var stream = z_stream()
    private var memberEnded = false
    private var completedMembers = 0
    private var stopped = false
    private var buffer = [UInt8](repeating: 0, count: 256 * 1024)

    static func isGzip(_ data: Data) -> Bool {
        data.count >= 2 && data[data.startIndex] == 0x1f && data[data.startIndex + 1] == 0x8b
    }

    init() throws {
        // 15 window bits + 32: accept gzip or zlib framing.
        guard inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw IPTVError("Could not start the gzip decoder.")
        }
    }

    deinit { inflateEnd(&stream) }

    /// Inflate one compressed chunk, handing each block of output to `sink`.
    func inflate(_ chunk: Data, into sink: (UnsafeBufferPointer<UInt8>) throws -> Void) throws {
        guard !stopped, !chunk.isEmpty else { return }
        try chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            stream.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress)
            stream.avail_in = uInt(raw.count)
            while stream.avail_in > 0, !stopped {
                if memberEnded {
                    // Concatenated gzip members are legal; start over when more input follows.
                    guard inflateReset(&stream) == Z_OK else { stopped = true; break }
                    memberEnded = false
                }
                let capacity = buffer.count
                let (status, produced): (Int32, Int) = buffer.withUnsafeMutableBufferPointer { out in
                    stream.next_out = out.baseAddress
                    stream.avail_out = uInt(capacity)
                    let status = zlib.inflate(&stream, Z_NO_FLUSH)
                    return (status, capacity - Int(stream.avail_out))
                }
                if produced > 0 {
                    try buffer.withUnsafeBufferPointer { try sink(UnsafeBufferPointer(rebasing: $0[0..<produced])) }
                }
                if status == Z_STREAM_END {
                    memberEnded = true
                    completedMembers += 1
                } else if status == Z_BUF_ERROR {
                    if produced == 0 { break }
                } else if status != Z_OK {
                    // Bytes after a complete member that are not another member are trailing padding.
                    if completedMembers > 0 { stopped = true; break }
                    throw IPTVError("The guide file is not valid gzip data.")
                }
            }
        }
    }
}
