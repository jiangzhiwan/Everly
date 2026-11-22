import SwiftUI

struct VoiceCallView: View {
    let title: String
    let session: VoiceCallSession
    let onClose: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Image(systemName: "phone.circle")
                    .font(.system(size: 45, weight: .light))
                    .foregroundStyle(EverlyTheme.textPrimary)
                    .frame(width: 86, height: 76)
                    .everlySurface(tint: EverlyTheme.blueSoft, radius: 22)
                    .overlay(alignment: .bottomTrailing) {
                        EverlyFloralCorner().frame(width: 24, height: 24).padding(3)
                    }
                    .accessibilityHidden(true)
                Text(title)
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)

                Text(status)
                    .font(.headline)
                    .foregroundStyle(EverlyTheme.textSecondary)
                    .accessibilityIdentifier("chat.call.phase")
                if case .failed(let reason) = session.phase {
                    Text(reason)
                        .foregroundStyle(EverlyTheme.destructive)
                        .multilineTextAlignment(.center)
                }
                if session.isConnected {
                    EverlyButton(role: .quiet, action: session.toggleSpeaker) {
                        Label(session.speakerEnabled ? "扬声器已开启" : "扬声器", systemImage: "speaker.wave.2")
                    }
                    .accessibilityIdentifier("chat.call.speaker")
                }
                EverlyButton(role: .prominent, action: onClose) {
                    Label(endsCall ? "结束通话" : "关闭", systemImage: endsCall ? "phone.down" : "xmark")
                }
                .accessibilityIdentifier("chat.call.end")
            }
            .frame(maxWidth: .infinity)
            .padding(EverlyMetrics.pagePadding)
            .everlySurface(tint: EverlyTheme.blueSoft, radius: 20)
            .padding(.horizontal, EverlyMetrics.pagePadding)
            .padding(.vertical, 54)
        }
        .everlyPageBackground()
        .onDisappear { session.end() }
    }

    private var endsCall: Bool { session.isConnected || session.phase == .preparing }

    private var status: LocalizedStringKey {
        switch session.phase {
        case .idle, .preparing: "正在接通"
        case .listening: "正在聆听"
        case .processing: "正在处理语音"
        case .responding: "正在回应"
        case .interrupted: "已打断回应"
        case .ended: "通话已结束"
        case .failed: "通话中断"
        }
    }
}
