import AVFoundation
import UIKit

enum CameraAccessResult: Equatable, Sendable {
    case granted
    case unavailable
    case denied
}

protocol CameraAccessAuthorizing: Sendable {
    func requestAccess() async -> CameraAccessResult
}

struct CameraAccessService: CameraAccessAuthorizing, Sendable {
    func requestAccess() async -> CameraAccessResult {
        let isAvailable = await MainActor.run {
            UIImagePickerController.isSourceTypeAvailable(.camera)
        }
        guard isAvailable else { return .unavailable }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return .granted
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video) ? .granted : .denied
        case .denied, .restricted:
            return .denied
        @unknown default:
            return .denied
        }
    }
}
