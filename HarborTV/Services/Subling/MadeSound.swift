import Foundation
#if canImport(Libavformat)
import Libavcodec
import Libavformat
import Libavutil
import Libswresample
#endif

// Subtitles made from the sound, part 1 of 3: getting the sound (2: MadeEars.swift, 3: SublingMade.swift).

/// The sound read so far, in seconds without a gap, and which moment of the video each part of it belongs to: the
/// viewer jumps around in a film, and a live channel starts its clock again at every advert.
/// Video times are the stream's own (the player's position plus `PlayerEngineState.startTime`).
struct MadeClock {
    private struct Part {
        var s: Double
        var v: Double
        /// Silence put in between, which belongs to one moment.
        var still: Bool
    }

    private var parts: [Part] = []
    /// Seconds of sound so far.
    private(set) var end = 0.0

    /// Where the sound that is being read now belongs, for the next bit of it.
    var edge: Double? { parts.isEmpty ? nil : video(end) }

    /// Adds `seconds` of sound from moment `v` of the video, or of silence (nil).
    mutating func add(_ seconds: Double, at v: Double?) {
        if let last = parts.last {
            let here = last.still ? last.v : last.v + end - last.s
            if v.map({ !last.still && abs($0 - here) < 0.25 }) ?? last.still { end += seconds; return }
            parts.append(Part(s: end, v: v ?? here, still: v == nil))
        } else {
            parts.append(Part(s: end, v: v ?? 0, still: v == nil))
        }
        end += seconds
        if parts.count > 400 { parts.removeFirst(100) }
    }

    private func length(_ index: Int) -> Double { (index + 1 < parts.count ? parts[index + 1].s : end) - parts[index].s }

    /// The moment of the video that `s` seconds of sound belong to.
    func video(_ s: Double) -> Double {
        guard let part = parts.last(where: { $0.s <= s }) ?? parts.first else { return 0 }
        return part.still ? part.v : part.v + s - part.s
    }

    /// Where moment `v` of the video is in the sound; nil when it was not read. The same moment can be there more
    /// than once: the one closest to `near` counts, else the newest. `beyond`: how far past the end is answered too (a live
    /// picture can be ahead of the sound; in a film, what is read next may come from somewhere else).
    func sound(_ v: Double, near: Double? = nil, beyond: Double = 0.3) -> Double? {
        var best: Double?
        for index in parts.indices.reversed() where !parts[index].still {
            let at = v - parts[index].v, length = length(index)
            guard at > -0.3, at < length + (index == parts.count - 1 ? beyond : 0.3) else { continue }
            let s = parts[index].s + max(0, at)
            guard let near else { return s }
            if best.map({ abs(s - near) < abs($0 - near) }) ?? true { best = s }
        }
        return best
    }

    /// From moment `v`, how far the sound has been read without a hole.
    func readUntil(from v: Double) -> Double {
        var at = v
        for _ in 0..<60 {
            let next = parts.indices.filter { !parts[$0].still && parts[$0].v - 0.5 <= at && at < parts[$0].v + length($0) - 0.05 }
                .map { parts[$0].v + length($0) }.max()
            guard let next else { break }
            at = next
        }
        return at
    }
}

/// Reads only the sound of a stream, with FFmpeg and over its own connection, so the player is left alone: 16 kHz
/// mono, as speech recognition wants it, together with the time each bit has in the stream. It reads as far ahead as
/// it is allowed to and waits there.
final class MadeSound: @unchecked Sendable {
    struct Source {
        var url: URL
        var headers: [String: String] = [:]
        var live = false
        /// The stream's own time to start from (files only).
        var start: Double?
        /// FFmpeg's number of the sound track the viewer hears, and its language.
        var track: Int?
        var language: String?
    }

    struct Opened {
        /// FFmpeg's name of the container ("hls", "mpegts", "matroska,webm"…).
        var format: String
        var startTime: Double
    }

    static let rate = 16000.0
    static var isSupported: Bool {
        #if canImport(Libavformat)
        return true
        #else
        return false
        #endif
    }

    private let source: Source
    /// All of these are called on the reading thread.
    private let onOpen: (Opened) -> Void
    /// 16-bit samples and the time of the first in the stream; nil for silence between two stretches.
    private let onSound: (Data, Double?) -> Void
    /// The stream ended (nil) or can't be read. After an end, `seek` starts it again.
    private let onEnd: (String?) -> Void

    private let condition = NSCondition()
    private var stopped = false
    private var allowed = 0.0
    private var wantedSeek: Double?
    /// Seconds given out so far.
    private var given = 0.0

    init(_ source: Source, onOpen: @escaping (Opened) -> Void, onSound: @escaping (Data, Double?) -> Void, onEnd: @escaping (String?) -> Void) {
        self.source = source
        self.onOpen = onOpen
        self.onSound = onSound
        self.onEnd = onEnd
    }

    func start() {
        let thread = Thread { [self] in
            #if canImport(Libavformat)
            read()
            #else
            onEnd("This build can't read sound.")
            #endif
        }
        thread.name = "harbor.made.sound"
        // Below the player's own threads: the picture comes first.
        thread.qualityOfService = .utility
        thread.start()
    }

    /// Returns at once; the thread ends by itself, also in the middle of a slow request.
    func stop() {
        condition.lock()
        stopped = true
        condition.broadcast()
        condition.unlock()
    }

    /// Read on until `seconds` of sound have been given out since the start.
    func allow(_ seconds: Double) {
        condition.lock()
        allowed = seconds
        condition.broadcast()
        condition.unlock()
    }

    /// Go on from this time of the stream (files only).
    func seek(_ time: Double) {
        condition.lock()
        wantedSeek = time
        condition.broadcast()
        condition.unlock()
    }

    private var isStopped: Bool {
        condition.lock()
        defer { condition.unlock() }
        return stopped
    }

    /// Waits until there is something to do. Returns false to stop; `ended`: only a seek can go on from here.
    private func wait(ended: Bool) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        while !stopped, wantedSeek == nil, ended || given >= allowed { condition.wait() }
        return !stopped
    }

    private func takeSeek() -> Double? {
        condition.lock()
        defer { condition.unlock() }
        defer { wantedSeek = nil }
        return wantedSeek
    }

    private func give(_ data: Data, _ time: Double?) {
        condition.lock()
        given += Double(data.count / 2) / Self.rate
        condition.unlock()
        onSound(data, time)
    }

    /// The last words before a jump only come out once it is quiet.
    private func silence() { if given > 0 { give(Data(count: Int(Self.rate * 1.5) * 2), nil) } }

    #if canImport(Libavformat)
    private static let noTime = Int64.min
    private static let endOfFile: Int32 = -0x20464F45 // AVERROR_EOF
    private static let tryAgain: Int32 = -EAGAIN

    private static func text(_ status: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 128)
        av_strerror(status, &buffer, buffer.count)
        return String(cString: buffer)
    }

    /// The same requests the player makes (MPVEngine.load).
    private func options() -> OpaquePointer? {
        var options: OpaquePointer?
        func set(_ name: String, _ value: String) { av_dict_set(&options, name, value, 0) }
        var agent = "VLC/3.0.20 LibVLC/3.0.20"
        var fields = ""
        for (name, value) in source.headers {
            switch name.lowercased() {
            case "user-agent": agent = value
            case "referer", "referrer": set("referer", value)
            default: fields += "\(name): \(value)\r\n"
            }
        }
        set("user_agent", agent)
        if !fields.isEmpty { set("headers", fields) }
        set("rw_timeout", "15000000")
        set("reconnect", "1")
        set("reconnect_on_network_error", "1")
        set("reconnect_delay_max", "5")
        if source.live { set("http_persistent", "0") }
        // A small window: a fast server should not push megabytes that wait for their turn.
        set("recv_buffer_size", "524288")
        if (source.url.host ?? "").hasSuffix("googlevideo.com") { set("request_size", "1048576") }
        // Playlists with unusual file names play in the player, so they are read here too.
        set("extension_picky", "0")
        set("allowed_extensions", "ALL")
        set("allowed_segment_extensions", "ALL")
        return options
    }

    private func read() {
        guard var context = avformat_alloc_context() as UnsafeMutablePointer<AVFormatContext>? else { return onEnd("Out of memory.") }
        // Asked by FFmpeg while it waits for the network, so stopping never hangs.
        context.pointee.interrupt_callback = AVIOInterruptCB(callback: { opaque in
            guard let opaque else { return 0 }
            return Unmanaged<MadeSound>.fromOpaque(opaque).takeUnretainedValue().isStopped ? 1 : 0
        }, opaque: Unmanaged.passUnretained(self).toOpaque())

        var options = options()
        var opening: UnsafeMutablePointer<AVFormatContext>? = context
        var status = avformat_open_input(&opening, source.url.isFileURL ? source.url.path : source.url.absoluteString, nil, &options)
        av_dict_free(&options)
        guard status >= 0, let opened = opening else {
            if !isStopped { onEnd(Self.text(status)) }
            return
        }
        context = opened
        defer { avformat_close_input(&opening) }
        context.pointee.max_analyze_duration = 5 * Int64(AV_TIME_BASE)
        status = avformat_find_stream_info(context, nil)
        guard status >= 0, !isStopped, let stream = pick(context) else {
            if !isStopped { onEnd(status < 0 ? Self.text(status) : "This stream has no sound.") }
            return
        }
        let index = stream.pointee.index
        for i in 0..<Int(context.pointee.nb_streams) where Int32(i) != index { context.pointee.streams[i]?.pointee.discard = AVDISCARD_ALL }

        guard let codec = avcodec_find_decoder(stream.pointee.codecpar.pointee.codec_id), let decoder = avcodec_alloc_context3(codec) else {
            return onEnd("This kind of sound can't be read.")
        }
        var ownedDecoder: UnsafeMutablePointer<AVCodecContext>? = decoder
        defer { avcodec_free_context(&ownedDecoder) }
        avcodec_parameters_to_context(decoder, stream.pointee.codecpar)
        decoder.pointee.pkt_timebase = stream.pointee.time_base
        guard avcodec_open2(decoder, codec, nil) >= 0 else { return onEnd("This kind of sound can't be read.") }

        let began = context.pointee.start_time == Self.noTime ? 0 : Double(context.pointee.start_time) / Double(AV_TIME_BASE)
        onOpen(Opened(format: context.pointee.iformat.pointee.name.map { String(cString: $0) } ?? "", startTime: began))

        let base = Double(stream.pointee.time_base.num) / Double(max(1, stream.pointee.time_base.den))
        var packet = av_packet_alloc(), frame = av_frame_alloc()
        var converter = Converter()
        defer { av_packet_free(&packet); av_frame_free(&frame); converter.free() }
        guard let packet, let frame else { return onEnd("Out of memory.") }

        var block = Data()
        var blockTime: Double?
        var next: Double?
        /// After a seek the file starts a little early.
        var skipUntil = -Double.infinity
        var ended = false

        func flush() {
            if !block.isEmpty { give(block, blockTime) }
            block = Data()
            blockTime = nil
        }
        func jump(to time: Double) {
            flush()
            if given > 0 { silence() }
            av_seek_frame(context, index, Int64(max(time, began) / base), AVSEEK_FLAG_BACKWARD)
            avcodec_flush_buffers(decoder)
            converter.free()
            skipUntil = time - 0.3
            next = nil
            ended = false
        }
        func drain() {
            while avcodec_receive_frame(decoder, frame) >= 0 {
                defer { av_frame_unref(frame) }
                let stamp = frame.pointee.best_effort_timestamp
                let time = stamp == Self.noTime ? (next ?? began) : Double(stamp) * base
                let seconds = Double(frame.pointee.nb_samples) / Double(max(1, frame.pointee.sample_rate))
                defer { next = time + seconds }
                guard time + seconds > skipUntil, let samples = converter.convert(frame), !samples.isEmpty else { continue }
                // A jump in the stream's clock (an advert, a hole): what comes now belongs somewhere else.
                if let next, abs(time - next) > 0.25 { flush() }
                if blockTime == nil { blockTime = time }
                block.append(samples)
                if block.count >= Int(Self.rate * 0.2) * 2 { flush() }
            }
        }

        if !source.live, let start = source.start, start - began > 5 { jump(to: start) }
        var failures = 0
        while wait(ended: ended) {
            if let time = takeSeek(), !source.live { jump(to: time) }
            if ended { continue }
            status = av_read_frame(context, packet)
            if status == Self.tryAgain {
                Thread.sleep(forTimeInterval: 0.02)
                continue
            }
            guard status >= 0 else {
                if isStopped { break }
                let isEnd = status == Self.endOfFile
                // A hiccup of the connection is not the end of it.
                failures += 1
                if !isEnd, failures < 4 {
                    Thread.sleep(forTimeInterval: 0.5)
                    continue
                }
                avcodec_send_packet(decoder, nil)
                drain()
                flush()
                avcodec_flush_buffers(decoder)
                silence()
                ended = true
                onEnd(isEnd && !source.live ? nil : isEnd ? "The stream ended." : Self.text(status))
                continue
            }
            failures = 0
            if packet.pointee.stream_index == index, avcodec_send_packet(decoder, packet) >= 0 { drain() }
            av_packet_unref(packet)
        }
    }

    /// The sound track the viewer hears. A playlist with several qualities has it in each of them: the smallest will do.
    private func pick(_ context: UnsafeMutablePointer<AVFormatContext>) -> UnsafeMutablePointer<AVStream>? {
        let streams = (0..<Int(context.pointee.nb_streams)).compactMap { context.pointee.streams[$0] }
            .filter { $0.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_AUDIO && $0.pointee.codecpar.pointee.sample_rate > 0 }
        guard streams.count > 1 else { return streams.first }
        let heard = source.track.flatMap { track in streams.first { Int($0.pointee.index) == track } }
        func language(_ stream: UnsafeMutablePointer<AVStream>) -> String? {
            av_dict_get(stream.pointee.metadata, "language", nil, 0).map { String(cString: $0.pointee.value) }
        }
        let isPlaylist = context.pointee.iformat.pointee.name.map { String(cString: $0) == "hls" } ?? false
        guard isPlaylist else {
            if let heard { return heard }
            if let wanted = source.language, let same = streams.first(where: { language($0) == wanted }) { return same }
            let best = av_find_best_stream(context, AVMEDIA_TYPE_AUDIO, -1, -1, nil, 0)
            return streams.first { $0.pointee.index == best } ?? streams.first
        }
        // Of the same language as the one heard, in the lightest quality that carries it.
        let wanted = heard.map(language) ?? source.language
        let same = wanted.map { wanted in streams.filter { language($0) == wanted } } ?? []
        var weight: [Int32: Int64] = [:]
        for i in 0..<Int(context.pointee.nb_programs) {
            guard let program = context.pointee.programs[i] else { continue }
            let rate = av_dict_get(program.pointee.metadata, "variant_bitrate", nil, 0).flatMap { Int64(String(cString: $0.pointee.value)) } ?? .max
            for j in 0..<Int(program.pointee.nb_stream_indexes) {
                let stream = Int32(program.pointee.stream_index[j])
                weight[stream] = min(weight[stream] ?? .max, rate)
            }
        }
        return (same.isEmpty ? streams : same).min { (weight[$0.pointee.index] ?? .max) < (weight[$1.pointee.index] ?? .max) }
    }

    /// Any sound FFmpeg decodes → 16 kHz mono 16-bit.
    private struct Converter {
        private var context: OpaquePointer?
        private var format: Int32 = -1
        private var rate: Int32 = 0
        private var channels: Int32 = 0

        mutating func free() { swr_free(&context) }

        mutating func convert(_ frame: UnsafeMutablePointer<AVFrame>) -> Data? {
            let f = frame.pointee
            if context == nil || f.format != format || f.sample_rate != rate || f.ch_layout.nb_channels != channels {
                free()
                (format, rate, channels) = (f.format, f.sample_rate, f.ch_layout.nb_channels)
                var mono = AVChannelLayout()
                av_channel_layout_default(&mono, 1)
                var from = f.ch_layout
                if from.order == AV_CHANNEL_ORDER_UNSPEC { av_channel_layout_default(&from, max(1, channels)) }
                guard swr_alloc_set_opts2(&context, &mono, AV_SAMPLE_FMT_S16, Int32(MadeSound.rate), &from, AVSampleFormat(rawValue: format), rate, 0, nil) >= 0,
                      swr_init(context) >= 0 else { free(); return nil }
            }
            let room = Int(swr_get_out_samples(context, f.nb_samples))
            guard room > 0 else { return nil }
            var out = Data(count: room * 2)
            let made = out.withUnsafeMutableBytes { raw -> Int32 in
                var plane: UnsafeMutablePointer<UInt8>? = raw.bindMemory(to: UInt8.self).baseAddress
                return frame.pointee.extended_data.withMemoryRebound(to: UnsafePointer<UInt8>?.self, capacity: Int(max(1, channels))) { input in
                    swr_convert(context, &plane, Int32(room), input, f.nb_samples)
                }
            }
            guard made > 0 else { return nil }
            out.count = Int(made) * 2
            return out
        }
    }
    #endif
}
