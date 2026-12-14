import CoreMotion
import GameController
import UIKit

/// The 3DS's gyroscope and accelerometer. They come from player 1's controller when it has motion sensors (DualSense,
/// DualShock 4, Switch Pro Controller, Joy-Con), otherwise from the phone itself, which is then held like the console.
///
/// Azahar asks for both sensors once, when the game loads, and never asks again; so the request is always granted and
/// the motion switch only decides whether real readings or a console lying still come back.
final class HandheldMotion {
    static let shared = HandheldMotion()

    enum Source: Equatable { case phone, controller }

    private let motion = CMMotionManager()
    private let lock = NSLock()
    private var enabled = false
    private var paused = false
    private var running = false
    private var requested: Set<UInt32> = []
    private var controller: GCController?
    /// Quarter turns of the interface counter-clockwise from portrait.
    private var rotation = 0
    private var orientationObserver: NSObjectProtocol?

    /// Where the readings come from now, or nil when there is no sensor at all (the simulator without a controller).
    var source: Source? {
        lock.withLock { currentSource }
    }

    private var currentSource: Source? {
        if let motion = controller?.motion, motion.hasRotationRate || motion.hasGravityAndUserAcceleration { return .controller }
        return motion.isDeviceMotionAvailable ? .phone : nil
    }

    /// Called on the main thread when a 3DS game starts, pauses, resumes or stops, and when its switch changes.
    func configure(enabled: Bool, paused: Bool = false, running: Bool = true) {
        lock.withLock {
            self.enabled = enabled
            self.paused = paused
            self.running = running
            if !running { requested.removeAll() }
            update()
        }
        if running && orientationObserver == nil {
            orientationObserver = NotificationCenter.default.addObserver(forName: UIDevice.orientationDidChangeNotification,
                                                                         object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.readOrientation() }
            }
        } else if !running, let orientationObserver {
            NotificationCenter.default.removeObserver(orientationObserver)
            self.orientationObserver = nil
        }
        if running { MainActor.assumeIsolated { readOrientation() } }
    }

    /// Player 1's controller; its motion sensors are used instead of the phone's when it has them.
    func use(controller: GCController?) {
        lock.withLock {
            guard controller !== self.controller else { return }
            self.controller = controller
            update()
        }
    }

    @MainActor private func readOrientation() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.first as? UIWindowScene
        let turns = switch scene?.effectiveGeometry.interfaceOrientation {
        case .landscapeRight: 1
        case .portraitUpsideDown: 2
        case .landscapeLeft: 3
        default: 0
        }
        lock.withLock { rotation = turns }
    }

    func request(port: UInt32, action: UInt32) -> Bool {
        lock.withLock {
            guard port == 0, action < 4 else { return false }
            if action % 2 == 0 { requested.insert(action) } else { requested.remove(action - 1) }
            update()
            return true
        }
    }

    /// Starts the sensors the game asked for while it runs with motion on, and stops them otherwise.
    private func update() {
        let wanted = enabled && running && !paused && !requested.isEmpty
        let source = currentSource
        if wanted && source == .phone {
            if !motion.isDeviceMotionActive {
                motion.deviceMotionUpdateInterval = 1 / 60.0
                motion.startDeviceMotionUpdates()
            }
        } else if motion.isDeviceMotionActive { motion.stopDeviceMotionUpdates() }
        // The core asks from its own thread; controllers are switched on the main thread.
        let chosen = wanted && source == .controller ? controller : nil
        DispatchQueue.main.async {
            for connected in GCController.controllers() {
                guard let sensors = connected.motion, sensors.sensorsRequireManualActivation else { continue }
                let active = connected === chosen
                if sensors.sensorsActive != active { sensors.sensorsActive = active }
            }
        }
    }

    /// Libretro sensor ids 0-2 are the accelerometer in g, 3-5 the gyroscope in radians per second, on the 3DS's axes.
    func value(port: UInt32, id: UInt32) -> Float {
        guard port == 0, id < 6 else { return 0 }
        let reading: (acceleration: SIMD3<Double>, rotation: SIMD3<Double>)? = lock.withLock {
            guard enabled, running, !paused else { return nil }
            switch currentSource {
            case .controller:
                guard let sensors = controller?.motion else { return nil }
                let a = sensors.hasGravityAndUserAcceleration
                    ? SIMD3(sensors.gravity.x + sensors.userAcceleration.x, sensors.gravity.y + sensors.userAcceleration.y,
                            sensors.gravity.z + sensors.userAcceleration.z)
                    : SIMD3(sensors.acceleration.x, sensors.acceleration.y, sensors.acceleration.z)
                let r = sensors.hasRotationRate ? SIMD3(sensors.rotationRate.x, sensors.rotationRate.y, sensors.rotationRate.z) : .zero
                // A controller held in front of you has the axes of a phone held upright, whatever the screen does.
                return (Self.consoleAxes(a, rotation: 0), Self.consoleAxes(r, rotation: 0))
            case .phone:
                guard let sample = motion.deviceMotion else { return nil }
                let a = SIMD3(sample.gravity.x + sample.userAcceleration.x, sample.gravity.y + sample.userAcceleration.y,
                              sample.gravity.z + sample.userAcceleration.z)
                let r = SIMD3(sample.rotationRate.x, sample.rotationRate.y, sample.rotationRate.z)
                return (Self.consoleAxes(a, rotation: rotation), Self.consoleAxes(r, rotation: rotation))
            case nil: return nil
            }
        }
        // Off, paused or without sensors: the console lies still on a table.
        let values = reading ?? (SIMD3(0, -1, 0), .zero)
        let vector = id < 3 ? values.acceleration : values.rotation
        return Float(vector[Int(id % 3)])
    }

    /// From the phone's axes (x right, y toward the top edge, z out of the screen) to the 3DS's (x left, y out of the
    /// lower screen, z toward the hinge), with the picture turned `rotation` quarter turns counter-clockwise. The same
    /// mapping as Azahar's Android version.
    static func consoleAxes(_ phone: SIMD3<Double>, rotation: Int) -> SIMD3<Double> {
        switch rotation & 3 {
        case 1: SIMD3(phone.y, phone.z, phone.x)
        case 2: SIMD3(phone.x, phone.z, -phone.y)
        case 3: SIMD3(-phone.y, phone.z, -phone.x)
        default: SIMD3(-phone.x, phone.z, phone.y)
        }
    }
}
