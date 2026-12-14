import SwiftUI
import UIKit

/// Texel Labs › Slide between buttons: a thumb slides from one face button to the next without lifting, as it does on
/// the d-pad. A finger keeps its own touch (UIKit sends every move to the button it went down on); this tracker finds
/// the face buttons under it on each move, presses those and lets go of the ones it left. Resting in the gap between
/// two buttons presses both. Hold buttons stay out of it: only a tap that starts on one latches it.
@Observable
final class FaceButtonSlide {
    /// How far past a button's edge a finger still counts, so the gap between two buttons presses both.
    static let reach: CGFloat = 14

    /// The face buttons a finger is pressing through this tracker, as libretro joypad bits; the buttons draw pressed
    /// from it. Written on the main thread.
    private(set) var pressed: UInt32 = 0

    @ObservationIgnored private unowned let input: GameInput
    @ObservationIgnored private var members: [Member] = []
    @ObservationIgnored private var fingers: [ObjectIdentifier: UInt32] = [:]
    @ObservationIgnored private var counts: [UInt32: Int] = [:]

    private struct Member {
        weak var view: UIView?
        let button: RetroPad
    }

    init(input: GameInput) {
        self.input = input
    }

    func isPressed(_ button: RetroPad) -> Bool { pressed & button.bit != 0 }

    /// A face button's touch surface, while it is on screen.
    func register(_ view: UIView, button: RetroPad) {
        members.removeAll { $0.view == nil || $0.view === view }
        members.append(Member(view: view, button: button))
    }

    func unregister(_ view: UIView) {
        members.removeAll { $0.view == nil || $0.view === view }
    }

    /// The buttons a point presses, from the frames of the buttons on screen (window coordinates). A point on a button
    /// presses that button alone; a point in the gap between buttons, within `reach` of them, presses each of them.
    static func buttons(at point: CGPoint, in frames: [(button: RetroPad, frame: CGRect)]) -> UInt32 {
        let inside = frames.filter { $0.frame.contains(point) }
        let hits = inside.isEmpty ? frames.filter { $0.frame.insetBy(dx: -reach, dy: -reach).contains(point) } : inside
        return hits.reduce(0) { $0 | $1.button.bit }
    }

    @MainActor private var frames: [(button: RetroPad, frame: CGRect)] {
        members.compactMap { member in
            guard let view = member.view, view.window != nil, !view.isHidden else { return nil }
            // Hold buttons latch on a tap of their own; a passing finger never presses them.
            if HoldButtons.shared.holds(member.button, on: input.system) { return nil }
            return (member.button, view.convert(view.bounds, to: nil))
        }
    }

    /// A finger went down or moved, at a point in window coordinates.
    @MainActor func move(_ finger: ObjectIdentifier, to point: CGPoint) {
        update(finger, to: Self.buttons(at: point, in: frames))
    }

    /// A finger lifted or its touch was cancelled.
    @MainActor func lift(_ finger: ObjectIdentifier, cancelled: Bool) {
        guard let held = fingers[finger] else { return }
        apply(finger, 0)
        fingers[finger] = nil
        if held != 0 && !cancelled { PadHaptics.release() }
    }

    /// Lets every finger's buttons go (the game ended or the controls were reset).
    func reset() {
        for finger in Array(fingers.keys) { apply(finger, 0) }
        fingers = [:]
    }

    /// Sets one finger's buttons. Two fingers on one button press it once and let go when both have left.
    @MainActor func update(_ finger: ObjectIdentifier, to next: UInt32) {
        let (isNew, old) = apply(finger, next)
        // A click when the finger lands on a button, a lighter detent each time it slides onto another.
        if next & ~old != 0 {
            if isNew || old == 0 { PadHaptics.press() } else { PadHaptics.direction() }
        }
    }

    /// Presses and lets go of the console buttons for one finger's change. Returns whether the finger is new and the
    /// buttons it held before.
    @discardableResult
    private func apply(_ finger: ObjectIdentifier, _ next: UInt32) -> (isNew: Bool, old: UInt32) {
        let isNew = fingers[finger] == nil
        let old = fingers[finger] ?? 0
        fingers[finger] = next
        guard next != old else { return (isNew, old) }
        var changed = pressed
        for raw in 0..<UInt32(16) {
            let bit: UInt32 = 1 << raw
            guard let button = RetroPad(rawValue: raw) else { continue }
            if next & bit != 0 && old & bit == 0 {
                counts[raw, default: 0] += 1
                if counts[raw] == 1 { input.setTouch(button, pressed: true); changed |= bit }
            } else if old & bit != 0 && next & bit == 0 {
                counts[raw, default: 1] -= 1
                if counts[raw, default: 0] <= 0 {
                    counts[raw] = nil
                    input.setTouch(button, pressed: false)
                    changed &= ~bit
                }
            }
        }
        if changed != pressed { pressed = changed }
        return (isNew, old)
    }
}

/// Where a face button's touch surface sends its finger while sliding is on.
struct PadSlide {
    let tracker: FaceButtonSlide
    let button: RetroPad
}
