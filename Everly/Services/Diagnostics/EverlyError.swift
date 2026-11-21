import Foundation

/// Errors crossing a feature boundary. Associated values must never contain secrets.
enum EverlyError: Error, Equatable, LocalizedError {
    case storageUnavailable
    case persistenceFailed
    case itemNotFound
    case characterDefinitionLocked
    case invalidInput(String)
    case mediaFileMissing
    case mediaWriteFailed
    case mediaDeleteFailed
    case microphonePermissionDenied
    case audioRecordingFailed
    case audioRecordingTooShort
    case audioRecordingTooLarge
    case invalidAudioData
    case audioPlaybackFailed
    case ttsVoiceRequired

    var errorDescription: String? {
        switch self {
        case .storageUnavailable:
            AppLocalization.string("本地存储暂不可用，请稍后重试。")
        case .persistenceFailed:
            AppLocalization.string("内容未能保存，请重试。")
        case .itemNotFound:
            AppLocalization.string("内容不存在或已被删除。")
        case .characterDefinitionLocked:
            AppLocalization.string("角色已锁定，只能调整活动设置。")
        case .invalidInput(let reason):
            reason
        case .mediaFileMissing:
            AppLocalization.string("媒体文件不存在。")
        case .mediaWriteFailed:
            AppLocalization.string("媒体文件未能保存。")
        case .mediaDeleteFailed:
            AppLocalization.string("媒体文件未能删除。")
        case .microphonePermissionDenied:
            AppLocalization.string("麦克风权限未开启，请在系统设置中允许访问。")
        case .audioRecordingFailed:
            AppLocalization.string("无法录制语音，请重试。")
        case .audioRecordingTooShort:
            AppLocalization.string("录音时间太短，请重新录制。")
        case .audioRecordingTooLarge:
            AppLocalization.string("录音过大，请缩短后重试。")
        case .invalidAudioData:
            AppLocalization.string("语音文件无效或不受支持。")
        case .audioPlaybackFailed:
            AppLocalization.string("无法播放这条语音。")
        case .ttsVoiceRequired:
            AppLocalization.string("请先为角色配置 TTS Voice。")
        }
    }
}

enum FeatureLoadState: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)
}
