import SwiftUI
import UIKit

/// The view the Wii U core draws into. The core renders with Metal straight into this view's layer,
/// so the layer has to be a `CAMetalLayer`.
class WiiUSurfaceView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }

    var onLayout: ((WiiUSurfaceView) -> Void)?
    fileprivate weak var outputHost: WiiUOutputContainer?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { setNeedsLayout() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?(self)
    }
}

/// A new SwiftUI layout may mount before the disappearing layout receives its final update.
final class WiiUOutputContainer: UIView {
    private var requested: WiiUSurfaceView?

    func display(_ surface: WiiUSurfaceView?) {
        guard requested !== surface else { return }
        if let previous = requested, previous.outputHost === self {
            previous.outputHost = nil
            if previous.superview === self { previous.removeFromSuperview() }
        }
        requested = surface
        if window != nil { claimOutput() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { claimOutput() }
        else if requested?.outputHost === self { requested?.outputHost = nil }
    }

    private func claimOutput() {
        requested?.outputHost = self
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard window != nil, !bounds.isEmpty, let surface = requested, surface.outputHost === self else { return }
        GameDisplaySurface.mount(surface, in: self)
    }
}

private struct WiiUOutputView: UIViewRepresentable {
    let surface: WiiUSurfaceView?
    func makeUIView(context: Context) -> WiiUOutputContainer { WiiUOutputContainer() }
    func updateUIView(_ host: WiiUOutputContainer, context: Context) { host.display(surface) }
}

struct WiiUScreenView: View {
    let session: WiiUSession
    var external = false

    var body: some View {
        let display = ExternalGameDisplay.shared
        let onTV = display.connected && display.wiiU === session
        WiiUOutputView(surface: external == onTV ? session.mainSurface : nil)
    }
}

/// Both outputs render into their view's own CAMetalLayer. The DRC also receives touchscreen input.
final class WiiUPadSurfaceView: WiiUSurfaceView {
    var onTouch: ((CGPoint, Bool) -> Void)?
    private var finger: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard finger == nil, let touch = touches.first else { return }
        finger = touch
        onTouch?(clamped(touch.location(in: self)), true)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let finger, touches.contains(finger) else { return }
        onTouch?(clamped(finger.location(in: self)), true)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches) }

    private func lift(_ touches: Set<UITouch>) {
        guard let finger, touches.contains(finger) else { return }
        onTouch?(clamped(finger.location(in: self)), false)
        self.finger = nil
    }

    private func clamped(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }
}

struct WiiUPadScreenView: UIViewRepresentable {
    let session: WiiUSession

    func makeCoordinator() -> WiiUSession { session }

    func makeUIView(context: Context) -> UIView { WiiUOutputContainer() }
    func updateUIView(_ container: UIView, context: Context) {
        (container as? WiiUOutputContainer)?.display(session.padSurface)
    }

    static func dismantleUIView(_ container: UIView, coordinator session: WiiUSession) {
        if let next = session.padSurface.outputHost, next !== container { return }
        guard session.padSurface.superview === container else { return }
        session.detachPad()
        session.padSurface.removeFromSuperview()
    }
}

/// The full-screen player for Wii U games. It follows `PlayerView`'s layout and menu, without the parts the
/// Wii U core has no support for yet (save states, rewind, fast forward).
struct WiiUPlayerView: View {
    let game: Game
    @Environment(LibraryStore.self) private var library
    @Environment(SystemControls.self) private var controls
    @Environment(MusicLink.self) private var music
    @Environment(ControllerManager.self) private var pad
    @Environment(ProStore.self) private var pro
    @Environment(SkinStore.self) private var skins
    @Environment(MappingStore.self) private var mappings
    @Environment(TouchLayoutStore.self) private var touchLayouts
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var session = WiiUSession()

    // The half-open iPhone Duo: the picture above the fold and the controls below it, as the other consoles do.
    @State private var hingeClosed: Bool?
    @State private var hingePartiallyOpen = false

    private func hingeSplit(_ geometry: GeometryProxy) -> (screen: CGRect, controls: CGRect)? {
        guard hingePartiallyOpen else { return nil }
        let duo = DuoSkinLayout(geometry: geometry, hingeClosed: hingeClosed, partiallyOpen: true)
        // Only upright (the fold across); held sideways the usual landscape layout stays.
        guard duo.foldAcross, let screen = duo.screen, let controls = duo.controls else { return nil }
        return (screen, controls)
    }
    @State private var showMenu = false
    @State private var exitConfirmation = ExitConfirmation()
    @State private var touchPlayerOne: Bool
    @State private var screenshotStatus: String?
    @State private var showControlSettings = false
    @State private var showPreferences = false
    /// Pause menu › Controller buttons.
    @State private var showControllerButtons = false
    /// Settings › Controller › On-screen menu button, and this game's own choice.
    @AppStorage(OnScreenButtonMode.menuKey) private var globalOnScreenMenu = OnScreenButtonMode.show
    @State private var gameOnScreenMenu: OnScreenButtonMode?
    @State private var menuIndex = 0
    /// The pause card shows the game and the actions side by side (iPad, a wide iPhone).
    @State private var menuTwoColumns = false
    @State private var menuFocusMap = PauseFocusMap()
    @State private var showMusicProviders = false
    @State private var showPauseSound = false
    @State private var menuHold: DispatchWorkItem?
    @AppStorage("showClockInGame") private var showClockInGame = false
    @AppStorage(FrameRate.showKey) private var showFrameRate = false
    /// Shows the GamePad's own screen below the TV picture in the console skin. Players who don't need it turn it off.
    @AppStorage("wiiu.showGamePadScreen") private var showGamePadScreen = true
    @AppStorage("wiiu.padOnly") private var padOnly = false
    @AppStorage("wiiu.swapScreens") private var swapScreens = false
    @FocusState private var keyboardFocus: Bool
    init(game: Game) {
        self.game = game
        let preferences = GamePreferences.read(game.id)
        _touchPlayerOne = State(initialValue: preferences.touchPlayerOne == true)
        _gameControllerPicture = State(initialValue: preferences.controllerPicture)
    }

    /// Settings › With a controller, and this game's own choice (read again when its settings close).
    @AppStorage(ControllerPicture.preferenceKey) private var globalControllerPicture = ControllerPicture.fit
    @State private var gameControllerPicture: ControllerPicture?
    private var controllerPicture: ControllerPicture { gameControllerPicture ?? globalControllerPicture }

    private var onTV: Bool { ExternalGameDisplay.shared.connected && ExternalGameDisplay.shared.wiiU === session }

    private var showsTouchPad: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-forceTouchPad") { return true }
        #endif
        return ControllerPicture.showsTouchControls(controllerConnected: pad.isConnected, touchPlayerOne: touchPlayerOne,
                                                    secondarySeat: pad.navigationUsesSecondarySeat, mode: controllerPicture)
    }

    private var showsStats: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-wiiuStats")
        #else
        return false
        #endif
    }

    private enum MenuItem: Int, CaseIterable {
        case resume, musicSource, track, playback, brightness, sound, preferences, exit, gamePadScreen, touchControls, controllerButtons, screenshot
    }

    private var menuItems: [MenuItem] {
        MenuItem.allCases.filter {
            switch $0 {
            case .gamePadScreen: session.supportsGamePadScreen && !onTV
            case .controllerButtons: pad.isConnected
            default: true
            }
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            let style = skins.builtIn(for: game.system, isPro: pro.isPro)
            let overlay = skins.display(for: game.system) == .overlay
            let gamePadOnly = !showGamePadScreen && padOnly && session.supportsGamePadScreen
            let bothScreens = showGamePadScreen && !onTV && session.supportsGamePadScreen
            GeometryReader { geo in
                let hinge = overlay ? nil : hingeSplit(geo)
                // Half open, both Wii U screens share the space above the fold, so the GamePad screen isn't in the controls.
                let splitSkin = bothScreens && showsTouchPad && !overlay && style.usesButtonColors && hinge == nil
                BuiltInPlayArea(size: geo.size, system: game.system, style: style, input: session.input, showsPad: showsTouchPad,
                                displayAspect: bothScreens ? WiiUScreens.stackedAspect : session.frameSize.width / session.frameSize.height,
                                overlayOpacity: overlay ? skins.opacity(for: game.system) : nil,
                                overlayLook: skins.overlayLook(for: game.system), overlayTint: skins.overlayTint(for: game.system),
                                layout: touchLayouts.layout(for: game, isPro: pro.isPro, overlay: overlay),
                                secondScreen: splitSkin ? AnyView(splitScreen(primary: false)) : nil,
                                quickActions: skins.quickActions(for: game),
                                onQuickAction: quickAction,
                                onSwapScreens: { swapScreens.toggle() },
                                hinge: hinge,
                                // On a TV the device shows the GamePad screen, whole; Fill never crops a GamePad screen.
                                controllerPicture: onTV ? .fit : controllerPicture.resolved(for: game.system, touchScreenPicture: bothScreens || gamePadOnly),
                                menu: touchMenu) { _ in
                    if onTV {
                        WiiUPadScreenView(session: session).aspectRatio(16/9, contentMode: .fit)
                    } else if splitSkin {
                        splitScreen(primary: true)
                    } else if bothScreens {
                        GeometryReader { area in
                            let frames = WiiUScreens.screens(in: CGRect(origin: .zero, size: area.size))
                            splitScreen(primary: true).frame(width: frames[0].width, height: frames[0].height)
                                .position(x: frames[0].midX, y: frames[0].midY)
                            splitScreen(primary: false)
                                .frame(width: frames[1].width, height: frames[1].height)
                                .position(x: frames[1].midX, y: frames[1].midY)
                        }
                        .aspectRatio(WiiUScreens.stackedAspect, contentMode: .fit)
                    } else {
                        screen.overlay {
                            if gamePadOnly {
                                WiiUPadScreenView(session: session).aspectRatio(16/9, contentMode: .fit)
                            }
                        }
                    }
                }
                    .disabled(showMenu)
                    .accessibilityHidden(showMenu)
            }

            VStack {
                HStack {
                    if showClockInGame {
                        TimelineView(.periodic(from: .now, by: 20)) { context in
                            Text(context.date, format: .dateTime.hour().minute())
                                .font(Theme.mono(12, weight: .medium))
                                .monospacedDigit()
                        }
                        .foregroundStyle(.white.opacity(0.28))
                        .accessibilityLabel("Clock")
                    }
                    if showsStats {
                        Text(String(format: "%.1f fps · %@", session.measuredFPS, session.cpuMode == .recompiler ? "JIT" : "interpreter"))
                            .font(Theme.mono(12, weight: .bold))
                            .padding(.horizontal, 10).frame(height: 28)
                            .background(.black.opacity(0.5), in: Capsule())
                    } else if showFrameRate, session.measuredFPS > 0 {
                        FrameRateBadge(fps: session.measuredFPS)
                    }
                    Spacer()
                    // A console skin carries its own swap key; the others get this floating one.
                    if bothScreens && !(showsTouchPad && !overlay && style.usesButtonColors) {
                        Button { swapScreens.toggle() } label: {
                            Image(systemName: "arrow.up.arrow.down")
                                .frame(width: 40, height: 40)
                                .background(.black.opacity(0.45), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .touchOnlyControl()
                        .accessibilityLabel("Swap TV and GamePad screens")
                    }
                    // With a controller: Settings › Controller › On-screen menu button.
                    GameMenuCornerButton(mode: !showsTouchPad
                                         ? OnScreenButtonMode.menuButton(gameOnScreenMenu ?? globalOnScreenMenu, controllerOpensMenu: pad.isConnected)
                                         : (!style.usesButtonColors && !overlay ? .show : .hide)) { toggleMenu("on-screen menu button") }
                }
                .foregroundStyle(.white.opacity(0.85))
                Spacer()
            }
            .padding(.horizontal, 14).padding(.top, 6)

            if case .failed(let message) = session.phase {
                GameProblemView(game: game, eyebrow: "COULDN’T START", message: message,
                                actions: [.init(title: "Back to library", systemImage: "chevron.backward", primary: true) { exit() }],
                                recordsReport: true)
            }

            if showMenu { menu }
            ExitConfirmationCard(confirmation: exitConfirmation, gameTitle: game.displayTitle, exit: exit)
        }
        .modifier(InGameControls(game: game, presented: $showControlSettings, supportsImports: false))
        .onChange(of: showMenu) { if !showMenu { exitConfirmation.dismiss() } }
        .sheet(isPresented: $showPreferences, onDismiss: applyControllerPreference) { Group { GamePreferencesView(game: game) }.texelEnvironment() }
        .sheet(isPresented: $showControllerButtons, onDismiss: applyControllerPreference) {
            Group { ControllerButtonsSheet(game: game) }.texelEnvironment()
        }
        .onChange(of: pad.portRevision) { session.updatePlayers(pad.playerControllers, touchPlayerOne: touchPlayerOne) }
        .onChange(of: pad.navigationControllerID) {
            menuHold?.cancel()
            menuHold = nil
        }
        .modifier(LabsGameplayChrome())
        .observeDuoHinge { closed, partial in
            hingeClosed = closed
            hingePartiallyOpen = partial
        }
        .persistentSystemOverlays(.hidden)
        .controllerEventsGoToGame()
        .focusable()
        .focusEffectDisabled()
        .focused($keyboardFocus)
        // During play the player keeps the focus (see PlayerView): a 1.0.5 report had A open the menu after a minute or two.
        .onChange(of: keyboardFocus, keepFocus)
        .onChange(of: inPlay, keepFocus)
        .onKeyPress(phases: [.down, .up]) { press in
            // Taken and dropped. A keyboard's game keys reach the game through ControllerManager.onGameKey, which reads the
            // keyboard itself; here a key can also be a controller's button that iPadOS passed on as a key press (✕ as Return,
            // the game's Start, which paused Kingdom Hearts II on every attack).
            switch press.key {
            case .upArrow, .downArrow, .leftArrow, .rightArrow, .return, .tab, .escape, "z", "x", "a", "s": return .handled
            default: return .ignored
            }
        }
        .onChange(of: controls.gameLevel) { session.setGameVolume(controls.gameLevel) }
        .onChange(of: onTV) { syncOutputs() }
        .onChange(of: session.phase) { if session.phase == .running { syncOutputs(); session.setGameVolume(controls.gameLevel) } }
        .onAppear(perform: begin)
        // Leaving the app pauses into the menu first: iOS refuses GPU work from a background app.
        .onChange(of: scenePhase) { _, phase in sceneChanged(to: phase) }
        .recordsFrameRate(game: game.id, running: !showMenu && scenePhase == .active) { session.measuredFPS }
        .onDisappear(perform: end)
        .keepsScreenAwakeWhilePlaying()
    }

    @ViewBuilder private func splitScreen(primary: Bool) -> some View {
        if primary == swapScreens { WiiUPadScreenView(session: session) }
        else { screen }
    }

    /// The TV picture, 16:9, as large as fits.
    private var screen: some View {
        WiiUScreenView(session: session)
            .aspectRatio(session.frameSize.width / session.frameSize.height, contentMode: .fit)
            .overlay { if session.phase == .idle { GameLoadingView(game: game) } }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Menu

    private var menu: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { toggleMenu() }
            GeometryReader { geometry in
                let size = CGSize(width: max(1, geometry.size.width - 24), height: max(1, geometry.size.height - 20))
                let selected = focusedMenuItem
                GamePauseCard(title: game.displayTitle, game: game, availableSize: size,
                              musicFocus: selected == .musicSource ? .source : selected == .track ? .track : selected == .playback ? .playback : nil,
                              musicProviders: $showMusicProviders, soundPresented: $showPauseSound,
                              brightnessFocused: selected == .brightness, shoulderBrightness: true, soundFocused: selected == .sound,
                              focusedAction: selected.flatMap { $0.rawValue > MenuItem.sound.rawValue ? $0.rawValue : nil },
                              onColumnsChange: { menuTwoColumns = $0 }, focusMap: menuFocusMap) {
                    menuRow(.resume, "Resume", "play.fill")
                    HStack(spacing: 6) {
                        menuRow(.preferences, "Game settings", "slider.horizontal.3")
                        menuRow(.exit, "Exit game", "xmark")
                    }
                    .environment(\.pauseTiles, true)
                    if session.supportsGamePadScreen && !onTV {
                        menuRow(.gamePadScreen, String(format: "Display · %@".localized, (showGamePadScreen ? "Both screens" : padOnly ? "GamePad" : "TV").localized), "rectangle.on.rectangle")
                    }
                    if showsTouchPad { PauseLookPicker(system: game.system, supportsImports: false) }
                    menuRow(.touchControls, "Touch controls", "gamecontroller")
                    if menuItems.contains(.controllerButtons) {
                        menuRow(.controllerButtons, "Controller buttons", "gamecontroller.fill")
                    }
                    menuRow(.screenshot, "Save screenshot", "camera")
                    if let screenshotStatus { Text(screenshotStatus.localized).font(.caption) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// A controller's left or right in the pause menu when the item has no use of its own for it: along the Game settings
    /// and Exit row, and, with two columns, between Resume (and Sound) and the actions (Hernan, iPad, 9 Dec 2026).
    private func crossMenu(by step: Int) {
        guard let item = focusedMenuItem else { return }
        let items = menuItems
        func select(_ target: MenuItem) { if let index = items.firstIndex(of: target) { menuIndex = index } }
        switch (item, step > 0) {
        case (.preferences, true): select(.exit)
        case (.exit, false): select(.preferences)
        case (.sound, false): menuIndex = max(0, menuIndex - 1)
        case (.resume, true), (.sound, true):
            if menuTwoColumns, let first = items.first(where: { $0.rawValue > MenuItem.sound.rawValue }) { select(first) }
        case (_, false) where menuTwoColumns && item.rawValue > MenuItem.sound.rawValue: select(.resume)
        default: break
        }
    }

    /// On the wide card the d-pad moves to what is visibly in that direction (see `PauseFocusMap`).
    private func menuIndex(onScreen direction: PauseFocusMap.Direction) -> Int? {
        guard menuTwoColumns, let item = focusedMenuItem else { return nil }
        return menuFocusMap.move(from: item, direction, in: menuItems, isAction: { $0.rawValue > MenuItem.sound.rawValue }, resume: .resume)
    }

    private var focusedMenuItem: MenuItem? {
        guard pad.isConnected, menuItems.indices.contains(menuIndex) else { return nil }
        return menuItems[menuIndex]
    }

    private func menuRow(_ item: MenuItem, _ title: String, _ symbol: String) -> some View {
        Button { activate(item) } label: {
            PauseActionLabel(title, symbol, primary: item == .resume, focused: focusedMenuItem == item, destructive: item == .exit)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("pause.action.\(item)")
        .id(item.rawValue)
        .pauseFocusFrame(item.rawValue)
        .pauseTile()
    }

    private func activate(_ item: MenuItem) {
        switch item {
        case .resume: toggleMenu()
        case .musicSource: showMusicProviders = true
        case .track: MusicTransportControls.activateTrack(music, providers: $showMusicProviders)
        case .playback:
            if MusicTransportControls.canPlay(music) { music.togglePlayback() }
            else { showMusicProviders = true }
        case .brightness: break
        case .sound: showPauseSound = true
        case .gamePadScreen:
            guard !onTV else { break }
            if showGamePadScreen { showGamePadScreen = false; padOnly = false }
            else if padOnly { padOnly = false; showGamePadScreen = true }
            else { padOnly = true }
            syncOutputs()
            toggleMenu()
        case .preferences: showPreferences = true
        case .screenshot:
            let image = session.screenshot()
            Task { screenshotStatus = await GameScreenshot.save(image) }
        case .touchControls: showControlSettings = true
        case .controllerButtons: showControllerButtons = true
        case .exit: exit()
        }
    }

    /// `reason` goes into the game log (and so into problem reports) when the menu opens (see PlayerView).
    private func toggleMenu(_ reason: String = "other") {
        if exitConfirmation.isShown { exitConfirmation.dismiss(); return }
        showMenu.toggle()
        if showMenu { CoreLogBuffer.shared.note("Game menu opened: \(reason)") }
        screenshotStatus = nil
        menuIndex = 0
        pad.suppressNavigation = !showMenu
        if showMenu { session.pause() } else { session.resume() }
    }

    // MARK: Lifecycle

    private func syncOutputs() {
        session.setGamePadOnly(!onTV && !showGamePadScreen && padOnly && session.supportsGamePadScreen)
    }

    private func applyControllerPreference() {
        touchPlayerOne = GamePreferences.read(game.id).touchPlayerOne == true
        gameControllerPicture = GamePreferences.read(game.id).controllerPicture
        gameOnScreenMenu = GamePreferences.read(game.id).onScreenMenu
        // Controller buttons (pause menu) and Game settings can change the mapping while the game runs.
        let profile = mappings.active(for: game, isPro: pro.isPro)
        session.input.mapping = profile
        pad.menuTrigger = profile?.menuTrigger(global: .global()) ?? .global()
        session.updatePlayers(pad.playerControllers, touchPlayerOne: touchPlayerOne)
        // Game settings can change which screens show while the game runs.
        syncOutputs()
    }

    /// The touch controls' Menu key.
    private func touchMenu() { toggleMenu("touch controls") }

    private func quickAction(_ action: QuickAction) {
        if action == .controls { showControlSettings = true } else if action == .menu { toggleMenu("touch controls") }
    }

    /// The player takes the focus back whenever the game alone is on screen.
    private func keepFocus() {
        if !keyboardFocus && inPlay { keyboardFocus = true }
    }

    private func sceneChanged(to phase: ScenePhase) {
        CoreLogBuffer.shared.note("App \(phase)")
        if phase != .active, session.phase == .running, !showMenu { toggleMenu("app \(phase)") }
    }

    /// The game alone is on screen: no menu or sheet above it.
    private var inPlay: Bool {
        !showMenu && !showPreferences && !showControlSettings && !showControllerButtons && !showMusicProviders && !showPauseSound
    }

    private func begin() {
        ExternalGameDisplay.shared.wiiU = session
        keyboardFocus = true
        library.markPlayed(game)
        session.input.system = .wiiu
        session.input.mapping = mappings.active(for: game, isPro: pro.isPro)
        applyControllerPreference()
        session.start(game: game, fileURL: library.fileURL(for: game))
        #if DEBUG
        // Test hooks. `-inputScript 20:a,26:start*1,30:leftStick:0;-1*3` presses buttons (or tilts the left stick) at
        // the given seconds after launch; `*n` holds for n seconds instead of 0.4. Writing the same kind of script to
        // Documents/texel-live-input.txt while the game runs plays it from that moment (times relative to now).
        let names: [String: RetroPad] = ["a": .a, "b": .b, "x": .x, "y": .y, "l": .l, "r": .r, "l2": .l2, "r2": .r2,
                                         "start": .start, "select": .select, "up": .up, "down": .down, "left": .left, "right": .right]
        let run: (String) -> Void = { script in
            for step in script.split(whereSeparator: { $0 == "," || $0 == "\n" }) {
                let parts = step.split(separator: ":").map(String.init)
                guard parts.count >= 2, let time = Double(parts[0]) else { continue }
                let last = parts[parts.count - 1].split(separator: "*").map(String.init)
                let hold = last.count > 1 ? Double(last[1]) ?? 0.4 : 0.4
                let stick = parts[1] == "leftStick" && parts.count > 2
                    ? (last.first ?? "").split(separator: ";").compactMap { Float($0) } : []
                let bits = stick.isEmpty
                    ? (parts[1].split(separator: "*").first ?? "").split(separator: "+").compactMap { names[String($0)]?.bit }.reduce(0, |) : 0
                DispatchQueue.main.asyncAfter(deadline: .now() + time) {
                    if stick.count == 2 { session.input.setTouchStick(0, x: stick[0], y: stick[1]) }
                    session.input.touchBits |= bits
                    NSLog("texel-wiiu input t=%.1f bits=%x stick=%d", time, bits, stick.count == 2 ? 1 : 0)
                    DispatchQueue.main.asyncAfter(deadline: .now() + hold) {
                        session.input.touchBits &= ~bits
                        if stick.count == 2 { session.input.setTouchStick(0, x: 0, y: 0) }
                    }
                }
            }
        }
        let arguments = ProcessInfo.processInfo.arguments
        if let at = arguments.firstIndex(of: "-inputScript"), at + 1 < arguments.count { run(arguments[at + 1]) }
        let live = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("texel-live-input.txt")
        try? FileManager.default.removeItem(at: live)
        var lastSeen: Date?
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            guard let date = (try? FileManager.default.attributesOfItem(atPath: live.path))?[.modificationDate] as? Date,
                  date != lastSeen, let script = try? String(contentsOf: live, encoding: .utf8) else { return }
            lastSeen = date
            NSLog("texel-wiiu live input: %@", script)
            run(script)
        }
        #endif

        pad.suppressNavigation = true
        pad.push("player") { command in
            guard showMenu, !showPreferences, !showControlSettings, !showControllerButtons else { return }
            if exitConfirmation.isShown {
                if exitConfirmation.handle(command) { exit() }
                return
            }
            switch command {
            case .up: menuIndex = menuIndex(onScreen: .up) ?? max(0, menuIndex - 1)
            case .down: menuIndex = menuIndex(onScreen: .down) ?? min(menuItems.count - 1, menuIndex + 1)
            case .right:
                if let index = menuIndex(onScreen: .right) { menuIndex = index }
                else if focusedMenuItem == .musicSource || focusedMenuItem == .track { menuIndex += 1 }
                else if focusedMenuItem == .playback { music.next() }
                else if focusedMenuItem == .brightness { controls.nudgeBrightness(1.0 / 16) }
                else { crossMenu(by: 1) }
            case .left:
                if let index = menuIndex(onScreen: .left) { menuIndex = index }
                else if focusedMenuItem == .track { menuIndex -= 1 }
                else if focusedMenuItem == .playback { music.previous() }
                else if focusedMenuItem == .brightness { controls.nudgeBrightness(-1.0 / 16) }
                else { crossMenu(by: -1) }
            case .previousTab, .nextTab:
                guard !showMusicProviders, !showPauseSound else { return }
                controls.adjustPauseShoulder(command)
            // A controller's Exit asks first, so one stray press can't end the game.
            case .confirm where menuItems.indices.contains(menuIndex) && menuItems[menuIndex] == .exit: exitConfirmation.ask()
            case .confirm: if menuItems.indices.contains(menuIndex) { activate(menuItems[menuIndex]) }
            case .back: toggleMenu()
            default: break
            }
        }
        // The core reads the controller itself, so a tap on Menu already reaches the game as +. Holding it opens this menu.
        // Settings › Controller › Open the game menu with, when it isn't Hold Menu.
        pad.onGameMenuTrigger = {
            guard !showPreferences, !showControlSettings, !showControllerButtons, !showMusicProviders, !showPauseSound else { return }
            toggleMenu("controller: \(pad.effectiveMenuTrigger.rawValue)")
        }
        pad.onGameKey = { key, pressed in
            guard let button = RetroPad(keyboardKey: key) else { return false }
            if !pressed {
                // A key let go is always taken back, even when the menu opened while it was held.
                let held = session.input.keyBits & button.bit != 0
                session.input.keyBits &= ~button.bit
                return held
            }
            // With the menu or a sheet up, the keys navigate it instead.
            guard inPlay else { return false }
            session.input.keyBits |= button.bit
            return true
        }
        pad.onHeldBackTap = { button in
            if !touchPlayerOne && !pad.navigationUsesSecondarySeat { session.input.pulse(tapOf: button) }
        }
        pad.onRawMenu = { pressed in
            if showControllerButtons { return }
            if showMenu {
                if pressed { toggleMenu() }
                return
            }
            if pressed {
                let hold = DispatchWorkItem {
                    menuHold = nil
                    toggleMenu("held Menu button")
                }
                menuHold = hold
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: hold)
            } else if let hold = menuHold {
                hold.cancel()
                menuHold = nil
                if session.input.mapping != nil && !touchPlayerOne && !pad.navigationUsesSecondarySeat { session.input.pulse(.start) }
            }
        }
    }

    private func end() {
        menuHold?.cancel()
        menuHold = nil
        if ExternalGameDisplay.shared.wiiU === session { ExternalGameDisplay.shared.wiiU = nil }
        session.stop()
        pad.pop("player")
        pad.onRawMenu = nil
        pad.onGameMenuTrigger = nil
        pad.onGameKey = nil
        pad.onHeldBackTap = nil
        pad.menuTrigger = .menuButton
        pad.suppressNavigation = false
    }

    private func exit() {
        dismiss()
    }
}
