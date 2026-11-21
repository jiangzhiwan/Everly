import AVFoundation

struct MicrophoneAccessService: MicrophoneAccessAuthorizing, Sendable {
    func requestAccess() async -> MicrophoneAccessResult {
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted:
                return .granted
            case .denied:
                return .denied
            case .undetermined:
                return await withCheckedContinuation { continuation in
                    AVAudioApplication.requestRecordPermission { granted in
                        continuation.resume(returning: granted ? .granted : .denied)
                    }
                }
            @unknown default:
                return .denied
            }
        }
        return .denied
    }
}
