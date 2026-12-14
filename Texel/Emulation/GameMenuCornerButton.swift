import SwiftUI

/// The round menu button in the top corner of every player (libretro consoles, Switch, Wii U, web PS2). With a controller
/// it follows Settings › Controller › On-screen menu button: shown, hidden, or tap to reveal (an invisible corner that shows
/// the button for a few seconds; a second tap opens the menu).
struct GameMenuCornerButton: View {
    let mode: OnScreenButtonMode
    let action: () -> Void

    /// The first time tap to reveal is in use, a short note points at the corner.
    @AppStorage("controller.revealHintShown") private var hintShown = false
    @State private var reveal = MenuRevealState()
    @State private var revealed = false
    @State private var showsHint = false
    @State private var hideTask: Task<Void, Never>?

    /// The invisible area a tap reveals the button from: about 80 points square around it.
    static let revealArea: CGFloat = 80

    var body: some View {
        switch mode {
        case .show:
            button.accessibilityLabel("Game menu").accessibilityIdentifier("game.menu").accessibilityAction { pressed() }
        case .hide:
            EmptyView()
        case .tapToReveal:
            // An invisible corner about 80 points square takes the taps; only the picture of the button fades in. The
            // negative padding keeps the layout at the button's own size.
            Color.clear
                .frame(width: Self.revealArea, height: Self.revealArea)
                .contentShape(Rectangle())
                .overlay {
                    icon.opacity(revealed ? 0.6 : 0).animation(.easeInOut(duration: 0.25), value: revealed)
                        .allowsHitTesting(false)
                }
                .onTapGesture(perform: pressed)
                .padding(-(Self.revealArea - 40) / 2)
                .accessibilityElement()
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(revealed ? "Game menu".localized : "Show the game menu button".localized)
                .accessibilityIdentifier("game.menuReveal")
                .accessibilityAction { pressed() }
                .overlay(alignment: .topTrailing) {
                    if showsHint {
                        Text("Tap here for the menu")
                            .font(Theme.display(13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12).frame(height: 32)
                            .background(.black.opacity(0.7), in: Capsule())
                            .fixedSize()
                            .offset(y: 46)
                            .transition(.opacity)
                            .allowsHitTesting(false)
                    }
                }
                .onAppear(perform: showHintOnce)
                .onDisappear { hideTask?.cancel() }
        }
    }

    private var icon: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 15, weight: .bold))
            .frame(width: 40, height: 40)
            .background(.black.opacity(0.45), in: Circle())
    }

    /// A tap target, not a `Button`: on an iPad (iPadOS 27.3, iPad Pro, an MCON controller, 9 Dec 2026) the controller's
    /// south button still pressed a `Button` marked unfocusable, so A or ✕ opened the menu at random during play
    /// (u/voeten on Reddit, iPad mini 7). A gesture has no primary action for the controller to trigger.
    private var button: some View {
        icon
            .contentShape(Circle())
            .onTapGesture(perform: pressed)
            .touchOnlyTapTarget()
    }

    private func pressed() {
        guard mode == .tapToReveal else { return action() }
        let now = ProcessInfo.processInfo.systemUptime
        if reveal.tap(at: now) {
            revealed = false
            hideTask?.cancel()
            action()
            return
        }
        withAnimation { showsHint = false }
        revealed = true
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(MenuRevealState.visibleFor))
            guard !Task.isCancelled else { return }
            if reveal.expire(at: ProcessInfo.processInfo.systemUptime) { revealed = false }
        }
    }

    private func showHintOnce() {
        guard !hintShown else { return }
        hintShown = true
        withAnimation { showsHint = true }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            withAnimation { showsHint = false }
        }
    }
}

/// The round rewind button beside it, with a controller connected on consoles that rewind.
struct GameRewindCornerButton: View {
    let action: () -> Void

    var body: some View {
        // A tap target, not a `Button`, for the same reason as the menu button above: for a player without Pro, a
        // controller press on it opened the game menu and the subscription screen.
        Image(systemName: "backward.fill")
            .font(.system(size: 14, weight: .bold))
            .frame(width: 44, height: 44)
            .background(.black.opacity(0.45), in: Circle())
            .contentShape(Circle())
            .onTapGesture(perform: action)
            .touchOnlyTapTarget()
            .accessibilityLabel("Open rewind")
            .accessibilityAction { action() }
    }
}
