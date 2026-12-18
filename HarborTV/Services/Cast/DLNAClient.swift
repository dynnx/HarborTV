import Foundation

/// UPnP AV / DLNA MediaRenderer control, ported from desktop's `src-tauri/src/dlna.rs`.
enum DLNAClient {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.waitsForConnectivity = false
        config.httpCookieStorage = nil
        return URLSession(configuration: config)
    }()

    // MARK: Discovery

    /// Turns SSDP replies into renderers: fetches each device description and keeps those with an AVTransport service.
    static func resolve(_ replies: [SSDP.Reply]) async -> [CastDevice] {
        var byDevice: [String: [String]] = [:]
        for reply in replies where SSDP.isRenderer(reply.st) {
            if byDevice[reply.deviceID]?.contains(reply.location) != true { byDevice[reply.deviceID, default: []].append(reply.location) }
        }
        return await withTaskGroup(of: CastDevice?.self) { group in
            for (id, locations) in byDevice {
                group.addTask { await resolveDevice(id: id, locations: locations) }
            }
            var out: [CastDevice] = []
            for await device in group { if let device { out.append(device) } }
            return out
        }
    }

    private static func resolveDevice(id: String, locations: [String]) async -> CastDevice? {
        var candidates = locations
        // Samsung TVs often advertise only their DIAL description; the renderer lives on one of these.
        if let first = locations.first, let host = URL(string: first)?.host {
            for fallback in samsungFallbackURLs(host) where !candidates.contains(fallback) { candidates.append(fallback) }
        }
        let advertised = locations.count
        // The advertised descriptions first; the Samsung guesses only when none of them is a renderer.
        for batch in [Array(candidates.prefix(advertised)), Array(candidates.dropFirst(advertised))] {
            let found = await withTaskGroup(of: (Int, CastDevice?).self) { group -> CastDevice? in
                for (index, location) in batch.enumerated() {
                    group.addTask { (index, await fetchDevice(id: id, location: location)) }
                }
                var hits: [(Int, CastDevice)] = []
                for await (index, device) in group { if let device { hits.append((index, device)) } }
                return hits.min { $0.0 < $1.0 }?.1
            }
            if let found { return found }
        }
        return nil
    }

    /// Desktop's `samsung_dlna_fallback_urls`.
    private static func samsungFallbackURLs(_ host: String) -> [String] {
        stride(from: 2, through: 20, by: 2).map { "http://\(host):7676/smp_\($0)_" }
            + ["http://\(host):9197/dmr", "http://\(host):9999/dmr", "http://\(host):9080/dmr", "http://\(host):7677/dmr"]
    }

    /// Desktop's `fetch_device`.
    private static func fetchDevice(id: String, location: String) async -> CastDevice? {
        guard let url = URL(string: location) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 1.5)
        request.setValue("Harbor/1.0 UPnP/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await session.data(for: request) else { return nil }
        let xml = String(decoding: data, as: UTF8.self)
        guard let control = serviceControl(xml, service: "AVTransport") else { return nil }
        let name = CastXML.tag(xml, "friendlyName").map(CastXML.unescape)
            ?? CastXML.tag(xml, "roomName").map(CastXML.unescape) ?? "Media Renderer"
        let model = CastXML.tag(xml, "modelName").map(CastXML.unescape)
        let manufacturer = CastXML.tag(xml, "manufacturer").map(CastXML.unescape)
        let hostPort = url.port.map { "\(url.host ?? ""):\($0)" } ?? (url.host ?? "")
        return CastDevice(id: "dlna-\(id)", name: name, model: model, kind: .dlna, host: hostPort,
                          controlURL: resolveURL(base: location, relative: control),
                          vendor: DLNAVendor.classify(name: name, model: model ?? "", manufacturer: manufacturer ?? ""),
                          audioOnly: CastDevice.looksAudioOnly(name: name, model: model, kind: .dlna))
    }

    /// Desktop's `extract_service_control`: the `controlURL` of the first `<service>` whose type names `service`.
    private static func serviceControl(_ xml: String, service: String) -> String? {
        var cursor = xml.startIndex
        while let start = xml.range(of: "<service>", range: cursor..<xml.endIndex),
              let end = xml.range(of: "</service>", range: start.upperBound..<xml.endIndex) {
            let block = String(xml[start.lowerBound..<end.lowerBound])
            if block.contains(":\(service):"), let url = CastXML.tag(block, "controlURL") { return CastXML.unescape(url) }
            cursor = end.upperBound
        }
        return nil
    }

    /// Desktop's `resolve_url`: control URLs are resolved against the description's host, not its path.
    private static func resolveURL(base: String, relative: String) -> String {
        if relative.hasPrefix("http://") || relative.hasPrefix("https://") { return relative }
        guard let schemeEnd = base.range(of: "://") else { return relative }
        let rest = base[schemeEnd.upperBound...]
        let hostPart = rest.firstIndex(of: "/").map { String(base[..<$0]) } ?? base
        return relative.hasPrefix("/") ? hostPart + relative : hostPart + "/" + relative
    }

    // MARK: Transport

    /// Desktop's `load`: SetAVTransportURI with DIDL-Lite metadata, Play, then a seek to the start position.
    static func load(_ device: CastDevice, media: CastMedia, mime: String) async throws {
        let control = try controlURL(device)
        let vendor = device.vendor
        let url = media.url.absoluteString
        let metadata = didl(url: url, title: media.title, mime: mime, isLive: media.isLive, vendor: vendor)
        if vendor == .sonyBravia {
            _ = try? await soap(control, "Stop", "<InstanceID>0</InstanceID>")
            try await Task.sleep(for: .milliseconds(200))
        }
        try await soap(control, "SetAVTransportURI",
                       "<InstanceID>0</InstanceID><CurrentURI>\(CastXML.escape(url))</CurrentURI><CurrentURIMetaData>\(CastXML.escape(metadata))</CurrentURIMetaData>")
        if vendor == .sonyBravia || vendor == .panasonic { try await Task.sleep(for: .milliseconds(400)) }
        do {
            try await soap(control, "Play", "<InstanceID>0</InstanceID><Speed>1</Speed>")
        } catch let error as CastError {
            // Some TVs (Samsung UE40H6400) start a new URI by themselves, then refuse Play with 701.
            var started = false
            if error.message.contains("UPnP 701"), let state = try? await status(device).state {
                started = state == .playing || state == .buffering
            }
            if !started { throw error }
        }
        if !media.isLive, media.position > 1 {
            try await Task.sleep(for: .milliseconds(1200))
            do {
                try await seek(device, to: media.position)
            } catch {
                try await Task.sleep(for: .milliseconds(700))
                _ = try? await seek(device, to: media.position)
            }
        }
    }

    static func play(_ device: CastDevice) async throws {
        try await soap(controlURL(device), "Play", "<InstanceID>0</InstanceID><Speed>1</Speed>")
    }

    static func pause(_ device: CastDevice) async throws {
        try await soap(controlURL(device), "Pause", "<InstanceID>0</InstanceID>")
    }

    static func stop(_ device: CastDevice) async throws {
        try await soap(controlURL(device), "Stop", "<InstanceID>0</InstanceID>")
    }

    static func seek(_ device: CastDevice, to seconds: Double) async throws {
        try await soap(controlURL(device), "Seek",
                       "<InstanceID>0</InstanceID><Unit>REL_TIME</Unit><Target>\(CastClock.hms(seconds))</Target>")
    }

    /// Desktop's `status`: GetPositionInfo (tolerated when it fails) and GetTransportInfo.
    static func status(_ device: CastDevice) async throws -> CastStatus {
        let control = try controlURL(device)
        let position = (try? await soap(control, "GetPositionInfo", "<InstanceID>0</InstanceID>")) ?? ""
        let transport = try await soap(control, "GetTransportInfo", "<InstanceID>0</InstanceID>")
        var status = CastStatus()
        status.state = CastPlayerState.normalize(CastXML.tag(transport, "CurrentTransportState") ?? "")
        status.position = CastXML.tag(position, "RelTime").flatMap(CastClock.parse)
        if let duration = CastXML.tag(position, "TrackDuration").flatMap(CastClock.parse), duration > 0 { status.duration = duration }
        if let health = CastXML.tag(transport, "CurrentTransportStatus"), health.uppercased() == "ERROR_OCCURRED" { status.failed = true }
        return status
    }

    private static func controlURL(_ device: CastDevice) throws -> URL {
        guard let text = device.controlURL, let url = URL(string: text) else { throw CastError("DLNA device missing control URL") }
        return url
    }

    /// Desktop's `soap_envelope` + `soap_post_service` for the AVTransport service.
    @discardableResult
    private static func soap(_ control: URL, _ action: String, _ body: String) async throws -> String {
        let envelope = "<?xml version=\"1.0\" encoding=\"utf-8\"?>"
            + "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">"
            + "<s:Body><u:\(action) xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:1\">\(body)</u:\(action)></s:Body>"
            + "</s:Envelope>"
        var request = URLRequest(url: control, timeoutInterval: 6)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"urn:schemas-upnp-org:service:AVTransport:1#\(action)\"", forHTTPHeaderField: "SOAPAction")
        request.httpBody = Data(envelope.utf8)
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw CastError("TV \(action) request failed. \(CastError.humanized(error).message)")
        }
        let text = String(decoding: data, as: UTF8.self)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let upnp = CastXML.tag(text, "errorCode") ?? ""
            throw CastError("TV \(action) failed (HTTP \(code), UPnP \(upnp))\(explain(upnp))")
        }
        return text
    }

    /// The UPnP AVTransport error codes a viewer can do something about.
    private static func explain(_ upnpCode: String) -> String {
        switch upnpCode {
        case "714": ". The TV does not accept this kind of file."
        case "716": ". The TV could not fetch the stream."
        case "704", "705": ". The TV is busy or locked by another app."
        case "710", "711": ". This stream cannot be seeked on the TV."
        default: ""
        }
    }

    /// Desktop's `build_didl`. A direct URL is range-seekable, so non-live streams advertise `DLNA.ORG_OP=01`.
    static func didl(url: String, title: String, mime: String, isLive: Bool, vendor: DLNAVendor) -> String {
        let audio = CastMIME.isAudio(mime)
        let itemClass = audio ? "object.item.audioItem.musicTrack"
            : isLive ? "object.item.videoItem.videoBroadcast" : "object.item.videoItem"
        // The Sony and Panasonic profile names describe MPEG-TS (live) and MP4; any other container gets none.
        let lower = mime.lowercased()
        let profiled = isLive ? lower == "video/mpeg" : lower == "video/mp4"
        let pn: String
        if audio || !profiled {
            pn = ""
        } else {
            switch (vendor, isLive) {
            case (.sonyBravia, true): pn = "DLNA.ORG_PN=AVC_TS_HD_60_AC3_ISO;"
            case (.sonyBravia, false): pn = "DLNA.ORG_PN=AVC_MP4_MP_HD_AC3;"
            case (.panasonic, true): pn = "DLNA.ORG_PN=MPEG_TS_SD_NA;"
            case (_, true): pn = "DLNA.ORG_PN=MPEG_TS;"
            default: pn = ""
            }
        }
        let op = isLive ? "00" : "01"
        let extra = ":\(pn)DLNA.ORG_OP=\(op);DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000"
        let extraNS: String
        switch vendor {
        case .sonyBravia: extraNS = " xmlns:av=\"urn:schemas-sony-com:av\""
        case .panasonic: extraNS = " xmlns:pv=\"http://www.pv.com/pvns/\""
        default: extraNS = ""
        }
        return "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\" xmlns:sec=\"http://www.sec.co.kr/\"\(extraNS)>"
            + "<item id=\"0\" parentID=\"-1\" restricted=\"1\">"
            + "<dc:title>\(CastXML.escape(title))</dc:title>"
            + "<upnp:class>\(itemClass)</upnp:class>"
            + "<res protocolInfo=\"http-get:*:\(CastXML.escape(mime))\(extra)\">\(CastXML.escape(url))</res>"
            + "</item></DIDL-Lite>"
    }
}
