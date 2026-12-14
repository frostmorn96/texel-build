import SwiftUI

/// One save state of a game as its page lists it.
struct GameSaveEntry: Identifiable {
    let slot: SaveSlot
    /// The device that made it, when sync brought it from another one.
    let origin: String?
    let image: UIImage?
    var id: String { slot.id }

    /// Every save state of a game, manual and automatic, newest first.
    static func list(for gameID: UUID, origins: SaveOrigins = .load()) -> [GameSaveEntry] {
        (SaveStateStore.slots(for: gameID, kind: .manual) + SaveStateStore.slots(for: gameID, kind: .auto))
            .sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
            .map { GameSaveEntry(slot: $0, origin: origins.device(for: $0), image: $0.thumbnail) }
    }

    /// "Save slot 2" for a save the player made; the automatic ones have numbers that mean nothing to them.
    var title: String { slot.kind == .manual ? SyncSlot.title(slot.id) : "Automatic save".localized }
}

/// Where the controller is on a game's Saves screen, kept apart from the view so its moves can be tested: the saves
/// in order, then the Save files row.
struct GameSavesNavigator: Equatable {
    enum Effect: Equatable {
        case none, close, files
        /// Start the game from the save at this index.
        case play(Int)
    }

    var saveCount: Int
    /// nil until the controller moves, so nothing is lit for a finger.
    private(set) var row: Int?

    var filesRow: Int { saveCount }

    mutating func handle(_ command: PadCommand) -> Effect {
        switch command {
        case .back: return .close
        case .up: row = max((row ?? 1) - 1, 0)
        case .down: row = min((row ?? -1) + 1, filesRow)
        case .confirm:
            guard let row else { return .none }
            return row < saveCount ? .play(row) : .files
        default: break
        }
        return .none
    }
}

/// A game's saves, from its page: every save state with its picture, to start the game from that moment (one made
/// here, or one sync brought from another device), and the way into the save files to export, share or import them.
struct GameSavesView: View {
    let game: Game
    /// Starts the game from this save; the page closes this screen first.
    let onPlay: (SaveSlot) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(ControllerManager.self) private var pad
    @State private var saves: [GameSaveEntry] = []
    @State private var showFiles = false
    @State private var nav = GameSavesNavigator(saveCount: 0)
    private static let handlerID = "game-saves"

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    Section {
                        if saves.isEmpty {
                            Text("No saves yet. Save from the game’s menu while you play, and your saves show up here.")
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("gameSaves.empty")
                        }
                        ForEach(Array(saves.enumerated()), id: \.element.id) { index, save in
                            Button { onPlay(save.slot) } label: { row(save) }
                                .buttonStyle(.plain)
                                .listRowBackground(nav.row == index ? Theme.brand.opacity(0.3) : nil)
                                .id(index)
                                .accessibilityIdentifier("gameSaves.save.\(save.id)")
                        }
                    } header: {
                        Text("Start from a save")
                    } footer: {
                        if !saves.isEmpty { Text("Tap a save to start the game from that moment.") }
                    }
                    Section {
                        Button { showFiles = true } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "externaldrive").font(.title3).frame(width: 30).foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Save files")
                                    Text("Export, share or import this game’s saves.")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.forward").font(.footnote.weight(.bold)).foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(nav.row == nav.filesRow ? Theme.brand.opacity(0.3) : nil)
                        .id(nav.filesRow)
                        .accessibilityIdentifier("gameSaves.files")
                    }
                }
                .onChange(of: nav.row) { _, row in
                    if let row { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(row, anchor: .center) } }
                }
            }
            .navigationTitle("Saves")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                refresh()
                #if DEBUG
                // Test hook: `-openSaveFiles` goes on to the game's Save files.
                if ProcessInfo.processInfo.arguments.contains("-openSaveFiles") { showFiles = true }
                #endif
            }
            // An import in there adds a save: the list is read again when it closes.
            .sheet(isPresented: $showFiles, onDismiss: refresh) { Group { GameSaveFilesView(game: game) }.texelEnvironment() }
        }
        .onAppear { pad.push(Self.handlerID, handlePad) }
        .onDisappear { pad.pop(Self.handlerID) }
    }

    private func row(_ save: GameSaveEntry) -> some View {
        HStack(spacing: 14) {
            thumbnail(save.image)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    // The same mark as in the rewind timeline: a save the player made.
                    if save.slot.kind == .manual { Circle().fill(Color.green).frame(width: 8, height: 8) }
                    Text(verbatim: save.title).font(.body.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                }
                Text(verbatim: RewindTimelineView.dayLabel(for: save.slot.date, locale: locale) + " · "
                     + save.slot.date.formatted(.dateTime.hour().minute().second().locale(locale)))
                    .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                if let origin = save.origin {
                    // Not a Label: in a list its icon takes a column of its own and pushes the name out of the row.
                    HStack(spacing: 4) {
                        Image(systemName: RewindTimelineView.originSymbol).font(.caption2.weight(.semibold))
                        Text(verbatim: RewindTimelineView.originLabel(origin))
                            .lineLimit(1).minimumScaleFactor(0.8).truncationMode(.middle)
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Image(systemName: "play.circle.fill")
                .font(.system(size: 28))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// The picture taken with the save, in its own shape (a Game Boy's is square, a PSP's wide).
    private func thumbnail(_ image: UIImage?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let aspect = image.flatMap { $0.size.height > 0 ? $0.size.width / $0.size.height : nil } ?? 4 / 3
        let width: CGFloat = 96
        return ZStack {
            Color.white.opacity(0.08)
            if let image {
                Image(uiImage: image).interpolation(.none).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.tertiary)
            }
        }
        .frame(width: width, height: min(max(width / aspect, 54), 96))
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
    }

    private func refresh() {
        saves = GameSaveEntry.list(for: game.id)
        nav.saveCount = saves.count
    }

    private func handlePad(_ command: PadCommand) {
        // The save files screen is open over this one and has the controller.
        guard !showFiles else { return }
        switch nav.handle(command) {
        case .none: break
        case .close: dismiss()
        case .files: showFiles = true
        case .play(let index): if saves.indices.contains(index) { onPlay(saves[index].slot) }
        }
    }
}
