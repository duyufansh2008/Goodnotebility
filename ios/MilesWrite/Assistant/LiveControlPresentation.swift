import Foundation

/// Names describe the user's requested control and its actual UI state, not
/// whether the microphone is actively recording or a reply is being spoken.
struct LiveControlPresentation: Equatable {
    let icon: String
    let action: String
    let state: String
    let identifier: String

    static func readAloud(enabled: Bool) -> Self {
        .init(icon: enabled ? "speaker.wave.2.fill" : "speaker.slash",
              action: enabled ? "关闭朗读" : "开启朗读",
              state: enabled ? "朗读已开启" : "朗读已关闭",
              identifier: "live-read-aloud-control")
    }

    static func input(keyboardShown: Bool) -> Self {
        // keyboard=false may also be a typed request awaiting its reply.
        // Do not describe that transient state as an active microphone.
        .init(icon: keyboardShown ? "mic.fill" : "keyboard",
              action: keyboardShown ? "改用语音输入" : "改用键盘输入",
              state: keyboardShown ? "键盘输入已展开" : "键盘输入已收起",
              identifier: "live-input-mode-control")
    }
}
