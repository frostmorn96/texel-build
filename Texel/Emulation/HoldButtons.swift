import SwiftUI

/// On-screen buttons latched down by a hold button: a tap keeps the button pressed and the next tap lets it go.
/// Kept apart from the finger bits (`GameInput.touchBits`) so a finger lifting off another control that shares the
/// button never drops the latch. Only the touch controls latch; controllers and the keyboard never do.
@Observable
final class TouchLatch {
    /// What the touch controls draw: the latched buttons, as libretro joypad bits. Written on the main thread.
    private(set) var latched: UInt32 = 0
    /// The same bits for the emulation thread, which reads them once per frame without observation.
    @ObservationIgnored private(set) var bits: UInt32 = 0

    func isLatched(_ button: RetroPad) -> Bool { latched & button.bit != 0 }

    /// A tap on a hold button: latches it when free, lets it go when latched. Returns whether it is now held.
    @discardableResult
    func toggle(_ button: RetroPad) -> Bool {
        set(latched ^ button.bit)
        return isLatched(button)
    }

    private static func mask(_ buttons: [RetroPad]) -> UInt32 { buttons.reduce(0) { $0 | $1.bit } }

    /// Whether every button of an extra button's combo is latched, so the combo draws held.
    func isLatched(all buttons: [RetroPad]) -> Bool {
        let mask = Self.mask(buttons)
        return mask != 0 && latched & mask == mask
    }

    /// A tap on an extra button set to stay pressed: latches its whole combo, or lets the whole combo go when it is held.
    @discardableResult
    func toggle(all buttons: [RetroPad]) -> Bool {
        let mask = Self.mask(buttons)
        set(isLatched(all: buttons) ? latched & ~mask : latched | mask)
        return isLatched(all: buttons)
    }

    func release(all buttons: [RetroPad]) {
        let mask = Self.mask(buttons)
        guard latched & mask != 0 else { return }
        set(latched & ~mask)
    }

    func release(_ button: RetroPad) {
        guard isLatched(button) else { return }
        set(latched & ~button.bit)
    }

    /// Lets every latched button go: the game paused, its menu opened, it ended, or the touch controls went away.
    func releaseAll() {
        guard latched != 0 || bits != 0 else { return }
        set(0)
    }

    private func set(_ value: UInt32) {
        bits = value
        latched = value
    }
}

/// The buttons the player chose to make hold buttons, for each console's touch controls (Game settings › Hold buttons).
@MainActor @Observable
final class HoldButtons {
    static let shared = HoldButtons()

    /// One console button the list offers, with the name and picture the touch controls give it.
    struct Choice: Identifiable, Equatable {
        let label: String
        let pad: RetroPad
        var symbol: String?
        var id: UInt32 { pad.rawValue }
    }

    @ObservationIgnored private let defaults: UserDefaults
    /// Bumped on every change, so views reading a console's buttons redraw.
    private var revision = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private static func key(_ system: GameSystem) -> String { "touch.holdButtons." + system.rawValue }

    /// The console's hold buttons as libretro joypad bits.
    func mask(for system: GameSystem) -> UInt32 {
        _ = revision
        return UInt32(truncatingIfNeeded: defaults.integer(forKey: Self.key(system)))
    }

    func holds(_ button: RetroPad, on system: GameSystem) -> Bool { mask(for: system) & button.bit != 0 }

    func set(_ button: RetroPad, holds: Bool, on system: GameSystem) {
        let old = mask(for: system)
        let new = holds ? old | button.bit : old & ~button.bit
        guard new != old else { return }
        if new == 0 { defaults.removeObject(forKey: Self.key(system)) } else { defaults.set(Int(new), forKey: Self.key(system)) }
        revision += 1
    }

    func toggle(_ button: RetroPad, on system: GameSystem) {
        set(button, holds: !holds(button, on: system), on: system)
    }

    /// The face buttons and shoulders of the console's touch controls, in the order the pad draws them. Start, Select
    /// and the d-pad stay ordinary buttons.
    static func choices(for system: GameSystem, wii: WiiController = .nunchuk, saturn3DPad: Bool = false) -> [Choice] {
        let spec = PadSpec.spec(for: system, wii: wii, saturn3DPad: saturn3DPad)
        let faces = spec.faces.compactMap { face in face.pad.map { Choice(label: face.label, pad: $0, symbol: face.symbol) } }
        let shoulders = (spec.leftShoulders + spec.rightShoulders).compactMap { key in key.pad.map { Choice(label: key.label, pad: $0) } }
        var seen = Set<UInt32>()
        return (faces + shoulders).filter { seen.insert($0.pad.rawValue).inserted }
    }

    /// The row's summary: the chosen buttons' names, or Off.
    func summary(for system: GameSystem, wii: WiiController = .nunchuk, saturn3DPad: Bool = false) -> String {
        let mask = mask(for: system)
        let names = Self.choices(for: system, wii: wii, saturn3DPad: saturn3DPad).filter { mask & $0.pad.bit != 0 }.map { $0.label.localized }
        return names.isEmpty ? "Off".localized : names.formatted(.list(type: .and, width: .narrow))
    }
}
