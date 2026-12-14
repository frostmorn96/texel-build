import Observation
import SwiftUI

/// Settings › Show game info bar: the strip at the bottom of the controller layout with the focused game's name,
/// console and size (and the controller's buttons). On unless the player turns it off (asked for on Reddit, 1.0.7).
enum GameInfoBar {
    static let preferenceKey = "grid.showGameInfoBar"
}

/// The controller layout: one full-screen grid where focus moves with the d-pad and everything is reachable from buttons.
struct ConsoleGridView: View {
    @Environment(AppModel.self) private var app
    @Environment(LibraryStore.self) private var library
    @Environment(LauncherStore.self) private var launcher
    @Environment(ControllerManager.self) private var pad
    /// False while the regular layout is in front: the grid stays built so switching back is instant, but it doesn't
    /// take controller input.
    var isActive = true
    @State private var model = GridModel()
    /// The iOS game whose cover is being chosen.
    @State private var artworkApp: StoreApp?
    /// Settings › Tap a game to play: A starts the focused game and X opens its page.
    @AppStorage(LibraryTap.preferenceKey) private var tapToPlay = false
    @AppStorage(AppStorePicks.preferenceKey) private var showPicks = true
    @AppStorage(GameInfoBar.preferenceKey) private var showInfoBar = true
    /// The iPhone Duo's hinge: nil on other phones, true while it is folded. It starts from what the Duo last
    /// reported, so the right top bar is drawn from the first frame.
    @State private var hingeClosed: Bool? = FoldingPhone.lastHingeClosed
    /// Whether the screen is wider than tall.
    @State private var sideways = false

    /// Whether the Duo has its strip at the right of the screen: open and held sideways, or folded and held upright.
    /// There the buttons go in the system toolbar, as in the regular layout, and iOS draws them in that strip, top to
    /// bottom; the grid's own top bar left it empty. Everywhere else the grid keeps its own top bar.
    private func hasSideStrip(sideways: Bool) -> Bool {
        FoldingPhone.isCurrent && sideways != (hingeClosed == true)
    }

    private var usesSystemBar: Bool { hasSideStrip(sideways: sideways) }

    /// The top buttons in the order they are drawn, as `GridModel.bar` values (0 quick menu, 1 touch layout,
    /// 2 Settings). The system toolbar follows the regular layout's order.
    private var barOrder: [Int] { usesSystemBar ? [1, 0, 2] : [0, 1, 2] }

    enum Tab: Hashable {
        case all, ios, system(GameSystem)

        var title: String {
            switch self {
            case .all: "All"
            case .ios: "iOS"
            case .system(let system): system.tag
            }
        }
    }

    enum Item: Identifiable, Hashable {
        case game(Game), app(StoreApp), add

        var id: String {
            switch self {
            case .game(let game): "game-\(game.id)"
            case .app(let app): "app-\(app.id)"
            case .add: "add"
            }
        }
    }

    @Observable
    final class GridModel {
        var focus = 0
        var tabIndex = 0
        var columns = 4
        /// One sideways-scrolling row: up and down have nowhere to go.
        var shelf = false
        /// The top bar's button the controller is on (0 quick menu, 1 touch layout, 2 Settings), or nil while it is
        /// on the games. Up from the first row reaches it, so Settings is never out of a controller's reach.
        var bar: Int?
    }

    private var tabs: [Tab] {
        [.all, .ios] + library.systemsInLibrary.map(Tab.system)
    }

    private var tab: Tab { tabs[min(model.tabIndex, tabs.count - 1)] }

    private var items: [Item] {
        switch tab {
        case .all:
            // Recently played first: this layout has no "Jump back in" row (Hernan, 6 Dec 2026).
            return library.gamesRecentFirst().map(Item.game) + launcher.pinned.map(Item.app) + [.add]
        case .ios:
            let pinnedIDs = Set(launcher.pinned.map(\.id))
            return launcher.pinned.map(Item.app)
                + (showPicks ? launcher.curated.filter { !pinnedIDs.contains($0.id) }.map(Item.app) : []) + [.add]
        case .system(let system):
            return library.games(in: system).map(Item.game) + [.add]
        }
    }

    /// A system tab shows that console's box scans in their own shape; mixed tabs show portrait art.
    private var tileArt: ArtKind {
        if case .system = tab { return .box }
        return .portrait
    }

    /// Switch has no box scans: its box slot holds the game's square icon, so the Switch tab shows the tall
    /// SteamGridDB cover when the game has one (seen on the 18 Pro, 4 Dec 2026).
    private func art(for game: Game) -> ArtKind {
        if case .system(.nintendoSwitch) = tab, CoverFiles.has(.portrait, for: game.id) { return .portrait }
        return tileArt
    }

    private var tileAspect: CGFloat {
        // The Switch tab shows the tall covers (see `art(for:)`), so its tiles take their 2:3 shape; the Switch box shape
        // left dark bands above and below every cover.
        if case .system(.nintendoSwitch) = tab { return ArtKind.portrait.aspectRatio() }
        if case .system(let system) = tab { return tileArt.aspectRatio(for: system) }
        return tileArt.aspectRatio()
    }

    private var focused: Item? {
        items.indices.contains(model.focus) ? items[model.focus] : nil
    }

    var body: some View {
        Group {
            if FoldingPhone.isCurrent {
                // The Duo's top bar depends on how it is held, which is known here before the grid is laid out.
                GeometryReader { screen in
                    let wide = screen.size.width > screen.size.height
                    layout(systemBar: hasSideStrip(sideways: wide), insets: screen.safeAreaInsets, wide: wide)
                        .onChange(of: wide, initial: true) { _, value in sideways = value }
                }
            } else {
                grid(buttons: true)
            }
        }
        .observeDuoHinge { closed, _ in
            hingeClosed = closed
            FoldingPhone.lastHingeClosed = closed
        }
        .onChange(of: isActive, initial: true) { _, active in
            if active { pad.push("grid", holdsConfirm: true, handle) } else { pad.pop("grid") }
        }
        // A game that was just played moves to the front of All: the controller stays on that game, not on the place
        // it left.
        .onChange(of: items.map(\.id)) { old, new in
            guard old.indices.contains(model.focus), new.count == old.count,
                  let place = new.firstIndex(of: old[model.focus]), place != model.focus else { return }
            model.focus = place
        }
        .onDisappear { if isActive { pad.pop("grid") } }
        .sheet(item: $artworkApp) { presented in Group { AppArtworkSheet(app: presented) }.texelEnvironment() }
        // iOS games get covers like console games once the grid is in front.
        .task(id: isActive) { if isActive { await launcher.fetchMissingCovers() } }
    }

    /// `insets` are the screen's own safe-area insets, measured outside the navigation stack.
    @ViewBuilder
    private func layout(systemBar: Bool, insets: EdgeInsets, wide: Bool) -> some View {
        if systemBar {
            NavigationStack {
                // The toolbar is only there for the buttons iOS draws in the strip. The grid's own top row, tabs and
                // covers stay where they are without it: the grid is laid out in the screen's own safe area, not in
                // the one the (empty) navigation bar leaves, which pushed everything down and to the left.
                grid(buttons: false)
                    .padding(.top, insets.top)
                    .padding(.leading, insets.leading)
                    .padding(.trailing, insets.trailing)
                    .ignoresSafeArea(.container, edges: [.top, .horizontal])
                    .background { AuroraBackground() }
                    .toolbarBackground(.hidden, for: .navigationBar)
                    .navigationTitle("")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            Button { app.layoutMode = .touch } label: { barIcon("rectangle.grid.1x2", focused: model.bar == 1) }
                                .accessibilityLabel("Switch to touch layout")
                            Button { app.showPanel = true } label: { barIcon("slider.horizontal.3", focused: model.bar == 0) }
                                .accessibilityLabel("Quick menu")
                            Menu {
                                Button { app.showAddGames = true } label: { Label("Add games", systemImage: "tray.and.arrow.down") }
                                Button { app.showAddApp = true } label: { Label("Add an iOS game", systemImage: "app.badge") }
                            } label: {
                                Image(systemName: "plus")
                            }
                            .accessibilityLabel("Add")
                            Button { app.showSettings = true } label: { barIcon("gearshape", focused: model.bar == 2) }
                                .accessibilityLabel("Settings")
                        }
                    }
                    // White reads on every part of the gradient; the mint accent does not.
                    .tint(.white)
            }
        } else if hingeClosed == false, !wide {
            // Open and upright, iOS keeps a tall band at the top with only the clock and signal at its right end.
            // The regular layout's bar sits in that band; this layout's top row started below it, leaving the
            // band empty (Hernan, 6 Dec 2026). The row moves up beside the clock, and the tabs and covers follow.
            grid(buttons: true, lift: max(insets.top - Self.statusRowTop, 0))
        } else {
            grid(buttons: true)
        }
    }

    /// On the open Duo held upright: where the top row starts so it is level with the system's clock (its centre is
    /// 48 points down), and the room the clock and signal take at the right end of that row.
    private static let statusRowTop: CGFloat = 22
    private static let statusRowSystemWidth: CGFloat = 134

    /// A toolbar button's picture, filled in while the controller is on it.
    private func barIcon(_ name: String, focused: Bool) -> some View {
        Image(systemName: name)
            .padding(5)
            .background { if focused { Circle().fill(Theme.brand) } }
    }

    /// `buttons`: whether the top row holds the layout and Settings buttons (false when the strip has them).
    /// `lift`: how far the whole grid moves up into the band above the safe area (open Duo, upright); 0 elsewhere.
    private func grid(buttons: Bool, lift: CGFloat = 0) -> some View {
        GeometryReader { geo in
            // A short, wide screen gets the single shelf; taller screens keep the multi-row grid.
            let shelf = geo.size.height < 480 && geo.size.width > geo.size.height
            let columns = shelf ? 1 : max(2, Int((geo.size.width - 40) / 172))
            VStack(spacing: 0) {
                if lift > 0 {
                    // Beside the clock there is less room: the controller is its icon alone, and the wordmark goes
                    // when the row still doesn't fit (a longer clock, as in "10:04 a. m.").
                    ViewThatFits(in: .horizontal) {
                        topBar(narrow: false, buttons: buttons, compactPill: true)
                        topBar(narrow: false, buttons: buttons, compactPill: true, wordmark: false)
                    }
                    .padding(.trailing, Self.statusRowSystemWidth - 20)
                } else {
                    topBar(narrow: geo.size.width < 600, buttons: buttons)
                }
                tabBar
                if shelf {
                    // Landscape on a phone: one row of covers that scrolls sideways, sized to the space between
                    // the tabs and the info strip, so nothing is cut off or hidden behind the strip.
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 16) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                    tile(item, focused: index == model.focus)
                                        .id(item.id)
                                        .onTapGesture {
                                            if model.focus == index { activate(item) } else { model.focus = index }
                                        }
                                }
                            }
                            .padding(.horizontal, 24)
                            .padding(.top, 14)
                            .padding(.bottom, 10)
                        }
                        .scrollIndicators(.hidden)
                        // The focused cover's glow spills past the row instead of being cut into a rectangle.
                        .scrollClipDisabled()
                        .onChange(of: model.focus) { _, index in
                            guard items.indices.contains(index) else { return }
                            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(items[index].id, anchor: .center) }
                        }
                    }
                    // The strip drops into the space beside the home indicator, which sits in the middle and
                    // doesn't touch text at either side. That height goes to the covers instead.
                    if showInfoBar {
                        hintBar(narrow: false, plain: true)
                            .padding(.bottom, -max(geo.safeAreaInsets.bottom - 4, 0))
                    }
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(
                                columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: columns), spacing: 16
                            ) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                    tile(item, focused: index == model.focus)
                                        .id(item.id)
                                        .onTapGesture {
                                            if model.focus == index { activate(item) } else { model.focus = index }
                                        }
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 18)
                        }
                        .scrollIndicators(.hidden)
                        // Tiles fade out under the tabs instead of being cut by a hard edge.
                        .mask {
                            VStack(spacing: 0) {
                                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 26)
                                Color.black
                            }
                            // Reach under the floating info strip so tiles pass beneath its glass.
                            .ignoresSafeArea(edges: .bottom)
                        }
                        // The info strip floats over the grid; the inset keeps the last row clear of it.
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            if showInfoBar { hintBar(narrow: geo.size.width < 600) }
                        }
                        .onChange(of: model.focus) { _, index in
                            guard items.indices.contains(index) else { return }
                            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(items[index].id, anchor: .center) }
                        }
                    }
                }
            }
            // Negative padding gives the stack the band above the safe area as well as moving it up.
            .padding(.top, -lift)
            .onAppear { model.columns = columns; model.shelf = shelf }
            .onChange(of: columns) { _, value in model.columns = value }
            .onChange(of: shelf) { _, value in model.shelf = value }
        }
    }

    // MARK: Bars

    private func topBar(narrow: Bool, buttons: Bool, compactPill: Bool = false, wordmark: Bool = true) -> some View {
        HStack(spacing: narrow ? 8 : 12) {
            TexelMark().frame(width: 30, height: 30)
            if !narrow, wordmark { Text("texel").font(Theme.display(22)).fixedSize() }
            Spacer(minLength: 4)
            if pad.isConnected { controllerPill(narrow: narrow || compactPill) }
            Button { app.showPanel = true } label: {
                StatusCluster()
                    .fixedSize()
                    .padding(.horizontal, 12).frame(height: 36)
                    .glassCard(cornerRadius: 18)
                    // With the buttons in the strip, the controller's place for the quick menu is the button there.
                    .focusRing(buttons && model.bar == 0, cornerRadius: 18)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the quick menu")
            if buttons {
                Button { app.layoutMode = .touch } label: {
                    Image(systemName: "rectangle.grid.1x2")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .glassCard(cornerRadius: 18)
                        .focusRing(model.bar == 1, cornerRadius: 18)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Switch to touch layout")
                Button { app.showSettings = true } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .glassCard(cornerRadius: 18)
                        .focusRing(model.bar == 2, cornerRadius: 18)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private func controllerPill(narrow: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "gamecontroller.fill")
            if !narrow { Text(pad.name.isEmpty ? "Controller".localized : pad.name).lineLimit(1) }
            // On a narrow screen only the icon: beside the status pill there is no room for the controller's battery,
            // and it was squeezed to a sliver (folded Duo, 6 Dec 2026). The quick menu shows it.
            if !narrow, let battery = pad.battery { Text("\(Int(battery * 100))%").font(Theme.mono(11)) }
        }
        .fixedSize()
        .font(.caption.weight(.semibold))
        // The same height as the status pill and the buttons beside it.
        .padding(.horizontal, 12).frame(height: 36)
        .background(.white.opacity(0.1), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Controller connected")
    }

    private var tabBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Array(tabs.enumerated()), id: \.offset) { index, item in
                        Button {
                            model.tabIndex = index
                            model.focus = 0
                        } label: {
                            Text(item.title.localized)
                                .font(Theme.mono(13, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 16)
                                .frame(height: 36)
                                .background {
                                    if index == model.tabIndex {
                                        Capsule().fill(Theme.brand)
                                    } else {
                                        Capsule().fill(.white.opacity(0.1))
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .id(index)
                    }
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
            // On the iPhone Duo the strip at the right holds the toolbar's buttons. A row that scrolls sideways
            // otherwise draws on under it, so the tabs showed behind the buttons: they stop at the content's edge,
            // with a short fade.
            .mask {
                if usesSystemBar {
                    HStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 24)
                    }
                } else {
                    Color.black.ignoresSafeArea(edges: .horizontal)
                }
            }
            .padding(.top, 14)
            .onChange(of: model.tabIndex) { _, index in
                withAnimation { proxy.scrollTo(index, anchor: .center) }
            }
        }
    }

    private func hintBar(narrow: Bool, plain: Bool = false) -> some View {
        let title = VStack(alignment: .leading, spacing: 1) {
            Text(focusTitle).font(Theme.display(17)).lineLimit(1)
            Text(focusSubtitle.localized).font(Theme.mono(12)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
        }
        let hints = HStack(spacing: narrow ? 12 : 16) {
            hint("A", tapToPlay ? "Play" : "Open")
            if !narrow, case .some(.game) = focused { hint("Hold A".localized, "Options") }
            if tapToPlay { hint("X", "Details") }
            hint("Y", "Favorite")
            hint("L1 R1", "Tabs")
            hint("☰", "Menu")
        }
        .fixedSize()
        return Group {
            if narrow {
                VStack(alignment: .leading, spacing: 10) {
                    title
                    if pad.isConnected { hints }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
            } else {
                HStack(spacing: 16) {
                    title
                    Spacer(minLength: 8)
                    if pad.isConnected { hints }
                }
                .frame(height: plain ? 44 : 52)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, plain ? 8 : 18)
        .background {
            // Floating over a grid it needs a glass plate to stay readable. Under the shelf nothing is behind it,
            // so it is plain text on the background.
            if !plain {
                Color.clear.glassCard(cornerRadius: 24)
                    .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, plain ? 0 : 8)
        .padding(.bottom, 6)
    }

    private func hint(_ glyph: String, _ label: String) -> some View {
        HStack(spacing: 6) {
            Text(glyph)
                .font(Theme.mono(11, weight: .bold))
                .padding(.horizontal, 7).frame(minWidth: 24, minHeight: 24)
                .background(.white.opacity(0.18), in: Capsule())
            Text(label.localized).font(.caption.weight(.semibold))
        }
    }

    private var focusTitle: String {
        switch focused {
        case .game(let game): game.displayTitle
        case .app(let app): app.name
        case .add, nil: (tab == .ios ? "Add an iOS game" : "Import games").localized
        }
    }

    private var focusSubtitle: String {
        switch focused {
        case .game(let game): "\(game.system.name) · \(game.sizeText)"
        case .app(let app): "\(app.genre) · \(app.developer)"
        case .add, nil: tab == .ios ? "Search the App Store" : "ZIP, 7z and loose files"
        }
    }

    // MARK: Tiles

    @ViewBuilder
    private func tile(_ item: Item, focused: Bool) -> some View {
        // A gentle corner: a tighter curve was slicing into the artwork at the edges of a cover.
        let radius: CGFloat = 12
        Group {
            switch item {
            case .game(let game):
                GameArtwork(game: game, art: art(for: game), isMixedGrid: tab == .all)
                    .task(id: tileArt) {
                        if tab == .all { library.prepareGridArt(for: game, preferring: tileArt) }
                    }
            case .app(let app):
                if let cover = launcher.cover(for: app) {
                    AppCoverTile(app: app, cover: cover, revision: launcher.coverRevisions[app.id] ?? 0)
                } else {
                    appIconTile(app)
                }
            case .add:
                ZStack {
                    Color.white.opacity(0.07)
                    VStack(spacing: 10) {
                        Image(systemName: "plus").font(.system(size: 34, weight: .semibold))
                        Text(tab == .ios ? "Add game" : "Import").font(Theme.display(15, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .aspectRatio(tileAspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .focusRing(focused, cornerRadius: radius)
        .zIndex(focused ? 1 : 0)
        .accessibilityAddTraits(.isButton)
        .contextMenu { PadOptionMenuItems(options: options(for: item)) }
    }

    /// What a tile offers when it is held, with a finger or with the controller's confirm button.
    private func options(for item: Item) -> [PadOption] {
        switch item {
        case .game(let game):
            return LibraryGameOptions.options(for: game, slot: tileArt, tapToPlay: tapToPlay, app: app, library: library)
        case .app(let storeApp):
            var list = [PadOption(title: "Change artwork", systemImage: "photo.on.rectangle") { artworkApp = storeApp }]
            if launcher.coverRevisions[storeApp.id] != nil {
                list.append(PadOption(title: "Use App Store icon", systemImage: "arrow.uturn.backward") {
                    launcher.removeCover(for: storeApp)
                })
            }
            return list
        case .add: return []
        }
    }

    /// An iOS game without a chosen cover: its App Store icon and name.
    private func appIconTile(_ app: StoreApp) -> some View {
        ZStack {
            LinearGradient(
                colors: [.white.opacity(0.16), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 10) {
                AppIconView(app: app, size: 84)
                Text(app.name)
                    .font(Theme.display(14, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2).multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
            }
        }
    }

    // MARK: Input

    private func activate(_ item: Item) {
        switch item {
        case .game(let game): app.open(game)
        case .app(let storeApp): StoreOpener.open(storeApp)
        case .add:
            if tab == .ios { app.showAddApp = true } else { app.showAddGames = true }
        }
    }

    /// A screen opened from the library is over the grid and doesn't take the controller itself (Settings, Add an iOS
    /// game, Controller skins, Controller mapping): B closes it, and nothing else reaches the hidden grid. Before, the
    /// d-pad moved the focus behind Settings and A opened a game's page under it.
    private var coveringScreenCloser: (() -> Void)? {
        if app.showSettings { return { app.showSettings = false } }
        if app.showAddApp { return { app.showAddApp = false } }
        if app.showSkins { return { app.showSkins = false } }
        if app.showMapping { return { app.showMapping = false } }
        // These take the controller themselves while open; this only keeps the grid still until they do.
        if app.showPaywall { return { app.showPaywall = false } }
        if app.artworkSelection != nil { return { app.artworkSelection = nil } }
        if app.renamingGame != nil { return { app.renamingGame = nil } }
        if artworkApp != nil { return { artworkApp = nil } }
        if app.selectedGame != nil || app.showAddGames || app.playRequest != nil { return {} }
        return nil
    }

    private func handle(_ command: PadCommand) {
        if let close = coveringScreenCloser {
            if command == .back { close() }
            return
        }
        if let bar = model.bar {
            let order = barOrder
            let place = order.firstIndex(of: bar) ?? 0
            // Held sideways on the open Duo the buttons run down the strip at the right: up and down move along them
            // and left goes back to the games. Everywhere else they are a row: left and right move, down goes back.
            let vertical = usesSystemBar
            switch command {
            case vertical ? .up : .left: model.bar = order[max(place - 1, 0)]
            case vertical ? .down : .right: model.bar = order[min(place + 1, order.count - 1)]
            case vertical ? .left : .down, .back: model.bar = nil
            // A button of the top bar has no options: held or not, the confirm button presses it.
            case .confirm, .options:
                model.bar = nil
                switch bar {
                case 0: app.showPanel = true
                case 1: app.layoutMode = .touch
                default: app.showSettings = true
                }
            default: break
            }
            return
        }
        let last = max(items.count - 1, 0)
        // Up from the first row (or the single shelf row) goes to the top bar, onto Settings.
        if command == .up, model.shelf || model.focus < model.columns {
            model.bar = 2
            return
        }
        // With the buttons in the strip at the right of the Duo's screen, right from the last tile goes on to them,
        // onto Settings: they are where right points, and right had nowhere to go from there (Hernan, Dec 2026: a tab
        // with one game and the Import tile).
        if command == .right, usesSystemBar, model.focus >= last {
            model.bar = 2
            return
        }
        switch command {
        case .left: model.focus = max(model.focus - 1, 0)
        case .right: model.focus = min(model.focus + 1, last)
        case .up: if !model.shelf, model.focus - model.columns >= 0 { model.focus -= model.columns }
        case .down: if !model.shelf { model.focus = min(model.focus + model.columns, last) }
        case .confirm: if let focused { activate(focused) }
        case .options:
            guard let focused else { break }
            let list = options(for: focused)
            // The Import tile has nothing to offer: holding the button on it presses it.
            if list.isEmpty { activate(focused) } else { app.libraryOptions = PadOptionsMenu(title: focusTitle, options: list) }
        case .favorite: if case .game(let game) = focused { library.toggleFavorite(game) }
        // With tap to play on, A starts the game, so X is the way to its page.
        case .secondary: if tapToPlay, case .game(let game) = focused { app.showDetails(game) }
        case .previousTab: switchTab(by: -1)
        case .nextTab: switchTab(by: 1)
        case .back: if model.tabIndex != 0 { model.tabIndex = 0; model.focus = 0 }
        case .menu: break
        }
    }

    private func switchTab(by step: Int) {
        let count = tabs.count
        model.tabIndex = (model.tabIndex + step + count) % count
        model.focus = 0
    }
}

/// An iOS game's chosen cover, drawn the way a console game's cover is in the mixed grid:
/// the whole picture, with its own colors filling any margin.
private struct AppCoverTile: View {
    let app: StoreApp
    let cover: UIImage
    let revision: Int

    var body: some View {
        GeometryReader { geo in
            let aspect = geo.size.width / max(1, geo.size.height)
            ZStack {
                Theme.substrate
                if CoverFiles.coverage(of: cover, in: aspect) < 0.98 {
                    Image(uiImage: AppArtFiles.colorField(for: cover, appID: app.id, revision: revision))
                        .resizable().interpolation(.high)
                        .overlay(.black.opacity(0.24))
                }
                Image(uiImage: cover).resizable().interpolation(.high).scaledToFit()
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(app.name), iOS"))
    }
}
