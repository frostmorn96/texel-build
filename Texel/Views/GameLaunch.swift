import SwiftUI

/// Where a tap on a game in the library goes. Settings › Tap a game to play: on, a tap starts the game and touch and
/// hold offers its page; off (the default), a tap opens the page as before.
enum LibraryTap: Equatable {
    case play, details

    static let preferenceKey = "library.tapToPlay"

    /// The player's setting; off unless they turned it on.
    static func isOn(in defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: preferenceKey) }

    static func action(tapToPlay: Bool) -> LibraryTap { tapToPlay ? .play : .details }
}

/// The checks the game page runs before a game starts (`GameDetailView.play`). The library's tap-to-play runs the same
/// ones: only `.ready` starts there; anything else opens the page, which explains it or fixes it.
enum GameStart {
    enum Check: Equatable {
        /// Starts now.
        case ready
        /// PS2 games need the player's BIOS in this version.
        case ps2BIOS
        /// An encrypted 3DS game, or a .cia: decrypted on the phone with the player's keys, or explained without them.
        case n3dsDecryption
        /// A protected Vita game: decrypted on the phone with its license and keys, or explained.
        case vitaDecryption
        /// A Saturn game whose BIOS (the named file) isn't installed.
        case saturnBIOS(String)
        /// The console's core isn't in this build, or the entry is a demo placeholder.
        case unavailable
    }

    static func hasCore(_ system: GameSystem) -> Bool {
        LibretroCore.Kind.forSystem(system) != nil || (system == .wiiu && CemuCore.isInstalled)
            || (system == .nintendoSwitch && SwitchCore.isInstalled)
    }

    /// What starting `game` needs. Also points a 3DS .cia at the .cxi it became if that finished just before Texel closed.
    static func check(_ game: Game, library: LibraryStore) -> Check {
        // Prepared pictures play for any console: no core, BIOS or system files needed.
        if ScreenshotMode.isOn { return .ready }
        #if DEBUG
        let allowsSlowPS2 = ProcessInfo.processInfo.arguments.contains("-allowPS2WithoutBIOS")
        #else
        let allowsSlowPS2 = false
        #endif
        if game.system == .ps2, LibretroCore.Kind.playStation2 == .play, !allowsSlowPS2 { return .ps2BIOS }
        // Texel's 3DS engine can't open encrypted games or .cia files (see `GameDetailView.play`).
        if game.system == .n3ds, let program = N3DSDecryption.finishedProgram(for: library.fileURL(for: game)) {
            library.replaceLaunchFile(of: game, with: program.lastPathComponent)
        }
        if game.system == .n3ds, N3DSDecryption.needsDecryption(library.fileURL(for: game)) { return .n3dsDecryption }
        if game.system == .vita, VitaContent.needsInstaller(library.fileURL(for: game)) { return .vitaDecryption }
        if game.system == .saturn, let missing = SystemFile.missingSaturnBIOS(for: library.fileURL(for: game)) {
            return .saturnBIOS(missing)
        }
        return hasCore(game.system) && !game.isDemo ? .ready : .unavailable
    }

    /// The save the next game starts from, chosen on its page (Save files › a save). The player takes it when it opens
    /// and loads it once the engine runs.
    @MainActor static var savedMoment: SaveSlot?

    /// The save `game` is to start from, if one was chosen for it. Asking clears it: it is used once.
    @MainActor
    static func takeSavedMoment(for game: Game) -> SaveSlot? {
        defer { savedMoment = nil }
        return savedMoment?.gameID == game.id ? savedMoment : nil
    }

    /// Bookkeeping for a game that is starting: it counts as played (Vita marks its own once it boots), and Cloud Sync
    /// holds uploads while it runs.
    @MainActor
    static func begin(_ game: Game, library: LibraryStore, cloudSync: CloudSync, token: UUID) {
        guard !ScreenshotMode.isOn else { return }
        if game.system != .vita { library.markPlayed(game) }
        cloudSync.beginPlaying(token)
    }
}

/// The full-screen player for a game, shared by the game page and the library's tap-to-play, with what happens when
/// it closes: Cloud Sync resumes, the crash reporter learns the game ended, then a rating or the Pro offer.
private struct GamePlayerCover: ViewModifier {
    @Binding var playing: Game?
    let token: UUID
    let proOffer: () -> Void
    @Environment(LibraryStore.self) private var library
    @Environment(CloudSync.self) private var cloudSync
    @Environment(ProStore.self) private var pro
    @Environment(MenuAudio.self) private var menuAudio

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $playing, onDismiss: {
            cloudSync.endPlaying(token)
            CrashReporter.shared.gameEnded()
            // After a good session: a rating; after hours of play, one Pro offer. Never both, never during a game.
            switch PlaySessions.shared.end(reportCount: CrashReporter.shared.reports.count, isPro: pro.isPro) {
            case .rating:
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { PlaySessions.requestRating() }
            case .proOffer:
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { proOffer() }
            case .none:
                break
            }
        }) { game in Group {
            Group {
                if ScreenshotMode.isOn {
                    PlayerView(game: game)
                } else if game.system == .nintendoSwitch {
                    SwitchPlayerView(game: game)
                } else if game.system == .wiiu {
                    WiiUPlayerView(game: game)
                } else if game.usesWebPS2Core {
                    PS2WebPlayerView(game: game)
                } else {
                    PlayerView(game: game)
                }
            }
            .gameExternalDisplay()
            // Cleared when the game closes normally; left behind, it becomes a crash report at the next launch.
            .onAppear { CrashReporter.shared.gameStarted(game, file: library.fileURL(for: game)) }
            .onAppear { PlaySessions.shared.begin(reportCount: CrashReporter.shared.reports.count) }
            .onAppear { menuAudio.setGamePlaying(true); GameSound.setGamePlaying(true) }
            .onDisappear { menuAudio.setGamePlaying(false); GameSound.setGamePlaying(false) }
        }.texelEnvironment() }
    }
}

extension View {
    /// Presents the player while `playing` is set. `proOffer` shows the one-time Texel Pro offer after a long session.
    func gamePlayerCover(_ playing: Binding<Game?>, token: UUID, proOffer: @escaping () -> Void) -> some View {
        modifier(GamePlayerCover(playing: playing, token: token, proOffer: proOffer))
    }
}

/// What a game in the library offers when its artwork is held: with a finger (a context menu) or with the controller's
/// confirm button (`PadOptionsMenu`). One list for both. First its page when a tap plays it, or Play when a tap opens
/// the page; then its artwork; and, in the library's own grid (`manages`), favorite, system and delete.
@MainActor
enum LibraryGameOptions {
    static func options(for game: Game, slot: ArtKind, manages: Bool = false, tapToPlay: Bool, app: AppModel,
                        library: LibraryStore) -> [PadOption] {
        var list: [PadOption] = []
        switch LibraryTap.action(tapToPlay: tapToPlay) {
        case .play: list.append(PadOption(title: "Game details", systemImage: "info.circle") { app.showDetails(game) })
        case .details: list.append(PadOption(title: "Play", systemImage: "play.fill") { app.play(game) })
        }
        list.append(PadOption(title: "Change artwork", systemImage: "photo.on.rectangle") {
            app.artworkSelection = ArtworkSelection(id: game.id, slot: slot)
        })
        list.append(PadOption(title: "Rename", systemImage: "pencil") { app.renamingGame = game })
        guard manages else { return list }
        list.append(PadOption(title: game.isFavorite ? "Remove favorite" : "Favorite", systemImage: "star") {
            library.toggleFavorite(game)
        })
        list.append(PadOption(title: "Change system", systemImage: "arrow.left.arrow.right", children: GameSystem.allCases.map { system in
            PadOption(title: system.name, verbatim: true, current: system == game.system) {
                library.setSystem(system, for: game)
            }
        }))
        list.append(PadOption(title: "Delete", systemImage: "trash", destructive: true,
                              confirmation: "Delete this game and its files?") { library.delete(game) })
        return list
    }
}
