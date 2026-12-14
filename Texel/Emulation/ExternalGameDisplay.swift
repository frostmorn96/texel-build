import SwiftUI
import UIKit

/// UIKit supplies the same noninteractive scene for wired TVs and AirPlay Screen Mirroring.
@Observable
final class ExternalGameDisplay {
    static let shared = ExternalGameDisplay()
    weak var session: EmulatorSession?
    weak var wiiU: WiiUSession?
    weak var webPS2: PS2WebSession?
    weak var switchGame: SwitchSession?
    private var receivers: [UUID] = []
    var connected: Bool {
        #if DEBUG
        if ScreenshotMode.pretendsTV { return true }
        #endif
        return !receivers.isEmpty
    }

    func splitsDSScreens(for game: EmulatorSession) -> Bool {
        game.input.system == .nds && game.dsTopScreenOnTV && session === game && connected
    }

    func didConnect(_ id: UUID) {
        guard !receivers.contains(id) else { return }
        receivers.append(id)
    }

    func didDisconnect(_ id: UUID) {
        receivers.removeAll { $0 == id }
    }

    func presents(on id: UUID) -> Bool { receivers.first == id }

    /// What a TV receiver shows.
    enum Content {
        /// Another receiver has the picture.
        case blank
        case game(EmulatorSession)
        case wiiU(WiiUSession)
        case webPS2(PS2WebSession)
        case nintendoSwitch(SwitchSession)
        /// No game is open.
        case waiting
    }

    func content(on id: UUID) -> Content {
        guard presents(on: id) else { return .blank }
        if let session { return .game(session) }
        if let wiiU { return .wiiU(wiiU) }
        if let webPS2 { return .webPS2(webPS2) }
        if let switchGame { return .nintendoSwitch(switchGame) }
        return .waiting
    }
}

final class ExternalGameSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let receiverID = UUID()

    func scene(_ scene: UIScene, willConnectTo connection: UISceneSession, options: UIScene.ConnectionOptions) {
        guard connection.role == .windowExternalDisplayNonInteractive, let screen = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: screen)
        window.rootViewController = UIHostingController(rootView: TVGameView(receiverID: receiverID))
        window.backgroundColor = .black
        window.isHidden = false
        self.window = window
        NSLog("Texel TV: scene connected %@ on %@", receiverID.uuidString, String(describing: screen.screen.bounds))
        ExternalGameDisplay.shared.didConnect(receiverID)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        NSLog("Texel TV: scene disconnected %@", receiverID.uuidString)
        ExternalGameDisplay.shared.didDisconnect(receiverID)
        window = nil
    }
}

extension View {
    /// iOS 27 starts the noninteractive scene only after the foreground player registers an accessory.
    @ViewBuilder func gameExternalDisplay() -> some View {
        if #available(iOS 27.0, *) {
            sceneAccessory {
                ExternalNonInteractiveAccessory { ExternalGameAccessoryView() }
            }
        } else {
            self
        }
    }
}

private struct ExternalGameAccessoryView: View {
    @State private var receiverID = UUID()

    var body: some View {
        TVGameView(receiverID: receiverID)
            .onAppear {
                NSLog("Texel TV: accessory appeared %@", receiverID.uuidString)
                ExternalGameDisplay.shared.didConnect(receiverID)
            }
            .onDisappear {
                NSLog("Texel TV: accessory disappeared %@", receiverID.uuidString)
                ExternalGameDisplay.shared.didDisconnect(receiverID)
            }
    }
}

private struct TVGameView: View {
    let receiverID: UUID
    var body: some View {
        ZStack {
            Color.black
            switch ExternalGameDisplay.shared.content(on: receiverID) {
            case .blank:
                Color.black
            case .game(let session):
                if ExternalGameDisplay.shared.splitsDSScreens(for: session) {
                    DSSingleScreen(session: session, panel: .topOnTV)
                } else {
                    GameScreenView(session: session, external: true, acceptsTouch: false)
                        .aspectRatio(session.frameSize, contentMode: .fit)
                }
            case .wiiU(let wiiU):
                WiiUScreenView(session: wiiU, external: true).aspectRatio(16/9, contentMode: .fit)
            case .webPS2(let web):
                PS2WebScreen(external: true, session: web).aspectRatio(web.displayAspect, contentMode: .fit)
            case .nintendoSwitch(let game):
                // 16:9 and centred, as in the player; the TV takes no touches.
                SwitchScreenView(session: game, external: true).aspectRatio(16.0 / 9, contentMode: .fit)
            case .waiting:
                Text("Open a game in Texel").font(.title2).foregroundStyle(.white)
            }
        }
        .ignoresSafeArea()
    }
}

/// A single core-owned drawing surface follows the active presentation window, including while paused.
struct GameDisplaySurface: UIViewRepresentable {
    let surface: UIView?

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ container: UIView, context: Context) {
        if let surface { Self.mount(surface, in: container) }
    }

    static func mount(_ surface: UIView, in container: UIView) {
        guard surface.superview !== container else { return }
        surface.frame = container.bounds
        surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(surface)
        surface.setNeedsLayout()
    }
}
