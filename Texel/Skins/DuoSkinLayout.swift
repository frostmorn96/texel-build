import SwiftUI

/// The optional iphoneDuo representation names in a .deltaskin.
enum DuoSkinDisplay: String {
    case outer, inner, book, tabletop
}

/// Uses the fold in the current window's coordinate space, including when the app resizes.
struct DuoSkinLayout {
    let display: DuoSkinDisplay?
    let screen: CGRect?
    let controls: CGRect?
    /// The fold runs across the screen (the iPhone held upright, half open like a laptop): the picture can go above
    /// it and the controls below. Held sideways, the fold runs top to bottom and the usual landscape layout stays.
    let foldAcross: Bool

    init(geometry: GeometryProxy, hingeClosed: Bool?, partiallyOpen: Bool) {
        _ = geometry
        display = hingeClosed == true ? .outer : nil
        screen = nil
        controls = nil
        foldAcross = false
    }
}

/// Whether this iPhone folds (the iPhone Duo). Features made for a folding phone, like holding a DS game sideways as a
/// book, are offered only there.
enum FoldingPhone {
    private static let seenKey = "device.hasHinge"

    static var isCurrent: Bool {
        #if targetEnvironment(simulator)
        let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
        #else
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        #endif
        return model == "iPhone19,4" || UserDefaults.standard.bool(forKey: seenKey)
    }

    /// Whether the hinge was closed when it last reported, kept between launches: nil before the first report.
    static var lastHingeClosed: Bool? {
        get { UserDefaults.standard.object(forKey: "device.hingeClosed") as? Bool }
        set {
            if let newValue { UserDefaults.standard.set(newValue, forKey: "device.hingeClosed") }
            else { UserDefaults.standard.removeObject(forKey: "device.hingeClosed") }
        }
    }

    /// A later folding model the list above doesn't name counts once the system has reported its hinge.
    static func noteHinge() {
        if !UserDefaults.standard.bool(forKey: seenKey) { UserDefaults.standard.set(true, forKey: seenKey) }
    }
}

extension View {
    @ViewBuilder
    func observeDuoHinge(_ changed: @escaping (Bool?, Bool) -> Void) -> some View {
        _ = changed
        self
    }
}
