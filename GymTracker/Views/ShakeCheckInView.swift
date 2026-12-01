import SwiftUI
import UIKit
import CoreMotion
import OSLog

enum ShakeCheckInLog {
    static let logger = Logger(subsystem: "GymTracker", category: "ShakeCheckIn")
}

/// Listens for a shake while the checked-out Home panel is shown.
@MainActor
struct ShakeCheckInView: UIViewRepresentable {
    let onShake: () -> Void

    func makeUIView(context: Context) -> ShakeCaptureView {
        let view = ShakeCaptureView()
        view.onShake = onShake
        return view
    }

    func updateUIView(_ view: ShakeCaptureView, context: Context) {
        view.onShake = onShake
    }

    static func dismantleUIView(_ view: ShakeCaptureView, coordinator: ()) {
        view.motionMonitor.stop()
        view.resignFirstResponder()
        view.onShake = nil
    }
}

@MainActor
final class ShakeCaptureView: UIView {
    var onShake: (() -> Void)?
    let motionMonitor = ShakeMotionMonitor()

    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            ShakeCheckInLog.logger.info("listener_detached")
            motionMonitor.stop()
            resignFirstResponder()
        } else {
            ShakeCheckInLog.logger.info("listener_attached")
            motionMonitor.start { [weak self] in self?.onShake?() }
            Task { @MainActor [weak self] in
                guard let self, self.window != nil else { return }
                let becameResponder = self.becomeFirstResponder()
                ShakeCheckInLog.logger.info("uikit_responder_ready success=\(becameResponder)")
            }
        }
    }

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        guard motion == .motionShake else {
            super.motionEnded(motion, with: event)
            return
        }
        ShakeCheckInLog.logger.info("shake_recognized source=uikit")
        onShake?()
    }
}

/// Core Motion covers cases where another UIKit view owns the first responder.
@MainActor
final class ShakeMotionMonitor {
    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private var detector = ShakeMotionDetector()
    private var onShake: (() -> Void)?
    private var isMonitoring = false
    private var lastCandidateLogTime: TimeInterval = -.infinity

    func start(onShake: @escaping () -> Void) {
        self.onShake = onShake
        guard !isMonitoring else { return }
        guard manager.isDeviceMotionAvailable else {
            ShakeCheckInLog.logger.info("motion_unavailable")
            return
        }
        detector = ShakeMotionDetector()
        lastCandidateLogTime = -.infinity
        isMonitoring = true
        ShakeCheckInLog.logger.info("motion_monitor_started")
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(to: queue) { [weak self] motion, error in
            guard let motion else {
                if error != nil {
                    ShakeCheckInLog.logger.error("motion_update_failed")
                }
                return
            }
            let acceleration = motion.userAcceleration
            let timestamp = motion.timestamp
            Task { @MainActor [weak self] in
                guard let self, self.isMonitoring else { return }
                let magnitudeSquared = acceleration.x * acceleration.x
                    + acceleration.y * acceleration.y + acceleration.z * acceleration.z
                if magnitudeSquared >= 1.0 && timestamp - self.lastCandidateLogTime >= 2 {
                    self.lastCandidateLogTime = timestamp
                    ShakeCheckInLog.logger.info("motion_candidate_detected")
                }
                if self.detector.ingest(x: acceleration.x, y: acceleration.y,
                                        z: acceleration.z, at: timestamp) {
                    ShakeCheckInLog.logger.info("shake_recognized source=core_motion")
                    self.onShake?()
                }
            }
        }
    }

    func stop() {
        if isMonitoring {
            ShakeCheckInLog.logger.info("motion_monitor_stopped")
        }
        isMonitoring = false
        manager.stopDeviceMotionUpdates()
        onShake = nil
    }
}
