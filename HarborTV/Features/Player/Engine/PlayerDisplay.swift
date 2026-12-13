import AVKit
import CoreMedia
import UIKit

/// Asks tvOS to switch the TV to the video's frame rate and dynamic range ("Match Content" in tvOS Settings).
@MainActor
enum PlayerDisplay {
    /// True when the Apple TV and the connected display can show HDR in the current video mode.
    static var supportsHDR: Bool { AVPlayer.eligibleForHDRPlayback }

    private static var window: UIWindow? { PlayerWindow.main }

    /// The window's display manager. The simulator's windows do not implement it, so check before asking.
    private static var manager: AVDisplayManager? {
        guard let window, window.responds(to: NSSelectorFromString("avDisplayManager")) else { return nil }
        return window.avDisplayManager
    }

    static func match(video: PlayerVideoParams, fps: Double, hdrOutput: Bool) {
        guard let manager, manager.isDisplayCriteriaMatchingEnabled else { return }
        let hdr = hdrOutput && video.isHDR
        var extensions: [CFString: Any] = [:]
        if hdr {
            extensions[kCMFormatDescriptionExtension_ColorPrimaries] = kCMFormatDescriptionColorPrimaries_ITU_R_2020
            extensions[kCMFormatDescriptionExtension_TransferFunction] = video.gamma == "hlg"
                ? kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG : kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ
            extensions[kCMFormatDescriptionExtension_YCbCrMatrix] = kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
        } else {
            extensions[kCMFormatDescriptionExtension_ColorPrimaries] = kCMFormatDescriptionColorPrimaries_ITU_R_709_2
            extensions[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_ITU_R_709_2
            extensions[kCMFormatDescriptionExtension_YCbCrMatrix] = kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
        }
        var description: CMFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: kCMVideoCodecType_HEVC,
                                       width: Int32(max(16, video.width)), height: Int32(max(16, video.height)),
                                       extensions: extensions as CFDictionary, formatDescriptionOut: &description)
        guard let description else { return }
        manager.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: standardRate(fps), formatDescription: description)
    }

    static func reset() {
        manager?.preferredDisplayCriteria = nil
    }

    /// Snaps a measured frame rate to the nearest broadcast rate; 0 leaves the refresh rate alone.
    private static func standardRate(_ fps: Double) -> Float {
        guard fps > 10 else { return 0 }
        let rates: [Double] = [23.976, 24, 25, 29.97, 30, 50, 59.94, 60]
        let nearest = rates.min { abs($0 - fps) < abs($1 - fps) } ?? fps
        return abs(nearest - fps) < 0.6 ? Float(nearest) : 0
    }
}
