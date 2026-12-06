import AppKit
import SwiftUI

/// Action and voice phases retained for existing runtime projections.
/// These phases no longer trigger an on-screen notification.
enum RemoteActionHUDState: Equatable {
    case pending
    case voiceStarting
    case voiceAudioReady
    case recording
    case ending
    case queued
    case success
    case failure

    var title: String {
        switch self {
        case .pending: return "识别中"
        case .voiceStarting: return "等待输入法"
        case .voiceAudioReady: return "音频已就绪"
        case .recording: return "正在语音中"
        case .ending: return "收尾中"
        case .queued: return "已排队"
        case .success: return "已执行"
        case .failure: return "执行失败"
        }
    }

    var color: NSColor {
        switch self {
        case .recording, .success:
            return NSColor(KeymapConsolePalette.green)
        case .pending, .voiceStarting, .voiceAudioReady, .ending, .queued:
            return NSColor(srgbRed: 1, green: 0.80, blue: 0.28, alpha: 1)
        case .failure:
            return NSColor(srgbRed: 1, green: 0.42, blue: 0.42, alpha: 1)
        }
    }

}

/// Silent presentation boundary: normal remote actions must never obscure
/// the foreground app, including during voice input. Retain the event API
/// so disabling visual feedback cannot alter gesture or voice lifecycles.
final class RemoteActionHUD {
    func show(
        button: RemoteButton,
        gesture: String,
        action: String,
        state: RemoteActionHUDState,
        keepsVisible: Bool = false
    ) {
        // Intentionally silent: no panel, timer, or dispatch to the main queue.
    }

    func dismiss() {
        // Nothing is presented or scheduled.
    }
}
