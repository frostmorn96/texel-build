import Foundation
import UIKit
import GameController
import Observation

/// What a controller press means on Texel's own screens (not inside a running game).
enum PadCommand {
    case up, down, left, right
    case confirm, back, menu, favorite, secondary, previousTab, nextTab
    /// The confirm button held down on a screen that asked for it (`push(holdsConfirm:)`): the focused item's options,
    /// what holding a finger on it shows.
    case options
}

/// Tracks the connected controller and turns its input into navigation commands.
/// Screens push a handler while they are on top. Menu normally opens the global panel.
@Observable
final class ControllerManager {
    private(set) var portRevision = 0
    private(set) var navigationControllerID: ObjectIdentifier?
    @ObservationIgnored private(set) var playerControllers = [GCController?](repeating: nil, count: 4)

    var navigationUsesSecondarySeat: Bool {
        guard let boundGamepad else { return false }
        return playerControllers.dropFirst().contains { $0?.extendedGamepad === boundGamepad }
    }

    func gameControllers(touchPlayerOne: Bool) -> [GCController?] {
        guard touchPlayerOne else { return playerControllers }
        return [nil] + playerControllers.dropLast()
    }

    /// Keep seats stable when another player presses a button or a middle seat disconnects.
    func refreshPlayers(_ connected: [GCController]) {
        let pads = connected.filter { $0.extendedGamepad != nil }
        var seats = playerControllers.map { seat in seat.flatMap { pad in pads.contains(pad) ? pad : nil } }
        for pad in pads where !seats.contains(where: { $0 === pad }) {
            guard let seat = seats.firstIndex(where: { $0 == nil }) else { break }
            seats[seat] = pad
        }
        guard !zip(seats, playerControllers).allSatisfy({ $0 === $1 }) else { return }
        playerControllers = seats
        for (seat, pad) in seats.enumerated() {
            pad?.playerIndex = GCControllerPlayerIndex(rawValue: seat) ?? .indexUnset
        }
        portRevision &+= 1
    }

    private(set) var isConnected = ControllerManager.simulatesController

    /// Test hook: `-simulateController` reports a controller as connected, so the players hide the touch controls as
    /// with a real one (Settings › With a controller in the simulator). Debug builds only.
    static var simulatesController: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-simulateController")
        #else
        false
        #endif
    }
    /// Test hook: `-simulateControllerBattery 1.0` gives a controller that reports no battery that level, to check
    /// how its percentage is laid out. Debug builds only.
    private static let simulatedBattery: Float? = {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: "-simulateControllerBattery"), at + 1 < arguments.count else { return nil }
        return Float(arguments[at + 1])
        #else
        return nil
        #endif
    }()
    private(set) var hasBothTriggers = false
    private(set) var confirmSymbol = "a.circle"
    private(set) var backSymbol = "b.circle"
    private(set) var shoulderSymbols: (left: String, right: String)?
    private(set) var name = ""
    private(set) var battery: Float?

    @ObservationIgnored var onMenu: () -> Void = {}
    /// Called for every command before it is routed, for interface sounds.
    @ObservationIgnored var onCommand: (PadCommand) -> Void = { _ in }
    /// Set while a game is running, so menu navigation commands don't fire underneath it.
    @ObservationIgnored var suppressNavigation = false
    /// Let native fields and system file pickers process keyboard events without app shortcuts.
    @ObservationIgnored var editingNativeInput = false
    /// When set, the player receives the Menu button's press and release itself (tap is Start, hold opens the menu).
    @ObservationIgnored var onRawMenu: ((Bool) -> Void)?
    @ObservationIgnored var onRewindShortcut: (() -> Void)? {
        didSet { rewindHold?.cancel() }
    }
    /// What opens the game menu in the running game (its mapping profile's choice, or Settings'). Players set it when a
    /// game starts and when its mapping changes.
    @ObservationIgnored var menuTrigger = MenuTrigger.menuButton {
        didSet { menuTriggerChanged() }
    }
    /// Set by the player while a game runs: the chosen trigger (other than Hold Menu) was pressed. Opens the menu, or
    /// closes it when it is open.
    @ObservationIgnored var onGameMenuTrigger: (() -> Void)? {
        didSet { menuTriggerChanged() }
    }
    /// Set by the player while a game runs: a hardware keyboard's key went down (`true`) or up. Returns whether the game
    /// took the key. Game keys come only from here, from `GCKeyboard`, and never from SwiftUI's key presses: with controller
    /// navigation on, iPadOS also delivers a controller's buttons there as keys, so ✕ on a PS2 game or A on a Wii U game
    /// arrived as Return, the game's Start, and paused it (1.0.6, iPad Pro M4 on iPadOS 27.2.1, DualSense, 8BitDo SN30 Pro,
    /// Razer Kishi V3).
    @ObservationIgnored var onGameKey: ((GCKeyCode, Bool) -> Bool)?
    /// A button held back to see whether it opens the menu was let go quickly: the player sends the game a short press.
    @ObservationIgnored var onHeldBackTap: ((MenuTriggerButton) -> Void)?
    /// While set, the next controller button pressed is reported here (remapping by pressing a button) and no navigation
    /// commands are sent.
    @ObservationIgnored var onCaptureSource: ((PadSource) -> Void)? {
        didSet { captureIgnores = boundGamepad.map { pad in Set(PadSource.allCases.filter { $0.isPressed(on: pad) }) } ?? [] }
    }
    @ObservationIgnored private var captureIgnores: Set<PadSource> = []
    @ObservationIgnored private(set) var menuDetector = MenuTriggerDetector(trigger: .menuButton)
    @ObservationIgnored private var menuTriggerTimer: DispatchWorkItem?

    /// The trigger in force with the bound controller: one it can't press falls back to Hold Menu.
    var effectiveMenuTrigger: MenuTrigger {
        guard onGameMenuTrigger != nil else { return .menuButton }
        #if DEBUG
        if Self.simulatesController && boundGamepad == nil { return menuTrigger }
        #endif
        guard boundGamepad != nil else { return .menuButton }
        return menuTrigger.resolved(available: MenuTriggerButton.available(on: boundGamepad))
    }
    @ObservationIgnored private weak var boundMicroPad: GCMicroGamepad?
    @ObservationIgnored private weak var boundGamepad: GCExtendedGamepad?
    /// The navigation controller's extended gamepad, for screens that read held buttons every frame (quick rewind).
    var navigationGamepad: GCExtendedGamepad? { boundGamepad }
    /// The full controller driving the menus, if any.
    var boundExtendedGamepad: GCExtendedGamepad? { boundGamepad }
    @ObservationIgnored private var rewindHold: DispatchWorkItem?
    @ObservationIgnored private var handlers: [(id: String, capturesMenu: Bool, holdsConfirm: Bool, run: (PadCommand) -> Void)] = []
    @ObservationIgnored private var dpadDirection: PadCommand?
    @ObservationIgnored private var stickDirection: PadCommand?
    @ObservationIgnored private var heldDirection: PadCommand?
    /// True while `heldDirection` began during a game (navigation suppressed). Such a hold never repeats into the screen
    /// that opens over the game: Mario running right kept the d-pad's repeat going, and when quick rewind opened it walked
    /// the selection back to Now ("the bar just moves by itself to the now point", 1.0.6 on the iPhone Duo).
    @ObservationIgnored private var heldFromGame = false
    @ObservationIgnored private var repeatTimer: Timer?
    /// L1 or R1 while it is held on one of Texel's screens, and the timer that repeats it.
    @ObservationIgnored private var heldShoulder: PadCommand?
    @ObservationIgnored private var shoulderTimer: Timer?
    /// The confirm button while it is down on a screen that tells a press from a hold: the screen it was pressed on, and
    /// the timer that turns the press into a hold.
    @ObservationIgnored private var confirmHold: (screen: String, timer: Timer)?
    /// How long the confirm button is held before it opens the focused item's options instead of opening the item.
    static let confirmHoldDelay: TimeInterval = 0.5
    /// How long L1 or R1 is held before it repeats, and how often it repeats after that.
    static let shoulderRepeatDelay: TimeInterval = 0.38
    static let shoulderRepeatInterval: TimeInterval = 0.15
    /// How far a stick must lean to count as a direction on Texel's screens; a resting or drifting stick stays below it.
    static let stickThreshold: Float = 0.6
    static let dpadThreshold: Float = 0.5

    init() {
        let center = NotificationCenter.default
        center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        // The touch controls come back the moment the controller goes away: the leaving controller is dropped at once
        // (it can still be listed while the notification is delivered), and the list is read again a moment later.
        center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] note in
            let gone = note.object as? GCController
            self?.refresh(connected: GCController.controllers().filter { $0 !== gone })
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.refresh() }
        }
        center.addObserver(forName: .GCControllerDidBecomeCurrent, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        center.addObserver(forName: .GCKeyboardDidConnect, object: nil, queue: .main) { [weak self] _ in self?.bindKeyboard() }
        bindKeyboard()
        refresh()
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let at = arguments.firstIndex(of: "-virtualPad"), at + 1 < arguments.count { playVirtualPad(arguments[at + 1]) }
        #endif
    }

    #if DEBUG
    @ObservationIgnored private var virtualPad: GCController?

    /// Test hook: `-virtualPad <script>` binds a virtual extended gamepad as the navigation controller one second after
    /// launch and plays holds on it, so controller-only paths (menus, rewind) can be checked in the simulator. The script
    /// is comma-separated `element[=value]@start[-end]`, in seconds after launch: `right@20-40,r2=0.2@0`.
    /// Elements: up, down, left, right (d-pad), stick (left stick, `stick=0.3:0.1`), l1, r1, l2, r2, a, b.
    /// The game itself doesn't see this pad; only Texel's own screens do.
    private func playVirtualPad(_ script: String) {
        let controller = GCController.withExtendedGamepad()
        virtualPad = controller
        guard let gamepad = controller.extendedGamepad else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.bind(controller: controller)
            NSLog("texel-test virtual pad bound")
        }
        for item in script.split(separator: ",") {
            let parts = item.split(separator: "@", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let named = parts[0].split(separator: "=", maxSplits: 1)
            let name = String(named[0])
            let values = named.count > 1 ? named[1].split(separator: ":").compactMap { Float($0) } : []
            let times = parts[1].split(separator: "-").compactMap { Double($0) }
            guard let start = times.first else { continue }
            let set: (Bool) -> Void = { on in
                let value = on ? (values.first ?? 1) : 0
                switch name {
                case "up": gamepad.dpad.setValueForXAxis(0, yAxis: value)
                case "down": gamepad.dpad.setValueForXAxis(0, yAxis: -value)
                case "left": gamepad.dpad.setValueForXAxis(-value, yAxis: 0)
                case "right": gamepad.dpad.setValueForXAxis(value, yAxis: 0)
                case "stick": gamepad.leftThumbstick.setValueForXAxis(on ? (values.first ?? 0) : 0,
                                                                      yAxis: on && values.count > 1 ? values[1] : 0)
                case "l1": gamepad.leftShoulder.setValue(value)
                case "r1": gamepad.rightShoulder.setValue(value)
                case "l2": gamepad.leftTrigger.setValue(value)
                case "r2": gamepad.rightTrigger.setValue(value)
                case "a": gamepad.buttonA.setValue(value)
                case "b": gamepad.buttonB.setValue(value)
                default: return
                }
                NSLog("texel-test virtual pad %@ %@", name, on ? "down" : "up")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + max(1.1, start)) { set(true) }
            if times.count > 1 { DispatchQueue.main.asyncAfter(deadline: .now() + max(1.1, times[1])) { set(false) } }
        }
    }
    #endif

    // MARK: Handler stack

    /// `holdsConfirm`: the screen has options for the item under the controller. There the confirm button sends
    /// `.confirm` when it is let go and `.options` when it is held (`confirmHoldDelay`); elsewhere it sends `.confirm`
    /// the moment it goes down.
    func push(_ id: String, capturesMenu: Bool = false, holdsConfirm: Bool = false, _ run: @escaping (PadCommand) -> Void) {
        handlers.removeAll { $0.id == id }
        handlers.append((id, capturesMenu, holdsConfirm, run))
    }

    func pop(_ id: String) {
        handlers.removeAll { $0.id == id }
    }

    /// Entry point for controller buttons and for keyboard keys mapped to the same commands.
    func send(_ command: PadCommand) {
        if onCaptureSource != nil { return }
        if suppressNavigation && command != .menu { return }
        onCommand(command)
        if command == .menu, handlers.last?.capturesMenu != true {
            onMenu()
        } else {
            handlers.last?.run(command)
        }
    }

    // MARK: Controller wiring

    private func refresh() {
        refresh(connected: GCController.controllers())
    }

    func refresh(connected: [GCController]) {
        refreshPlayers(connected)
        // The remaining player can use the menus without changing their in-game port.
        let primary = playerControllers.compactMap { $0 }.first ?? connected.first(where: { $0.microGamepad != nil })
        if navigationControllerID != primary.map(ObjectIdentifier.init) {
            bind(controller: primary)
        }
    }

    func bind(controller pad: GCController?) {
        navigationControllerID = pad.map(ObjectIdentifier.init)
        rewindHold?.cancel()
        rewindHold = nil
        if let old = boundGamepad, old !== pad?.extendedGamepad {
            for button in [old.buttonA, old.buttonB, old.buttonX, old.buttonY, old.buttonMenu,
                           old.leftShoulder, old.rightShoulder, old.leftTrigger, old.rightTrigger] {
                button.pressedChangedHandler = nil
            }
            old.buttonOptions?.pressedChangedHandler = nil
            old.valueChangedHandler = nil
            old.buttonHome?.preferredSystemGestureState = .enabled
            old.dpad.valueChangedHandler = nil
            old.leftThumbstick.valueChangedHandler = nil
        }
        if let old = boundMicroPad, old !== pad?.microGamepad {
            old.dpad.valueChangedHandler = nil
            for button in [old.buttonA, old.buttonX, old.buttonMenu] { button.pressedChangedHandler = nil }
        }
        boundMicroPad = pad?.microGamepad
        boundGamepad = pad?.extendedGamepad
        shoulderSymbols = boundGamepad.map {
            ($0.leftShoulder.sfSymbolsName ?? "l1.button.roundedbottom.horizontal",
             $0.rightShoulder.sfSymbolsName ?? "r1.button.roundedbottom.horizontal")
        }
        let micro = pad?.microGamepad
        isConnected = pad != nil || Self.simulatesController
        hasBothTriggers = pad?.physicalInputProfile.buttons[GCInputLeftTrigger] != nil
            && pad?.physicalInputProfile.buttons[GCInputRightTrigger] != nil
        name = pad?.vendorName ?? ""
        battery = pad?.battery.map(\.batteryLevel) ?? Self.simulatedBattery
        confirmSymbol = (boundGamepad?.buttonA ?? micro?.buttonA)?.sfSymbolsName ?? "a.circle"
        backSymbol = (boundGamepad?.buttonB ?? micro?.buttonX)?.sfSymbolsName
            ?? (boundGamepad == nil && micro != nil ? "x.circle" : "b.circle")
        dpadDirection = nil
        stickDirection = nil
        setHeld(nil)
        heldShoulder = nil
        shoulderTimer?.invalidate()
        shoulderTimer = nil
        confirmHold?.timer.invalidate()
        confirmHold = nil
        guard let gamepad = boundGamepad else {
            if let micro {
                bindDirections(micro.dpad)
                bindConfirm(micro.buttonA)
                bind(micro.buttonX, to: .back)
                bindMenu(micro.buttonMenu)
            }
            return
        }

        bindDirections(gamepad.dpad)
        gamepad.leftThumbstick.valueChangedHandler = { [weak self] _, x, y in
            self?.stickDirection = Self.direction(x: x, y: y, threshold: Self.stickThreshold)
            self?.directionChanged()
        }
        bindConfirm(gamepad.buttonA)
        bind(gamepad.buttonB, to: .back)
        bind(gamepad.buttonY, to: .favorite)
        bind(gamepad.buttonX, to: .secondary)
        bindShoulder(gamepad.leftShoulder, to: .previousTab)
        bindShoulder(gamepad.rightShoulder, to: .nextTab)
        bindMenu(gamepad.buttonMenu)
        gamepad.buttonOptions?.pressedChangedHandler = { [weak self] _, _, pressed in
            guard let self, self.onRawMenu == nil, pressed else { return }
            self.send(.menu)
        }
        let triggersChanged: GCControllerButtonValueChangedHandler = { [weak self, weak gamepad] _, _, _ in
            guard let self, let gamepad, gamepad === self.boundGamepad else { return }
            self.rewindHold?.cancel()
            self.rewindHold = nil
            guard self.onRewindShortcut != nil, gamepad.leftTrigger.isPressed, gamepad.rightTrigger.isPressed else { return }
            let hold = DispatchWorkItem { [weak self, weak gamepad] in
                guard let gamepad, gamepad.leftTrigger.isPressed, gamepad.rightTrigger.isPressed else { return }
                self?.onRewindShortcut?()
            }
            self.rewindHold = hold
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: hold)
        }
        gamepad.leftTrigger.pressedChangedHandler = triggersChanged
        gamepad.rightTrigger.pressedChangedHandler = triggersChanged
        gamepad.valueChangedHandler = { [weak self] pad, _ in
            guard let self, pad === self.boundGamepad else { return }
            self.gamepadChanged(pad)
        }
        menuTriggerChanged()
    }

    // MARK: Opening the game menu and remapping by pressing

    private func gamepadChanged(_ pad: GCExtendedGamepad) {
        if let capture = onCaptureSource {
            let down = Set(PadSource.allCases.filter { $0.isPressed(on: pad) })
            captureIgnores.formIntersection(down)
            if let source = PadSource.allCases.first(where: { down.contains($0) && !captureIgnores.contains($0) }) {
                onCaptureSource = nil
                capture(source)
            }
        }
        let trigger = effectiveMenuTrigger
        guard trigger != .menuButton else { return }
        feedMenuTrigger(held: MenuTriggerButton.held(on: pad, among: trigger.buttons.union([.menu])))
    }

    /// Runs the detector on the buttons now down. Also the test hook `-padScript press:options+menu`, which uses the chosen
    /// trigger even when the controller bound in the simulator lacks those buttons (`scripted`).
    func feedMenuTrigger(held: Set<MenuTriggerButton>, at time: TimeInterval = ProcessInfo.processInfo.systemUptime,
                         scripted: Bool = false) {
        guard onGameMenuTrigger != nil else { return }
        menuDetector.trigger = scripted ? menuTrigger : effectiveMenuTrigger
        let events = menuDetector.update(held: held, menuOpen: !suppressNavigation, at: time)
        #if DEBUG
        if Self.simulatesController {
            NSLog("texel-test menu trigger %@ (chosen %@, controller %d) held=%@ events=%@", menuDetector.trigger.rawValue,
                  menuTrigger.rawValue, boundGamepad == nil ? 0 : 1,
                  held.map { "\($0)" }.sorted().joined(separator: "+"), "\(events)")
        }
        #endif
        handle(events)
    }

    private func handle(_ events: [MenuTriggerDetector.Event]) {
        syncMenuGate()
        scheduleMenuTriggerTick()
        for event in events {
            switch event {
            case .toggleMenu: onGameMenuTrigger?()
            case .tap(let button): onHeldBackTap?(button)
            }
        }
        // Opening or closing the menu may have changed the state; the buttons that did it stay held back.
        syncMenuGate()
    }

    private func scheduleMenuTriggerTick() {
        menuTriggerTimer?.cancel()
        menuTriggerTimer = nil
        guard let deadline = menuDetector.deadline else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.menuTriggerTimer = nil
            self.handle(self.menuDetector.tick(menuOpen: !self.suppressNavigation, at: ProcessInfo.processInfo.systemUptime))
        }
        menuTriggerTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - ProcessInfo.processInfo.systemUptime) + 0.005, execute: work)
    }

    private func syncMenuGate() {
        let trigger = effectiveMenuTrigger
        guard trigger != .menuButton, let pad = boundGamepad else {
            MenuTriggerGate.shared.clear()
            return
        }
        MenuTriggerGate.shared.update(pad: pad, blocked: menuDetector.blocked, menuToGame: true)
    }

    private func menuTriggerChanged() {
        menuTriggerTimer?.cancel()
        menuTriggerTimer = nil
        menuDetector = MenuTriggerDetector(trigger: effectiveMenuTrigger)
        // The Home button opens the system's game overlay unless the game takes it.
        boundGamepad?.buttonHome?.preferredSystemGestureState = effectiveMenuTrigger == .home ? .disabled : .enabled
        syncMenuGate()
    }

    private func bindDirections(_ dpad: GCControllerDirectionPad) {
        dpad.valueChangedHandler = { [weak self] _, x, y in
            self?.dpadDirection = Self.direction(x: x, y: y, threshold: Self.dpadThreshold)
            self?.directionChanged()
        }
    }

    private func bindMenu(_ menu: GCControllerButtonInput) {
        menu.pressedChangedHandler = { [weak self] _, _, pressed in
            guard let self else { return }
            if let raw = self.onRawMenu {
                // Another trigger opens the menu: Menu is the game's Start, and the detector closes the menu with it.
                if self.effectiveMenuTrigger == .menuButton { raw(pressed) }
            } else if pressed { self.send(.menu) }
        }
    }

    /// A hardware keyboard drives the same commands as a controller: arrows, Return, Escape, M, F and the bracket keys.
    private func bindKeyboard() {
        GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = { [weak self] _, _, key, pressed in
            // Typing in a text field (a report's note, Settings' player name, a search) types; it doesn't navigate.
            // Space and Return used to press A on the screen under the field.
            guard let self, !self.editingNativeInput, !Self.isEditingText else { return }
            if let gameKey = self.onGameKey, gameKey(key, pressed) { return }
            guard pressed else { return }
            // Escape during a game opens its menu. It is read here, from the keyboard itself, not from the player's key
            // presses: with controller navigation on, a controller's Back button (○ on a DualSense) can reach those as
            // Escape too, and players saw the menu open on a game button (1.0.6: DualSense, 8BitDo SN30 Pro, Kishi V3).
            if key == .escape, self.suppressNavigation, let openMenu = self.onGameMenuTrigger {
                openMenu()
                return
            }
            let command: PadCommand? = switch key {
            case .upArrow: .up
            case .downArrow: .down
            case .leftArrow: .left
            case .rightArrow: .right
            case .returnOrEnter, .spacebar: .confirm
            case .escape: .back
            case .keyM: .menu
            case .keyF: .favorite
            case .openBracket: .previousTab
            case .closeBracket: .nextTab
            default: nil
            }
            if let command { self.send(command) }
        }
    }

    /// Whether a text field or text view has the keyboard focus.
    private static var isEditingText: Bool {
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated {
            FirstResponderProbe.found = nil
            UIApplication.shared.sendAction(#selector(UIResponder.texelReportFirstResponder), to: nil, from: nil, for: nil)
            defer { FirstResponderProbe.found = nil }
            return FirstResponderProbe.found is UITextInput
        }
    }

    private func bind(_ button: GCControllerButtonInput, to command: PadCommand) {
        button.pressedChangedHandler = { [weak self] _, _, pressed in
            if pressed { self?.send(command) }
        }
    }

    private func bindConfirm(_ button: GCControllerButtonInput) {
        button.pressedChangedHandler = { [weak self] _, _, pressed in self?.confirmChanged(pressed: pressed) }
    }

    /// The confirm button (A; Cross on a PlayStation controller). On most screens it confirms the moment it goes down.
    /// On a screen pushed with `holdsConfirm` a press confirms when it is let go, and holding it sends `.options`
    /// instead, as holding a finger on a game's artwork does (Hernan, 6 Dec 2026). A press only counts on the screen
    /// it started on: if another screen opened meanwhile, letting go does nothing there.
    func confirmChanged(pressed: Bool) {
        let held = confirmHold
        confirmHold?.timer.invalidate()
        confirmHold = nil
        guard pressed else {
            if let held, held.screen == handlers.last?.id { send(.confirm) }
            return
        }
        guard let screen = handlers.last, screen.holdsConfirm, !suppressNavigation, onCaptureSource == nil else {
            send(.confirm)
            return
        }
        let timer = Timer.scheduledTimer(withTimeInterval: Self.confirmHoldDelay, repeats: false) { [weak self] _ in
            guard let self, let held = self.confirmHold else { return }
            self.confirmHold = nil
            if held.screen == self.handlers.last?.id { self.send(.options) }
        }
        confirmHold = (screen.id, timer)
    }

    private func bindShoulder(_ button: GCControllerButtonInput, to command: PadCommand) {
        button.pressedChangedHandler = { [weak self] _, _, pressed in self?.shoulderChanged(command, pressed: pressed) }
    }

    /// L1 and R1 fire once on press, then repeat while held, so a long row of consoles doesn't take a press each
    /// (Hernan, 6 Dec 2026: "just leave it pressed and move a little bit faster"). Releasing the held one stops it;
    /// pressing the other one takes over.
    func shoulderChanged(_ command: PadCommand, pressed: Bool) {
        if !pressed {
            guard heldShoulder == command else { return }
            heldShoulder = nil
            shoulderTimer?.invalidate()
            shoulderTimer = nil
            return
        }
        shoulderTimer?.invalidate()
        shoulderTimer = nil
        heldShoulder = nil
        // Pressed in a game it is the game's button: no repeat into a menu that opens while it is still down.
        guard !suppressNavigation else { return }
        send(command)
        heldShoulder = command
        shoulderTimer = Timer.scheduledTimer(withTimeInterval: Self.shoulderRepeatDelay, repeats: false) { [weak self] _ in
            self?.shoulderTimer = Timer.scheduledTimer(withTimeInterval: Self.shoulderRepeatInterval, repeats: true) { [weak self] _ in
                guard let self, let held = self.heldShoulder, !self.suppressNavigation else { return }
                self.send(held)
            }
        }
    }

    static func direction(x: Float, y: Float, threshold: Float) -> PadCommand? {
        guard max(abs(x), abs(y)) >= threshold else { return nil }
        if abs(x) > abs(y) { return x > 0 ? .right : .left }
        return y > 0 ? .up : .down
    }

    private func directionChanged() {
        setHeld(dpadDirection ?? stickDirection)
    }

    /// Fires once on press, then repeats after a short hold so long lists scroll.
    private func setHeld(_ direction: PadCommand?) {
        guard direction != heldDirection else { return }
        heldDirection = direction
        repeatTimer?.invalidate()
        repeatTimer = nil
        guard let direction else { return }
        // Pressed in the game: it moves the game only. The screen opening on top waits for a fresh press.
        heldFromGame = suppressNavigation
        guard !heldFromGame else { return }
        send(direction)
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.38, repeats: false) { [weak self] _ in
            self?.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.11, repeats: true) { [weak self] _ in
                guard let self, let held = self.heldDirection, !self.heldFromGame else { return }
                self.send(held)
            }
        }
    }
}

/// Finds the first responder: a nil-targeted action goes to it, and it records itself.
@MainActor private enum FirstResponderProbe {
    static weak var found: UIResponder?
}

extension UIResponder {
    @MainActor @objc fileprivate func texelReportFirstResponder() {
        FirstResponderProbe.found = self
    }
}
