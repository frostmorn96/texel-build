import Foundation
import GameController

// What opens Texel's in-game menu from a controller, and which on-screen buttons show while playing with one (the owner's
// request, Dec 2026, playing on the folded iPhone Duo with a controller: "give the controller access to the menu button so
// users can assign a button … to open the in-game menu", and let players hide the rewind and menu buttons or reveal the
// menu button with a tap).

/// A physical controller button that can open the game menu.
enum MenuTriggerButton: UInt8, CaseIterable, Hashable {
    /// Menu, Options on a DualSense, + on a Switch Pro Controller: the game's Start.
    case menu
    /// View on Xbox, Create on a DualSense, − on a Switch Pro Controller: the game's Select.
    case options
    /// The Xbox, PS or Home button.
    case home
    /// The stick clicks.
    case l3, r3

    var bit: UInt8 { 1 << rawValue }

    /// The mapping-editor button this physical button is, if any. Menu and Home aren't remappable.
    var padSource: PadSource? {
        switch self {
        case .options: .options
        case .l3: .l3
        case .r3: .r3
        case .menu, .home: nil
        }
    }

    func isPressed(on pad: GCExtendedGamepad) -> Bool {
        switch self {
        case .menu: pad.buttonMenu.isPressed
        case .options: pad.buttonOptions?.isPressed == true
        case .home: pad.buttonHome?.isPressed == true
        case .l3: pad.leftThumbstickButton?.isPressed == true
        case .r3: pad.rightThumbstickButton?.isPressed == true
        }
    }

    /// The buttons this controller has. Menu is always there on a full controller.
    static func available(on pad: GCExtendedGamepad?) -> Set<Self> {
        guard let pad else { return [.menu] }
        var buttons: Set<Self> = [.menu]
        if pad.buttonOptions != nil { buttons.insert(.options) }
        if pad.buttonHome != nil { buttons.insert(.home) }
        if pad.leftThumbstickButton != nil { buttons.insert(.l3) }
        if pad.rightThumbstickButton != nil { buttons.insert(.r3) }
        return buttons
    }

    static func held(on pad: GCExtendedGamepad, among buttons: Set<Self>) -> Set<Self> {
        buttons.filter { $0.isPressed(on: pad) }
    }
}

/// What opens Texel's in-game menu from a controller. Settings › Controller sets it for every game; a mapping profile
/// can choose its own.
enum MenuTrigger: String, Codable, CaseIterable, Identifiable {
    /// Hold Menu (a tap is the game's Start). The behaviour before this setting.
    case menuButton
    /// Press Home (Xbox, PS or Home button).
    case home
    /// Press Options / View (Create on a DualSense, − on a Switch Pro Controller).
    case options
    /// Press Select and Start together (View + Menu, Create + Options, − and +).
    case selectStart
    /// Press both sticks in (L3 + R3).
    case stickClicks
    /// Hold Select for about a second (a tap is still the game's Select).
    case holdSelect

    var id: Self { self }

    static let preferenceKey = "controller.menuTrigger"

    /// The choice in Settings; Hold Menu when none was made.
    static func global(_ defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .menuButton
    }

    var title: String {
        switch self {
        case .menuButton: "Hold Menu"
        case .home: "Home button"
        case .options: "Options / View button"
        case .selectStart: "Select + Start"
        case .stickClicks: "L3 + R3"
        case .holdSelect: "Hold Select"
        }
    }

    var summary: String {
        switch self {
        case .menuButton: "Hold the Menu button. A quick press is the game's Start."
        case .home: "The Xbox, PS or Home button. Not every controller has one."
        case .options: "View on Xbox, Create on PlayStation, − on Switch. It no longer reaches the game."
        case .selectStart: "Press both together. Each one alone still reaches the game, and Menu becomes a plain Start."
        case .stickClicks: "Press both sticks in together. Each one alone still reaches the game."
        case .holdSelect: "Hold Select (View, Create or −) for a second. A quick press is the game's Select."
        }
    }

    /// The physical buttons this choice needs.
    var buttons: Set<MenuTriggerButton> {
        switch self {
        case .menuButton: [.menu]
        case .home: [.home]
        case .options, .holdSelect: [.options]
        case .selectStart: [.options, .menu]
        case .stickClicks: [.l3, .r3]
        }
    }

    /// Two buttons pressed together.
    var isChord: Bool { self == .selectStart || self == .stickClicks }

    /// The choice that works on a controller with these buttons: a controller without them keeps Hold Menu, so the menu is
    /// never out of reach.
    func resolved(available: Set<MenuTriggerButton>) -> Self {
        buttons.isSubset(of: available) ? self : .menuButton
    }

    /// Mapping-editor buttons that this choice takes from the game, wholly (Options) or in part (a chord, hold Select).
    var sharedSources: [PadSource] {
        switch self {
        case .menuButton, .home: []
        case .options, .selectStart, .holdSelect: [.options]
        case .stickClicks: [.l3, .r3]
        }
    }

    /// A note for the mapping editor next to a button the menu also uses, or nil.
    func note(for source: PadSource) -> String? {
        guard sharedSources.contains(source) else { return nil }
        switch self {
        case .options: return "Opens Texel's menu, so the game doesn't get it."
        case .selectStart: return "With Start, opens Texel's menu. Alone it reaches the game."
        case .stickClicks: return "With the other stick click, opens Texel's menu. Alone it reaches the game."
        case .holdSelect: return "Held for a second, opens Texel's menu. A quick press reaches the game."
        case .menuButton, .home: return nil
        }
    }
}

extension MappingProfile {
    /// The profile's own choice, or Settings'.
    func menuTrigger(global: MenuTrigger = .global()) -> MenuTrigger { menuTrigger ?? global }
}

/// Watches the buttons that open the game menu and decides what the game may see. Pure logic, run on the main thread by
/// `ControllerManager`, so it can be tested without a controller.
///
/// - A chord (Select + Start, L3 + R3): the first button is held back for `chordWindow`. If its partner arrives, the menu
///   opens and neither reaches the game (no stray Start); if not, it goes to the game (as a short tap when it was already
///   let go).
/// - Hold Select: Select is held back while down. Let go before `holdDuration`, the game gets a tap; held, the menu opens.
/// - Home or Options alone: opens the menu and never reaches the game.
/// - While the menu is open, the trigger closes it, and so does the Menu button.
/// A button that opened or closed the menu stays held back until it is let go.
struct MenuTriggerDetector {
    enum Event: Equatable {
        /// Open the menu, or close it when it is open.
        case toggleMenu
        /// A held-back button was let go quickly: the game should get a short press of it.
        case tap(MenuTriggerButton)
    }

    static let chordWindow: TimeInterval = 0.12
    static let holdDuration: TimeInterval = 1.0

    var trigger: MenuTrigger {
        didSet { if trigger != oldValue { reset() } }
    }

    /// Buttons down at the last update.
    private(set) var held: Set<MenuTriggerButton> = []
    /// Buttons the game must not see right now.
    private(set) var blocked: Set<MenuTriggerButton> = []
    /// Chord buttons waiting for their partner, with when they went down.
    private var pending: [MenuTriggerButton: TimeInterval] = [:]
    /// When Select went down, for Hold Select, until the menu opens or it is let go.
    private var holdStart: TimeInterval?

    init(trigger: MenuTrigger) { self.trigger = trigger }

    mutating func reset() {
        held = []
        blocked = []
        pending = [:]
        holdStart = nil
    }

    /// The next time `tick` has something to do.
    var deadline: TimeInterval? {
        let chord = pending.values.min().map { $0 + Self.chordWindow }
        let hold = holdStart.map { $0 + Self.holdDuration }
        return [chord, hold].compactMap { $0 }.min()
    }

    /// Feeds the buttons now down. `menuOpen` is true while Texel's menu is showing.
    mutating func update(held now: Set<MenuTriggerButton>, menuOpen: Bool, at time: TimeInterval) -> [Event] {
        guard trigger != .menuButton else { held = now; return [] }
        var events = tick(menuOpen: menuOpen, at: time)
        let released = held.subtracting(now)
        let pressed = now.subtracting(held)
        held = now

        for button in released.sorted(by: { $0.rawValue < $1.rawValue }) {
            if pending.removeValue(forKey: button) != nil {
                // Let go before its partner came: in the menu a lone Menu closes it, in the game the button was a tap.
                if menuOpen { if button == .menu { events.append(.toggleMenu) } } else { events.append(.tap(button)) }
            }
            if trigger == .holdSelect, button == .options, holdStart != nil {
                holdStart = nil
                if !menuOpen { events.append(.tap(.options)) }
            }
            blocked.remove(button)
        }

        let members = trigger.buttons
        var chordDone = false
        for button in pressed.sorted(by: { $0.rawValue < $1.rawValue }) {
            if members.contains(button) {
                // Both chord buttons in the same update: one toggle.
                if chordDone { continue }
                switch trigger {
                case .home, .options:
                    blocked.insert(button)
                    events.append(.toggleMenu)
                case .holdSelect:
                    blocked.insert(button)
                    holdStart = time
                case .selectStart, .stickClicks:
                    let partner = members.subtracting([button]).first!
                    if now.contains(partner) {
                        // Both down: the menu, and neither reaches the game while held.
                        pending = [:]
                        blocked.formUnion(members)
                        events.append(.toggleMenu)
                        chordDone = true
                    } else {
                        pending[button] = time
                        blocked.insert(button)
                    }
                case .menuButton:
                    break
                }
            } else if menuOpen, button == .menu {
                // The Menu button closes the menu whatever opens it.
                blocked.insert(button)
                events.append(.toggleMenu)
            }
        }
        return events
    }

    /// Lets time pass: a chord partner that didn't come, or Select held long enough.
    mutating func tick(menuOpen: Bool, at time: TimeInterval) -> [Event] {
        var events: [Event] = []
        for (button, start) in pending where time - start >= Self.chordWindow {
            pending.removeValue(forKey: button)
            if menuOpen && button == .menu {
                events.append(.toggleMenu)
            } else if !menuOpen {
                // Alone after all: from now on it reaches the game while held.
                blocked.remove(button)
            }
        }
        if let start = holdStart, time - start >= Self.holdDuration {
            holdStart = nil
            events.append(.toggleMenu)
        }
        return events
    }

    /// Holds back a button pressed for Texel's own use until it is let go.
    mutating func consume(_ button: MenuTriggerButton) {
        if held.contains(button) { blocked.insert(button) }
    }
}

/// What the game input may read from the controller that opens the menu, shared between the main thread (which runs
/// `MenuTriggerDetector`) and the emulation thread (`GameInput.poll`).
final class MenuTriggerGate: @unchecked Sendable {
    static let shared = MenuTriggerGate()

    struct State: Equatable {
        var blocked: UInt8 = 0
        /// The Menu button is a plain Start for the game, because something else opens the menu.
        var menuToGame = false

        func blocks(_ button: MenuTriggerButton) -> Bool { blocked & button.bit != 0 }

        func blocks(_ source: PadSource) -> Bool {
            let button: MenuTriggerButton? = switch source {
            case .options: .options
            case .l3: .l3
            case .r3: .r3
            default: nil
            }
            return button.map { blocks($0) } ?? false
        }
    }

    private let lock = NSLock()
    private var pad: ObjectIdentifier?
    private var state = State()

    func update(pad: AnyObject?, blocked: Set<MenuTriggerButton>, menuToGame: Bool) {
        let bits = blocked.reduce(UInt8(0)) { $0 | $1.bit }
        lock.withLock {
            self.pad = pad.map(ObjectIdentifier.init)
            state = State(blocked: bits, menuToGame: menuToGame)
        }
    }

    func clear() { update(pad: nil, blocked: [], menuToGame: false) }

    /// The rules for this controller; other controllers have none.
    func state(for pad: AnyObject) -> State {
        lock.withLock { self.pad == ObjectIdentifier(pad) ? state : State() }
    }
}

// MARK: - On-screen buttons while playing with a controller

/// Whether a floating button shows over the game while a controller is connected and the touch controls are hidden.
enum OnScreenButtonMode: String, Codable, CaseIterable, Identifiable {
    case show
    case hide
    /// Invisible until a tap in its corner shows it for a few seconds; a second tap presses it. Menu button only.
    case tapToReveal

    var id: Self { self }

    static let menuKey = "controller.onScreenMenu"
    static let rewindKey = "controller.onScreenRewind"

    static func globalMenu(_ defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: menuKey).flatMap(Self.init(rawValue:)) ?? .show
    }

    static func globalRewind(_ defaults: UserDefaults = .standard) -> Self {
        let stored = defaults.string(forKey: rewindKey).flatMap(Self.init(rawValue:)) ?? .show
        return stored == .tapToReveal ? .show : stored
    }

    static let menuChoices: [Self] = [.show, .hide, .tapToReveal]
    static let rewindChoices: [Self] = [.show, .hide]

    var title: String {
        switch self {
        case .show: "Show"
        case .hide: "Hide"
        case .tapToReveal: "Tap to reveal"
        }
    }

    var menuSummary: String {
        switch self {
        case .show: "The menu button stays in the top corner."
        case .hide: "No menu button. The controller opens the menu."
        case .tapToReveal: "Tap the top corner to show the menu button, then tap it."
        }
    }

    /// What the menu button actually does. Hidden only when a controller can open the menu; otherwise a tap in the corner
    /// still reveals it, so a player is never left without a way into the menu.
    static func menuButton(_ chosen: Self, controllerOpensMenu: Bool) -> Self {
        chosen == .hide && !controllerOpensMenu ? .tapToReveal : chosen
    }
}

extension GamePreferences {
    /// This game's choice for the on-screen menu button with a controller, or Settings'.
    func onScreenMenu(global: OnScreenButtonMode = .globalMenu()) -> OnScreenButtonMode { onScreenMenu ?? global }

    /// This game's choice for the on-screen rewind button with a controller, or Settings'.
    func onScreenRewind(global: OnScreenButtonMode = .globalRewind()) -> OnScreenButtonMode {
        let chosen = onScreenRewind ?? global
        return chosen == .tapToReveal ? .show : chosen
    }
}

/// Tap to reveal: the first tap in the corner shows the menu button for `visibleFor` seconds, a tap on it then opens the
/// menu, and left alone it fades away again.
struct MenuRevealState: Equatable {
    static let visibleFor: TimeInterval = 3

    private(set) var revealedUntil: TimeInterval?

    func isRevealed(at time: TimeInterval) -> Bool { revealedUntil.map { time < $0 } ?? false }

    /// A tap in the corner. Returns true when it should open the menu.
    mutating func tap(at time: TimeInterval) -> Bool {
        if isRevealed(at: time) {
            revealedUntil = nil
            return true
        }
        revealedUntil = time + Self.visibleFor
        return false
    }

    /// Hides the button once its time is up. Returns true when it changed.
    @discardableResult
    mutating func expire(at time: TimeInterval) -> Bool {
        guard let until = revealedUntil, time >= until else { return false }
        revealedUntil = nil
        return true
    }
}

// MARK: - Remapping by pressing a button

extension MappingProfile {
    /// Makes `source` press `target`. A button that pressed `target` before takes over `source`'s old job, so no console
    /// button is lost by a swap.
    mutating func capture(_ source: PadSource, for target: RetroPad) {
        let previous = self.target(for: source)
        guard previous != target else { return }
        for other in PadSource.allCases where other != source && self.target(for: other) == target {
            set(previous, for: other)
        }
        set(target, for: source)
    }

    /// The controller buttons that press `target`.
    func sources(for target: RetroPad) -> [PadSource] {
        PadSource.allCases.filter { self.target(for: $0) == target }
    }
}
