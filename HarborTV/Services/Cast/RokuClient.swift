import Foundation

/// Roku External Control Protocol, ported from desktop's `src-tauri/src/roku.rs`. Like desktop, playback goes
/// through the free "Media Assistant" channel: Roku's built-in media player no longer accepts third-party
/// launches on OS 11.5+. ECP has no absolute seek, so (as on desktop) a Roku cast cannot be scrubbed.
enum RokuClient {
    private static let mediaAssistantChannel = "782875"

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.waitsForConnectivity = false
        config.httpCookieStorage = nil
        return URLSession(configuration: config)
    }()

    // MARK: Discovery

    static func resolve(_ replies: [SSDP.Reply]) async -> [CastDevice] {
        var bases: [String: String] = [:]
        for reply in replies where reply.st.contains("roku:ecp") {
            // Desktop drops any candidate that is not on Roku's ECP port.
            guard let url = URL(string: reply.location), url.port == 8060 else { continue }
            if bases[reply.deviceID] == nil { bases[reply.deviceID] = reply.location.hasSuffix("/") ? reply.location : reply.location + "/" }
        }
        return await withTaskGroup(of: CastDevice.self) { group in
            for (id, base) in bases {
                group.addTask {
                    let info = (try? await get(base + "query/device-info", timeout: 3))?.body ?? ""
                    let model = CastXML.tag(info, "model-name").map(CastXML.unescape)
                    let name = CastXML.tag(info, "friendly-device-name").map(CastXML.unescape)
                        ?? CastXML.tag(info, "user-device-name").map(CastXML.unescape) ?? model ?? "Roku"
                    let host = URL(string: base).flatMap { u in u.host.map { "\($0):\(u.port ?? 8060)" } } ?? base
                    return CastDevice(id: "roku-\(id)", name: name, model: model, kind: .roku, host: host, controlURL: base)
                }
            }
            var out: [CastDevice] = []
            for await device in group { out.append(device) }
            return out
        }
    }

    // MARK: Control

    /// Desktop's `load`: launches Media Assistant with the stream as launch parameters.
    static func load(_ device: CastDevice, media: CastMedia, served: String?) async throws {
        let base = try ecpBase(device)
        let format = CastMIME.rokuFormat(url: media.url, served: served)
        let channel = try await locateMediaAssistant(base)
        var launch = "\(base)launch/\(channel)?u=\(encode(media.url.absoluteString))&t=v&k=(null)"
            + "&videoName=\(encode(media.title))&videoFormat=\(format)&streamformat=\(format)"
        if !media.isLive, media.position > 1 { launch += "&startMS=\(Int(media.position * 1000))" }
        let (status, body) = try await post(launch)
        guard (200..<300).contains(status) else {
            throw CastError("The Roku refused to start the stream (HTTP \(status)). \(String(body.prefix(120)))")
        }
    }

    /// ECP's Play key toggles between playing and paused, so desktop sends it for both.
    static func togglePlayPause(_ device: CastDevice) async throws { try await keypress(device, "Play") }

    static func stop(_ device: CastDevice) async throws { try await keypress(device, "Home") }

    /// Desktop's `status`: `query/media-player`.
    static func status(_ device: CastDevice) async throws -> CastStatus {
        let xml = try await get(try ecpBase(device) + "query/media-player", timeout: 3).body
        var status = CastStatus()
        status.state = CastPlayerState.normalize(CastXML.attribute(xml, tag: "player", "state") ?? "")
        status.failed = CastXML.attribute(xml, tag: "player", "error")?.lowercased() == "true"
        status.position = CastXML.tag(xml, "position").flatMap(milliseconds).map { $0 / 1000 }
        if let duration = CastXML.tag(xml, "duration").flatMap(milliseconds), duration > 0 { status.duration = duration / 1000 }
        return status
    }

    /// Desktop's `locate_media_player_channel`.
    private static func locateMediaAssistant(_ base: String) async throws -> String {
        let (status, xml) = try await get(base + "query/apps", timeout: 3)
        guard (200..<300).contains(status) else {
            switch status {
            case 401, 403:
                throw CastError("This Roku rejected the request. On the Roku, open Settings > System > Advanced system settings > Control by mobile apps and set Network access to Default or Permissive.")
            case 404: throw CastError("No Roku control service at this address (the device may not be a Roku).")
            default: throw CastError("The Roku answered HTTP \(status) when asked for its channels.")
            }
        }
        for (id, name) in apps(xml) where name.lowercased().contains("media assistant") || id == mediaAssistantChannel { return id }
        if let probe = try? await get(base + "query/icon/\(mediaAssistantChannel)", timeout: 3), (200..<300).contains(probe.status) {
            return mediaAssistantChannel
        }
        throw CastError("Media Assistant is not installed on this Roku. Casting to Roku needs the free Media Assistant channel from the Roku Channel Store (the built-in Roku Media Player no longer accepts streams from other apps).")
    }

    /// Desktop's `iter_apps`: `<app id="…" …>Name</app>` pairs.
    private static func apps(_ xml: String) -> [(String, String)] {
        var out: [(String, String)] = []
        var cursor = xml.startIndex
        while let start = xml.range(of: "<app ", range: cursor..<xml.endIndex),
              let close = xml.range(of: ">", range: start.upperBound..<xml.endIndex),
              let end = xml.range(of: "</app>", range: close.upperBound..<xml.endIndex) {
            let header = xml[start.upperBound..<close.lowerBound]
            let name = xml[close.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if let idStart = header.range(of: "id=\""), let idEnd = header.range(of: "\"", range: idStart.upperBound..<header.endIndex) {
                let id = String(header[idStart.upperBound..<idEnd.lowerBound])
                if !id.isEmpty, !name.isEmpty { out.append((id, CastXML.unescape(name))) }
            }
            cursor = end.upperBound
        }
        return out
    }

    private static func keypress(_ device: CastDevice, _ key: String) async throws {
        let (status, _) = try await post(try ecpBase(device) + "keypress/\(key)")
        guard (200..<300).contains(status) else { throw CastError("The Roku refused the command (HTTP \(status)).") }
    }

    private static func ecpBase(_ device: CastDevice) throws -> String {
        guard let base = device.controlURL, !base.isEmpty else { throw CastError("Roku device missing ECP address") }
        return base
    }

    /// Desktop's `percent_encode`: everything but unreserved characters.
    private static func encode(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    /// Desktop's `parse_ms`: "12345 ms".
    private static func milliseconds(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: "ms", with: "").trimmingCharacters(in: .whitespaces))
    }

    private static func get(_ address: String, timeout: TimeInterval) async throws -> (status: Int, body: String) {
        guard let url = URL(string: address) else { throw CastError("Bad Roku address") }
        do {
            let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: timeout))
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
        } catch {
            throw CastError.humanized(error)
        }
    }

    private static func post(_ address: String) async throws -> (Int, String) {
        // The stream URL is already percent-encoded inside the query; build the URL without re-encoding it.
        guard let url = URL(string: address) else { throw CastError("Bad Roku address") }
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.httpMethod = "POST"
        request.httpBody = Data()
        do {
            let (data, response) = try await session.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
        } catch {
            throw CastError.humanized(error)
        }
    }
}
