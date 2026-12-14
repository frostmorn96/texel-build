import Foundation

/// Where the controller is on the regular library screen (the touch layout), for players who keep that layout with a
/// controller connected. Top to bottom: the toolbar's buttons, the "Jump back in" row, the system filters, the games.
enum HomeZone: Equatable {
    /// A toolbar button: 0 grid layout, 1 quick menu, 2 add, 3 Settings.
    case bar(Int)
    case shelf
    case chips
    /// A game in the grid, by its position.
    case grid(Int)
}

/// The controller's moves on that screen, kept apart from the view so they can be tested.
struct HomeNavigator {
    static let barCount = 4
    static let settingsButton = 3

    struct Context {
        /// Games in the "Jump back in" row (0 when the row isn't shown).
        var shelfCount: Int
        /// Where the system filters are: under the "Jump back in" row in the page (upright), in the toolbar above
        /// everything (sideways), or not shown.
        var chips: ChipsPlace
        var gameCount: Int
        /// Games per row in the grid.
        var columns: Int
        /// The iPhone Duo's strip at the right: the toolbar's buttons run top to bottom there.
        var barIsVertical: Bool
    }

    enum ChipsPlace { case none, inPage, inBar }

    enum Effect: Equatable {
        case none
        /// Bring the previous (-1) or next (+1) game of the row to the front.
        case moveShelf(Int)
        /// Choose the previous (-1) or next (+1) system filter.
        case selectChip(Int)
        /// Open the game the controller is on.
        case open
        case activateBar(Int)
        case favorite
        case details
        /// Show the options of the game the controller is on (the confirm button, held).
        case options
    }

    /// It starts on the "Jump back in" row, the first thing on the page; `settle` moves it on when there is none.
    var zone: HomeZone = .shelf
    /// Where the controller was before it went to the toolbar, to go back there.
    private(set) var beforeBar: HomeZone = .shelf

    /// The zones present, top to bottom (the toolbar is always above them).
    private func zones(_ context: Context) -> [HomeZone] {
        var list: [HomeZone] = []
        if context.chips == .inBar { list.append(.chips) }
        if context.shelfCount > 0 { list.append(.shelf) }
        if context.chips == .inPage { list.append(.chips) }
        if context.gameCount > 0 { list.append(.grid(0)) }
        return list
    }

    /// Puts the controller somewhere that exists: after a filter changes the games, or the row disappears.
    mutating func settle(_ context: Context) {
        let present = zones(context)
        switch zone {
        case .bar(let index): zone = .bar(min(max(index, 0), Self.barCount - 1))
        case .shelf: if context.shelfCount == 0 { zone = present.first ?? .bar(Self.settingsButton) }
        case .chips: if context.chips == .none { zone = present.first ?? .bar(Self.settingsButton) }
        case .grid(let index):
            if context.gameCount == 0 { zone = present.first ?? .bar(Self.settingsButton) }
            else { zone = .grid(min(max(index, 0), context.gameCount - 1)) }
        }
    }

    private mutating func enterBar() {
        if case .bar = zone { return }
        beforeBar = zone
        zone = .bar(Self.settingsButton)
    }

    /// The zone above (-1) or below (+1) the current one; above the first is the toolbar.
    private mutating func step(_ direction: Int, _ context: Context) {
        let present = zones(context)
        let kind: (HomeZone) -> Int = { zone in
            switch zone { case .shelf: 0; case .chips: 1; case .grid: 2; case .bar: -1 }
        }
        guard let place = present.firstIndex(where: { kind($0) == kind(zone) }) else { return }
        let next = place + direction
        if next < 0 { enterBar() } else if next < present.count { zone = present[next] }
    }

    mutating func handle(_ command: PadCommand, _ context: Context) -> Effect {
        settle(context)
        // The shoulder buttons change the system from anywhere, as in the grid layout.
        if command == .previousTab || command == .nextTab {
            if case .bar = zone { zone = beforeBar }
            // The games change with the system, so the grid starts again at its first game.
            if case .grid = zone { zone = .grid(0) }
            return .selectChip(command == .nextTab ? 1 : -1)
        }
        switch zone {
        case .bar(let index):
            let vertical = context.barIsVertical
            switch command {
            case vertical ? .up : .left: zone = .bar(max(index - 1, 0))
            case vertical ? .down : .right: zone = .bar(min(index + 1, Self.barCount - 1))
            case vertical ? .left : .down, .back:
                zone = beforeBar
                settle(context)
            // A toolbar button has no options: held or not, the confirm button presses it.
            case .confirm, .options:
                zone = beforeBar
                settle(context)
                return .activateBar(index)
            default: break
            }
        case .shelf:
            switch command {
            case .left: return .moveShelf(-1)
            case .right: return .moveShelf(1)
            case .up: step(-1, context)
            case .down: step(1, context)
            case .confirm: return .open
            case .options: return .options
            case .favorite: return .favorite
            case .secondary: return .details
            default: break
            }
        case .chips:
            switch command {
            case .left: return .selectChip(-1)
            case .right: return .selectChip(1)
            case .up: step(-1, context)
            case .down: step(1, context)
            default: break
            }
        case .grid(let index):
            let last = context.gameCount - 1
            let columns = max(context.columns, 1)
            switch command {
            case .left: zone = .grid(max(index - 1, 0))
            case .right:
                // On the Duo's strip the buttons are at the right: right from the last game goes on to them.
                if index >= last, context.barIsVertical { enterBar() } else { zone = .grid(min(index + 1, last)) }
            case .up:
                if index - columns >= 0 { zone = .grid(index - columns) } else { step(-1, context) }
            case .down:
                // From the row above a short last row, down still reaches the last game.
                if index + columns <= last { zone = .grid(index + columns) }
                else if index / columns < last / columns { zone = .grid(last) }
            case .confirm: return .open
            case .options: return .options
            case .favorite: return .favorite
            case .secondary: return .details
            default: break
            }
        }
        return .none
    }
}
