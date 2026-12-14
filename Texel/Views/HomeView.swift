import SwiftUI

/// "Great on iPhone", Texel's picks from the App Store, on Home and in the grid's iOS tab. Players can hide it from
/// the section itself or in Settings (asked for 8 Dec 2026); games they pinned stay either way.
enum AppStorePicks {
    static let preferenceKey = "home.showAppStorePicks"
}

/// The touch layout: an iOS-style library with search, carousels and a cover grid.
/// In landscape (compact height) it drops the large title and packs headers onto one line so covers get the room.
struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(LibraryStore.self) private var library
    @Environment(LauncherStore.self) private var launcher
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var query = ""
    @State private var system: GameSystem?
    @State private var directLaunchApp: StoreApp?
    @State private var barSearching = false
    /// Jump back in: the game in front, and the row's width (for the card size and the room after the last game).
    @State private var quickScrolled: UUID?
    @State private var quickRowWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var barSearchFocused: Bool
    @AppStorage(LibraryTap.preferenceKey) private var tapToPlay = false
    @AppStorage(AppStorePicks.preferenceKey) private var showPicks = true
    @Environment(ControllerManager.self) private var pad
    /// False while the grid layout is in front: this layout stays built, but it doesn't take controller input.
    var isActive = true
    /// Where the controller is. A class, so the toolbar's buttons follow it too.
    @State private var focus = FocusModel()
    /// Games per row in the grid, measured from its width.
    @State private var gridColumns = 1
    /// The iPhone Duo's hinge (nil on other phones) and whether the screen is wider than tall: together they tell
    /// whether the toolbar's buttons are in the strip at the right, top to bottom.
    @State private var hingeClosed: Bool? = FoldingPhone.lastHingeClosed
    @State private var sideways = false

    @Observable
    final class FocusModel {
        var nav = HomeNavigator()
        /// The page's current shape (landscape packs the filters into the toolbar). The controller's handler is handed
        /// to the controller manager once, with the view as it was then, so it reads the shape from here: read from the
        /// view, it stayed "upright" after the phone was turned, and up from the row skipped the filters.
        var compact = false
    }

    /// The controller's place is drawn only while a controller is connected and this layout is in front.
    private var showsFocus: Bool { pad.isConnected && isActive }
    /// On the Duo iOS draws this toolbar's buttons in a strip at the right, top to bottom, in every posture except open
    /// and upright (seen on the phone: open sideways, folded upright, folded sideways).
    private var barIsVertical: Bool { FoldingPhone.isCurrent && (sideways || hingeClosed == true) }
    /// The page's width, to give the toolbar's filters the room the strip leaves them.
    @State private var pageWidth: CGFloat = 0
    /// Set when L1 or R1 changes the system on the Duo's strip: there the logo and filters leave the screen once the
    /// page scrolls, so the page stays at the top, where the filters show, until the next move.
    @State private var holdsTop = false

    private var games: [Game] { library.games(in: system, matching: query) }
    private var compact: Bool { verticalSizeClass == .compact }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: compact ? 18 : 26) {
                        if !compact {
                            Text("Library")
                                .font(Theme.display(34))
                                .padding(.horizontal, 20)
                                .padding(.bottom, -12)
                                .accessibilityAddTraits(.isHeader)
                                .id("home.top")
                        }
                        if library.games.isEmpty {
                            emptyLibrary
                        } else {
                            if query.isEmpty {
                                let height = compact ? min(104, max(76, geometry.size.height * 0.31))
                                                     : min(174, max(98, geometry.size.width * 0.215))
                                quickPlayShelf(height: height)
                            }
                            emulated
                        }
                        if query.isEmpty {
                            pinnedApps
                            if showPicks { curated }
                        }
                    }
                    .padding(.top, compact ? 4 : 0)
                    .padding(.bottom, compact ? 24 : 40)
                }
                .softScrollEdges()
                // The page follows the controller.
                .onChange(of: focus.nav.zone) { _, zone in
                    guard showsFocus else { return }
                    withAnimation(.easeOut(duration: 0.2)) {
                        switch zone {
                        case .bar, .shelf: proxy.scrollTo(compact ? "home.shelf" : "home.top", anchor: .top)
                        case .chips: proxy.scrollTo(compact ? "home.shelf" : "home.chips", anchor: compact ? .top : .center)
                        case .grid(let index):
                            if holdsTop { proxy.scrollTo("home.shelf", anchor: .top) }
                            else if games.indices.contains(index) { proxy.scrollTo("grid-\(games[index].id)", anchor: .center) }
                        }
                    }
                }
                .onChange(of: system) {
                    guard holdsTop else { return }
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("home.shelf", anchor: .top) }
                }
                }
                .onChange(of: geometry.size.width > geometry.size.height, initial: true) { _, wide in sideways = wide }
                .onChange(of: geometry.size.width, initial: true) { _, width in pageWidth = width }
                .onChange(of: compact, initial: true) { _, compact in focus.compact = compact }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .background { AuroraBackground() }
            // The title lives in the page, not the bar: with four buttons the bar has no room for it once it collapses.
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .uprightSearch(text: $query, enabled: !compact)
            .toolbar {
                logoItem
                filterItem
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if compact {
                        // Landscape has no room for a search field under the bar, so search opens in the bar itself.
                        Button {
                            barSearching.toggle()
                            if !barSearching { query = "" }
                        } label: { Image(systemName: barSearching ? "xmark" : "magnifyingglass") }
                            .accessibilityLabel(barSearching ? "Close search" : "Search")
                    }
                    Button { app.layoutMode = .grid } label: { barIcon("square.grid.2x2", 0) }
                        .accessibilityLabel("Switch to grid layout")
                    Button { app.showPanel = true } label: { barIcon("slider.horizontal.3", 1) }
                        .accessibilityLabel("Quick menu")
                    Menu {
                        Button { app.showAddGames = true } label: { Label("Add games", systemImage: "tray.and.arrow.down") }
                        Button { app.showAddApp = true } label: { Label("Add an iOS game", systemImage: "app.badge") }
                    } label: {
                        barIcon("plus", 2)
                    }
                    .accessibilityLabel("Add")
                    Button { app.showSettings = true } label: { barIcon("gearshape", 3) }
                        .accessibilityLabel("Settings")
                }
            }
            // White reads on every part of the gradient; the mint accent does not.
            .tint(.white)
        }
        .sheet(item: $directLaunchApp) { item in Group { DirectLaunchSheet(app: item) }.texelEnvironment() }
        .observeDuoHinge { closed, _ in hingeClosed = closed }
        .onChange(of: isActive, initial: true) { _, active in
            if active { pad.push("home", holdsConfirm: true, handle) } else { pad.pop("home") }
        }
        .onDisappear { if isActive { pad.pop("home") } }
    }

    // MARK: Controller

    /// A toolbar button's picture, filled in while the controller is on it.
    private func barIcon(_ name: String, _ index: Int) -> some View {
        Image(systemName: name)
            .padding(5)
            .background { if showsFocus, focus.nav.zone == .bar(index) { Circle().fill(Theme.brand) } }
    }

    private var navigationContext: HomeNavigator.Context {
        let hasGames = !library.games.isEmpty
        return .init(shelfCount: hasGames && query.isEmpty ? library.quickPlayGames(in: system).count : 0,
                     chips: !hasGames ? .none : focus.compact ? .inBar : .inPage,
                     gameCount: hasGames ? games.count : 0,
                     columns: gridColumns,
                     barIsVertical: barIsVertical)
    }

    /// A screen opened from the library is over it and doesn't take the controller itself: B closes it, and nothing
    /// else reaches the library underneath (the same rule as the grid layout).
    private var coveringScreenCloser: (() -> Void)? {
        if app.showSettings { return { app.showSettings = false } }
        if app.showAddApp { return { app.showAddApp = false } }
        if app.showSkins { return { app.showSkins = false } }
        if app.showMapping { return { app.showMapping = false } }
        if app.showPaywall { return { app.showPaywall = false } }
        if app.artworkSelection != nil { return { app.artworkSelection = nil } }
        if app.renamingGame != nil { return { app.renamingGame = nil } }
        if directLaunchApp != nil { return { directLaunchApp = nil } }
        if app.selectedGame != nil || app.showAddGames || app.playRequest != nil { return {} }
        return nil
    }

    /// What a game offers when it is held, with a finger or with the controller's confirm button: in the "Jump back in"
    /// row (`slot` nil) its page and its wide artwork; in the grid also favorite, system and delete.
    private func options(for game: Game, slot: ArtKind?) -> [PadOption] {
        LibraryGameOptions.options(for: game, slot: slot ?? .wide, manages: slot != nil, tapToPlay: tapToPlay, app: app,
                                   library: library)
    }

    private func handle(_ command: PadCommand) {
        if let close = coveringScreenCloser {
            if command == .back { close() }
            return
        }
        // The search field takes the keyboard; the controller leaves it alone.
        if barSearching { return }
        let context = navigationContext
        let picks = library.quickPlayGames(in: system)
        let shoulder = command == .previousTab || command == .nextTab
        holdsTop = shoulder && focus.compact && barIsVertical
        switch focus.nav.handle(command, context) {
        case .none: break
        case .moveShelf(let delta):
            guard !picks.isEmpty else { break }
            let place = picks.firstIndex { $0.id == (quickScrolled ?? picks[0].id) } ?? 0
            let next = min(max(place + delta, 0), picks.count - 1)
            withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.3)) { quickScrolled = picks[next].id }
        case .selectChip(let delta):
            let options: [GameSystem?] = [nil] + library.systemsInLibrary.map(Optional.some)
            let place = options.firstIndex { $0 == system } ?? 0
            system = options[min(max(place + delta, 0), options.count - 1)]
            focus.nav.settle(navigationContext)
        case .open:
            if let game = focusedGame(picks) { app.open(game) }
        case .options:
            guard let game = focusedGame(picks) else { break }
            // The grid's artwork style, from `focus.compact`: this handler's own size class can be out of date.
            let gridSlot: ArtKind = system != nil ? .box : focus.compact ? .portrait : .wide
            app.libraryOptions = PadOptionsMenu(title: game.displayTitle,
                                                options: options(for: game, slot: focus.nav.zone == .shelf ? nil : gridSlot))
        case .favorite:
            if let game = focusedGame(picks) { library.toggleFavorite(game) }
        case .details:
            // With tap to play on, A starts the game, so X is the way to its page.
            if tapToPlay, let game = focusedGame(picks) { app.showDetails(game) }
        case .activateBar(let index):
            switch index {
            case 0: app.layoutMode = .grid
            case 1: app.showPanel = true
            case 2: app.showAddGames = true
            default: app.showSettings = true
            }
        }
    }

    /// The game the controller is on: the one in front of the "Jump back in" row, or the one in the grid.
    private func focusedGame(_ picks: [Game]) -> Game? {
        switch focus.nav.zone {
        case .shelf: return picks.first { $0.id == quickScrolled } ?? picks.first
        case .grid(let index): return games.indices.contains(index) ? games[index] : nil
        default: return nil
        }
    }

    private var logo: some View {
        HStack(spacing: 7) {
            TexelMark().frame(width: 28, height: 28)
            Text("texel").font(Theme.display(21)).foregroundStyle(.white)
        }
        .fixedSize()
        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Texel")
        .accessibilityAddTraits(.isHeader)
    }

    /// The logo is a label, not a control, so it sits in the bar without the glass capsule buttons get.
    @ToolbarContentBuilder
    private var logoItem: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .topBarLeading) { logo }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarLeading) { logo }
        }
    }

    /// The system filters, shown in the middle of the navigation bar in landscape.
    @ViewBuilder
    private var barFilters: some View {
        if compact && !library.games.isEmpty {
            if barSearching {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.7))
                    TextField("Search your games", text: $query)
                        .focused($barSearchFocused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: 420, minHeight: 36)
                .background(.white.opacity(0.14), in: Capsule())
                .onAppear { barSearchFocused = true }
            } else if barIsVertical, pageWidth > 0 {
                // With the buttons in the Duo's strip the row after the logo is free: the filters take all of it
                // (they stopped at 420 points, cut hard in the middle of a name, with empty room after them). The
                // toolbar centres its middle item, so it is given the row's width to reach the end.
                systemChips
                    .mask(fadedEnd)
                    .frame(width: max(pageWidth - 124, 200))
            } else {
                systemChips.mask(fadedEnd).frame(maxWidth: 420)
            }
        }
    }

    /// The filters fade out at both ends of their row instead of being cut through a name.
    private var fadedEnd: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 12)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 28)
        }
    }

    @ToolbarContentBuilder
    private var filterItem: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .principal) { barFilters }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) { barFilters }
        }
    }

    /// Which artwork the game grid shows, its tile shape and the narrowest a tile may be.
    /// One system selected: that console's box scans. Otherwise wide art upright and portrait art in landscape.
    private var gridArt: (kind: ArtKind, aspect: CGFloat, minWidth: CGFloat) {
        if let system { return (.box, system.boxAspect, compact ? 112 : 150) }
        if compact { return (.portrait, ArtKind.portrait.aspectRatio(), 104) }
        return (.wide, ArtKind.wide.aspectRatio(), 150)
    }

    // MARK: Sections

    private func header(_ title: String, _ subtitle: String? = nil) -> some View {
        Group {
            if compact {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(title.localized).font(Theme.display(20))
                    if let subtitle { Text(subtitle.localized).font(.subheadline).foregroundStyle(.secondary) }
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.localized).font(Theme.display(22))
                    if let subtitle { Text(subtitle.localized).font(.subheadline).foregroundStyle(.secondary) }
                }
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 20)
    }

    private var emptyLibrary: some View {
        VStack(alignment: .leading, spacing: 16) {
            TexelMark().frame(width: 64, height: 64)
            Text("Add your first game").font(Theme.display(26))
            Text("Pick game files, archives or a whole folder. Texel unpacks them, sorts each game by system and finds its cover.")
                .font(.callout).foregroundStyle(.secondary)
            Button { app.showAddGames = true } label: {
                Label("Add games", systemImage: "tray.and.arrow.down")
                    .font(Theme.display(17))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Theme.brand, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(22)
        .frame(maxWidth: 560, alignment: .leading)
        .glassCard(cornerRadius: 28)
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    @ViewBuilder
    private func quickPlayShelf(height: CGFloat) -> some View {
        let picks = library.quickPlayGames(in: system)
        if let first = picks.first {
            // Every game gets a wide card. The one in front nearly fills the row and the next peeks in, so each game is
            // shown big. Swiping pages one game at a time; the cards only scale and dim (no layout change), so the row
            // scrolls natively and the incoming card grows with the finger.
            let aspect = ArtKind.wide.aspectRatio()
            // Nearly the row's width in portrait; on short landscape screens the cards stay close to the row's usual height.
            let cardWidth = max(160, min(quickRowWidth - 20 - 56, height * (compact ? 1.15 : 1.7) * aspect))
            let cardHeight = cardWidth / aspect
            let current = quickScrolled ?? first.id
            VStack(alignment: .leading, spacing: compact ? 7 : 10) {
                header(first.lastPlayedAt == nil ? "Quick play" : "Jump back in")
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, -14)
                    .id("home.shelf")
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(picks) { game in
                            // With a controller, the ring shows where it is: on this row only while it is here.
                            quickPlayCard(game, current: game.id == current, ringed: !showsFocus || focus.nav.zone == .shelf,
                                          width: cardWidth, height: cardHeight)
                                .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                    content
                                        .scaleEffect(phase.isIdentity || reduceMotion ? 1 : 0.88, anchor: .center)
                                        .opacity(phase.isIdentity ? 1 : 0.55)
                                }
                        }
                    }
                    .scrollTargetLayout()
                    // Room above and below for the front card's glow.
                    .padding(.vertical, 14)
                }
                .scrollClipDisabled()
                .scrollPosition(id: $quickScrolled, anchor: .leading)
                .contentMargins(.leading, 20, for: .scrollContent)
                // Room after the last game so it can come to the front like the others.
                .contentMargins(.trailing, max(20, quickRowWidth - cardWidth - 20), for: .scrollContent)
                .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
                .scrollIndicators(.hidden)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { quickRowWidth = $0 }
                .accessibilityIdentifier("quickPlayShelf")
                .id(first.id)
                .onChange(of: first.id) { quickScrolled = nil }
            }
        }
    }

    /// A tap on the card in front opens the game (its page, or the game itself with tap to play); a tap on the peeking
    /// one brings it to the front.
    private func quickPlayCard(_ game: Game, current: Bool, ringed: Bool, width: CGFloat, height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button {
            if current {
                app.open(game)
            } else {
                withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.3)) { quickScrolled = game.id }
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                GameArtwork(game: game, showsTitle: false, art: .wide, isMixedGrid: true)
                    .frame(width: width, height: height)
                    .clipShape(shape)
                    // The card in front wears the controller view's focus ring: the brand gradient and a soft glow.
                    .overlay { shape.strokeBorder(current && ringed ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(.white.opacity(0.16)),
                                                  lineWidth: current && ringed ? 3 : 0.5) }
                    .shadow(color: Theme.u.opacity(current && ringed ? 0.6 : 0), radius: 18, y: 6)
                    .animation(.easeOut(duration: 0.25), value: current && ringed)
                HStack(spacing: 5) {
                    Image(systemName: "play.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Theme.brand)
                        .opacity(current ? 1 : 0)
                    Text(game.displayTitle)
                        .font(.system(.caption, design: .rounded, weight: .bold))
                        .lineLimit(1)
                    Text(game.system.tag)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 2)
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(game.displayTitle), \(game.system.name)")
        .accessibilityHint(current ? (tapToPlay ? "Starts the game" : "Opens the game") : "Brings the game to the front")
        .accessibilityIdentifier("quickPlay.\(game.id.uuidString)")
        .contextMenu { PadOptionMenuItems(options: options(for: game, slot: nil)) }
        .task { library.prepareGridArt(for: game, preferring: .wide) }
    }

    private var systemChips: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    chip("All", selected: system == nil) { system = nil }
                        .id("chip-all")
                    ForEach(library.systemsInLibrary) { item in
                        chip(item.tag, selected: system == item) { system = item }
                            .id("chip-\(item.rawValue)")
                    }
                }
                // In the bar the row starts clear of the fade at its start.
                .padding(.horizontal, compact ? 12 : 20)
                // Room for the last filter to clear the fade at the end of the row.
                .padding(.trailing, compact ? 16 : 0)
            }
            .scrollIndicators(.hidden)
            // The row follows the chosen system: the controller's L1 and R1 change it without touching the row, and it
            // stayed where it was, so the chosen filter could be out of sight.
            .onChange(of: system) { _, chosen in
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(chosen.map { "chip-\($0.rawValue)" } ?? "chip-all", anchor: .center)
                }
            }
        }
    }

    private var emulated: some View {
        let subtitle = String(format: "%lld across %lld systems".localized, library.games.count, library.systemsInLibrary.count)
        return VStack(alignment: .leading, spacing: 14) {
            if compact {
                header(system?.name ?? "All games", "\(games.count)")
            } else {
                header("Your games", subtitle)
                systemChips.id("home.chips")
            }

            if games.isEmpty {
                Text(query.isEmpty ? "No games for this system yet." : "No games match \"\(query)\".")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
            }

            gameGrid.padding(.horizontal, 20)
        }
    }

    private var gameGrid: some View {
        let art = gridArt
        let mixed = system == nil
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let columns = [GridItem(.adaptive(minimum: art.minWidth, maximum: art.kind == .wide ? 320 : 230), spacing: 14)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
            ForEach(Array(games.enumerated()), id: \.element.id) { index, game in
                Button { app.open(game) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        GameArtwork(game: game, showsTitle: !mixed, art: art.kind, isMixedGrid: mixed)
                            .aspectRatio(art.aspect, contentMode: .fit)
                            .clipShape(shape)
                            .overlay { if mixed { shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5) } }
                            .focusRing(showsFocus && focus.nav.zone == .grid(index), cornerRadius: 10, lift: 1.04)
                        if mixed {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(game.displayTitle)
                                    .font(.system(.caption, design: .rounded, weight: .semibold))
                                    .lineLimit(2, reservesSpace: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(game.system.tag)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                            }
                            .multilineTextAlignment(.leading)
                            .padding(.horizontal, 2)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .id("grid-\(game.id)")
                .accessibilityLabel("\(game.displayTitle), \(game.system.name)")
                .task(id: art.kind) { if mixed { library.prepareGridArt(for: game, preferring: art.kind) } }
                .contextMenu { PadOptionMenuItems(options: options(for: game, slot: art.kind)) }
            }
        }
        // How many fit in a row, for the controller's up and down: the same sum the adaptive grid makes.
        .onGeometryChange(for: Int.self) { max(1, Int(($0.size.width + 14) / (art.minWidth + 14))) } action: { gridColumns = $0 }
    }

    private var pinnedApps: some View {
        VStack(alignment: .leading, spacing: 12) {
            header(String(format: "On this %@".localized, UIDevice.current.model), "iOS games you pinned")
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(launcher.pinned) { item in
                        Button { StoreOpener.open(item) } label: {
                            VStack(spacing: 8) {
                                AppIconView(app: item, size: 76)
                                    .overlay(alignment: .bottomTrailing) {
                                        if item.shortcutName != nil {
                                            Image(systemName: "bolt.fill")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(.black)
                                                .frame(width: 20, height: 20)
                                                .background(Theme.v, in: Circle())
                                                .offset(x: 4, y: 4)
                                                .accessibilityLabel("Opens directly")
                                        }
                                    }
                                Text(item.name).font(.caption).lineLimit(2).multilineTextAlignment(.center)
                            }
                            .frame(width: 84)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button { directLaunchApp = item } label: {
                                Label(item.shortcutName == nil ? "Set up direct launch" : "Edit direct launch", systemImage: "bolt")
                            }
                            Button { StoreOpener.openStorePage(item) } label: { Label("View in App Store", systemImage: "bag") }
                            Button(role: .destructive) { launcher.togglePin(item) } label: { Label("Unpin", systemImage: "pin.slash") }
                        }
                    }
                    Button { app.showAddApp = true } label: {
                        VStack(spacing: 8) {
                            Image(systemName: "plus")
                                .font(.system(size: 24, weight: .semibold))
                                .frame(width: 76, height: 76)
                                .glassCard(cornerRadius: 17)
                            Text("Add game").font(.caption)
                        }
                        .frame(width: 84)
                    }
                    .buttonStyle(.plain)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .padding(.bottom, 6)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var curated: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 0) {
                header(String(format: "Great on %@".localized, UIDevice.current.model), "Texel's picks from the App Store")
                Spacer(minLength: 0)
                Button {
                    withAnimation(reduceMotion ? nil : .snappy) { showPicks = false }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(.white.opacity(0.12), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 12)
                .accessibilityLabel("Hide App Store picks")
                .accessibilityHint("You can show them again in Settings.")
                .accessibilityIdentifier("home.hidePicks")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 12)], spacing: 0) {
                ForEach(launcher.curated) { item in
                    HStack(spacing: 12) {
                        AppIconView(app: item, size: 56)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.headline).lineLimit(1)
                            Text(item.blurb ?? item.genre).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 4)
                        Button { launcher.togglePin(item) } label: {
                            Image(systemName: launcher.isPinned(item) ? "pin.fill" : "pin")
                                .frame(width: 36, height: 36)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(launcher.isPinned(item) ? Theme.v : .secondary)
                        .accessibilityLabel(launcher.isPinned(item) ? "Unpin \(item.name)" : "Pin \(item.name)")
                        Button("View") { StoreOpener.openStorePage(item) }
                            .font(.system(size: 14, weight: .bold))
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                    }
                    .padding(.vertical, 10)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .glassCard(cornerRadius: 24)
            .padding(.horizontal, 20)
        }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title.localized)
                .font(Theme.mono(13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background {
                    if selected {
                        Capsule().fill(Theme.brand)
                    } else {
                        Capsule().fill(.white.opacity(0.12))
                    }
                }
                // The controller is on the filters: the chosen one is outlined.
                .overlay { if selected, showsFocus, focus.nav.zone == .chips { Capsule().strokeBorder(.white, lineWidth: 2) } }
        }
        .buttonStyle(.plain)
    }
}

private extension View {
    /// The standard search field, used when the phone is upright. Landscape searches from the bar instead.
    @ViewBuilder
    func uprightSearch(text: Binding<String>, enabled: Bool) -> some View {
        if enabled {
            self.searchable(text: text, prompt: "Search your games")
        } else {
            self
        }
    }
}
