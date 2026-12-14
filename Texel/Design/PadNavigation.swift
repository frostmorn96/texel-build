import SwiftUI

/// A yes/no question a game controller can answer. The system's confirmation dialogs can't be driven by a controller, so
/// a screen shows this one instead when the action was chosen with the controller (touch keeps the system dialog).
/// Cancel has the focus first; the d-pad moves between the two buttons, A presses the focused one and B cancels.
struct PadConfirmation: Identifiable {
    let id = UUID()
    /// English keys, localized when shown.
    var title: String
    var message: String?
    var confirmTitle: String
    var destructive = false
    var action: () -> Void
}

extension View {
    /// Shows `item` as a controller-driven confirmation over this view while it is set.
    func padConfirmation(_ item: Binding<PadConfirmation?>) -> some View {
        modifier(PadConfirmationHost(item: item))
    }
}

private struct PadConfirmationHost: ViewModifier {
    @Binding var item: PadConfirmation?

    func body(content: Content) -> some View {
        content.overlay {
            if let current = item {
                PadConfirmationCard(item: current) { item = nil }
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: item?.id)
    }
}

private struct PadConfirmationCard: View {
    let item: PadConfirmation
    let close: () -> Void
    @State private var confirmFocused = false
    private static let handlerID = "pad-confirmation"

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture(perform: close)
            VStack(spacing: 12) {
                Text(item.title.localized)
                    .font(Theme.display(19))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if let message = item.message {
                    Text(message.localized)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 12) {
                    choice("Cancel", focused: !confirmFocused, destructive: false, action: close)
                        .accessibilityIdentifier("padConfirm.cancel")
                    choice(item.confirmTitle, focused: confirmFocused, destructive: item.destructive) { confirm() }
                        .accessibilityIdentifier("padConfirm.confirm")
                }
                .padding(.top, 6)
                PadHintBar(hints: [("A", "Select"), ("B", "Cancel")])
            }
            .foregroundStyle(.white)
            .padding(22)
            .frame(maxWidth: 400)
            .glassCard(cornerRadius: 26)
            .padding(24)
        }
        .onAppear { TexelObjects.shared?.pad.push(Self.handlerID, capturesMenu: true, handle) }
        .onDisappear { TexelObjects.shared?.pad.pop(Self.handlerID) }
    }

    private func choice(_ title: String, focused: Bool, destructive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title.localized)
                .font(Theme.display(16, weight: .semibold))
                .foregroundStyle(destructive ? Color.red : .white)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .focusRing(focused, cornerRadius: 15, lift: 1.04)
        }
        .buttonStyle(.plain)
    }

    private func confirm() {
        close()
        item.action()
    }

    private func handle(_ command: PadCommand) {
        switch command {
        case .left, .up: confirmFocused = false
        case .right, .down: confirmFocused = true
        case .confirm: if confirmFocused { confirm() } else { close() }
        case .back: close()
        default: break
        }
    }
}

/// The controller legend at the bottom of a screen: each button's glyph in a capsule and what it does there.
struct PadHintBar: View {
    /// (glyph, English label). Labels are localized when shown; glyphs are not.
    let hints: [(String, String)]

    var body: some View {
        HStack(spacing: 14) {
            ForEach(Array(hints.enumerated()), id: \.offset) { _, hint in
                HStack(spacing: 6) {
                    Text(verbatim: hint.0)
                        .font(Theme.mono(11, weight: .bold))
                        .padding(.horizontal, 7).frame(minWidth: 24, minHeight: 24)
                        .background(.white.opacity(0.18), in: Capsule())
                    Text(hint.1.localized).font(.caption.weight(.semibold)).lineLimit(1)
                }
            }
        }
        .foregroundStyle(.white)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
    }
}
