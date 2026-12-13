import Foundation

extension PlayerEngine {
    /// An engine that cannot record ignores the request.
    func setStreamRecord(_ path: String?) {}
}

#if canImport(Libmpv)
extension MPVEngine {
    /// Points mpv's `stream-record` at `path`: the packets the demuxer reads are written there without
    /// re-encoding, in the container the file extension names. Nil stops and closes the file.
    ///
    /// mpv overwrites the file whenever a demuxer starts recording to it, so give every (re)open of the
    /// stream its own path.
    func setStreamRecord(_ path: String?) {
        setStringProperty("stream-record", path ?? "")
    }
}
#endif
