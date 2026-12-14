import Metal
import SwiftUI
import UniformTypeIdentifiers

/// The Switch picture's one surface: the engine's Metal layer and the frame images over it. The session owns it, and
/// it moves to the view that shows the game: the TV while one is connected, this device otherwise.
final class SwitchSurface: UIView {
    // MoltenVK configures its swapchain on the render thread. Give it a layer
    // of its own so UIKit retains control of the view's backing layer.
    private let metal = CAMetalLayer()
    let imageLayer = CALayer()
    var ready: ((CAMetalLayer) -> Void)?
    /// Fingers on the picture, as points on the guest's touch screen. Nil: touches aren't taken.
    var onTouches: (([SwitchTouchPoint]) -> Void)? {
        didSet {
            isUserInteractionEnabled = onTouches != nil
            isMultipleTouchEnabled = true
            if onTouches == nil { fingers.removeAll() }
        }
    }
    private var fingers: [UITouch] = []
    /// The container showing this surface now (`SwitchDisplay.Container`).
    weak var host: UIView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        // UI tests find the picture by this to tap the game's touch screen (SwitchTouchScreenUITests).
        accessibilityIdentifier = "switch.picture"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func sendFingers() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        onTouches?(fingers.compactMap { SwitchSession.touchScreenPoint($0.location(in: self), in: bounds.size) })
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        fingers += touches.sorted { $0.timestamp < $1.timestamp }.filter { !fingers.contains($0) }
        sendFingers()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { sendFingers() }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        fingers.removeAll { touches.contains($0) }
        sendFingers()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil, !fingers.isEmpty { fingers.removeAll(); sendFingers() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let window, bounds.width > 1, bounds.height > 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if metal.superlayer == nil {
            metal.device = MTLCreateSystemDefaultDevice()
            metal.framebufferOnly = false
            metal.pixelFormat = .bgra8Unorm
            layer.addSublayer(metal)
            imageLayer.contentsGravity = .resizeAspect
            imageLayer.magnificationFilter = .nearest
            layer.addSublayer(imageLayer)
        }
        let scale = min(window.screen.scale, 1280 / bounds.width)
        let pixels = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        if metal.frame != bounds { metal.frame = bounds }
        imageLayer.bounds = CGRect(origin: .zero, size: bounds.size)
        imageLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        if metal.contentsScale != scale { metal.contentsScale = scale }
        if metal.drawableSize != pixels { metal.drawableSize = pixels }
        CATransaction.commit()
        ready?(metal)
    }
}

/// The game picture on this device, or on the TV (`external`). Like `WiiUScreenView`, only one of them holds the
/// session's surface at a time: the TV while it's connected, the device otherwise.
struct SwitchScreenView: View {
    let session: SwitchSession
    var external = false
    /// Fingers on the picture; the TV never takes touches.
    var onTouches: (([SwitchTouchPoint]) -> Void)?
    /// Starts the game once the surface has a window and a size. Only the player passes it.
    var start: ((CAMetalLayer) -> Void)?

    static func showsSurface(_ session: SwitchSession, external: Bool, display: ExternalGameDisplay = .shared) -> Bool {
        external == (display.connected && display.switchGame === session)
    }

    var body: some View {
        let hosts = Self.showsSurface(session, external: external)
        SwitchDisplay(surface: session.surface, hosts: hosts, onTouches: external ? nil : onTouches, start: start)
    }
}

struct SwitchDisplay: UIViewRepresentable {
    let surface: SwitchSurface
    let hosts: Bool
    let onTouches: (([SwitchTouchPoint]) -> Void)?
    let start: ((CAMetalLayer) -> Void)?

    func makeUIView(context: Context) -> Container { Container() }

    func updateUIView(_ view: Container, context: Context) {
        // The player's start closure reaches the surface even while the TV holds it: a game opened with the TV
        // already connected starts from the TV's first layout.
        if let start { surface.ready = start }
        if hosts, (surface.onTouches == nil) != (onTouches == nil) { surface.onTouches = onTouches }
        view.display(hosts ? surface : nil)
    }

    static func dismantleUIView(_ view: Container, coordinator: ()) { view.display(nil) }

    /// SwiftUI can mount the new host (the TV, or the device again) before the old one gets its last update, so a
    /// container mounts the surface only while it's the surface's claimed host (as `WiiUOutputContainer` does).
    final class Container: UIView {
        private(set) var requested: SwitchSurface?

        func display(_ surface: SwitchSurface?) {
            if requested !== surface {
                if let previous = requested, previous.host === self {
                    previous.host = nil
                    if previous.superview === self { previous.removeFromSuperview() }
                }
                requested = surface
                if window != nil { requested?.host = self }
            }
            // The TV's window went away and released the surface: take it back.
            if window != nil, let requested, requested.host == nil { requested.host = self }
            setNeedsLayout()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { requested?.host = self } else if requested?.host === self { requested?.host = nil }
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let surface = requested, surface.host === self, window != nil, !bounds.isEmpty else { return }
            GameDisplaySurface.mount(surface, in: self)
            surface.setNeedsLayout()
        }
    }
}

struct SwitchPlayerView: View {
    let game: Game
    @Environment(LibraryStore.self) private var library
    @Environment(SkinStore.self) private var skins
    @Environment(ProStore.self) private var pro
    @Environment(MappingStore.self) private var mappings
    @Environment(TouchLayoutStore.self) private var layouts
    @Environment(ControllerManager.self) private var pad
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var phase
    @Environment(SystemControls.self) private var controls
    @State private var session = SwitchSession()
    @State private var showMenu = false
    @AppStorage(FrameRate.showKey) private var showFrameRate = false
    @State private var exitConfirmation = ExitConfirmation()
    @State private var showControlSettings = false
    @State private var showPreferences = false
    /// Pause menu › Controller buttons.
    @State private var showControllerButtons = false
    /// Settings › Controller › On-screen menu button, and this game's own choice.
    @AppStorage(OnScreenButtonMode.menuKey) private var globalOnScreenMenu = OnScreenButtonMode.show
    @State private var gameOnScreenMenu: OnScreenButtonMode?
    @State private var showMusicProviders = false
    @State private var showPauseSound = false
    @State private var menuIndex = 0
    /// The pause card shows the game and the actions side by side (iPad, a wide iPhone).
    @State private var menuTwoColumns = false
    @State private var menuFocusMap = PauseFocusMap()
    @State private var menuHold: DispatchWorkItem?
    @State private var pickingKeys = false
    @State private var keyError: String?
    @State private var keysReady = FileManager.default.fileExists(atPath: SwitchCore.keysURL.path)
    /// Touch screen mode, experimental: the on-screen controls step aside so the whole picture takes touches, as the
    /// Switch's screen does in handheld play (visual novels, touch menus). Remembered for all Switch games. It was held
    /// back in 1.0.6; it returns in 1.0.7 under a new key, so a choice saved by 1.0.5 doesn't come back without the
    /// notice below.
    @AppStorage(SwitchTouchScreenMode.key) private var touchScreenMode = false
    /// The notice shown the first time a player turns touch screen mode on.
    @AppStorage(SwitchTouchScreenMode.noticeKey) private var touchScreenNoticeSeen = false
    @State private var showTouchScreenNotice = false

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

    /// The touch controller shows unless a game controller is connected. Test hook: `-forceTouchPad` shows it anyway
    /// (simulators report a connected controller).
    private var showsTouchPad: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-forceTouchPad") { return true }
        #endif
        return ControllerPicture.showsTouchControls(controllerConnected: pad.isConnected, mode: controllerPicture) && !touchScreenMode
    }

    /// Settings › With a controller, and this game's own choice (read again when its settings close).
    @AppStorage(ControllerPicture.preferenceKey) private var globalControllerPicture = ControllerPicture.fit
    @State private var gameControllerPicture: ControllerPicture?
    private var controllerPicture: ControllerPicture { gameControllerPicture ?? globalControllerPicture }
    /// Settings › With touch controls, and this game's own choice (read again when its settings close).
    @AppStorage(ControllerPicture.touchPreferenceKey) private var globalTouchPicture = ControllerPicture.fit
    @State private var gameTouchPicture: ControllerPicture?
    /// Fit, Fill or Stretch while the touch controls show; Fit while a TV shows the game.
    private var touchPictureMode: ControllerPicture {
        onTV ? .fit : (gameTouchPicture ?? globalTouchPicture).resolvedForTouch(game.system)
    }

    /// The picture's mode on the device while the touch controls are hidden: only for play with a controller (touch screen
    /// mode hides them too), Fit while a TV shows the game, and never cropping the picture while it takes touches.
    private var pictureMode: ControllerPicture {
        guard pad.isConnected, !onTV else { return .fit }
        return controllerPicture.resolved(for: game.system, touchScreenPicture: touchScreenMode)
    }

    /// The picture is on a TV (wired or AirPlay); this device shows the controls.
    private var onTV: Bool { ExternalGameDisplay.shared.connected && ExternalGameDisplay.shared.switchGame === session }

    private var needsKeys: Bool { library.fileURL(for: game).pathExtension.lowercased() != "nro" && !keysReady }

    private var errorActions: [GameProblemView.Action] {
        if session.missingUpdate {
            return [.init(title: "Add the update", systemImage: "square.and.arrow.down", primary: true) {
                        dismiss()
                        // Close the game's sheet too, then open Add games once both have gone.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { app.selectedGame = nil }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { app.showAddGames = true }
                    },
                    .init(title: "Back to library") { dismiss() }]
        }
        var actions: [GameProblemView.Action] = [
            .init(title: "Try again", systemImage: "arrow.clockwise", primary: true) { resetSession() }]
        if library.fileURL(for: game).pathExtension.lowercased() != "nro" {
            actions.append(.init(title: "Replace Switch keys", systemImage: "key") { pickingKeys = true })
        }
        actions.append(.init(title: "Back to library") { dismiss() })
        return actions
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if needsKeys {
                GameProblemView(
                    game: game, eyebrow: "SWITCH KEYS NEEDED",
                    message: keyError ?? "Choose the prod.keys file from your Switch to open this game.",
                    symbol: "key.fill",
                    actions: [.init(title: "Import prod.keys", systemImage: "key", primary: true) { pickingKeys = true },
                              .init(title: "Back to library") { dismiss() }])
            } else if let error = session.error {
                GameProblemView(game: game, eyebrow: session.missingUpdate ? "UPDATE NEEDED" : "GAME STOPPED",
                                message: keyError ?? error,
                                symbol: session.missingUpdate ? "arrow.down.circle.fill" : "exclamationmark.triangle.fill",
                                details: session.errorDetails, actions: errorActions, recordsReport: true)
            } else {
                GeometryReader { area in
                    let style = skins.builtIn(for: game.system, isPro: pro.isPro)
                    let overlay = skins.display(for: game.system) == .overlay
                    BuiltInPlayArea(size: area.size, system: game.system, style: style, input: session.input,
                                    showsPad: showsTouchPad, displayAspect: 16.0 / 9,
                                    overlayOpacity: overlay ? skins.opacity(for: game.system) : nil,
                                    overlayLook: skins.overlayLook(for: game.system), overlayTint: skins.overlayTint(for: game.system),
                                    layout: layouts.layout(for: game, isPro: pro.isPro, overlay: overlay),
                                    quickActions: skins.quickActions(for: game),
                                    onQuickAction: { action in
                                        if action == .controls { showControlSettings = true } else if action == .menu { showMenu = true }
                                    },
                                    hinge: overlay ? nil : hingeSplit(area),
                                    controllerPicture: pictureMode, touchPicture: touchPictureMode,
                                    menu: { showMenu = true }) { _ in
                        SwitchScreenView(session: session, onTouches: session.takesTouches ? { session.touch($0) } : nil) { layer in
                            let preferences = GamePreferences.read(game.id)
                            session.start(game: library.fileURL(for: game), layer: layer, imageLayer: session.surface.imageLayer,
                                          renderScale: preferences.profile().switchRenderScale,
                                          language: GameLanguage.environment(for: .nintendoSwitch,
                                                                             language: preferences.language(for: .nintendoSwitch))?.value,
                                          controller: preferences.switchController)
                        }.aspectRatio(16.0 / 9, contentMode: .fit)
                        // Centred on the game's screen, not on the whole view, where it sat over the controls.
                        .overlay {
                            if !session.rendering {
                                GameLoadingView(game: game)
                            } else if onTV {
                                // The picture is on the TV; this device keeps the controls (as with the Wii U's TV picture).
                                Label("External display connected", systemImage: "tv")
                                    .font(.headline).foregroundStyle(.white.opacity(0.7))
                            }
                        }
                        .overlay(alignment: .topLeading) {
                            if showFrameRate, session.rendering, session.measuredFPS > 0 {
                                FrameRateBadge(fps: session.measuredFPS).padding(8)
                            }
                        }
                    }
                }
                // The on-screen controls have their own menu button, so this one is only for play with a controller,
                // when they're hidden; on top of the touch skin it covered ZR.
                // With a controller it follows Settings › Controller › On-screen menu button; in touch screen mode without
                // one it always shows.
                if !showsTouchPad {
                    VStack {
                        HStack {
                            Spacer()
                            GameMenuCornerButton(mode: pad.isConnected
                                                 ? OnScreenButtonMode.menuButton(gameOnScreenMenu ?? globalOnScreenMenu, controllerOpensMenu: true)
                                                 : .show) { showMenu = true }
                        }
                        Spacer()
                    }.padding(8)
                }
            }
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .modifier(LabsGameplayChrome())
        // Like the other players: the home indicator stays out of the way of the picture.
        .persistentSystemOverlays(.hidden)
        .controllerEventsGoToGame()
        .observeDuoHinge { closed, partial in
            hingeClosed = closed
            hingePartiallyOpen = partial
        }
        .onAppear {
            session.input.system = game.system
            session.input.mapping = mappings.active(for: game, isPro: pro.isPro)
            ExternalGameDisplay.shared.switchGame = session
        }
        .recordsFrameRate(game: game.id, running: !showMenu && phase == .active && session.rendering) { session.measuredFPS }
        .onDisappear {
            if ExternalGameDisplay.shared.switchGame === session { ExternalGameDisplay.shared.switchGame = nil }
            session.stop()
        }
        .keepsScreenAwakeWhilePlaying()
        .onChange(of: session.finished) { if session.finished { dismiss() } }
        .onChange(of: showMenu) { session.pause(showMenu || phase != .active) }
        .onChange(of: controls.gameLevel) { session.setVolume(controls.gameLevel) }
        .onChange(of: phase) { session.pause(showMenu || phase != .active) }
        // The same pause card as the other consoles: resume, game settings, touch controls (skins and layout),
        // brightness and music. It used to be a bare dialog with only "Return to library".
        .overlay { if showMenu { pauseMenu } }
        // The first time touch screen mode is turned on: what it is for, that it's experimental and how to leave it.
        .alert(SwitchTouchScreenMode.noticeTitle, isPresented: $showTouchScreenNotice) {
            Button("Cancel", role: .cancel) {}
            Button("Turn on") {
                touchScreenNoticeSeen = true
                touchScreenMode = true
                showMenu = false
            }
        } message: {
            Text(SwitchTouchScreenMode.noticeMessage)
        }
        .overlay { ExitConfirmationCard(confirmation: exitConfirmation, gameTitle: game.displayTitle) { session.stop(); dismiss() } }
        .onChange(of: showMenu) {
            if !showMenu { exitConfirmation.dismiss() }
            // While playing, controller buttons belong to the game: no menu navigation and no interface sounds
            // (players heard a click on every button press). The pause menu takes them back.
            pad.suppressNavigation = !showMenu
        }
        .modifier(InGameControls(game: game, presented: $showControlSettings, supportsImports: false))
        // The game asks for text (a name, a message): Texel's text box stands in for the Switch keyboard.
        .modifier(SwitchTextBox(session: session))
        .sheet(isPresented: $showPreferences, onDismiss: {
            applyControllerChoices()
        }) { Group { GamePreferencesView(game: game) }.texelEnvironment() }
        .sheet(isPresented: $showControllerButtons, onDismiss: applyControllerChoices) {
            Group { ControllerButtonsSheet(game: game) }.texelEnvironment()
        }
        .onAppear {
            applyControllerChoices()
            pad.suppressNavigation = !showMenu
            // Settings › Controller › Open the game menu with, when it isn't Hold Menu.
            pad.onGameMenuTrigger = {
                guard !showPreferences, !showControlSettings, !showMusicProviders, !showPauseSound, !showControllerButtons else { return }
                showMenu.toggle()
            }
            pad.onHeldBackTap = { button in session.input.pulse(tapOf: button) }
            // The controller's Menu button is the game's + (SwitchCore reads it directly). Here, as on the other
            // consoles, holding it opens Texel's pause menu and pressing it in the menu closes it. Before, every press
            // also beeped and opened the app's quick panel under the game.
            pad.onRawMenu = { pressed in
                if showControllerButtons { return }
                if showMenu {
                    if pressed, !showPreferences, !showControlSettings, !showMusicProviders, !showPauseSound {
                        showMenu = false
                    }
                    return
                }
                if pressed {
                    let hold = DispatchWorkItem {
                        menuHold = nil
                        showMenu = true
                    }
                    menuHold = hold
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: hold)
                } else {
                    menuHold?.cancel()
                    menuHold = nil
                }
            }
            pad.push("switch-player") { command in
                guard showMenu, !showPreferences, !showControlSettings, !showMusicProviders, !showPauseSound, !showControllerButtons,
                      !showTouchScreenNotice else { return }
                if exitConfirmation.isShown {
                    if exitConfirmation.handle(command) { session.stop(); dismiss() }
                    return
                }
                switch command {
                case .up: menuIndex = menuIndex(onScreen: .up) ?? max(0, menuIndex - 1)
                case .down: menuIndex = menuIndex(onScreen: .down) ?? min(menuItems.count - 1, menuIndex + 1)
                // Along the Game settings and Exit row, and, with two columns, between Resume and the actions.
                case .right, .left:
                    if let index = menuIndex(onScreen: command == .right ? .right : .left) { menuIndex = index; return }
                    guard let item = focusedMenuItem else { return }
                    let forward = command == .right
                    let target: MenuItem? = switch (item, forward) {
                    case (.preferences, true): .exit
                    case (.exit, false): .preferences
                    case (.resume, true): menuTwoColumns ? .preferences : nil
                    case (_, false) where menuTwoColumns && item != .resume: .resume
                    default: nil
                    }
                    if let target, let index = menuItems.firstIndex(of: target) { menuIndex = index }
                // A controller's Exit asks first, so one stray press can't end the game.
                case .confirm where focusedMenuItem == .exit: exitConfirmation.ask()
                case .confirm: if let item = focusedMenuItem { activate(item) }
                case .back: showMenu = false
                default: break
                }
            }
        }
        .onDisappear {
            pad.pop("switch-player")
            menuHold?.cancel()
            menuHold = nil
            pad.onRawMenu = nil
            pad.onGameMenuTrigger = nil
            pad.onHeldBackTap = nil
            pad.menuTrigger = .menuButton
            pad.suppressNavigation = false
        }
        #if DEBUG
        // Test hook: `-switchKeyboardTest` asks for text through the engine's keyboard callback after 10 s.
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-switchKeyboardTest") else { return }
            try? await Task.sleep(for: .seconds(10))
            session.testKeyboardRequest()
        }
        // Test hook: `-switchMenu` opens the pause menu a few seconds after the game starts.
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-switchMenu") else { return }
            try? await Task.sleep(for: .seconds(6))
            showMenu = true
        }
        #endif
        .texelFileImporter(isPresented: $pickingKeys, allowedContentTypes: [.item]) { result in
            do {
                try SwitchCore.importKeys(result.get())
                if session.error != nil { resetSession() }
                keysReady = true
                keyError = nil
            } catch {
                if (error as NSError).code != NSUserCancelledError {
                    keyError = "Couldn’t read Switch keys from that file. Choose your prod.keys file.".localized
                }
            }
        }
    }
    private enum MenuItem: Int, CaseIterable { case resume, preferences, exit, touchScreen, touchControls, controllerButtons }

    /// The pause menu's rows in order, for controller navigation.
    private var menuItems: [MenuItem] {
        MenuItem.allCases.filter {
            switch $0 {
            case .touchScreen: session.takesTouches && !pad.isConnected
            case .controllerButtons: pad.isConnected
            default: true
            }
        }
    }

    /// The mapping, what opens the menu and the on-screen menu button, read again when Game settings or Controller
    /// buttons close.
    private func applyControllerChoices() {
        let preferences = GamePreferences.read(game.id)
        gameControllerPicture = preferences.controllerPicture
        gameTouchPicture = preferences.touchPicture
        gameOnScreenMenu = preferences.onScreenMenu
        let profile = mappings.active(for: game, isPro: pro.isPro)
        session.input.mapping = profile
        pad.menuTrigger = profile?.menuTrigger(global: .global()) ?? .global()
    }

    /// On the wide card the d-pad moves to what is visibly in that direction (see `PauseFocusMap`).
    private func menuIndex(onScreen direction: PauseFocusMap.Direction) -> Int? {
        guard menuTwoColumns, let item = focusedMenuItem else { return nil }
        return menuFocusMap.move(from: item, direction, in: menuItems, isAction: { $0 != .resume }, resume: .resume)
    }

    private var focusedMenuItem: MenuItem? {
        pad.isConnected && menuItems.indices.contains(menuIndex) ? menuItems[menuIndex] : nil
    }

    private var pauseMenu: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { showMenu = false }
            GeometryReader { geometry in
                let size = CGSize(width: max(1, geometry.size.width - 24), height: max(1, geometry.size.height - 20))
                GamePauseCard(title: game.displayTitle, game: game, availableSize: size,
                              musicProviders: $showMusicProviders, soundPresented: $showPauseSound,
                              focusedAction: focusedMenuItem?.rawValue,
                              onColumnsChange: { menuTwoColumns = $0 }, focusMap: menuFocusMap) {
                    menuRow(.resume, "Resume", "play.fill")
                    HStack(spacing: 6) {
                        menuRow(.preferences, "Game settings", "slider.horizontal.3")
                        menuRow(.exit, "Exit game", "xmark")
                    }
                    .environment(\.pauseTiles, true)
                    if showsTouchPad { PauseLookPicker(system: game.system, supportsImports: false) }
                    if menuItems.contains(.touchScreen) {
                        menuRow(.touchScreen, touchScreenMode ? "Show the controls" : "Touch screen (experimental)",
                                touchScreenMode ? "gamecontroller" : "hand.tap")
                    }
                    menuRow(.touchControls, "Touch controls", "gamecontroller")
                    if menuItems.contains(.controllerButtons) {
                        menuRow(.controllerButtons, "Controller buttons", "gamecontroller.fill")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { menuIndex = 0 }
    }

    private func menuRow(_ item: MenuItem, _ title: String, _ symbol: String) -> some View {
        Button { activate(item) } label: {
            PauseActionLabel(title, symbol, primary: item == .resume, focused: focusedMenuItem == item, destructive: item == .exit)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("pause.action.\(item)")
        .pauseFocusFrame(item.rawValue)
        .pauseTile()
    }

    private func activate(_ item: MenuItem) {
        switch item {
        case .resume: showMenu = false
        case .preferences: showPreferences = true
        case .touchControls: showControlSettings = true
        case .controllerButtons: showControllerButtons = true
        case .touchScreen:
            if touchScreenMode || touchScreenNoticeSeen {
                touchScreenMode.toggle()
                showMenu = false
            } else {
                showTouchScreenNotice = true
            }
        case .exit: session.stop(); dismiss()
        }
    }

    private func resetSession() {
        session.stop()
        let previous = session
        session = SwitchSession()
        if ExternalGameDisplay.shared.switchGame === previous { ExternalGameDisplay.shared.switchGame = session }
        session.input.system = game.system
        session.input.mapping = mappings.active(for: game, isPro: pro.isPro)
        keyError = nil
    }

}

/// Touch screen mode for Switch games (pause menu › Touch screen (experimental)).
enum SwitchTouchScreenMode {
    /// Whether it's on, for all Switch games. 1.0.5 kept its choice in "switch.touchScreenMode"; 1.0.6 ignored that, and
    /// 1.0.7 doesn't read it, so every player sees the notice before the controls go away.
    static let key = "switch.touchScreenExperimental"
    /// Whether the player has seen the notice and turned the mode on once.
    static let noticeKey = "switch.touchScreenNoticeSeen"
    static let noticeTitle: LocalizedStringKey = "Touch screen (experimental)"
    static let noticeMessage: LocalizedStringKey = "This mode is experimental. It hides the on-screen controls so you can tap the picture, for games played by touch such as visual novels. Some games ignore touches or respond in the wrong place. To turn it off, open the pause menu with the button in the corner and choose Show the controls."
}

/// Texel's text box for a game's text request (the Switch software keyboard).
private struct SwitchTextBox: ViewModifier {
    let session: SwitchSession
    @State private var text = ""

    private var title: String {
        guard let request = session.keyboard else { return "" }
        return request.header.isEmpty ? "Enter text".localized : request.header
    }

    private var presented: Binding<Bool> {
        // The alert closes only through its own buttons (which answer the game) or when the game closes the keyboard,
        // so the setter has nothing to do. Cancelling here used to cancel the game's NEXT request when a game asked
        // again while the previous alert was still closing (Tomodachi Life after a name it rejects).
        Binding(get: { session.keyboard != nil }, set: { _ in })
    }

    private var message: String {
        guard let request = session.keyboard else { return "" }
        let limit = request.maxLength > 0 ? String(format: "Up to %lld characters.".localized, request.maxLength) : ""
        return [request.subtitle, limit].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: presented) {
                TextField(session.keyboard.map { $0.guide.isEmpty ? $0.initial : $0.guide } ?? "", text: $text)
                    .keyboardType(session.keyboard?.numeric == true ? .numberPad : .default)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) { session.answerKeyboard(text, accepted: false) }
                Button("OK") { session.answerKeyboard(text, accepted: true) }
            } message: {
                Text(message)
            }
            .onChange(of: session.keyboard?.id) { text = session.keyboard?.initial ?? "" }
    }
}
