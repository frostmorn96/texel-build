import AVFoundation

/// The pieces of menu music bundled with Texel (`Texel/Resources/MenuMusic`). They are original ambient compositions
/// made for Texel by `Tools/menu-music/render_menu_music.py`, which renders 48 kHz stereo masters whose last sample
/// runs into the first. The bundled files are those masters as AAC:
/// `afconvert -f m4af -d aac -b 128000 -q 127 -s 0 texel-menu-glass-loop.wav menu-glass.m4a`.
/// Decoded, each file has exactly the master's length and no artefact at either end (checked against the masters), so
/// playing it back to back loops without a gap.
enum MenuTrack: String, CaseIterable, Identifiable {
    case glass, deep, warm

    /// The piece Texel starts with. Players vote on which one it should be (Settings › Menu music).
    static let standard = MenuTrack.glass
    static let preferenceKey = "menuMusic.track"

    var id: String { rawValue }

    /// A name, the same in every language.
    var title: String {
        switch self {
        case .glass: "Glass"
        case .deep: "Deep"
        case .warm: "Warm"
        }
    }

    /// English key, localized when shown.
    var summary: String {
        switch self {
        case .glass: "Bright, with soft bells"
        case .deep: "Dark and slow"
        case .warm: "Soft electric piano"
        }
    }

    var url: URL? { Bundle.main.url(forResource: "menu-\(rawValue)", withExtension: "m4a") }

    /// The player's own choice, or Texel's default while they haven't made one.
    static func chosen(_ defaults: UserDefaults = .standard) -> MenuTrack {
        defaults.string(forKey: preferenceKey).flatMap(MenuTrack.init(rawValue:)) ?? standard
    }
}

/// What the menu music should be doing right now, decided apart from the audio engine so it can be tested.
struct MenuMusicPolicy: Equatable {
    /// The level a preview plays at when menu music is off or very low, so a piece can still be heard.
    static let previewFloor = 0.35
    /// The level of a fresh install: on, under the level of a game.
    static let standardLevel = 0.4

    /// 0 is off.
    var level: Double
    var chosen: MenuTrack
    /// The piece being listened to in Settings › Menu music, if any.
    var preview: MenuTrack?
    /// A game's player is on screen.
    var gamePlaying = false
    /// The player's own music or podcast is playing, in another app or through Texel's music controls.
    var otherAudio = false
    var appActive = true

    struct Playing: Equatable {
        var track: MenuTrack
        var volume: Float
    }

    /// The piece to play and how loud, or nil for silence. Never over a game, and never over the player's own music
    /// unless they pressed play on a piece themselves.
    var playing: Playing? {
        guard !gamePlaying, appActive else { return nil }
        if let preview { return Playing(track: preview, volume: Float(max(level, Self.previewFloor))) }
        guard level > 0, !otherAudio else { return nil }
        return Playing(track: chosen, volume: Float(level))
    }
}

/// Queues a piece on a player node so it repeats without a gap.
enum MenuMusicLoop {
    /// One pass of the whole file after whatever is already queued. `finished` runs (on an audio thread) once the
    /// player has taken all of it, which is when the next pass should be queued.
    static func queuePass(_ file: AVAudioFile, on player: AVAudioPlayerNode, finished: @escaping () -> Void) {
        player.scheduleSegment(file, startingFrame: 0, frameCount: AVAudioFrameCount(file.length), at: nil,
                               completionCallbackType: .dataConsumed) { _ in finished() }
    }
}
