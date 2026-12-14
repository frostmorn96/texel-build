import CoreGraphics
import Foundation

/// How the game picture uses the device's own screen while a controller is connected and the touch controls are hidden
/// (a player's request on Reddit, Dec 2026: GBA on the folded iPhone Duo with a controller, the front screen filled the
/// way it is with the touch skin). Settings › With a controller sets it for every game; each game can choose its own.
/// A TV connected for the game keeps its own picture.
enum ControllerPicture: String, Codable, CaseIterable, Identifiable {
    /// The whole picture at its shape, centred (the behaviour before this setting).
    case fit
    /// Zoomed until the screen is covered, keeping the shape; the edges are cropped.
    case fill
    /// The screen exactly, changing the picture's shape.
    case stretch
    /// The touch layout or console skin, as without a controller; its buttons still work.
    case skin

    var id: Self { self }

    static let preferenceKey = "controllerPicture"

    /// The choice in Settings; Fit when none was made.
    static func global(_ defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .fit
    }

    var title: String {
        switch self {
        case .fit: "Fit"
        case .fill: "Fill"
        case .stretch: "Stretch"
        case .skin: "Keep the skin"
        }
    }

    var summary: String {
        switch self {
        case .fit: "The whole picture at its shape, centred."
        case .fill: "Zooms until the screen is filled. The edges are cropped."
        case .stretch: "Fills the screen exactly. The picture changes shape."
        case .skin: "Shows the touch controls or console skin, as without a controller. Touches still work."
        }
    }

    static let footer = "Used when a controller is connected and the touch controls are hidden."
    static let touchScreenFooter = "DS and 3DS always show both screens whole. On Vita and the Wii U GamePad screen, Fill shows the whole picture so all of the touch screen can be reached."

    // MARK: With touch controls

    /// The same choice while the touch controls show (a player's request on Reddit, 8 Dec 2026: Stretch without their
    /// Backbone, with the on-screen controls). Its own setting, so a Stretch chosen for a controller doesn't change touch
    /// play. Settings › With touch controls sets it for every game; each game can choose its own.
    static let touchPreferenceKey = "touchPicture"

    /// The choices with the touch controls: they always show, so Keep the skin has no meaning there.
    static let touchCases: [Self] = [.fit, .fill, .stretch]

    /// The choice in Settings for the touch controls; Fit when none was made.
    static func globalTouch(_ defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: touchPreferenceKey).flatMap(Self.init(rawValue:)).flatMap { touchCases.contains($0) ? $0 : nil } ?? .fit
    }

    static let touchFooter = "With touch controls: Fill and Stretch use the whole screen of a console skin, or the whole space the full-screen controls leave for the picture."

    /// What the picture does with the touch controls on this console. As with a controller, two-screen consoles keep both
    /// screens whole, and a touch-screen picture doesn't crop. The Wii U keeps Fit: its skins lay out the GamePad screen
    /// beside the TV picture.
    func resolvedForTouch(_ system: GameSystem, touchScreenPicture: Bool = false) -> Self {
        guard self != .skin, system != .wiiu else { return .fit }
        return resolved(for: system, touchScreenPicture: touchScreenPicture)
    }

    /// Consoles where the choice for touch controls can change the picture (the others always show it whole: see
    /// `resolvedForTouch`).
    static func touchChoicesApply(to system: GameSystem) -> Bool { ![.nds, .n3ds, .wiiu].contains(system) }

    /// Consoles whose picture `touchScreenFooter` is about.
    static func mentionsTouchScreens(_ system: GameSystem) -> Bool { [.nds, .n3ds, .vita, .wiiu].contains(system) }

    /// The touch controls show when no controller is connected, when a touch player shares the game, or with Keep the
    /// skin.
    static func showsTouchControls(controllerConnected: Bool, touchPlayerOne: Bool = false, secondarySeat: Bool = false,
                                   mode: Self) -> Bool {
        touchPlayerOne || !controllerConnected || secondarySeat || mode == .skin
    }

    /// What the picture does on this console. Two-screen consoles keep both screens whole (Fill would crop the touch screen,
    /// and Stretch would change the screens' layout under the player's fingers); a picture that is itself a touch screen
    /// (Vita, the Wii U GamePad) doesn't crop either, though it may stretch.
    func resolved(for system: GameSystem, touchScreenPicture: Bool = false) -> Self {
        if system == .nds || system == .n3ds, self == .fill || self == .stretch { return .fit }
        if self == .fill, touchScreenPicture || system == .vita { return .fit }
        return self
    }

    /// Where a picture of `aspect` (width over height) sits on a screen of `screen` size, in the screen's coordinates.
    /// Fit lies inside the screen, Fill covers it (centred, so the crop is even on both sides), Stretch equals it. Keep the
    /// skin isn't drawn by this; it answers as Fit.
    static func pictureRect(aspect: CGFloat, in screen: CGSize, mode: Self) -> CGRect {
        let full = CGRect(origin: .zero, size: screen)
        guard aspect.isFinite, aspect > 0, screen.width > 0, screen.height > 0 else { return full }
        let size: CGSize
        switch mode {
        case .stretch:
            return full
        case .fill:
            size = screen.width / screen.height > aspect
                ? CGSize(width: screen.width, height: screen.width / aspect)
                : CGSize(width: screen.height * aspect, height: screen.height)
        case .fit, .skin:
            size = screen.width / screen.height > aspect
                ? CGSize(width: screen.height * aspect, height: screen.height)
                : CGSize(width: screen.width, height: screen.width / aspect)
        }
        return CGRect(x: (screen.width - size.width) / 2, y: (screen.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// Fit with the touch controls hidden: the largest picture the whole screen holds, centred on the whole screen, not
    /// on the safe area. The folded iPhone Duo's cover screen keeps a wide safe-area inset down the camera's side, and
    /// centring the picture on the safe area left it off-centre and smaller than the screen allowed (owner's report,
    /// Dec 2026). Only a cutout (`cutouts`: a camera and its housing, the Dynamic Island) holds the picture back, and only
    /// when the picture would cover it: then it shrinks about the screen's centre just enough to clear it, by up to 15%
    /// (`centredShrinkLimit`). Past that, it keeps 85% of its size and moves off-centre only as far as it must.
    static func centredFitRect(aspect: CGFloat, in screen: CGSize, avoiding cutouts: [CGRect] = []) -> CGRect {
        let fit = pictureRect(aspect: aspect, in: screen, mode: .fit)
        guard aspect.isFinite, aspect > 0, fit.width > 0, fit.height > 0 else { return fit }
        let bounds = CGRect(origin: .zero, size: screen)
        let cuts = cutouts.map { $0.intersection(bounds) }.filter { !$0.isNull && $0.width > 0.5 && $0.height > 0.5 }
        func overlaps(_ rect: CGRect, _ cut: CGRect) -> Bool {
            let overlap = rect.intersection(cut)
            return !overlap.isNull && overlap.width > 0.5 && overlap.height > 0.5
        }
        guard cuts.contains(where: { overlaps(fit, $0) }) else { return fit }

        // Centred: the scale about the centre at which the picture's edge meets each cutout it covers, sideways or up
        // and down.
        var scale: CGFloat = 1
        for cut in cuts where overlaps(fit, cut) {
            let gapX = cut.minX >= fit.midX ? cut.minX - fit.midX : (cut.maxX <= fit.midX ? fit.midX - cut.maxX : 0)
            let gapY = cut.minY >= fit.midY ? cut.minY - fit.midY : (cut.maxY <= fit.midY ? fit.midY - cut.maxY : 0)
            scale = min(scale, max(gapX / (fit.width / 2), gapY / (fit.height / 2)))
        }
        let centred = CGRect(x: fit.midX - fit.width * scale / 2, y: fit.midY - fit.height * scale / 2,
                             width: fit.width * scale, height: fit.height * scale)
        if scale >= centredShrinkLimit { return centred }

        // Shrinking that far isn't worth staying centred: the picture keeps `centredShrinkLimit` of its size and moves
        // off-centre, up or down or sideways, only as far as it must to clear the cutouts. If no such move clears them,
        // it shrinks further, as little as it can.
        func moved(_ scale: CGFloat) -> CGRect? {
            let size = CGSize(width: fit.width * scale, height: fit.height * scale)
            var best: (rect: CGRect, distance: CGFloat)?
            for vertical in [true, false] {
                let length = vertical ? size.height : size.width
                // The band the picture can slide along, and the stretches of it no cutout in that band blocks.
                let band = vertical ? CGRect(x: fit.midX - size.width / 2, y: 0, width: size.width, height: screen.height)
                    : CGRect(x: 0, y: fit.midY - size.height / 2, width: screen.width, height: size.height)
                var free: [ClosedRange<CGFloat>] = [0...(vertical ? screen.height : screen.width)]
                for cut in cuts where overlaps(band, cut) {
                    let blocked = vertical ? cut.minY...cut.maxY : cut.minX...cut.maxX
                    free = free.flatMap { range -> [ClosedRange<CGFloat>] in
                        guard blocked.overlaps(range) else { return [range] }
                        return [range.lowerBound...max(range.lowerBound, blocked.lowerBound),
                                min(range.upperBound, blocked.upperBound)...range.upperBound]
                    }
                }
                let centre = (vertical ? fit.midY : fit.midX) - length / 2
                for range in free where range.upperBound - range.lowerBound >= length - 0.01 {
                    let start = min(max(centre, range.lowerBound), range.upperBound - length)
                    let distance = abs(start - centre)
                    if best == nil || distance < best!.distance {
                        let rect = vertical ? CGRect(x: band.minX, y: start, width: size.width, height: size.height)
                            : CGRect(x: start, y: band.minY, width: size.width, height: size.height)
                        best = (rect, distance)
                    }
                }
            }
            return best?.rect
        }
        if let rect = moved(centredShrinkLimit) { return rect }
        // A smaller picture is blocked by fewer cutouts, so the largest size that can move clear is found by halving.
        var low = scale, high = centredShrinkLimit
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if moved(middle) != nil { low = middle } else { high = middle }
        }
        return low > scale + 0.001 ? moved(low) ?? centred : centred
    }

    /// How much of its full-screen size Fit may lose to stay centred beside a cutout (see `centredFitRect`).
    static let centredShrinkLimit: CGFloat = 0.85
}

extension GamePreferences {
    /// This game's choice for play with a controller, or Settings' when it has none.
    func controllerPicture(global: ControllerPicture = .global()) -> ControllerPicture { controllerPicture ?? global }

    /// This game's choice for play with the touch controls, or Settings' when it has none.
    func touchPicture(global: ControllerPicture = .globalTouch()) -> ControllerPicture { touchPicture ?? global }
}
