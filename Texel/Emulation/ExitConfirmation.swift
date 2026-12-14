import SwiftUI

/// Asks before leaving a game when Exit was chosen with a game controller, so a single stray press can't end the session.
/// "Keep playing" is selected first: left and right move between the two choices, A takes the selected one, B keeps
/// playing. A finger tap on Exit game still leaves at once; touch is deliberate.
@MainActor @Observable
final class ExitConfirmation {
    private(set) var isShown = false
    /// Games with save states also offer Save and exit, between Keep playing and Exit.
    private(set) var offersSave = false
    /// 0 Keep playing, 1 Save and exit, 2 Exit.
    private(set) var selection = 0
    /// The player chose Save and exit (read after `handle` returns true).
    private(set) var saveChosen = false

    var exitSelected: Bool { selection == 2 }

    func ask(offersSave: Bool = false) {
        self.offersSave = offersSave
        selection = 0
        saveChosen = false
        withAnimation(.snappy(duration: 0.2)) { isShown = true }
    }

    func dismiss() {
        withAnimation(.snappy(duration: 0.2)) { isShown = false }
    }

    private var choices: [Int] { offersSave ? [0, 1, 2] : [0, 2] }

    private func step(_ delta: Int) {
        let index = choices.firstIndex(of: selection) ?? 0
        selection = choices[min(max(index + delta, 0), choices.count - 1)]
    }

    /// Handles a controller command while the question is shown. Returns true when the player chose to exit; then
    /// `saveChosen` says whether to save first.
    func handle(_ command: PadCommand) -> Bool {
        switch command {
        case .left, .up: step(-1)
        case .right, .down: step(1)
        case .confirm:
            guard selection != 0 else { dismiss(); return false }
            saveChosen = selection == 1
            isShown = false
            return true
        case .back, .menu: dismiss()
        default: break
        }
        return false
    }
}

/// The question itself, drawn over the pause card in Texel's style.
struct ExitConfirmationCard: View {
    let confirmation: ExitConfirmation
    let gameTitle: String
    let exit: () -> Void
    /// Saves the game, then leaves. Nil where the game has no save states.
    var saveAndExit: (() -> Void)? = nil

    var body: some View {
        if confirmation.isShown {
            ZStack {
                Color.black.opacity(0.45).ignoresSafeArea()
                    .onTapGesture { confirmation.dismiss() }
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(Theme.rose)
                        Text("Exit game?").font(.system(.title3, design: .rounded, weight: .bold))
                    }
                    Text(String(format: "%@ closes. Progress since your last save will be lost.".localized, gameTitle))
                        .font(.subheadline).foregroundStyle(.white.opacity(0.75))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        let selection = confirmation.selection
                        choice("Keep playing", glyph: selection == 0 ? "A" : "B", selected: selection == 0,
                               destructive: false, id: "exit.cancel") { confirmation.dismiss() }
                        if confirmation.offersSave, let saveAndExit {
                            choice("Save and exit", glyph: selection == 1 ? "A" : nil, selected: selection == 1,
                                   destructive: false, id: "exit.save") { confirmation.dismiss(); saveAndExit() }
                        }
                        choice("Exit", glyph: selection == 2 ? "A" : nil, selected: selection == 2,
                               destructive: true, id: "exit.confirm") { confirmation.dismiss(); exit() }
                    }
                }
                .foregroundStyle(.white)
                .padding(18)
                .frame(maxWidth: confirmation.offersSave && saveAndExit != nil ? 460 : 360)
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(red: 0.09, green: 0.09, blue: 0.14)))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.1)))
                .shadow(color: .black.opacity(0.5), radius: 30, y: 10)
                .padding(24)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("exit.confirmation")
            }
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }
    }

    private func choice(_ title: String, glyph: String?, selected: Bool, destructive: Bool, id: String,
                        action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let tint = destructive ? Theme.rose : Theme.v
        return Button(action: action) {
            HStack(spacing: 6) {
                if let glyph {
                    Text(glyph).font(.system(size: 11, weight: .bold, design: .rounded))
                        .frame(width: 20, height: 20).background(.white.opacity(0.14), in: Circle())
                }
                Text(title.localized).font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(selected ? .white : .white.opacity(0.75))
            .background(shape.fill(selected ? tint.opacity(destructive ? 0.35 : 0.25) : .white.opacity(0.06)))
            .overlay(shape.strokeBorder(selected ? tint : .white.opacity(0.1), lineWidth: selected ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
