import Foundation
import Observation

/// Screen-level state shared by the touch home and the controller grid.
@Observable
final class AppModel {
    enum LayoutMode: String, CaseIterable, Identifiable {
        case auto, touch, grid
        var id: String { rawValue }
        var label: String {
            switch self {
            case .auto: "Automatic"
            case .touch: "Touch"
            case .grid: "Grid"
            }
        }
    }

    /// Automatic switches to the grid whenever a controller is connected.
    var layoutMode: LayoutMode {
        didSet { UserDefaults.standard.set(layoutMode.rawValue, forKey: "layoutMode") }
    }

    /// The full-screen batch import flow.
    var showAddGames = false
    /// Files handed to the app from outside, waiting for the import flow to scan them.
    var pendingImports: [URL] = []
    var showPanel = false
    var showSettings = false
    var showAddApp = false
    var showPaywall = false
    var showSkins = false
    var showMapping = false
    /// The game whose page is open.
    var selectedGame: Game?
    /// A game the library asked to start (tap to play, or Play in its menu). `RootView` runs the game page's checks and
    /// starts it, or opens the page when a check needs the player.
    var playRequest: Game?
    /// The page opened for this game starts it as soon as it appears, so its alert or setup shows there.
    var autoPlayGameID: Game.ID?
    var artworkSelection: ArtworkSelection?
    /// The game whose Rename alert is open, chosen in a library menu (`LibraryGameOptions`).
    var renamingGame: Game?
    /// The options of the item under the controller, opened by holding its confirm button in the library.
    var libraryOptions: PadOptionsMenu?

    init() {
        let stored = UserDefaults.standard.string(forKey: "layoutMode") ?? ""
        layoutMode = LayoutMode(rawValue: stored) ?? .auto
        if ProcessInfo.processInfo.arguments.contains("-forceGrid") { layoutMode = .grid }
        if ProcessInfo.processInfo.arguments.contains("-forceTouch") { layoutMode = .touch }
        if ProcessInfo.processInfo.arguments.contains("-showPanel") { showPanel = true }
        if ProcessInfo.processInfo.arguments.contains("-showSkins") { showSkins = true }
        if ProcessInfo.processInfo.arguments.contains("-showMapping") { showMapping = true }
        if ProcessInfo.processInfo.arguments.contains("-showPaywall") { showPaywall = true }
        if ProcessInfo.processInfo.arguments.contains("-showAddGames") { showAddGames = true }
        if ProcessInfo.processInfo.arguments.contains("-showSettings") { showSettings = true }
    }

    /// A tap on a game in the library: starts it or opens its page, as Settings › Tap a game to play says.
    func open(_ game: Game, defaults: UserDefaults = .standard) {
        switch LibraryTap.action(tapToPlay: LibraryTap.isOn(in: defaults)) {
        case .play: play(game)
        case .details: showDetails(game)
        }
    }

    func play(_ game: Game) { playRequest = game }

    func showDetails(_ game: Game) { selectedGame = game }

    /// Opens the import flow and queues files for it.
    func importGames(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        pendingImports.append(contentsOf: urls)
        showAddGames = true
    }
}
