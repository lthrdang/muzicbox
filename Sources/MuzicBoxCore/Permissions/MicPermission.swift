import AVFoundation
import Foundation

/// Microphone (TCC) permission. Requires NSMicrophoneUsageDescription in the app's Info.plist —
/// without it, macOS kills the process on the first input access.
public enum MicPermission: String, Sendable {
    case notDetermined = "Chưa hỏi"
    case granted = "Đã cho phép"
    case denied = "Bị từ chối"
    case restricted = "Bị hạn chế"

    public static var current: MicPermission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    /// Shows the system prompt if needed. Completion runs on the main queue.
    public static func request(_ completion: @escaping (MicPermission) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { _ in
            DispatchQueue.main.async { completion(current) }
        }
    }

    /// Opens System Settings → Privacy & Security → Microphone.
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
}
