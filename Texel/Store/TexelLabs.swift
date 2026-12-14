import Foundation

/// Texel Labs: features still being tested, in Settings › Texel Labs. Texel Pro unlocks Labs, and so does any
/// Patreon tier (on the US storefront the Labs screen says so). Each feature is a toggle kept in UserDefaults, off by
/// default. To add one, add a case with its texts; to graduate one to everyone, add it to `graduated` and give it its
/// own place in Settings.
enum TexelLabs {
    enum Feature: String, CaseIterable, Identifiable {
        case ps2Speedups, ps2Metal, showTouches, screenshotsAlbum, statusBar, consoleSaveFiles, slideFaceButtons

        var id: String { rawValue }

        var title: String {
            switch self {
            case .ps2Speedups: "PS2 speed-ups for any game"
            case .ps2Metal: "PS2 Metal renderer for any game"
            case .showTouches: "Show touches"
            case .screenshotsAlbum: "Screenshots album"
            case .statusBar: "Status bar while playing"
            case .consoleSaveFiles: "Save files for Switch, Wii, Wii U, PSP and Vita"
            case .slideFaceButtons: "Slide between buttons"
            }
        }

        var detail: String {
            switch self {
            case .ps2Speedups:
                "Uses Texel's PS2 speed-ups in games they haven't been tested with yet. Some games may run faster, show glitches or stop. A game's own Interpreter speed-ups setting still wins when it's Disabled."
            case .ps2Metal:
                "Draws PS2 games with Texel's native Metal renderer on iPhone, not only God of War. Starts with the next PS2 game you open."
            case .showTouches:
                "Draws a circle where you touch the screen while you play, for recordings and tutorials."
            case .screenshotsAlbum:
                "Saves game screenshots to a Texel album in Photos. Photos asks for access to your library the first time."
            case .statusBar:
                "Shows the time, battery and signal at the top of the screen while you play."
            case .consoleSaveFiles:
                "Export a game’s save to Files, or import one from another emulator, from the game’s page › Save files."
            case .slideFaceButtons:
                "Slide your thumb from one face button to the next without lifting it, as on the d-pad. Resting between two buttons presses both. Works on the console skins and the full-screen overlay."
            }
        }

        var symbol: String {
            switch self {
            case .ps2Speedups: "hare"
            case .ps2Metal: "cpu"
            case .showTouches: "hand.tap"
            case .screenshotsAlbum: "photo.on.rectangle"
            case .statusBar: "battery.75percent"
            case .consoleSaveFiles: "externaldrive"
            case .slideFaceButtons: "hand.draw"
            }
        }

        /// Read once when Texel starts, so the toggle applies the next time Texel opens.
        var appliesAtLaunch: Bool { self == .ps2Speedups }

        var defaultsKey: String { "labs." + rawValue }
    }

    /// Features that have left Labs: on for everyone who turns them on, and no longer listed in Labs.
    static let graduated: Set<Feature> = []
    static var listed: [Feature] { Feature.allCases.filter { !graduated.contains($0) } }

    // MARK: Gating

    static func isUnlocked(isPro: Bool, isPatron: Bool) -> Bool { isPro || isPatron }

    /// Unlocked right now, from the last known Texel Pro and Patreon state.
    static var unlockedNow: Bool { isUnlocked(isPro: ProStore.entitled, isPatron: PatreonMembership.patronActive) }

    static func isEnabled(_ feature: Feature, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: feature.defaultsKey)
    }

    static func setEnabled(_ feature: Feature, _ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: feature.defaultsKey)
    }

    /// Whether a feature is in effect: turned on, and Labs is unlocked (or the feature has graduated).
    static func isOn(_ feature: Feature, unlocked: Bool = unlockedNow, defaults: UserDefaults = .standard) -> Bool {
        isEnabled(feature, defaults: defaults) && (unlocked || graduated.contains(feature))
    }

    static func activeFeatures(unlocked: Bool = unlockedNow, defaults: UserDefaults = .standard) -> [Feature] {
        Feature.allCases.filter { isOn($0, unlocked: unlocked, defaults: defaults) }
    }

    /// For problem reports: which Labs features are on. Nil when none are.
    static func reportLine(unlocked: Bool = unlockedNow, defaults: UserDefaults = .standard) -> String? {
        let on = activeFeatures(unlocked: unlocked, defaults: defaults)
        return on.isEmpty ? nil : "Texel Labs on: " + on.map(\.rawValue).joined(separator: ", ")
    }

    // MARK: Launch environment

    /// Texel Pro as last confirmed by StoreKit. StoreKit answers after launch, so the launch environment uses this.
    static let lastKnownProKey = "labs.lastKnownPro"
    static func rememberPurchasedPro(_ entitled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(entitled, forKey: lastKnownProKey)
    }

    static let ps2SpeedupsVariable = "TEXEL_PS2_SPEEDUPS"

    /// The variables Labs sets before any core loads.
    static func launchEnvironment(unlocked: Bool, defaults: UserDefaults = .standard) -> [String: String] {
        isOn(.ps2Speedups, unlocked: unlocked, defaults: defaults) ? [ps2SpeedupsVariable: "all"] : [:]
    }

    /// Whether this run of Texel started with the PS2 speed-ups lab on.
    nonisolated(unsafe) private(set) static var ps2SpeedupsAtLaunch = false

    /// Called from TexelApp.init, before any core is opened. ARMSX2 reads TEXEL_PS2_SPEEDUPS when a game starts.
    static func applyLaunchEnvironment(defaults: UserDefaults = .standard,
                                       arguments: [String] = ProcessInfo.processInfo.arguments) {
        var pro = defaults.bool(forKey: lastKnownProKey)
        #if DEBUG
        if arguments.contains("-unlockPro") { pro = true }
        #endif
        let unlocked = isUnlocked(isPro: pro, isPatron: PatreonMembership.storedPatronActive())
        let environment = launchEnvironment(unlocked: unlocked, defaults: defaults)
        for (name, value) in environment { setenv(name, value, 1) }
        ps2SpeedupsAtLaunch = environment[ps2SpeedupsVariable] != nil
    }

    /// The value for one PS2 game: "all" from Labs, or "off" when the game's own setting turns the speed-ups off (the
    /// core lets the variable override its per-game option). Nil when Labs didn't set the variable at launch.
    static func ps2SpeedupsValue(perGame: String?, appliedAtLaunch: Bool = ps2SpeedupsAtLaunch) -> String? {
        guard appliedAtLaunch else { return nil }
        return perGame == "Disabled" ? "off" : "all"
    }
}
