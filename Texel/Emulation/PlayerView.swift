import GameController
import SwiftUI
import TipKit
import UIKit

/// The layer the session draws frames into. Nearest-neighbour scaling keeps pixels sharp.
struct GameScreenView: View {
    let session: EmulatorSession
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    var secondary = false
    var external = false
    var acceptsTouch: Bool?
    var screenName: String?
    /// See `GameSurfaceView.visibleRects` and `touchRect`.
    var visibleRects: [CGRect]?
    var touchRect: CGRect?

    var body: some View {
        let display = ExternalGameDisplay.shared
        let onTV = display.connected && display.session === session
        let hostsHardware = !secondary && external == onTV
        GameScreenSurface(session: session, crop: crop, secondary: secondary, external: external,
                          hardwareLayer: hostsHardware ? session.hardwareLayer : nil,
                          smoothPixels: session.gamePreferences.smoothPixels,
                          screenEffect: session.screenEffect,
                          acceptsTouch: acceptsTouch ?? session.usesPointer,
                          screenName: screenName ?? (session.input.system == .vita ? "Vita touch screen" : nil),
                          visibleRects: visibleRects, touchRect: touchRect,
                          optionsRevision: session.liveOptionsRevision)
            .overlay {
                if !session.translatedLines.isEmpty, session.hardwareLayer == nil || hostsHardware {
                    TranslatedGamePicture(lines: session.translatedLines, crop: crop)
                }
            }
    }
}

private extension EnvironmentValues {
    @Entry var vitaUsesBothPanels = false
}

private struct GameScreenSurface: UIViewRepresentable {
    @Environment(\.vitaUsesBothPanels) var vitaUsesBothPanels

    let session: EmulatorSession
    let crop: CGRect
    let secondary: Bool
    let external: Bool
    let hardwareLayer: CALayer?
    let smoothPixels: Bool
    let screenEffect: ScreenEffect
    let acceptsTouch: Bool
    let screenName: String?
    let visibleRects: [CGRect]?
    let touchRect: CGRect?
    var optionsRevision = 0

    func makeUIView(context: Context) -> GameSurfaceView {
        let view = GameSurfaceView()
        view.backgroundColor = .black
        view.layer.magnificationFilter = .nearest
        view.layer.minificationFilter = .linear
        view.layer.contentsGravity = .resize
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: GameSurfaceView, context: Context) {
        view.showFrames(of: session, as: external ? .tv : (secondary ? .secondary : .main))
        view.layer.magnificationFilter = smoothPixels ? .linear : .nearest
        if view.layer.contentsRect != crop {
            view.layer.contentsRect = crop
            view.redrawEffect()
        }
        view.isAccessibilityElement = screenName != nil
        view.accessibilityLabel = screenName
        view.hardwareLayer = hardwareLayer
        if view.optionsRevision != optionsRevision {
            // A live option change (the PS2's resolution) can change the size of the picture's drawable.
            view.optionsRevision = optionsRevision
            view.setNeedsLayout()
        }
        view.setScreenEffect(screenEffect, parameters: session.screenEffectParameters)
        if hardwareLayer == nil, view.layer.contents == nil, let frame = session.presentedSoftwareFrame {
            GameSurfaceView.show(frame, on: view.layer)
        }

        view.visibleRects = visibleRects
        view.touchRect = touchRect
        view.tracksBothPanels = vitaUsesBothPanels && session.input.system == .vita
        view.pointerInput = acceptsTouch && (session.input.system != .vita || session.phase == .running) ? session.input : nil
    }
}

/// The full-screen player: the game picture, an on-screen pad when no controller is connected, and the in-game menu.
struct PlayerView: View {
    let game: Game
    @Environment(LibraryStore.self) private var library
    @Environment(MusicLink.self) private var music
    @Environment(ControllerManager.self) private var pad
    @Environment(SystemControls.self) private var controls
    @Environment(ProStore.self) private var pro
    @Environment(SkinStore.self) private var skins
    @Environment(MappingStore.self) private var mappings
    @Environment(TouchLayoutStore.self) private var touchLayouts
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @State private var session = EmulatorSession()
    @State private var wiiPreferences = GamePreferences()
    /// The Wii disc's six-character ID, which picks the controller a game starts with.
    @State private var wiiGameID: String?
    @AppStorage("wii.motionPlus") private var defaultMotionPlus = false
    @AppStorage("wii.phoneMotion") private var defaultPhoneMotion = false
    @AppStorage("wii.stickSwing") private var defaultStickSwing = false
    @AppStorage("n3ds.motion") private var defaultHandheldMotion = true
    @State private var translateGame = false
    @AppStorage("translation.source") private var sourceLanguage = "ja"
    @AppStorage("translation.target") private var targetLanguage = "en"
    @State private var screenshotStatus: String?
    @State private var confirmRestart = false
    @State private var exitConfirmation = ExitConfirmation()
    @State private var showPreferences = false
    /// Core options as the running game started with them, to tell which Game settings changes need a restart.
    @State private var appliedOptions: [String: String] = [:]
    @State private var restartToApply = false
    /// Play was pressed and the game is about to load. The engine loads on the main thread (Dolphin needs a few
    /// seconds for a disc), so the skin is drawn first with a note, then the game loads.
    @State private var startRequested = false
    /// The folded iPhone Duo's cover screen with a console skin: how far the play area reaches into the camera's column
    /// on the right (its safe-area inset), and how far down it starts so nothing sits under the camera housing.
    @State private var coverReach: CGFloat = 0
    @State private var coverDrop: CGFloat = 0
    /// The screen's left and right safe-area insets (the folded Duo's camera column when it is held sideways), so the
    /// sideways DS/3DS housing can run to both edges.
    @State private var sideInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0)
    /// The folded Duo held sideways: where the camera's housing is, in global coordinates (see `cameraHoles`).
    @State private var cameraHoles: [CGRect] = []
    @Environment(\.layoutDirection) private var appLayoutDirection
    /// The whole screen in global coordinates, to measure the camera's column on either side (`foldedSideways`).
    @State private var screenFrame: CGRect = .zero
    @State private var ended = false
    @State private var touchPlayerOne = false
    @State private var showCheats = false
    @State private var vitaTouchMode: GamePreferences.VitaTouchMode = .front
    @State private var showMenu = false
    @State private var showControlSettings = false
    /// Pause menu › Controller buttons: the mapping editor for this game, over the paused game.
    @State private var showControllerButtons = false
    /// Non-nil while the player is rearranging the on-screen pad.
    @State private var layoutDraft: TouchLayout?
    @State private var layoutSelection: PadGroup?
    @State private var layoutIsLandscape = false
    @State private var menuSelection = MenuItem.resume
    /// The pause card shows the game and the actions side by side (iPad, a wide iPhone).
    @State private var menuTwoColumns = false
    @State private var menuFocusMap = PauseFocusMap()
    /// DS: touch screen first, from this game's settings; read again when the settings close.
    @State private var dsSwapScreens = false
    /// Dreamcast: shows Player 1's VMU screen over the picture.
    @State private var showVMUScreen = false
    /// Sega Saturn: switches Player 1 between the 6-button Control Pad and the analog 3D Control Pad.
    @State private var saturn3DPad = false
    /// DS: played on its side like a book, from this game's settings.
    @State private var dsBook: DSBook?
    /// Where the turned DS skin puts the top screen and the touch screen, in the player's coordinates.
    @State private var bookScreens: [CGRect] = []
    /// The 3DS layout the composed picture asked for (screens opened flat, or at an imported skin's frames).
    @State private var threeDSComposedLayout: String?
    @State private var showMusicProviders = false
    @State private var showPauseSound = false
    @State private var notice: String?
    @State private var latestSlot: SaveSlot?
    @State private var menuHold: DispatchWorkItem?
    @State private var showRewind = false
    @State private var showQuickRewind = false
    @State private var hingeClosed: Bool?
    @State private var hingePartiallyOpen = false
    /// Texel shares a landscape screen with another app (Split View on an iPad or the open iPhone Duo).
    @State private var inSplitView = false
    /// Test hook value: how many moments back quick rewind opens at.
    @State private var quickRewindStartBack = 0
    @State private var paywallFeature: ProFeature?
    /// 4× fast forward was offered this session (once is enough).
    @State private var fastForwardOffered = false
    @State private var autoSaveTimer: Timer?
    @State private var secondsSinceAutoSave = 0
    /// Seconds between automatic saves for the rewind timeline. 0 turns them off.
    @AppStorage("rewindInterval") private var rewindInterval = 30
    @AppStorage("showClockInGame") private var showClockInGame = false
    @AppStorage(FrameRate.showKey) private var showFrameRate = false
    /// Ambient mode: the game's colours glow in the bars around the picture (consoles in `supportsAmbientGlow`).
    @AppStorage("ambientGlow") private var ambientGlow = true
    /// Tips for the game menu's symbol buttons, one at a time, for the buttons this console has (TexelTips).
    @State private var menuTips: TipGroup?
    @FocusState private var keyboardFocus: Bool
    /// Settings › With a controller, and this game's own choice (read again when its settings close).
    @AppStorage(ControllerPicture.preferenceKey) private var globalControllerPicture = ControllerPicture.fit
    @State private var gameControllerPicture: ControllerPicture?
    /// Settings › With touch controls, and this game's own choice (read again when its settings close).
    @AppStorage(ControllerPicture.touchPreferenceKey) private var globalTouchPicture = ControllerPicture.fit
    @State private var gameTouchPicture: ControllerPicture?
    /// Settings › Controller › On-screen menu and rewind buttons, and this game's own choices.
    @AppStorage(OnScreenButtonMode.menuKey) private var globalOnScreenMenu = OnScreenButtonMode.show
    @AppStorage(OnScreenButtonMode.rewindKey) private var globalOnScreenRewind = OnScreenButtonMode.show
    @State private var gameOnScreenMenu: OnScreenButtonMode?
    @State private var gameOnScreenRewind: OnScreenButtonMode?

    private var controllerPicture: ControllerPicture { gameControllerPicture ?? globalControllerPicture }

    /// Keep touch available when the first player's controller is unplugged, and with Keep the skin.
    private var showsTouchPad: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-forceTouchPad") { return true }
        #endif
        return ControllerPicture.showsTouchControls(controllerConnected: pad.isConnected, touchPlayerOne: touchPlayerOne,
                                                    secondarySeat: pad.navigationUsesSecondarySeat, mode: controllerPicture)
    }

    /// Fit, Fill or Stretch for this console's picture on the device while the touch controls are hidden. A TV showing the
    /// game keeps the device on Fit.
    private var pictureMode: ControllerPicture {
        let display = ExternalGameDisplay.shared
        if display.connected && display.session === session { return .fit }
        return controllerPicture.resolved(for: game.system)
    }

    /// Fit, Fill or Stretch for the picture while the touch controls show. A TV showing the game keeps the device on Fit.
    private var touchPictureMode: ControllerPicture {
        let display = ExternalGameDisplay.shared
        if display.connected && display.session === session { return .fit }
        return (gameTouchPicture ?? globalTouchPicture).resolvedForTouch(game.system)
    }

    private enum MenuItem: Int, CaseIterable {
        // Controller focus follows this order, which matches the menu: settings, restart and exit come right after the
        // game column.
        case resume, musicSource, track, playback, brightness, sound, preferences, restart, exit, quickRewind, save, load, rewind, disc
        case translate, ambientGlow, fastForward, sourceLanguage, targetLanguage, rearTouch, vmuScreen, saturn3DPad, handheldMotion, wiiController, motionPlus, phoneMotion, stickSwing
        case cheats, controllerLook, skinChoice, touchControls, controllerButtons, screenshot
    }

    private var menuItems: [MenuItem] {
        MenuItem.allCases.filter { item in
            switch item {
            case .quickRewind: game.system.supportsRewind && !hardcore
            case .rewind: game.system.supportsSaveStates && !hardcore
            case .cheats: game.system.cheatDirectory != nil && !hardcore
            case .controllerLook: showsTouchPad
            case .skinChoice: showsTouchPad && skins.display(for: game.system) == .skin
                && PauseLookPicker.entries(for: game.system, skins: skins, supportsImports: true).count > 1
            case .disc: session.discCount > 1
            case .translate: game.system.supportsTextTranslation
            case .sourceLanguage, .targetLanguage: game.system.supportsTextTranslation && translateGame
            case .rearTouch: game.system == .vita
            case .vmuScreen: game.system == .dreamcast
            case .saturn3DPad: game.system == .saturn
            case .handheldMotion: game.system == .n3ds
            case .wiiController, .motionPlus, .phoneMotion, .stickSwing: game.system == .wii
            case .ambientGlow: game.system.supportsAmbientGlow
            case .controllerButtons: pad.isConnected && game.system.supportsMapping
            default: true
            }
        }
    }

    /// The menu button while a controller hides the touch controls: hidden only when the controller can open the menu.
    private var controllerMenuButton: OnScreenButtonMode {
        OnScreenButtonMode.menuButton(gameOnScreenMenu ?? globalOnScreenMenu, controllerOpensMenu: pad.isConnected)
    }

    /// What opens the menu in this game: its mapping profile's choice, or Settings'.
    private var gameMenuTrigger: MenuTrigger {
        mappings.active(for: game, isPro: pro.isPro)?.menuTrigger(global: .global()) ?? .global()
    }

    private var allowsTriggerRewind: Bool {
        !hardcore && game.system.allowsTriggerRewind(using: mappings.active(for: game, isPro: pro.isPro))
    }

    /// RetroAchievements hardcore mode: no loading states, rewind or cheats while it's on.
    private var hardcore: Bool { RetroAchievements.shared.hardcoreActive }

    /// The camera's column on the folded iPhone Duo held sideways, beside `geo`'s area: how far the screen reaches past
    /// its left and right edges. iOS 27.1 reports the camera housing as an occlusion; earlier, the safe-area insets stand in.
    static func cameraColumns(_ geo: GeometryProxy, fallback: (leading: CGFloat, trailing: CGFloat)) -> (CGFloat, CGFloat) {
        if #available(iOS 27.1, *) {
            let cutouts = geo.reservedRegions(kind: .occlusion).map(\.frame)
            if !cutouts.isEmpty {
                var lead: CGFloat = 0, trail: CGFloat = 0
                for cut in cutouts {
                    if cut.midX < geo.size.width / 2 { lead = max(lead, -cut.minX, cut.maxX > 0 ? cut.maxX : 0) }
                    else { trail = max(trail, cut.maxX - geo.size.width, cut.minX < geo.size.width ? geo.size.width - cut.minX : 0) }
                }
                return (lead, trail)
            }
        }
        return (fallback.leading, fallback.trailing)
    }

    /// The folded Duo with one of Texel's own skins (not the overlay, an imported skin or a controller): the skin uses the
    /// whole cover screen below the camera, instead of stopping beside the camera's column and leaving it empty all the
    /// way down. The DS and 3DS open like the real consoles there; every console since 1.0.7 (Reddit, 8 Dec 2026).
    private var usesWholeCover: Bool {
        Self.coverWholeWidthOn && hingeClosed == true && coverReach > 0 && showsTouchPad
            && skins.display(for: game.system) != .overlay
            && skins.builtIn(for: game.system, isPro: pro.isPro).usesButtonColors
            && skins.importedLayout(for: game.system, landscape: false, duo: .outer) == nil
    }

    /// The folded Duo held sideways with one of Texel's own skins: the skin runs under the camera's column to the screen's
    /// edge, so its right-hand buttons sit at the edge and its screen in the middle, instead of leaving that column empty
    /// (the camera is in one of its corners: the controls keep clear of it). Dreamcast and Saturn first; every console
    /// but the DS and 3DS since 1.0.7.
    private var usesWholeCoverSideways: Bool {
        Self.coverWholeWidthOn && hingeClosed == true && layoutIsLandscape && showsTouchPad
            && max(sideInsets.leading, sideInsets.trailing) > 20
            // The DS and 3DS lay out their two screens for the space beside the column.
            && ![.nds, .n3ds].contains(game.system)
            && skins.display(for: game.system) != .overlay
            && skins.builtIn(for: game.system, isPro: pro.isPro).usesButtonColors
            && skins.importedLayout(for: game.system, landscape: true, duo: .outer) == nil
    }

    /// Test hook: `-coverWholeWidth NO` keeps every folded Duo skin beside the camera, as before 1.0.7.
    static let coverWholeWidthOn = UserDefaults.standard.string(forKey: "coverWholeWidth").map { $0 != "NO" } ?? true

    /// The folded Duo held sideways: where the camera sits, in global coordinates, so a skin that runs under its column
    /// keeps its buttons clear of it (the shoulder button in the corner sat under the camera). Upright the camera is at
    /// the top of the right-hand column, so turned with the column on the left it is at the column's top, and with the
    /// column on the right at its bottom. The lens takes about 30 to 66 points from that corner (the simulator's own
    /// drawing of it, 8 Dec 2026); the system's measurement is used when it gives one.
    private static func cameraHoles(_ proxy: GeometryProxy) -> [CGRect] {
        let insets = proxy.safeAreaInsets, size = proxy.size
        let column = max(insets.leading, insets.trailing)
        guard size.width > size.height, column > 20 else { return [] }
        let origin = proxy.frame(in: .global).origin
        if #available(iOS 27.1, *) {
            let cutouts = proxy.reservedRegions(kind: .occlusion).map(\.frame).filter { $0.width > 1 && $0.height > 1 }
            if !cutouts.isEmpty { return cutouts.map { $0.offsetBy(dx: origin.x, dy: origin.y) } }
        }
        let side = column * 0.88
        let hole = insets.leading > insets.trailing
            ? CGRect(x: -insets.leading, y: -insets.top, width: side, height: side)
            : CGRect(x: size.width + insets.trailing - side, y: size.height + insets.bottom - side, width: side, height: side)
        return [hole.offsetBy(dx: origin.x, dy: origin.y)]
    }

    /// The camera's column on the cover screen and where its housing ends, from the screen's insets and cutouts.
    /// `rightToLeft`: the app's language runs right to left, so the proxy's leading edge is the screen's right.
    private static func coverArea(_ proxy: GeometryProxy, rightToLeft: Bool) -> [CGFloat] {
        let raw = proxy.safeAreaInsets
        let insets = rightToLeft ? (leading: raw.trailing, trailing: raw.leading) : (leading: raw.leading, trailing: raw.trailing)
        let size = proxy.size
        // Only upright, with the camera beside the picture on the right.
        guard size.height > size.width, insets.trailing > 20, insets.leading < 1 else { return [0, 0] }
        var housingBottom = insets.trailing
        if #available(iOS 27.1, *) {
            let right = proxy.reservedRegions(kind: .occlusion).map(\.frame).filter { $0.midX > size.width / 2 }
            if let lowest = right.map(\.maxY).max() { housingBottom = lowest }
        }
        // `proxy` measures inside the safe area: the housing's bottom is counted from its top edge.
        return [insets.trailing, max(0, housingBottom + 6)]
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { screenFrame = $0 }
            if ambientGlow && game.system.supportsAmbientGlow {
                AmbientGlowView(session: session).ignoresSafeArea()
            }

            GeometryReader { geo in
                let landscape = geo.size.width > geo.size.height
                let duo = DuoSkinLayout(geometry: geo, hingeClosed: hingeClosed, partiallyOpen: hingePartiallyOpen)
                let style = skins.builtIn(for: game.system, isPro: pro.isPro)
                let overlay = skins.display(for: game.system) == .overlay
                let dual = game.system == .nds || game.system == .n3ds
                // A DS or 3DS opened halfway uses its open layout below (top screen above the fold, the touch screen
                // with the buttons below it), like the real handheld. Split at the hinge, the DS picture stayed white
                // and the 3DS lost its bottom screen.
                // Only upright: held sideways (the fold top to bottom) the usual landscape layout stays.
                let splitAtHinge = !overlay && (hingePartiallyOpen || (showsTouchPad && style.id == "duo")) && duo.foldAcross
                    && !(dual && hingePartiallyOpen && showsTouchPad && style.usesButtonColors)
                let splitDSScreens = ExternalGameDisplay.shared.splitsDSScreens(for: session)
                // A DS game played on its side (Brain Age): the DS turned a quarter, screens side by side. Only while the
                // screen is wider than tall: held upright, the player turns the phone instead and sees the usual DS. With
                // the TV showing the top screen, the phone keeps the touch screen as usual.
                let book = splitDSScreens || !landscape ? nil : dsBook
                let displayWide = splitAtHinge ? (duo.screen.map { $0.width > $0.height } ?? landscape) : landscape
                // The folded iPhone Duo held sideways, after Delta: the DS or 3DS screens side by side across the top
                // and the console's controller below them (Hernan, 5 Dec 2026).
                let foldedSideways = hingeClosed == true && landscape && dual && showsTouchPad && !overlay
                    && style.usesButtonColors && !splitDSScreens && book == nil
                    && skins.importedLayout(for: game.system, landscape: true, duo: .outer) == nil
                let arrangement = foldedSideways ? DualScreenLayout.sideBySide : skins.screenLayout(for: game.system)
                // On a squarer screen (the open Duo, an iPad) the DS skin opens flat: top screen, hinge, touch screen. The
                // 3DS too, held upright.
                let opensFlat = !overlay && showsTouchPad && style.usesButtonColors && !splitDSScreens && !splitAtHinge && book == nil
                    && !foldedSideways
                    && ConsoleSkinLayout.opensDS(game.system, in: geo.size)
                let openDS: Bool? = opensFlat ? !landscape : nil
                let usualAspect: CGFloat = dual ? arrangement.aspect(system: game.system, landscape: displayWide)
                    : session.frameSize.width / session.frameSize.height
                let aspect: CGFloat = splitDSScreens ? 4.0 / 3 : (opensFlat ? DualScreenLayout.openAspect(game.system, upright: !landscape) : usualAspect)
                let imported = showsTouchPad && !overlay ? skins.importedLayout(for: game.system, landscape: landscape, duo: duo.display) : nil
                // The 3DS composes its picture to Texel's own screen positions when it opens flat or an imported skin
                // places both screens.
                let composes = game.system == .n3ds && !splitDSScreens
                    && (imported.map { $0.threeDSScreens != nil } ?? opensFlat)
                let skinHasMenu = imported.map { skin in
                    skin.items.contains { if case .action(.menu) = $0.target { return true }; return false }
                } ?? style.usesButtonColors
                // Beside another app, the DS keeps its top screen in Texel's window and puts the touch screen with
                // its controls along the bottom of the whole screen, the way a keyboard appears.
                let dsKeyboard = game.system == .nds && !splitDSScreens && showsTouchPad && !overlay && imported == nil && style.usesButtonColors
                    && (inSplitView || Self.forcesDSKeyboard) && book == nil
                // With the console's own skin, the whole DS skin turns on its side, as the real DS does in Brain Age:
                // shell, hinge, buttons and both screens. On a squarer screen (the open Duo) it is the DS opened flat,
                // so the top screen sits on one side of the fold and the touch screen among the buttons on the other.
                let bookSkin = book != nil && showsTouchPad && !overlay && imported == nil && style.usesButtonColors
                // Otherwise (a controller, the overlay, an imported skin) only the turned screens show: on the open Duo,
                // one on each side of the fold; on any other iPhone they fill the screen.
                let bookPages: [CGRect]? = book == nil ? nil
                    : (!duo.foldAcross ? duo.screen.flatMap { left in duo.controls.map { [left, $0] } } : nil) ?? DSBook.pages(in: geo.size)
                ZStack {
                    if dsKeyboard {
                        DSSingleScreen(session: session, panel: .top)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if !showMenu && !showQuickRewind && !showRewind {
                            ScreenWideKeyboard {
                                ConsoleSkinView(system: .nds, style: style, input: session.input, presentation: .keyboard,
                                                layout: currentLayout, menu: touchMenu) { _ in
                                    DSSingleScreen(session: session, panel: .touch)
                                }
                            }
                            .frame(width: 1, height: 1)
                            .accessibilityHidden(true)
                        }
                    } else if let book, bookSkin {
                        let turned = CGSize(width: geo.size.height, height: geo.size.width)
                        let opens = ConsoleSkinLayout.opensDS(.nds, in: turned)
                        BuiltInPlayArea(size: turned, system: .nds, style: style, input: session.input, showsPad: true,
                                        displayAspect: opens ? DualScreenLayout.openAspect(upright: true) : arrangement.aspect(system: .nds, landscape: false),
                                        layout: currentLayout, quickActions: skins.activeQuickActions, onQuickAction: performQuickAction,
                                        menu: touchMenu) { size in
                            DSScreenSlots(size: size, layout: arrangement, open: opens ? true : nil, space: "player") { bookScreens = $0 }
                        }
                        .frame(width: turned.width, height: turned.height)
                        .rotationEffect(.degrees(book.degrees))
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                        if bookScreens.count == 2 {
                            DSBookPair(session: session, book: book, size: geo.size, pages: book.sources.map { bookScreens[$0] })
                        }
                    } else if let book, let bookPages {
                        DSBookPair(session: session, book: book, size: geo.size, pages: bookPages)
                    } else if let imported {
                        DeltaSkinPlayArea(session: session, layout: imported, size: geo.size, onAction: skinAction) { threeDSComposedLayout = $0 }
                    } else if foldedSideways {
                        // After Delta and the DS Lite: a plastic lid with the two screens recessed side by side, the hinge
                        // bar, and the controller below. Lid and controller run to both screen edges under the camera's
                        // column; the screens stay centred and clear of the camera on either side.
                        // iOS keeps the app's window off the camera's column, so measure the window against the
                        // physical screen.
                        let (lead, trail) = Self.cameraColumns(geo, fallback: sideInsets)
                        let fullWidth = geo.size.width + lead + trail
                        let fullMinX = -lead
                        let fullMidX = fullMinX + fullWidth / 2
                        let aspect = arrangement.aspect(system: game.system, landscape: true)
                        // Up to about 42% of the height. The DS's pair fits centred on the physical screen, between the
                        // camera's column and its mirror image; the 3DS's wider pair would lose a tenth of its size
                        // there, so it takes the window's width and sits off the camera's column, slightly off centre.
                        let widest = min(geo.size.width - 24, geo.size.height * 0.42 * aspect)
                        let centred = 2 * min(fullMidX - 3, geo.size.width - 3 - fullMidX)
                        let fitsCentred = centred >= widest * 0.95
                        let pictureWidth = fitsCentred ? min(widest, centred) : widest
                        let pictureHeight = pictureWidth / aspect
                        let pictureMidX = fitsCentred ? fullMidX
                            : min(max(fullMidX, 12 + pictureWidth / 2), geo.size.width - 12 - pictureWidth / 2)
                        let pictureTop: CGFloat = 16
                        let pictureOrigin = CGPoint(x: pictureMidX - pictureWidth / 2, y: pictureTop)
                        let screens = arrangement.screens(system: game.system, in: CGSize(width: pictureWidth, height: pictureHeight), landscape: true)
                            .map { $0.offsetBy(dx: pictureOrigin.x, dy: pictureOrigin.y) }
                        let deckTop = pictureTop + pictureHeight + 12
                        let lid = CGRect(x: fullMinX, y: -80, width: fullWidth, height: deckTop + 80 + 4)
                        SidewaysDSLid(colors: style.shell ?? [Color.gray, Color.black], darkFrames: game.system == .n3ds,
                                      screens: screens.map { $0.offsetBy(dx: -lid.minX, dy: -lid.minY) }, size: lid.size)
                            .frame(width: lid.width, height: lid.height)
                            .position(x: lid.midX, y: lid.midY)
                        gamePicture(in: CGSize(width: pictureWidth, height: pictureHeight), landscape: true,
                                    arrangement: arrangement, fill: true)
                            .frame(width: pictureWidth, height: pictureHeight)
                            .position(x: pictureMidX, y: pictureTop + pictureHeight / 2)
                        ConsoleSkinView(system: game.system, style: style, input: session.input, presentation: .controls,
                                        layout: currentLayout, editor: layoutEditor, quickActions: skins.activeQuickActions,
                                        onQuickAction: performQuickAction, menu: touchMenu) { _ in EmptyView() }
                            .frame(width: fullWidth, height: geo.size.height - deckTop)
                            .position(x: fullMidX, y: deckTop + (geo.size.height - deckTop) / 2)
                    } else if splitAtHinge, let picture = duo.screen, let controls = duo.controls {
                        gamePicture(in: picture.size, landscape: displayWide, arrangement: arrangement, fill: true)
                            .frame(width: picture.width, height: picture.height)
                            .position(x: picture.midX, y: picture.midY)
                        if showsTouchPad {
                            if style.usesButtonColors {
                                ConsoleSkinView(system: game.system, style: style, input: session.input, presentation: .controls,
                                                layout: currentLayout, editor: layoutEditor, menu: touchMenu) { _ in EmptyView() }
                                    .frame(width: controls.width, height: controls.height)
                                    .position(x: controls.midX, y: controls.midY)
                            } else {
                                let scale = min(1, controls.width / 370, controls.height / 350)
                                SkinnedPad(input: session.input, style: style, system: game.system, compact: false,
                                           layout: currentLayout, editor: layoutEditor)
                                    .frame(width: max(350, controls.width / scale - 20), height: max(330, controls.height / scale - 20))
                                    .scaleEffect(scale)
                                    .position(x: controls.midX, y: controls.midY)
                            }
                        }
                    } else {
                        BuiltInPlayArea(size: geo.size, system: game.system, style: style, input: session.input, showsPad: showsTouchPad,
                                        displayAspect: aspect, dsTouchScreenOnly: splitDSScreens,
                                        overlayOpacity: overlay ? skins.opacity(for: game.system) : nil,
                                        overlayLook: skins.overlayLook(for: game.system), overlayTint: skins.overlayTint(for: game.system), layout: currentLayout,
                                        editor: layoutEditor, quickActions: skins.activeQuickActions, onQuickAction: performQuickAction,
                                        controllerPicture: pictureMode, touchPicture: touchPictureMode, menu: touchMenu) { size in
                            // With a controller (Fit, Fill or Stretch) the play area has already sized the picture: it is
                            // drawn exactly at that size, without whole-number pixel steps. In Fit the steps left a wide
                            // black band around a SNES game on the folded iPhone Duo (5x instead of 5.85x in landscape).
                            gamePicture(in: size, landscape: displayWide, arrangement: arrangement,
                                        fill: !showsTouchPad || overlay || style.usesButtonColors, open: openDS)
                        }
                    }
                    playerHUD(showMenuButton: !showsTouchPad || (!skinHasMenu && !overlay) || (book != nil && !bookSkin))
                }
                // The turned DS skin reports where its screens are in this space.
                .coordinateSpace(.named("player"))
                .disabled(showMenu || showQuickRewind || showRewind || paywallFeature != nil)
                .accessibilityHidden(showMenu || showQuickRewind || showRewind || paywallFeature != nil)
                .onChange(of: composes ? threeDSComposedLayout ?? "default" : (displayWide ? arrangement.azaharOption : "default"),
                          initial: true) { _, value in
                    if game.system == .n3ds { session.setThreeDSLayout(value) }
                }
                .onChange(of: landscape && !(splitAtHinge && duo.controls != nil), initial: true) { _, wide in layoutIsLandscape = wide }
                .background(SplitViewReader { inSplitView = $0 }.allowsHitTesting(false))
            }
            // Folded iPhone Duo: the camera takes only the top of the right-hand column, so the skin uses the whole
            // width below it instead of leaving that column empty all the way down (GameCube's buttons sat left of an
            // empty strip, and the narrower area kept the 3DS from opening like the real console).
            .environment(\.skinSpreadsControls, usesWholeCover)
            .environment(\.skinCameraHoles, usesWholeCoverSideways ? cameraHoles : [])
            .padding(.trailing, usesWholeCover ? -coverReach : 0)
            .padding(.top, usesWholeCover ? coverDrop : 0)
            .padding(.leading, usesWholeCoverSideways ? -sideInsets.leading : 0)
            .padding(.trailing, usesWholeCoverSideways ? -sideInsets.trailing : 0)
            // The game area (screens, skins, the turned DS, the Duo's camera column) keeps the console's left and right
            // in right-to-left languages; the menus over it follow the app's language.
            .environment(\.layoutDirection, .leftToRight)

            if case .failed(let message) = session.phase {
                GameProblemView(game: game, eyebrow: "COULDN’T START", message: message,
                                actions: [.init(title: "Back to library", systemImage: "chevron.backward", primary: true) { exit() }],
                                recordsReport: true)
            }

            if showMenu { menu }
            if layoutDraft != nil { layoutBar }

            if showQuickRewind {
                QuickRewindView(session: session, hingeClosed: hingeClosed, partiallyOpen: hingePartiallyOpen, startBack: quickRewindStartBack) { seconds in
                    showQuickRewind = false
                    pad.suppressNavigation = true
                    session.resume()
                    if let seconds { show(String(format: "Rewound %.0f s", seconds)) }
                }
                .transition(.opacity)
            }

            if showRewind {
                RewindTimelineView(
                    session: session, game: game, interval: $rewindInterval, isPro: pro.isPro,
                    onUpgrade: { paywallFeature = .rewind }
                ) { message in
                    showRewind = false
                    pad.suppressNavigation = true
                    session.resume()
                    if let message { show(message) }
                }
                .transition(.opacity)
            }
        }
        .environment(\.vitaUsesBothPanels, game.system == .vita && vitaTouchMode == .both)
        .modifier(InGameControls(game: game, presented: $showControlSettings))
        .sheet(item: $paywallFeature) { presented in Group { PaywallView(highlight: presented) }.texelEnvironment() }
        .modifier(LabsGameplayChrome())
        .persistentSystemOverlays(.hidden)
        .controllerEventsGoToGame()
        .focusable()
        .focusEffectDisabled()
        .focused($keyboardFocus)
        // During play the player keeps the focus. A 1.0.5 report (Wii U, iPad Air) had ✕ open the menu only after a minute
        // or two of play: something took the focus, and the controller's ✕ then pressed what held it.
        .onChange(of: keyboardFocus) { _, focused in if !focused && inPlay { keyboardFocus = true } }
        .onChange(of: inPlay) { _, playing in if playing { keyboardFocus = true } }
        .onKeyPress(phases: [.down, .up]) { press in
            // Taken and dropped. A keyboard's game keys reach the game through ControllerManager.onGameKey, which reads the
            // keyboard itself; here a key can also be a controller's button that iPadOS passed on as a key press (✕ as Return,
            // the game's Start, which paused Kingdom Hearts II on every attack).
            guard !showCheats else { return .ignored }
            switch press.key {
            case .upArrow, .downArrow, .leftArrow, .rightArrow, .return, .tab, .escape, "z", "x", "a", "s": return .handled
            default: return .ignored
            }
        }
        .onChange(of: controls.gameLevel, initial: true) { _, level in
            session.audio.gain = Float(level)
            #if DEBUG
            NSLog("texel-emu game volume=%.2f", level)
            #endif
        }
        .onChange(of: pro.isPro) { _, enabled in
            session.setRewindEnabled(enabled && game.system.supportsRewind)
            // A Pro screen effect turns on or off with Pro.
            let preferences = GamePreferences.read(game.id)
            session.unlocksProEffects = enabled
            session.setScreenEffect(preferences.screenEffect(for: game.system, isPro: enabled), for: game.system,
                                    keepWhenSlow: preferences.keepsScreenEffectWhenSlow == true)
        }
        .observeDuoHinge { closed, partial in
            hingeClosed = closed
            hingePartiallyOpen = partial
        }
        .onChange(of: session.displayedVitaFrame) { _, presented in
            if presented, game.system == .vita { library.markPlayed(game) }
        }
        .onChange(of: pad.portRevision) { updateControllerSeats() }
        .onChange(of: pad.navigationControllerID) {
            menuHold?.cancel()
            menuHold = nil
        }
        .overlay {
            ExitConfirmationCard(confirmation: exitConfirmation, gameTitle: game.displayTitle, exit: exit,
                                 saveAndExit: savesOnExit ? saveAndExit : nil)
        }
        .onChange(of: showMenu) { if !showMenu { exitConfirmation.dismiss() } }
        .confirmationDialog("Restart this game?", isPresented: $confirmRestart, titleVisibility: .visible) {
            Button("Restart", role: .destructive) { session.restart(); toggleMenu() }
        } message: { Text("Progress since your last save will be lost.") }
        .sheet(isPresented: $showPreferences, onDismiss: { applyControllerPreference(); applyOptionChanges() }) {
            Group { GamePreferencesView(game: game) }.texelEnvironment()
        }
        .alert("Restart the game to apply?", isPresented: $restartToApply) {
            Button("Restart now") { restartWithNewSettings() }
            Button("Later", role: .cancel) {}
        } message: {
            Text("Some of these changes take effect when the game starts again. Texel brings you back to where you are now.")
        }
        .sheet(isPresented: $showControllerButtons, onDismiss: applyControllerPreference) {
            Group { ControllerButtonsSheet(game: game) }.texelEnvironment()
        }
        .sheet(isPresented: $showCheats) { Group { GameCheatsView(game: game, rom: library.fileURL(for: game), session: session) }.texelEnvironment() }
        .onAppear(perform: begin)
        .onGeometryChange(for: [CGFloat].self, of: { [rightToLeft = appLayoutDirection == .rightToLeft] in
            Self.coverArea($0, rightToLeft: rightToLeft)
        }) { area in
            coverReach = area[0]
            coverDrop = area[1]
        }
        .onGeometryChange(for: [CGFloat].self) { [$0.safeAreaInsets.leading, $0.safeAreaInsets.trailing] } action: { insets in
            // Measured in the app's direction; the game area that uses them is always left to right.
            sideInsets = appLayoutDirection == .rightToLeft ? (insets[1], insets[0]) : (insets[0], insets[1])
        }
        .onGeometryChange(for: [CGRect].self, of: Self.cameraHoles) { cameraHoles = $0 }
        .overlay {
            if startRequested && session.phase == .idle {
                HStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text("Starting the game…").font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(.black.opacity(0.6), in: Capsule())
                .allowsHitTesting(false)
                .accessibilityIdentifier("player.starting")
            }
        }
        .overlay(alignment: .top) { AchievementToastView() }
        .onChange(of: hardcore) { _, on in
            // Hardcore ended (a game RetroAchievements doesn't know): rewind works again.
            if !on { session.setRewindEnabled(pro.isPro && game.system.supportsRewind) }
        }
        .overlay {
            if translateGame && sourceLanguage != targetLanguage && !showMenu {
                GameTranslation(session: session, gameID: game.id, source: sourceLanguage, target: targetLanguage)
                    .id(sourceLanguage + "-" + targetLanguage)
            }
        }
        // Leaving the app (Home, lock, the app switcher, Control Center) pauses into the menu first. iOS refuses GPU work
        // from a background app, and a core still submitting frames then stops itself (PPSSPP: "Lost the Vulkan device").
        .onChange(of: scenePhase) { _, phase in
            CoreLogBuffer.shared.note("App \(phase)")
            if phase != .active, session.phase == .running, !showMenu, layoutDraft == nil { openMenu("app \(phase)") }
        }
        .recordsFrameRate(game: game.id, running: !showMenu && scenePhase == .active && session.speed <= 1) {
            session.measuredFPS
        }
        .onDisappear(perform: end)
        .keepsScreenAwakeWhilePlaying()
    }

    /// Sizes the picture to a whole number of device pixels per game pixel when one fits, otherwise to fit.
    /// Test hook: `-forceDSKeyboard` shows the Split View arrangement on the full screen.
    private static var forcesDSKeyboard: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-forceDSKeyboard")
        #else
        return false
        #endif
    }

    @ViewBuilder
    private func gamePicture(in size: CGSize, landscape: Bool, arrangement: DualScreenLayout, fill: Bool, open: Bool? = nil) -> some View {
        if ExternalGameDisplay.shared.splitsDSScreens(for: session) {
            DSSingleScreen(session: session, panel: .touch)
                .frame(width: size.width, height: size.height)
        } else if game.system == .n3ds, let open {
            ThreeDSComposedPicture(session: session, size: size,
                                   screens: DualScreenLayout.openScreens(.n3ds, in: size, upright: open)) { threeDSComposedLayout = $0 }
                .overlay { if session.phase == .idle { GameLoadingView(game: game) } }
        } else if game.system == .nds {
            let overlay = skins.display(for: game.system) == .overlay && showsTouchPad
            DSScreenPair(session: session, size: size, layout: arrangement, landscape: landscape,
                         placements: overlay ? currentLayout : nil, open: open, swapped: dsSwapScreens,
                         stacks: overlay && UIDevice.current.userInterfaceIdiom == .pad)
        } else {
            screen(in: size, fillViewport: fill)
        }
    }

    private func screen(in available: CGSize, fillViewport: Bool = false) -> some View {
        let size = session.frameSize
        // Read here so the screen view updates when a hardware-rendered core brings its Metal layer.
        _ = session.hardwareLayer
        let pixelScale = min(available.width * displayScale / size.width, available.height * displayScale / size.height)
        // Whole-number scaling keeps low-resolution pixel art crisp. Larger pictures (PS2, Wii, 3DS) fill the space instead,
        // and so does the PSP: its 272-line picture is 3D, and whole-number steps left a band below it in landscape.
        let pixelArt = !fillViewport && size.height <= 272 && pixelScale >= 2 && game.system != .psp
        let scale = (pixelArt ? floor(pixelScale) : pixelScale) / displayScale
        return GameScreenView(session: session, acceptsTouch: game.system == .vita ? true : nil,
                              screenName: game.system == .vita ? "Vita touch screen" : (game.system == .n3ds ? "3DS display" : nil))
            .frame(width: size.width * scale, height: size.height * scale)
            // While the core boots, the game's screen shows the loading view (never the controls around it).
            .overlay { if session.phase == .idle { GameLoadingView(game: game) } }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The game alone is on screen: no menu, sheet or editor above it.
    private var inPlay: Bool {
        !showMenu && !showRewind && !showQuickRewind && !showCheats && !showControllerButtons && !showPreferences
            && !showControlSettings && !showMusicProviders && !showPauseSound && paywallFeature == nil && layoutDraft == nil
    }

    private func playerHUD(showMenuButton: Bool) -> some View {
        VStack {
            HStack {
                if showClockInGame {
                    // Deliberately faint: readable at a glance, easy to ignore.
                    TimelineView(.periodic(from: .now, by: 20)) { context in
                        Text(context.date, format: .dateTime.hour().minute())
                            .font(Theme.mono(12, weight: .medium))
                            .monospacedDigit()
                    }
                    .foregroundStyle(.white.opacity(0.28))
                    .accessibilityLabel("Clock")
                }
                if showFrameRate, session.measuredFPS > 0 { FrameRateBadge(fps: session.measuredFPS) }
                if session.speed > 1 {
                    Label("\(session.speed)×", systemImage: "forward.fill")
                        .font(Theme.mono(12, weight: .bold))
                        .padding(.horizontal, 10).frame(height: 28)
                        .background(.black.opacity(0.5), in: Capsule())
                }
                Spacer()
                if pad.isConnected, game.system.supportsRewind, !hardcore,
                   showsTouchPad || (gameOnScreenRewind ?? globalOnScreenRewind) != .hide {
                    GameRewindCornerButton(action: openQuickRewind)
                }
                // With the touch controls hidden by a controller: Settings › Controller › On-screen menu button.
                GameMenuCornerButton(mode: showsTouchPad ? (showMenuButton ? .show : .hide) : controllerMenuButton) { toggleMenu("on-screen menu button") }
            }
            .foregroundStyle(.white.opacity(0.85))
            Spacer()
            if session.screenEffectSlowdown {
                ScreenEffectSlowdownBanner(turnOff: turnOffScreenEffect, keep: keepScreenEffect,
                                           timeOut: { withAnimation { session.dismissScreenEffectSlowdown() } })
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }
            if let notice {
                Text(notice.localized)
                    .font(Theme.display(14, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).frame(height: 36)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 14).padding(.top, 6)
    }

    // MARK: Menu

    private var menu: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { toggleMenu() }
            GeometryReader { geometry in
                let duo = DuoSkinLayout(geometry: geometry, hingeClosed: hingeClosed, partiallyOpen: hingePartiallyOpen)
                let panel = duo.controls ?? CGRect(origin: .zero, size: geometry.size)
                let size = CGSize(width: max(1, panel.width - 24), height: max(1, panel.height - 20))
                menuCard(in: size)
                    .onChange(of: menuItems) { _, visible in
                        if !visible.contains(menuSelection) {
                            menuSelection = visible.last { $0.rawValue < menuSelection.rawValue } ?? .resume
                        }
                    }
                    .frame(width: size.width, height: size.height)
                .position(x: panel.midX, y: panel.midY)
            }
        }
    }

    private var focusedMenuItem: MenuItem? {
        pad.isConnected ? menuSelection : nil
    }

    /// On the wide card, the d-pad moves to what is visibly in that direction among the actions (a grid three tiles wide).
    /// Returns false when the list order should decide: a one-column card, the game's side, or an item whose left and
    /// right change its own value (skin, Wii controller, languages, Vita rear touch).
    private func moveOnScreen(_ direction: PauseFocusMap.Direction) -> Bool {
        guard menuTwoColumns, let item = focusedMenuItem, item.rawValue > MenuItem.sound.rawValue else { return false }
        let ownsSides: Set<MenuItem> = [.rearTouch, .controllerLook, .skinChoice, .wiiController, .sourceLanguage, .targetLanguage]
        if (direction == .left || direction == .right) && ownsSides.contains(item) { return false }
        // The skin row is drawn inside the look picker, under its display row.
        if direction == .down, item == .controllerLook, menuItems.contains(.skinChoice) { menuSelection = .skinChoice; return true }
        if direction == .up, item == .skinChoice { menuSelection = .controllerLook; return true }
        let from = item == .skinChoice ? MenuItem.controllerLook : item
        guard menuFocusMap.frames[from.rawValue] != nil else { return false }
        let actions = menuItems.filter { $0.rawValue > MenuItem.sound.rawValue && $0 != .skinChoice }.map(\.rawValue)
        if let id = menuFocusMap.nearest(from: from.rawValue, direction, among: actions), var target = MenuItem(rawValue: id) {
            if target == .controllerLook, direction == .up, menuItems.contains(.skinChoice) { target = .skinChoice }
            menuSelection = target
        } else if direction == .left {
            // Nothing further left: over to the game's side.
            menuSelection = .resume
        }
        return true
    }

    private func moveMenuSelection(_ step: Int) {
        let items = menuItems
        guard let current = items.firstIndex(of: menuSelection) else { return }
        menuSelection = items[min(max(0, current + step), items.count - 1)]
    }

    private func menuCard(in size: CGSize) -> some View {
        let selected = focusedMenuItem
        return GamePauseCard(title: game.displayTitle, game: game, availableSize: size,
                             musicFocus: selected == .musicSource ? .source : selected == .track ? .track : selected == .playback ? .playback : nil,
                             musicProviders: $showMusicProviders, soundPresented: $showPauseSound,
                             brightnessFocused: selected == .brightness, shoulderBrightness: true, soundFocused: selected == .sound,
                             focusedAction: selected.flatMap { $0.rawValue > MenuItem.sound.rawValue ? $0.rawValue : nil },
                             onColumnsChange: { menuTwoColumns = $0 }, focusMap: menuFocusMap) {
            menuRow(.resume, "Resume", "play.fill")
            // The actions players reach for most, first and side by side.
            HStack(spacing: 6) {
                menuRow(.preferences, "Game settings", "slider.horizontal.3")
                menuRow(.restart, "Restart", "arrow.counterclockwise")
                menuRow(.exit, "Exit game", "xmark")
            }
            .environment(\.pauseTiles, true)
            if game.system.supportsRewind && !hardcore {
                menuRow(.quickRewind, pro.isPro ? "Rewind" : "Rewind · Pro", "gobackward")
            }
            HStack(spacing: 6) {
                menuRow(.save, "Save state", "square.and.arrow.down")
                menuRow(.load, "Load state", "square.and.arrow.up")
                    .disabled(latestSlot == nil || hardcore)
                    .opacity(latestSlot == nil || hardcore ? 0.45 : 1)
                    .accessibilityValue(hardcore ? "Off in hardcore mode".localized
                                        : latestSlot?.date.formatted(date: .omitted, time: .shortened) ?? "No save yet")
            }
            .pauseTile(2)
            if game.system.supportsSaveStates && !hardcore {
                menuRow(.rewind, "Saves", "clock.arrow.circlepath")
            }
            if session.discCount > 1 {
                menuRow(.disc, String(format: "Switch disc · %lld of %lld".localized, session.discNumber, session.discCount), "opticaldisc")
            }
            // Quick switches as small symbol buttons side by side; their names are for VoiceOver.
            HStack(spacing: 6) {
                if game.system.supportsTextTranslation {
                    iconToggle(.translate, "Translate game text", "character.bubble", isOn: translationEnabled.wrappedValue)
                        .popoverTip(menuTips?.currentTip as? TranslateTip)
                }
                if game.system.supportsAmbientGlow {
                    iconToggle(.ambientGlow, "Ambient glow", "light.max", isOn: ambientGlow)
                        .popoverTip(menuTips?.currentTip as? AmbientGlowTip)
                }
                iconToggle(.fastForward, "Fast forward", "forward.fill", isOn: session.speed != 1,
                           value: session.speed == 1 ? nil : "\(session.speed)×")
            }
            // Touch players only: a popover tip can't be closed from a controller, and while it is up the menu can't
            // present anything else.
            .onAppear { if menuTips == nil, GCController.controllers().isEmpty { menuTips = Self.menuTips(for: game.system) } }
            if game.system.supportsTextTranslation {
                if translateGame {
                    languagePicker(.sourceLanguage, "Game language", selection: $sourceLanguage)
                    languagePicker(.targetLanguage, "Translate to", selection: $targetLanguage)
                    if sourceLanguage == targetLanguage { Text("Choose two different languages.").font(.caption) }
                }
            }
            if game.system == .vita {
                menuRow(.rearTouch, "Vita touch input", "hand.tap", value: vitaTouchMode.title)
                if vitaTouchMode == .both {
                    Text("On the game picture, the first finger controls the front screen and the second controls the rear pad.")
                        .font(.caption)
                }
                if let touchpad = VitaRearTouchpad(controller: pad.gameControllers(touchPlayerOne: touchPlayerOne)[0]) {
                    if touchpad.surface != nil {
                        Text("Use your controller’s touchpad for rear touch.").font(.caption)
                    } else {
                        Text("For rear touch, hold the controller’s touchpad button and slide your finger.").font(.caption)
                    }
                }
            }
            if game.system == .dreamcast {
                menuToggle(.vmuScreen, "Show VMU screen", isOn: vmuScreenBinding)
            }
            if game.system == .saturn {
                menuToggle(.saturn3DPad, "3D Control Pad", isOn: saturn3DPadBinding)
            }
            if game.system == .n3ds {
                menuToggle(.handheldMotion, "Motion controls", isOn: handheldMotion)
                    .onChange(of: handheldMotion.wrappedValue) { session.setHandheldMotion(handheldMotion.wrappedValue) }
                if handheldMotion.wrappedValue { Text(handheldMotionHint.localized).font(.caption) }
            }
            if game.system == .wii {
                menuRow(.wiiController, "Wii controller", "gamecontroller.fill", value: wiiController.title)
                Text(wiiControllerHint.localized).font(.caption)
                menuToggle(.motionPlus, "Wii MotionPlus", isOn: motionPlus)
                    .onChange(of: motionPlus.wrappedValue) { updateControllerSeats() }
                menuToggle(.phoneMotion, "iPhone motion · player 1", isOn: phoneMotion)
                    .onChange(of: phoneMotion.wrappedValue) { session.setPhoneMotion(phoneMotion.wrappedValue) }
                if phoneMotion.wrappedValue { Text("Hold your phone flat with its top edge pointing toward the TV.").font(.caption) }
                menuToggle(.stickSwing, "Stick gestures", isOn: stickSwing)
                    .onChange(of: stickSwing.wrappedValue) { session.setSwing(stickSwing.wrappedValue) }
                if stickSwing.wrappedValue {
                    Text("Move with the left stick. Hold L3 and move it to swing the Nunchuk. On the touchscreen, hold the stick’s center before dragging. The right stick swings the Wii Remote.")
                        .font(.caption)
                }
            }
            if game.system.cheatDirectory != nil && !hardcore { menuRow(.cheats, "Cheats", "list.bullet") }
            if showsTouchPad {
                PauseLookPicker(system: game.system,
                                focus: focusedMenuItem == .controllerLook ? .display : focusedMenuItem == .skinChoice ? .skin : nil)
                    .id(MenuItem.controllerLook.rawValue)
                    .pauseFocusFrame(MenuItem.controllerLook.rawValue)
            }
            menuRow(.touchControls, "Touch controls", "gamecontroller")
            if menuItems.contains(.controllerButtons) {
                menuRow(.controllerButtons, "Controller buttons", "gamecontroller.fill")
            }
            if showsTouchPad && skins.display(for: game.system) == .skin && !skins.selection(for: game.system).hasPrefix("import:") {
                Button { beginLayoutEdit() } label: {
                    PauseActionLabel("Move on-screen buttons", "hand.draw")
                }
                .buttonStyle(.plain)
                .pauseTile()
            }
            menuRow(.screenshot, "Save screenshot", "camera")
            if let screenshotStatus { Text(screenshotStatus.localized).font(.caption) }
        }

    }

    private func wiiSetting(_ key: WritableKeyPath<GamePreferences, Bool?>, fallback: Bool) -> Binding<Bool> {
        Binding(get: { wiiPreferences[keyPath: key] ?? fallback }, set: { enabled in
            var preferences = GamePreferences.read(game.id)
            preferences[keyPath: key] = enabled
            preferences.save(game.id)
            wiiPreferences = preferences
        })
    }

    private var motionPlus: Binding<Bool> { wiiSetting(\.wiiMotionPlus, fallback: defaultMotionPlus) }

    /// The player's choice for this game, or the one its disc ID suggests.
    private var wiiController: WiiController { wiiPreferences.wiiController ?? WiiController.suggested(forGameID: wiiGameID) }

    private var wiiControllerHint: String {
        switch wiiController {
        case .nunchuk: "For 3D games such as Super Mario Galaxy."
        case .sideways: "The Remote held like an NES pad, for 2D games such as New Super Mario Bros. Wii."
        case .classic: "Two sticks and four face buttons, for games such as Xenoblade Chronicles."
        }
    }

    private func changeWiiController(by step: Int) {
        let choices = WiiController.allCases
        let current = choices.firstIndex(of: wiiController) ?? 0
        var preferences = GamePreferences.read(game.id)
        preferences.wiiController = choices[(current + step + choices.count) % choices.count]
        preferences.save(game.id)
        wiiPreferences = preferences
        updateControllerSeats()
    }

    private var phoneMotion: Binding<Bool> { wiiSetting(\.wiiPhoneMotion, fallback: defaultPhoneMotion) }

    private var stickSwing: Binding<Bool> { wiiSetting(\.wiiStickSwing, fallback: defaultStickSwing) }

    private var handheldMotion: Binding<Bool> { wiiSetting(\.n3dsMotion, fallback: defaultHandheldMotion) }

    /// Which sensors move the 3DS: player 1's controller when it has them, otherwise the phone.
    private var handheldMotionHint: String {
        switch HandheldMotion.shared.source {
        case .controller: "Tilt and turn your controller to move the 3DS."
        case .phone: "Tilt and turn your phone to move the 3DS."
        case nil: "Connect a controller with motion sensors, such as a DualSense, to use motion."
        }
    }

    private var translationEnabled: Binding<Bool> {
        Binding(get: { translateGame }, set: { enabled in
            translateGame = enabled
            var preferences = GamePreferences.read(game.id)
            preferences.translateText = enabled
            preferences.save(game.id)
        })
    }

    private func menuToggle(_ item: MenuItem, _ title: String, isOn: Binding<Bool>) -> some View {
        let symbol = switch item {
        case .translate: "character.bubble"
        case .motionPlus, .handheldMotion: "gyroscope"
        case .phoneMotion: "iphone.radiowaves.left.and.right"
        case .stickSwing: "hand.wave"
        case .ambientGlow: "light.max"
        default: "switch.2"
        }
        return PauseToggle(title: title, symbol: symbol, isOn: isOn, focused: focusedMenuItem == item)
            .accessibilityIdentifier("pause.action.\(item)")
            .id(item.rawValue)
            .pauseFocusFrame(item.rawValue)
            .pauseTile()
    }

    private static func menuTips(for system: GameSystem) -> TipGroup? {
        switch (system.supportsAmbientGlow, system.supportsTextTranslation) {
        case (true, true): TipGroup(.ordered) { AmbientGlowTip(); TranslateTip() }
        case (true, false): TipGroup(.ordered) { AmbientGlowTip() }
        case (false, true): TipGroup(.ordered) { TranslateTip() }
        case (false, false): nil
        }
    }

    private func iconToggle(_ item: MenuItem, _ title: String, _ symbol: String, isOn: Bool, value: String? = nil) -> some View {
        PauseIconButton(title: title, symbol: symbol, isOn: isOn, value: value, focused: focusedMenuItem == item) { activate(item) }
            .accessibilityIdentifier("pause.action.\(item)")
            .id(item.rawValue)
            .pauseFocusFrame(item.rawValue)
    }

    private static let languages = ["en", "es", "ja", "fr", "de", "it", "pt", "ko", "zh-Hans", "zh-Hant"]
    /// Translations can also go into Arabic; game text is read only in the languages above.
    private static let targetLanguages = languages + ["ar"]
    private static func languages(for item: MenuItem) -> [String] { item == .targetLanguage ? targetLanguages : languages }

    private func languagePicker(_ item: MenuItem, _ title: String, selection: Binding<String>) -> some View {
        HStack {
            Text(title.localized).accessibilityHidden(true)
            Spacer(minLength: 4)
            Picker(title.localized, selection: selection) {
                ForEach(Self.languages(for: item), id: \.self) { id in
                    Text(Locale.current.localizedString(forIdentifier: id) ?? id).tag(id)
                }
            }
            .labelsHidden()
            .accessibilityLabel(title.localized)
            if focusedMenuItem == item {
                Image(systemName: "arrow.left.and.right").font(.caption).foregroundStyle(Theme.v)
                    .accessibilityHidden(true)
            }
        }
        .modifier(PauseSettingFocus(focused: focusedMenuItem == item))
        .accessibilityIdentifier("pause.action.\(item)")
        .id(item.rawValue)
        .pauseFocusFrame(item.rawValue)
    }

    private func changeLanguage(_ item: MenuItem, by step: Int) {
        let selection = item == .sourceLanguage ? $sourceLanguage : $targetLanguage
        let choices = Self.languages(for: item)
        let current = choices.firstIndex(of: selection.wrappedValue) ?? 0
        selection.wrappedValue = choices[(current + step + choices.count) % choices.count]
    }

    private func menuRow(_ item: MenuItem, _ title: String, _ symbol: String, value: String? = nil) -> some View {
        let hint = item == .quickRewind && pad.hasBothTriggers && allowsTriggerRewind ? "Hold L2 + R2" : value
        return Button { activate(item) } label: {
            PauseActionLabel(title, symbol, value: hint, primary: item == .resume,
                             focused: focusedMenuItem == item, destructive: item == .exit)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("pause.action.\(item)")
        .id(item.rawValue)
        .pauseFocusFrame(item.rawValue)
        .pauseTile()
    }

    private func changeVitaTouchMode(by step: Int) {
        vitaTouchMode = vitaTouchMode.next(step)
        session.setRearTouch(vitaTouchMode == .rear)
        var preferences = GamePreferences.read(game.id)
        preferences.vitaTouchMode = vitaTouchMode
        preferences.save(game.id)
    }

    private func activate(_ item: MenuItem) {
        switch item {
        case .quickRewind:
            openQuickRewind()
        case .resume:
            toggleMenu()
        case .musicSource:
            showMusicProviders = true
        case .track: MusicTransportControls.activateTrack(music, providers: $showMusicProviders)
        case .playback:
            if MusicTransportControls.canPlay(music) { music.togglePlayback() }
            else { showMusicProviders = true }
        case .translate: translationEnabled.wrappedValue.toggle()
        case .sourceLanguage, .targetLanguage: changeLanguage(item, by: 1)
        case .rearTouch: changeVitaTouchMode(by: 1)
        case .vmuScreen: vmuScreenBinding.wrappedValue.toggle()
        case .saturn3DPad: saturn3DPadBinding.wrappedValue.toggle()
        case .wiiController: changeWiiController(by: 1)
        case .controllerLook:
            PauseLookPicker.setDisplay(skins.display(for: game.system) == .skin ? .overlay : .skin, system: game.system, skins: skins)
        case .skinChoice: PauseLookPicker.step(1, system: game.system, skins: skins, isPro: pro.isPro, supportsImports: true)
        case .motionPlus: motionPlus.wrappedValue.toggle()
        case .phoneMotion: phoneMotion.wrappedValue.toggle()
        case .handheldMotion: handheldMotion.wrappedValue.toggle()
        case .stickSwing: stickSwing.wrappedValue.toggle()
        case .ambientGlow: ambientGlow.toggle()
        case .brightness: break
        case .sound:
            showPauseSound = true
        case .save:
            // Free keeps a few slots per game; Pro has no limit.
            if !pro.isPro && session.slots().count >= ProStore.freeSaveSlots {
                paywallFeature = .saveStates
                return
            }
            // Each manual save is its own slot, so all of them appear on the rewind timeline.
            let next = (session.slots().map(\.index).max() ?? 0) + 1
            if let slot = session.saveSlot(next) {
                latestSlot = slot
                show("Saved")
            } else {
                show("Couldn't save")
            }
            toggleMenu()
        case .load:
            guard let slot = latestSlot, !hardcore else { return }
            show(session.loadSlot(slot) ? "Loaded" : "Couldn't load")
            toggleMenu()
        case .rewind:
            openRewind()
        case .disc:
            show(session.switchDisc() ? String(format: "Disc %lld inserted".localized, session.discNumber) : "Couldn’t switch discs")
        case .fastForward:
            // 2× is free. 4× is part of Pro: going past 2× offers it once a session, from the paused menu.
            if pro.isPro {
                session.speed = session.speed == 1 ? 2 : (session.speed == 2 ? 4 : 1)
            } else {
                if session.speed == 2 && !fastForwardOffered {
                    fastForwardOffered = true
                    paywallFeature = .fastForward
                }
                session.speed = session.speed == 1 ? 2 : 1
            }
        case .screenshot:
            let image = session.currentImage.map { UIImage(cgImage: $0) }
            Task { screenshotStatus = await GameScreenshot.save(image) }
        case .restart: confirmRestart = true
        case .preferences: showPreferences = true
        case .cheats: if !hardcore { showCheats = true }
        case .touchControls:
            showControlSettings = true
        case .controllerButtons:
            showControllerButtons = true
        case .exit:
            exit()
        }
    }

    /// A shortcut in the bezel under the picture.
    private func performQuickAction(_ action: QuickAction) {
        guard layoutDraft == nil else { return }
        switch action {
        case .none: break
        case .quickRewind: openQuickRewind()
        case .rewind: openRewind()
        case .saveState:
            if !pro.isPro && session.slots().count >= ProStore.freeSaveSlots {
                paywallFeature = .saveStates
            } else if let slot = session.saveSlot((session.slots().map(\.index).max() ?? 0) + 1) {
                latestSlot = slot
                show("Saved")
            } else {
                show("Couldn't save")
            }
        case .loadState:
            if hardcore { show("Off in hardcore mode") } else if let slot = latestSlot { show(session.loadSlot(slot) ? "Loaded" : "Couldn't load") } else { show("No save yet") }
        case .fastForward:
            let offersFourTimes = !pro.isPro && session.speed == 2 && !fastForwardOffered
            session.speed = session.speed == 1 ? 2 : (session.speed == 2 && pro.isPro ? 4 : 1)
            if offersFourTimes {
                // During play a note is enough; the paywall would stop the game.
                fastForwardOffered = true
                show("Normal speed · 4× is part of Texel Pro")
            } else {
                show(session.speed == 1 ? "Normal speed" : String(format: "%lld× speed".localized, session.speed))
            }
        case .controls: showControlSettings = true
        case .menu: toggleMenu("touch controls")
        }
    }

    /// Buttons an imported skin can carry besides the game's own.
    private func skinAction(_ action: DeltaSkin.Action, pressed: Bool) {
        switch action {
        case .menu:
            if pressed { toggleMenu("skin menu key") }
        case .rewind:
            if pressed { openQuickRewind() }
        case .quickSave:
            guard pressed else { return }
            if !pro.isPro && session.slots().count >= ProStore.freeSaveSlots {
                paywallFeature = .saveStates
            } else if let slot = session.saveSlot((session.slots().map(\.index).max() ?? 0) + 1) {
                latestSlot = slot
                show("Saved")
            }
        case .quickLoad:
            if pressed, hardcore { show("Off in hardcore mode") } else if pressed, let slot = latestSlot { show(session.loadSlot(slot) ? "Loaded" : "Couldn't load") }
        case .toggleFastForward:
            if pressed { session.speed = session.speed == 1 ? 2 : 1 }
        case .fastForward:
            session.speed = pressed ? 2 : 1
        }
    }

    // MARK: Moving the on-screen buttons

    private var currentLayout: TouchLayout {
        layoutDraft ?? touchLayouts.layout(for: game, isPro: pro.isPro, overlay: skins.display(for: game.system) == .overlay)
    }

    private var layoutEditor: PadLayoutEditor? {
        guard layoutDraft != nil else { return nil }
        return PadLayoutEditor(selection: $layoutSelection) { group, placement in
            layoutDraft?.set(placement, for: group, landscape: layoutIsLandscape)
        }
    }

    /// Closes the menu and keeps the game paused while the pad is rearranged.
    private func beginLayoutEdit() {
        layoutDraft = touchLayouts.layout(for: game, isPro: pro.isPro)
        layoutSelection = nil
        showMenu = false
        session.pause()
    }

    private func endLayoutEdit(save: Bool, thisGameOnly: Bool = false) {
        if save, let draft = layoutDraft { touchLayouts.save(draft, for: game, thisGameOnly: thisGameOnly) }
        layoutDraft = nil
        layoutSelection = nil
        // The game resumes, so the controller goes back to the game: no menu navigation or interface sounds.
        pad.suppressNavigation = true
        session.resume()
    }

    private func resize(_ step: CGFloat) {
        guard let group = layoutSelection, var placement = layoutDraft?.placement(group, landscape: layoutIsLandscape) else { return }
        placement.scale = min(1.8, max(0.6, placement.scale + step))
        layoutDraft?.set(placement, for: group, landscape: layoutIsLandscape)
    }

    /// The bar shown while rearranging: size for the selected part, reset, and where to save.
    private var layoutBar: some View {
        VStack(spacing: 10) {
            Text(layoutSelection.map { "\($0.title) selected" } ?? "Drag a part of the pad to move it")
                .font(Theme.display(14, weight: .semibold))
            HStack(spacing: 10) {
                Button { resize(-0.1) } label: { Image(systemName: "minus.magnifyingglass").frame(width: 40, height: 36) }
                    .disabled(layoutSelection == nil).accessibilityLabel("Smaller")
                Button { resize(0.1) } label: { Image(systemName: "plus.magnifyingglass").frame(width: 40, height: 36) }
                    .disabled(layoutSelection == nil).accessibilityLabel("Larger")
                Button("Reset") { layoutDraft?.reset(landscape: layoutIsLandscape) }
                Button("Cancel") { endLayoutEdit(save: false) }
            }
            .buttonStyle(.bordered)
            HStack(spacing: 10) {
                Button("Save for \(game.system.tag)") { endLayoutEdit(save: true) }
                    .buttonStyle(.borderedProminent)
                Button {
                    if pro.isPro { endLayoutEdit(save: true, thisGameOnly: true) } else { paywallFeature = .touchLayout }
                } label: {
                    HStack(spacing: 6) {
                        Text("Save for this game")
                        if !pro.isPro { ProBadge() }
                    }
                }
                .buttonStyle(.bordered)
            }
        }
        .font(.callout)
        .foregroundStyle(.white)
        .padding(14)
        .glassCard(cornerRadius: 22)
        .padding(.horizontal, 16)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, 8)
    }

    /// `reason` goes into the game log (and so into problem reports) when the menu opens: 1.0.6 players saw it open on ✕
    /// a minute or two into a game, and the log tells which path did it.
    private func toggleMenu(_ reason: String = "other") {
        // Menu while the exit question is up answers it with "keep playing".
        if exitConfirmation.isShown { exitConfirmation.dismiss(); return }
        // Hardcore RetroAchievements: pausing again right after a pause is refused, so it can't act as slow motion.
        if !showMenu, let frames = RetroAchievements.shared.framesBeforePause() {
            show(String(format: "Hardcore mode: you can pause again in %lld s".localized, max(1, Int((Double(frames) / 60).rounded(.up)))))
            return
        }
        showMenu.toggle()
        if showMenu { CoreLogBuffer.shared.note("Game menu opened: \(reason)") }
        menuSelection = .resume
        pad.suppressNavigation = !showMenu
        if showMenu { session.pause() } else { session.resume() }
    }

    /// The touch controls' Menu key.
    private func touchMenu() { toggleMenu("touch controls") }

    /// Leaving the app always pauses into the menu, also in hardcore: iOS stops a background app's GPU work.
    private func openMenu(_ reason: String) {
        guard !showMenu else { return }
        if exitConfirmation.isShown { exitConfirmation.dismiss() }
        CoreLogBuffer.shared.note("Game menu opened: \(reason)")
        showMenu = true
        menuSelection = .resume
        pad.suppressNavigation = false
        session.pause()
    }

    private func openQuickRewind() {
        guard game.system.supportsRewind, !hardcore, !showQuickRewind, !showRewind, layoutDraft == nil,
              paywallFeature == nil, session.phase == .running || showMenu else { return }
        guard pro.isPro else {
            if !showMenu { toggleMenu() }
            paywallFeature = .rewind
            return
        }
        showMenu = false
        session.pause()
        pad.suppressNavigation = false
        withAnimation(.easeOut(duration: 0.18)) { showQuickRewind = true }
    }

    private func openRewind() {
        guard game.system.supportsSaveStates, !hardcore else { return }
        showMenu = false
        session.pause()
        pad.suppressNavigation = false
        withAnimation { showRewind = true }
    }

    /// Counts seconds of actual play and writes an automatic save each time the interval is reached.
    private func tickAutoSave() {
        // Eligible systems use a fixed interval for Free and the selected interval for Pro.
        let interval = pro.isPro ? rewindInterval : RewindTimelineView.freeInterval
        let limit = pro.isPro ? RewindTimelineView.autoLimit : RewindTimelineView.freeAutoLimit
        guard game.system.supportsAutoSave, interval > 0, session.phase == .running, !showMenu, !showRewind else { return }
        secondsSinceAutoSave += 1
        guard secondsSinceAutoSave >= interval else { return }
        secondsSinceAutoSave = 0
        let autos = session.slots(kind: .auto)
        session.saveSlot((autos.map(\.index).max() ?? 0) + 1, kind: .auto)
        // `slots` is newest first; drop whatever falls past the limit.
        autos.dropFirst(limit - 1).forEach(SaveStateStore.delete)
        // The first time Free replaces its oldest automatic save, say once that Pro keeps more.
        if !pro.isPro, autos.count >= limit, !UserDefaults.standard.bool(forKey: "pro.autoSaveNoteShown") {
            UserDefaults.standard.set(true, forKey: "pro.autoSaveNoteShown")
            show("Automatic save · Texel Pro keeps up to 40")
        }
    }

    /// From the slowdown notice: this game plays without its effect from now on.
    private func turnOffScreenEffect() {
        var preferences = GamePreferences.read(game.id)
        preferences.screenEffect = ScreenEffect.none
        preferences.save(game.id)
        withAnimation { session.setScreenEffect(.none, for: game.system) }
        show("Screen effect off")
    }

    /// From the slowdown notice: keep the effect and don't ask again for this game.
    private func keepScreenEffect() {
        var preferences = GamePreferences.read(game.id)
        preferences.keepsScreenEffectWhenSlow = true
        preferences.save(game.id)
        withAnimation { session.dismissScreenEffectSlowdown() }
    }

    private func show(_ text: String) {
        let text = text.localized
        withAnimation { notice = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            withAnimation { if notice == text { notice = nil } }
        }
    }

    // MARK: Lifecycle

    private func updateControllerSeats() {
        if game.system == .n3ds { HandheldMotion.shared.use(controller: pad.gameControllers(touchPlayerOne: touchPlayerOne).first ?? nil) }
        session.updatePlayers(pad.gameControllers(touchPlayerOne: touchPlayerOne), motionPlus: game.system == .wii && motionPlus.wrappedValue,
                              wiiController: game.system == .wii ? wiiController : .nunchuk,
                              saturn3DPad: game.system == .saturn && saturn3DPad)
    }

    private var saturn3DPadBinding: Binding<Bool> {
        Binding(
            get: { saturn3DPad },
            set: { value in
                saturn3DPad = value
                updateControllerSeats()
                var preferences = GamePreferences.read(game.id)
                preferences.saturn3DPad = value ? true : nil
                preferences.save(game.id)
            }
        )
    }

    private var vmuScreenBinding: Binding<Bool> {
        Binding(
            get: { showVMUScreen },
            set: { value in
                showVMUScreen = value
                session.setDreamcastVMUScreen(value)
                var preferences = GamePreferences.read(game.id)
                preferences.showVMUScreen = value ? true : nil
                preferences.save(game.id)
            }
        )
    }

    /// The core options this game would start with now, from its Game settings.
    private func currentLaunchOptions() -> [String: String] {
        guard let kind = LibretroCore.Kind.forSystem(game.system) else { return [:] }
        return GamePreferences.read(game.id).launchOptions(for: game.system, kind: kind)
    }

    /// After Game settings closes: options the engine takes while running are handed over at once (the PS2's
    /// resolution); for the rest the player is asked whether to restart the game now.
    private func applyOptionChanges() {
        guard session.phase != .idle else { return }
        let wanted = currentLaunchOptions()
        let changed = Set(wanted.keys).union(appliedOptions.keys).filter { wanted[$0] != appliedOptions[$0] }
        for key in changed where EmulatorSession.liveOptionKeys.contains(key) {
            guard let value = wanted[key] else { continue }
            session.applyLiveOption(key, value)
            appliedOptions[key] = value
        }
        if changed.contains(where: { !EmulatorSession.liveOptionKeys.contains($0) || wanted[$0] == nil }) {
            restartToApply = true
        }
    }

    /// Starts the game again with its new settings and puts it back where it was, from a snapshot taken just before.
    private func restartWithNewSettings() {
        let snapshot = session.saveState()
        session.stop()
        appliedOptions = currentLaunchOptions()
        let launch = GameCubeDiscSet.launch(for: game, in: library)
        session.start(game: game, fileURL: launch.file, discNumbers: launch.discNumbers)
        guard let snapshot else { return }
        Task { @MainActor in
            // Back to the moment once the engine runs (some boot on their own thread first).
            for _ in 0..<100 where session.phase != .running { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(500))
            if !session.loadState(snapshot) { show("Restarted. Couldn't return to the same moment.") }
        }
    }

    /// Loads `slot` once the engine runs (some boot on their own thread first), as a restart with new settings does.
    private func loadWhenRunning(_ slot: SaveSlot) {
        Task { @MainActor in
            for _ in 0..<300 where session.phase == .idle && !ended { try? await Task.sleep(for: .milliseconds(100)) }
            guard !ended, session.phase == .running else { return }
            try? await Task.sleep(for: .milliseconds(500))
            guard !ended else { return }
            if hardcore { show("Off in hardcore mode") } else { show(session.loadSlot(slot) ? "Loaded" : "Couldn't load") }
            NSLog("texel-emu start from save %@ frame=%d", slot.id, session.frameCount)
        }
    }

    private func applyControllerPreference() {
        let preferences = GamePreferences.read(game.id)
        session.unlocksProEffects = pro.isPro
        session.setScreenEffect(preferences.screenEffect(for: game.system, isPro: pro.isPro), for: game.system,
                                keepWhenSlow: preferences.keepsScreenEffectWhenSlow == true)
        session.dsTopScreenOnTV = game.system == .nds && preferences.dsTopScreenOnTV == true
        dsSwapScreens = game.system == .nds && preferences.dsSwapScreens == true
        showVMUScreen = game.system == .dreamcast && preferences.showVMUScreen == true
        if game.system == .dreamcast { session.setDreamcastVMUScreen(showVMUScreen) }
        saturn3DPad = game.system == .saturn && preferences.saturn3DPad == true
        dsBook = game.system == .nds && FoldingPhone.isCurrent ? preferences.dsBook : nil
        #if DEBUG
        if let side = UserDefaults.standard.string(forKey: "dsBook"), game.system == .nds { dsBook = DSBook(rawValue: side) }
        #endif
        touchPlayerOne = game.system.supportsTouchMultiplayer && preferences.touchPlayerOne == true
        gameControllerPicture = preferences.controllerPicture
        gameTouchPicture = preferences.touchPicture
        gameOnScreenMenu = preferences.onScreenMenu
        gameOnScreenRewind = preferences.onScreenRewind
        // Controller buttons (pause menu) and Game settings can change the mapping while the game runs.
        session.input.mapping = mappings.active(for: game, isPro: pro.isPro)
        pad.menuTrigger = gameMenuTrigger
        // Game settings can change the Wii controller while the game runs.
        if game.system == .wii || game.system == .n3ds { wiiPreferences = preferences }
        updateControllerSeats()
    }

    private func begin() {
        if game.system == .vita {
            vitaTouchMode = GamePreferences.read(game.id).vitaTouchMode ?? .front
            session.setRearTouch(vitaTouchMode == .rear)
        }
        if game.system == .n3ds { wiiPreferences = GamePreferences.read(game.id) }
        if game.system == .wii {
            wiiPreferences = GamePreferences.read(game.id)
            wiiGameID = GameIdentifier.serial(primary: library.fileURL(for: game), extras: [], system: .wii)
        }
        translateGame = game.system.supportsTextTranslation && GamePreferences.read(game.id).translateText == true
        keyboardFocus = true
        latestSlot = SaveStateStore.slots(for: game.id).first
        if game.system != .vita { library.markPlayed(game) }
        session.input.mapping = mappings.active(for: game, isPro: pro.isPro)
        // Quick rewind keeps the last half minute in memory while playing; only Pro uses it.
        session.setRewindEnabled(pro.isPro && game.system.supportsRewind)
        applyControllerPreference()
        session.setPhoneMotion(phoneMotion.wrappedValue && game.system == .wii)
        if game.system == .n3ds { session.setHandheldMotion(handheldMotion.wrappedValue) }
        session.setSwing(stickSwing.wrappedValue && game.system == .wii)
        ExternalGameDisplay.shared.session = session
        appliedOptions = currentLaunchOptions()
        let launch = GameCubeDiscSet.launch(for: game, in: library)
        startRequested = true
        // A save chosen on the game's page (Save files): the game starts, then goes to that moment.
        let savedMoment = GameStart.takeSavedMoment(for: game)
        // After the screen has come up, so the console skin and "Starting the game…" show while the engine loads.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard !ended else { return }
            session.start(game: game, fileURL: launch.file, discNumbers: launch.discNumbers)
            if let savedMoment { loadWhenRunning(savedMoment) }
        }

        pad.suppressNavigation = true
        if allowsTriggerRewind {
            pad.onRewindShortcut = {
                guard !touchPlayerOne, !showMenu, session.phase == .running, allowsTriggerRewind else { return }
                openQuickRewind()
            }
        }
        pad.push("player") { command in
            guard showMenu, !showRewind, !showQuickRewind, !showCheats, !showControllerButtons else { return }
            if exitConfirmation.isShown {
                if exitConfirmation.handle(command) { exitConfirmation.saveChosen ? saveAndExit() : exit() }
                return
            }
            switch command {
            case .up: if !moveOnScreen(.up) { moveMenuSelection(-1) }
            case .down: if !moveOnScreen(.down) { moveMenuSelection(1) }
            case .right where moveOnScreen(.right), .left where moveOnScreen(.left): break
            case .right:
                switch focusedMenuItem {
                case .musicSource, .track, .save, .preferences, .restart, .translate, .ambientGlow: moveMenuSelection(1)
                case .rearTouch: changeVitaTouchMode(by: 1)
                case .controllerLook: PauseLookPicker.setDisplay(.overlay, system: game.system, skins: skins)
                case .skinChoice: PauseLookPicker.step(1, system: game.system, skins: skins, isPro: pro.isPro, supportsImports: true)
                case .wiiController: changeWiiController(by: 1)
                case .sourceLanguage, .targetLanguage: changeLanguage(menuSelection, by: 1)
                case .brightness: controls.nudgeBrightness(1.0 / 16)
                case .playback: music.next()
                // Two columns: from the game's side over to the actions (Game settings first).
                case .resume, .sound:
                    if menuTwoColumns, let first = menuItems.first(where: { $0.rawValue > MenuItem.sound.rawValue }) {
                        menuSelection = first
                    }
                default: break
                }
            case .left:
                switch focusedMenuItem {
                case .load, .track, .restart, .exit: moveMenuSelection(-1)
                case .ambientGlow where game.system.supportsTextTranslation: moveMenuSelection(-1)
                case .fastForward where game.system.supportsTextTranslation || game.system.supportsAmbientGlow: moveMenuSelection(-1)
                case .rearTouch: changeVitaTouchMode(by: -1)
                case .controllerLook: PauseLookPicker.setDisplay(.skin, system: game.system, skins: skins)
                case .skinChoice: PauseLookPicker.step(-1, system: game.system, skins: skins, isPro: pro.isPro, supportsImports: true)
                case .wiiController: changeWiiController(by: -1)
                case .sourceLanguage, .targetLanguage: changeLanguage(menuSelection, by: -1)
                case .brightness: controls.nudgeBrightness(-1.0 / 16)
                case .playback: music.previous()
                case .sound: moveMenuSelection(-1)
                // Two columns: an action with no left of its own goes back to Resume.
                case let item? where menuTwoColumns && item.rawValue > MenuItem.sound.rawValue: menuSelection = .resume
                default: break
                }
            case .previousTab, .nextTab:
                guard !showMusicProviders, !showPauseSound, !showControlSettings, !showPreferences, !showControllerButtons,
                      !confirmRestart, paywallFeature == nil, layoutDraft == nil else { return }
                controls.adjustPauseShoulder(command)
            // A controller's Exit asks first, so one stray press can't end the game.
            case .confirm where menuSelection == .exit: exitConfirmation.ask(offersSave: savesOnExit)
            case .confirm: if menuItems.contains(menuSelection) { activate(menuSelection) }
            case .back: toggleMenu()
            default: break
            }
        }
        // The controller's Menu button does two jobs here: a tap is Start, a hold opens this menu.
        // Settings › Controller › Open the game menu with: another button or a combination. Menu is then the game's Start.
        pad.onGameMenuTrigger = {
            guard !showRewind, !showQuickRewind, !showCheats, !showControllerButtons, !showPreferences, !showControlSettings,
                  paywallFeature == nil, layoutDraft == nil else { return }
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
            if showRewind || showQuickRewind || showCheats || showControllerButtons { return }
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
                // On the Wii the pause button is Plus, which the core reads from R.
                if !touchPlayerOne && !pad.navigationUsesSecondarySeat {
                    session.input.pulse(game.system == .wii ? .r : .start)
                }
            }
        }

        if game.system.supportsAutoSave {
            autoSaveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in tickAutoSave() }
        }

        #if DEBUG
        runDebugScript()
        // UserDefaults reads -rewindInterval from the launch arguments for this run.
        let arguments = ProcessInfo.processInfo.arguments
        // Test hook: `-pointerTap <x>,<y>` holds a finger on the game picture (0...1 from its top left corner)
        // from 6 s to 8 s after the game starts, for cores with a touch screen.
        if let at = arguments.firstIndex(of: "-pointerTap"), at + 1 < arguments.count {
            let parts = arguments[at + 1].split(separator: ",").compactMap { Float($0) }
            if parts.count == 2 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                    session.input.setPointer(x: parts[0], y: parts[1], pressed: true)
                    NSLog("texel-emu pointer down %.2f,%.2f usesPointer=%d", parts[0], parts[1], session.usesPointer ? 1 : 0)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                    session.input.setPointer(x: parts[0], y: parts[1], pressed: false)
                }
            }
        }
        if let at = arguments.firstIndex(of: "-openRewindAfter"), at + 1 < arguments.count, let delay = Double(arguments[at + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                openRewind()
            }
        }
        #endif
    }

    private func end() {
        ended = true
        if ExternalGameDisplay.shared.session === session { ExternalGameDisplay.shared.session = nil }
        menuHold?.cancel()
        menuHold = nil
        autoSaveTimer?.invalidate()
        autoSaveTimer = nil
        session.stop()
        pad.pop("player")
        pad.onRawMenu = nil
        pad.onRewindShortcut = nil
        pad.onGameMenuTrigger = nil
        pad.onGameKey = nil
        pad.onHeldBackTap = nil
        pad.menuTrigger = .menuButton
        pad.suppressNavigation = false
    }

    /// The exit question offers Save and exit for games with save states once the game runs.
    private var savesOnExit: Bool { game.system.supportsSaveStates && session.phase != .idle }

    /// Saves where the player will find it, then leaves: a regular save while there's room for one (Free keeps a few),
    /// otherwise an automatic save, so leaving never stops at the plans screen.
    private func saveAndExit() {
        let manualRoom = pro.isPro || session.slots().count < ProStore.freeSaveSlots
        if manualRoom {
            latestSlot = session.saveSlot((session.slots().map(\.index).max() ?? 0) + 1) ?? latestSlot
        } else {
            let autos = session.slots(kind: .auto)
            session.saveSlot((autos.map(\.index).max() ?? 0) + 1, kind: .auto)
            let limit = pro.isPro ? RewindTimelineView.autoLimit : RewindTimelineView.freeAutoLimit
            autos.dropFirst(limit - 1).forEach(SaveStateStore.delete)
        }
        exit()
    }

    private func exit() {
        ended = true
        session.stop()
        dismiss()
    }

    #if DEBUG
    /// Test hook: `-inputScript 20:a+b,26:a:0.2;-0.3,40:a*8` presses buttons at the given seconds. An optional
    /// `leftStick:x;y` sets the left stick. Coordinates after a button set the right stick or Wii pointer. `*n` holds
    /// the buttons for n seconds instead of 0.4. For Vita, `frontPanel` and `rearPanel` select the target of subsequent touches.
    private func runInputScript(_ given: String? = nil) {
        let arguments = ProcessInfo.processInfo.arguments
        if given == nil {
            // Test hook: a script written to Documents/texel-live-input.txt while the game runs plays from that moment.
            let live = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("texel-live-input.txt")
            try? FileManager.default.removeItem(at: live)
            var lastSeen: Date?
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
                guard let date = (try? FileManager.default.attributesOfItem(atPath: live.path))?[.modificationDate] as? Date,
                      date != lastSeen, let text = try? String(contentsOf: live, encoding: .utf8) else { return }
                lastSeen = date
                NSLog("texel-emu live input: %@", text)
                runInputScript(text)
            }
        }
        let script: String
        if let given { script = given } else {
            guard let at = arguments.firstIndex(of: "-inputScript"), at + 1 < arguments.count else { return }
            script = arguments[at + 1]
        }
        let names: [String: RetroPad] = [
            "a": .a, "b": .b, "x": .x, "y": .y, "l": .l, "r": .r, "l2": .l2, "r2": .r2, "start": .start, "select": .select,
            "up": .up, "down": .down, "left": .left, "right": .right,
        ]
        for step in script.split(separator: ",") {
            let parts = step.split(separator: ":").map(String.init)
            guard parts.count >= 2, let time = Double(parts[0]) else { continue }
            let press = parts[1].split(separator: "*").map(String.init)
            let hold = press.count > 1 ? Double(press[1]) ?? 0.4 : 0.4
            let bits = (press.first ?? "").split(separator: "+").compactMap { names[String($0)]?.bit }.reduce(0, |)
            // The button word without its hold time ("leftStick*6" is the left stick).
            let word = press.first ?? ""
            let stick = parts.count > 2 ? parts[2].split(separator: ";").compactMap { Float($0) } : []
            DispatchQueue.main.asyncAfter(deadline: .now() + time) {
                if game.system == .vita, parts[1] == "frontPanel" || parts[1] == "rearPanel" {
                    vitaTouchMode = parts[1] == "rearPanel" ? .rear : .front
                    session.setRearTouch(vitaTouchMode == .rear)
                    return
                }
                if stick.count == 2 {
                    // `leftStick` always moves the stick, even on consoles whose touch screen takes the other coordinates.
                    if !session.usesPointer || word == "leftStick" {
                        let index = word == "leftStick" ? 0 : 1
                        session.input.setTouchStick(index, x: stick[0], y: stick[1])
                        NSLog("texel-emu stick=%d x=%.2f y=%.2f frame=%d", index, stick[0], stick[1], session.frameCount)
                    } else {
                        // `-rawPointer` sends the numbers straight to the core, for measuring its own mapping.
                        if arguments.contains("-rawPointer") { session.input.pointerCalibration = (0, 0, 1, 1) }
                        if arguments.contains("-rawPointer") {
                            session.input.setPointer(x: stick[0], y: stick[1], pressed: true)
                        } else {
                            session.input.setPointer(x: (stick[0] + 1) / 2, y: (stick[1] + 1) / 2, pressed: true)
                        }
                    }
                }
                session.input.touchBits |= bits
                NSLog("texel-emu input t=%.0f bits=%x frame=%d", time, bits, session.frameCount)
                DispatchQueue.main.asyncAfter(deadline: .now() + hold) {
                    session.input.touchBits &= ~bits
                    // A tap on the picture lifts the finger again, so the next tap is a new press.
                    if stick.count == 2, session.usesPointer {
                        session.input.setPointer(x: (stick[0] + 1) / 2, y: (stick[1] + 1) / 2, pressed: false)
                    }
                }
            }
        }
    }

    /// Test hook: `-playerScript` saves a state after 4 s, lets the game run on, reloads it at 8 s and
    /// switches to 4× at 10 s, logging each step so a headless run can be checked.
    private func runDebugScript() {
        runInputScript()
        // Test hook: `-quickRewindAt <seconds> [-quickRewindBack <moments>]` opens quick rewind then.
        if let at = ProcessInfo.processInfo.arguments.firstIndex(of: "-quickRewindAt"), at + 1 < ProcessInfo.processInfo.arguments.count,
           let time = Double(ProcessInfo.processInfo.arguments[at + 1]) {
            if let back = ProcessInfo.processInfo.arguments.firstIndex(of: "-quickRewindBack"), back + 1 < ProcessInfo.processInfo.arguments.count {
                quickRewindStartBack = Int(ProcessInfo.processInfo.arguments[back + 1]) ?? 0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + time) { openQuickRewind() }
        }
        // Test hooks: `-saveSlotAt <seconds>` saves a manual state then; `-loadSlotAt <seconds>` loads the newest one.
        let arguments = ProcessInfo.processInfo.arguments
        // Dedicated benchmark checkpoints live in the app's temporary directory.
        let benchmarkURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("texel-benchmark-\(game.id.uuidString).state")
        for (flag, capture) in [("-captureBenchmarkAt", true), ("-loadBenchmarkAt", false)] {
            guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count,
                  let delay = Double(arguments[i + 1]), delay.isFinite, delay >= 0 else { continue }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                do {
                    if capture {
                        guard let state = session.saveState() else {
                            NSLog("texel-benchmark capture failed")
                            return
                        }
                        try state.write(to: benchmarkURL, options: .atomic)
                        NSLog("texel-benchmark captured bytes=%d", state.count)
                    } else {
                        let state = try Data(contentsOf: benchmarkURL, options: .mappedIfSafe)
                        NSLog("texel-benchmark loaded ok=%d", session.loadState(state) ? 1 : 0)
                    }
                } catch {
                    NSLog("texel-benchmark checkpoint error %@", error.localizedDescription)
                }
            }
        }
        if let at = arguments.firstIndex(of: "-saveSlotAt"), at + 1 < arguments.count, let time = Double(arguments[at + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + time) {
                let slot = session.saveSlot((session.slots().map(\.index).max() ?? 0) + 1)
                NSLog("texel-emu hook: saved %@ frame=%d", slot?.id ?? "nil", session.frameCount)
            }
        }
        if let at = arguments.firstIndex(of: "-loadSlotAt"), at + 1 < arguments.count, let time = Double(arguments[at + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + time) {
                let newest = session.slots().max { $0.date < $1.date }
                let ok = newest.map { session.loadSlot($0) } ?? false
                NSLog("texel-emu hook: loaded %@ ok=%d", newest?.id ?? "none", ok ? 1 : 0)
            }
        }
        // Test hook: `-editLayout` opens the pad editor shortly after the game starts, with one part already moved.
        if ProcessInfo.processInfo.arguments.contains("-editLayout") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                beginLayoutEdit()
                layoutSelection = .faces
                layoutDraft?.set(.init(dx: -30, dy: -24, scale: 1.2), for: .faces, landscape: layoutIsLandscape)
            }
        }
        // Test hook: `-openPauseMenu` pauses the game a few seconds in, for checking the menu's layout.
        if ProcessInfo.processInfo.arguments.contains("-openPauseMenu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if !showMenu { toggleMenu() } }
        }
        // Test hook: `-speed 4` starts in fast-forward, so a core's reported rate shows how fast it can run.
        if let at = ProcessInfo.processInfo.arguments.firstIndex(of: "-speed"), at + 1 < ProcessInfo.processInfo.arguments.count,
           let value = Int(ProcessInfo.processInfo.arguments[at + 1]) {
            session.speed = value
        }
        // Test hook: `-openExitConfirmation` opens the menu and asks the controller exit question, for checking its look.
        if ProcessInfo.processInfo.arguments.contains("-openExitConfirmation") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if !showMenu { toggleMenu() }; exitConfirmation.ask(offersSave: savesOnExit) }
        }
        // Test hook: `-openRewind <seconds>` opens the rewind timeline that many seconds in.
        if let at = ProcessInfo.processInfo.arguments.firstIndex(of: "-openRewind"), at + 1 < ProcessInfo.processInfo.arguments.count,
           let time = Double(ProcessInfo.processInfo.arguments[at + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + time) { NSLog("texel-emu hook: open rewind supported=%d", game.system.supportsSaveStates ? 1 : 0); openRewind() }
        }
        // Test hook: `-openCheats` opens the Cheats screen a few seconds in (its automatic lookup runs on open).
        if ProcessInfo.processInfo.arguments.contains("-openCheats") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { showCheats = true }
        }
        guard ProcessInfo.processInfo.arguments.contains("-playerScript") else { return }
        func after(_ seconds: Double, _ work: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
        after(4) {
            let slot = session.saveSlot(1)
            latestSlot = slot
            let size = (slot.flatMap { SaveStateStore.read($0) })?.count ?? 0
            NSLog("texel-emu script: saved slot=%@ bytes=%d frame=%d", slot?.id ?? "nil", size, session.frameCount)
        }
        after(8) {
            let ok = latestSlot.map { session.loadSlot($0) } ?? false
            NSLog("texel-emu script: loaded ok=%d frame=%d", ok ? 1 : 0, session.frameCount)
        }
        after(10) {
            session.speed = 4
            NSLog("texel-emu script: speed=4")
        }
    }
    #endif
}

/// Keeps native touch and accessibility behavior while marking a setting for gamepad input.
private struct PauseSettingFocus: ViewModifier {
    let focused: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10).frame(minHeight: 44)
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(focused ? Theme.v : .clear, lineWidth: 2)
                    .allowsHitTesting(false)
            }
    }
}

/// Offered once when a game runs below full speed with a screen effect on. It goes away by itself after a while,
/// which counts as keeping the effect for this session (Game settings can still turn it off).
private struct ScreenEffectSlowdownBanner: View {
    let turnOff: () -> Void
    let keep: () -> Void
    let timeOut: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text("This game is running below full speed. Turning off the screen effect may help.")
                .font(Theme.display(14, weight: .semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                // Touch only, like every control over a running game: a controller's ✕ must never press them.
                Button("Turn off", action: turnOff)
                    .buttonStyle(.borderedProminent)
                    .touchOnlyControl()
                    .accessibilityIdentifier("player.screenEffect.turnOff")
                Button("Keep", action: keep)
                    .buttonStyle(.bordered)
                    .touchOnlyControl()
                    .accessibilityIdentifier("player.screenEffect.keep")
            }
            .font(Theme.display(14, weight: .semibold))
        }
        .foregroundStyle(.white)
        .padding(14)
        .frame(maxWidth: 360)
        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .task {
            guard (try? await Task.sleep(for: .seconds(15))) != nil else { return }
            timeOut()
        }
    }
}


/// The DS lid held sideways on the folded iPhone Duo: moulded plastic in the console's colours, each screen recessed in a
/// dark glossy frame, and the speaker grilles beside them when there is room.
private struct SidewaysDSLid: View {
    let colors: [Color]
    /// The 3DS frames its screens in black gloss; the DS Lite in the shell's own plastic, a shade darker.
    var darkFrames = false
    let screens: [CGRect]
    let size: CGSize
    private var lid: CGRect { CGRect(origin: .zero, size: size) }

    var body: some View {
        let base = colors.first ?? .gray, deep = colors.last ?? .black
        Canvas { context, _ in
            // The lid: lighter toward the top, a soft shade where it meets the hinge.
            let lidPath = Path(lid)
            context.fill(lidPath, with: .linearGradient(Gradient(stops: [
                .init(color: base.mix(with: .white, by: 0.18), location: 0),
                .init(color: base, location: 0.55),
                .init(color: base.mix(with: deep, by: 0.45), location: 1)]),
                startPoint: CGPoint(x: lid.midX, y: lid.minY), endPoint: CGPoint(x: lid.midX, y: lid.maxY)))
            context.fill(Path(CGRect(x: lid.minX, y: lid.maxY - 10, width: lid.width, height: 10)),
                         with: .linearGradient(Gradient(colors: [.clear, .black.opacity(0.18)]),
                                               startPoint: CGPoint(x: 0, y: lid.maxY - 10), endPoint: CGPoint(x: 0, y: lid.maxY)))
            if darkFrames {
                for screen in screens {
                    // The frame round each screen: a dark recess with a lit lower lip and a shaded upper one.
                    let frame = screen.insetBy(dx: -9, dy: -9)
                    let shape = Path(roundedRect: frame, cornerRadius: 11, style: .continuous)
                    var shadow = context
                    shadow.addFilter(.blur(radius: 2.5))
                    shadow.fill(shape.offsetBy(dx: 0, dy: -1.5), with: .color(.black.opacity(0.45)))
                    context.fill(Path(roundedRect: frame.insetBy(dx: -1.5, dy: -1.5).offsetBy(dx: 0, dy: 1), cornerRadius: 12, style: .continuous),
                                 with: .color(.white.opacity(0.35)))
                    context.fill(shape, with: .linearGradient(Gradient(colors: [Color(hex: 0x2A2B30), Color(hex: 0x111216)]),
                                                              startPoint: CGPoint(x: frame.midX, y: frame.minY), endPoint: CGPoint(x: frame.midX, y: frame.maxY)))
                    context.stroke(shape, with: .color(.black.opacity(0.55)), lineWidth: 1)
                }
            } else if let first = screens.first {
                // The DS Lite's frame: one panel of the shell's plastic, a shade darker and set slightly into the lid,
                // round both screens; each screen sits in it behind a fine dark edge.
                let all = screens.dropFirst().reduce(first) { $0.union($1) }
                let frame = all.insetBy(dx: -10, dy: -10)
                let shape = Path(roundedRect: frame, cornerRadius: 9, style: .continuous)
                let plastic = base.mix(with: deep, by: 0.2)
                context.fill(Path(roundedRect: frame.insetBy(dx: -1.2, dy: -1.2).offsetBy(dx: 0, dy: 1), cornerRadius: 10, style: .continuous),
                             with: .color(.white.opacity(0.55)))
                context.fill(Path(roundedRect: frame.insetBy(dx: -1.2, dy: -1.2).offsetBy(dx: 0, dy: -0.8), cornerRadius: 10, style: .continuous),
                             with: .color(.black.opacity(0.16)))
                context.fill(shape, with: .linearGradient(Gradient(colors: [plastic.mix(with: deep, by: 0.1), plastic.mix(with: .white, by: 0.12)]),
                                                          startPoint: CGPoint(x: frame.midX, y: frame.minY), endPoint: CGPoint(x: frame.midX, y: frame.maxY)))
                for screen in screens {
                    context.stroke(Path(roundedRect: screen.insetBy(dx: -0.75, dy: -0.75), cornerRadius: 2.5, style: .continuous),
                                   with: .color(.black.opacity(0.4)), lineWidth: 1.5)
                }
            }
            // Speaker grilles left and right of the screens.
            if let first = screens.first, let last = screens.last {
                let leftRoom = first.minX - 9 - lid.minX, rightRoom = lid.maxX - (last.maxX + 9)
                let cy = (first.minY + first.maxY) / 2
                for (room, cx) in [(leftRoom, lid.minX + leftRoom / 2), (rightRoom, last.maxX + 9 + rightRoom / 2)] where room > 34 {
                    if darkFrames {
                        for row in 0..<5 {
                            for column in 0..<3 {
                                let dot = CGRect(x: cx + CGFloat(column - 1) * 7 - 1.7, y: cy + CGFloat(row - 2) * 7 - 1.7, width: 3.4, height: 3.4)
                                context.fill(Path(ellipseIn: dot), with: .color(.black.opacity(0.38)))
                            }
                        }
                    } else {
                        // The DS Lite's speaker: six holes in two slanted rows.
                        for row in 0..<2 {
                            for column in 0..<3 {
                                let x = cx + CGFloat(column - 1) * 11 + (row == 0 ? -3 : 3)
                                let dot = CGRect(x: x - 2.1, y: cy + (row == 0 ? -6 : 6) - 2.1, width: 4.2, height: 4.2)
                                context.fill(Path(ellipseIn: dot.offsetBy(dx: 0, dy: 0.8)), with: .color(.white.opacity(0.5)))
                                context.fill(Path(ellipseIn: dot), with: .color(.black.opacity(0.42)))
                            }
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}
