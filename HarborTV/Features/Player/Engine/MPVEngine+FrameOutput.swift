import CoreGraphics
import CoreVideo
import Foundation
import Libmpv

/// Software-rendered frames for picture in picture: owns the render context and a pixel buffer pool.
/// Lives apart from the engine so teardown can finish after the engine itself is gone.
final class MPVFrameOutput: @unchecked Sendable {
    /// True while mpv renders into pixel buffers instead of the Metal layer. Main thread only.
    fileprivate(set) var isOn = false
    /// Hardware decoding was moved to its copy-back variant for the software renderer. Command queue only.
    fileprivate var switchedHwdec = false

    private let queue = DispatchQueue(label: "harbor.mpv.frames", qos: .userInteractive)
    // Queue only.
    private var renderer: MPVSoftwareRenderer?
    private var handler: ((CVPixelBuffer) -> Void)?
    private var pool: CVPixelBufferPool?
    private var poolSize = (width: 0, height: 0)
    private var display = (width: 0, height: 0)
    private var dead = false
    private let scratch = UnsafeMutableRawPointer.allocate(byteCount: 16 * 16 * 4, alignment: 16)
    /// The picture-in-picture window is never wider than this many pixels.
    private static let maxWidth = 960

    deinit { scratch.deallocate() }

    /// Creates the render context on first use. Returns false when mpv refuses or the engine is shutting down.
    fileprivate func start(handle: OpaquePointer, display size: (width: Int, height: Int), handler: ((CVPixelBuffer) -> Void)?) -> Bool {
        queue.sync {
            guard !dead else { return false }
            if renderer == nil {
                guard let created = MPVSoftwareRenderer(handle: handle, queue: queue) else { return false }
                created.onFrame = { [weak self] in self?.draw() }
                renderer = created
            }
            if size.width > 1, size.height > 1 { display = size }
            self.handler = handler
            return true
        }
    }

    fileprivate func stop() {
        queue.async { self.handler = nil }
    }

    /// Blocks until the render context is freed. Called right before `mpv_terminate_destroy`.
    func invalidate() {
        queue.sync {
            dead = true
            handler = nil
            renderer?.invalidate()
            renderer = nil
            pool = nil
        }
    }

    private func draw() {
        guard let renderer else { return }
        // mpv waits for every frame to be drawn, wanted or not.
        guard let handler, display.width > 1, display.height > 1 else {
            renderer.draw(into: scratch, width: 16, height: 16, stride: 64)
            return
        }
        let width = min(display.width, Self.maxWidth) & ~1
        let height = max(Int((Double(width) * Double(display.height) / Double(display.width)).rounded()) & ~1, 2)
        if pool == nil || poolSize != (width, height) {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ]
            var created: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey: 3] as CFDictionary,
                                    attributes as CFDictionary, &created)
            pool = created
            poolSize = (width, height)
        }
        var buffer: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer,
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess,
              let base = CVPixelBufferGetBaseAddress(buffer) else {
            renderer.draw(into: scratch, width: 16, height: 16, stride: 64)
            return
        }
        let drawn = renderer.draw(into: base, width: width, height: height, stride: CVPixelBufferGetBytesPerRow(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        if drawn { handler(buffer) }
    }
}

extension MPVEngine {
    /// True while mpv renders into pixel buffers (picture in picture) instead of the Metal layer. Main thread only.
    var isFrameOutput: Bool { frameOutput.isOn }

    /// Switches between the on-screen Metal output and software-rendered pixel buffers (the only thing
    /// picture in picture can show). `handler` runs on a private queue, once per frame, with a BGRA buffer
    /// at most 960 px wide. mpv only builds its video output together with the video track, so the track is
    /// switched off and on again; sound keeps playing. `fallbackSize` is the picture's size in case mpv
    /// cannot say; `onFailure` runs on the main thread when mpv refuses the software renderer.
    /// Main thread only.
    func setFrameOutput(_ on: Bool, fallbackSize: CGSize = .zero, handler: ((CVPixelBuffer) -> Void)? = nil,
                        onFailure: (() -> Void)? = nil) {
        let frames = frameOutput
        guard on != frames.isOn else { return }
        frames.isOn = on
        performOnCore { handle in
            func set(_ name: String, _ value: String) { mpv_set_property_string(handle, name, value) }
            if on {
                // The display size (after aspect overrides), read before the video output goes away.
                var width: Int64 = 0, height: Int64 = 0
                mpv_get_property(handle, "dwidth", MPV_FORMAT_INT64, &width)
                mpv_get_property(handle, "dheight", MPV_FORMAT_INT64, &height)
                var size = (width: Int(width), height: Int(height))
                if size.width <= 1 || size.height <= 1 { size = (Int(fallbackSize.width), Int(fallbackSize.height)) }
                // `vo=libmpv` fails to start without a render context, so the context comes first.
                guard frames.start(handle: handle, display: size, handler: handler) else {
                    DispatchQueue.main.async {
                        frames.isOn = false
                        onFailure?()
                    }
                    return
                }
                // The software renderer cannot read VideoToolbox surfaces directly.
                if let current = mpv_get_property_string(handle, "hwdec") {
                    if String(cString: current) == "videotoolbox" {
                        frames.switchedHwdec = true
                        set("hwdec", "videotoolbox-copy")
                    }
                    mpv_free(current)
                }
            } else {
                frames.stop()
                if frames.switchedHwdec {
                    frames.switchedHwdec = false
                    set("hwdec", "videotoolbox")
                }
            }
            set("vo", on ? "libmpv" : "gpu-next")
            set("vid", "no")
            set("vid", "auto")
        }
    }
}
