import Foundation
import Libmpv

/// mpv's software render API (`vo=libmpv` + `MPV_RENDER_API_TYPE_SW`): mpv hands over each frame and
/// it is scaled on the CPU into a caller-supplied BGRX buffer. Used for seek-bar thumbnails and for
/// feeding picture in picture, never for the main on-screen picture.
///
/// Threading: `onFrame`, `draw` and `invalidate` all run on the queue given at init. mpv's update
/// callback only hops onto that queue; it never calls back into mpv.
final class MPVSoftwareRenderer {
    private final class Box {
        weak var renderer: MPVSoftwareRenderer?
    }

    private var context: OpaquePointer?
    private let queue: DispatchQueue
    private let box = Box()
    private static let apiType = strdup("sw")
    private static let pixelFormat = strdup("bgr0")

    /// Called on the queue when mpv has a new frame. The receiver must call `draw` (mpv waits for it).
    var onFrame: (() -> Void)?

    /// Must be created after `mpv_initialize`. Only one render context can exist per mpv handle.
    init?(handle: OpaquePointer, queue: DispatchQueue) {
        self.queue = queue
        var params = [
            mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: UnsafeMutableRawPointer(Self.apiType)),
            mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
        ]
        var created: OpaquePointer?
        guard mpv_render_context_create(&created, handle, &params) >= 0, let created else { return nil }
        context = created
        box.renderer = self
        mpv_render_context_set_update_callback(created, { raw in
            guard let raw else { return }
            let box = Unmanaged<Box>.fromOpaque(raw).takeUnretainedValue()
            guard let renderer = box.renderer else { return }
            renderer.queue.async { renderer.updated() }
        }, Unmanaged.passUnretained(box).toOpaque())
    }

    private func updated() {
        guard let context else { return }
        let flags = mpv_render_context_update(context)
        if flags & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 { onFrame?() }
    }

    /// Draws the current frame (video, subtitles) scaled to fit `width` × `height`, 4 bytes per pixel
    /// in B, G, R, unused order. Queue only.
    @discardableResult
    func draw(into pointer: UnsafeMutableRawPointer, width: Int, height: Int, stride: Int) -> Bool {
        guard let context, width > 0, height > 0, stride >= width * 4 else { return false }
        var size: [Int32] = [Int32(width), Int32(height)]
        var stride = stride
        return size.withUnsafeMutableBytes { sizePointer in
            withUnsafeMutableBytes(of: &stride) { stridePointer in
                var params = [
                    mpv_render_param(type: MPV_RENDER_PARAM_SW_SIZE, data: sizePointer.baseAddress),
                    mpv_render_param(type: MPV_RENDER_PARAM_SW_FORMAT, data: UnsafeMutableRawPointer(Self.pixelFormat)),
                    mpv_render_param(type: MPV_RENDER_PARAM_SW_STRIDE, data: stridePointer.baseAddress),
                    mpv_render_param(type: MPV_RENDER_PARAM_SW_POINTER, data: pointer),
                    mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                ]
                return mpv_render_context_render(context, &params) >= 0
            }
        }
    }

    /// Frees the render context. Call on the queue, before `mpv_terminate_destroy`.
    func invalidate() {
        guard let context else { return }
        self.context = nil
        onFrame = nil
        box.renderer = nil
        mpv_render_context_set_update_callback(context, nil, nil)
        mpv_render_context_free(context)
    }

    deinit {
        // The owner calls `invalidate()` first; this only covers an early failure path.
        if let context {
            mpv_render_context_set_update_callback(context, nil, nil)
            mpv_render_context_free(context)
        }
    }
}
