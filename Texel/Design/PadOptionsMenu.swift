import SwiftUI

/// One thing an item in the library offers when it is held: with a finger (the system's context menu, through
/// `PadOptionMenuItems`) or with the controller's confirm button (`PadOptionsMenu`). Both are drawn from the same list,
/// so the two can't drift apart.
struct PadOption {
    /// An English key, localized when shown; with `verbatim`, a name shown as it is (a console's name).
    var title: String
    var verbatim = false
    var systemImage: String?
    var destructive = false
    /// The choice in force in a list of choices (the game's console in "Change system"): marked, and where the
    /// controller starts in that list.
    var current = false
    /// A question the controller menu asks before it runs the option (the system's context menu doesn't ask).
    var confirmation: String?
    /// A second level: choosing the option shows these instead of running `action`.
    var children: [PadOption] = []
    var action: () -> Void = {}

    var shownTitle: String { verbatim ? title : title.localized }
}

/// The options of one item, as the controller shows them: a card over the screen with a list. The d-pad moves, the
/// confirm button chooses, B goes back a level or closes. A system context menu can't be opened or driven by a
/// controller, so holding the confirm button shows this instead.
struct PadOptionsMenu: Identifiable {
    let id = UUID()
    /// Shown as it is: the game's name.
    var title: String
    var options: [PadOption]
}

/// Where the controller is in a `PadOptionsMenu`, kept apart from the view so its moves can be tested.
struct PadOptionsNavigator {
    struct Level {
        var title: String
        var options: [PadOption]
        var focus = 0
        /// A "Cancel / Delete" question: its first row goes back.
        var asks = false
    }

    enum Effect: Equatable {
        case none
        /// The menu is done and nothing runs.
        case close
        /// The menu is done and the chosen option runs.
        case run
    }

    private(set) var levels: [Level]
    /// The option to run after `.run`.
    private(set) var chosen: PadOption?

    init(_ menu: PadOptionsMenu) {
        levels = [Level(title: menu.title, options: menu.options)]
    }

    var level: Level { levels[levels.count - 1] }
    var depth: Int { levels.count - 1 }

    mutating func handle(_ command: PadCommand) -> Effect {
        let last = level.options.count - 1
        switch command {
        case .up: levels[depth].focus = max(level.focus - 1, 0)
        case .down: levels[depth].focus = min(level.focus + 1, last)
        case .confirm: return choose(level.focus)
        case .right:
            if level.options.indices.contains(level.focus), !level.options[level.focus].children.isEmpty {
                return choose(level.focus)
            }
        case .back, .left:
            if depth > 0 { levels.removeLast() } else if command == .back { return .close }
        default: break
        }
        return .none
    }

    /// Chooses the row at `index`, as the confirm button or a tap does.
    mutating func choose(_ index: Int) -> Effect {
        guard level.options.indices.contains(index) else { return .none }
        levels[depth].focus = index
        let option = level.options[index]
        if level.asks, index == 0 {
            levels.removeLast()
            return .none
        }
        if !option.children.isEmpty {
            levels.append(Level(title: option.shownTitle, options: option.children,
                                focus: option.children.firstIndex(where: \.current) ?? 0))
            return .none
        }
        if let question = option.confirmation, !level.asks {
            // Cancel has the focus first, as in a confirmation.
            var sure = option
            sure.confirmation = nil
            levels.append(Level(title: question.localized, options: [PadOption(title: "Cancel"), sure], asks: true))
            return .none
        }
        chosen = option
        return .run
    }
}

extension View {
    /// Shows `menu` as a controller-driven list of options over this view while it is set.
    func padOptions(_ menu: Binding<PadOptionsMenu?>) -> some View {
        modifier(PadOptionsHost(menu: menu))
    }
}

private struct PadOptionsHost: ViewModifier {
    @Binding var menu: PadOptionsMenu?

    func body(content: Content) -> some View {
        content.overlay {
            if let current = menu {
                PadOptionsCard(menu: current) { menu = nil }
                    .id(current.id)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: menu?.id)
    }
}

private struct PadOptionsCard: View {
    let close: () -> Void
    @State private var nav: PadOptionsNavigator
    private static let handlerID = "pad-options"

    init(menu: PadOptionsMenu, close: @escaping () -> Void) {
        self.close = close
        _nav = State(initialValue: PadOptionsNavigator(menu))
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture(perform: close)
            VStack(spacing: 14) {
                Text(verbatim: nav.level.title)
                    .font(Theme.display(19))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                // A short list is as tall as its rows; a long one (the consoles) scrolls and follows the controller.
                ViewThatFits(in: .vertical) {
                    rows
                    ScrollViewReader { proxy in
                        ScrollView { rows.padding(.vertical, 6) }
                            .scrollIndicators(.hidden)
                            .onChange(of: nav.level.focus) { _, focus in
                                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(focus, anchor: .center) }
                            }
                            // A list can open on a row further down (the game's own console).
                            .onAppear { proxy.scrollTo(nav.level.focus, anchor: .center) }
                    }
                    .id(nav.depth)
                }
                PadHintBar(hints: [("A", "Select"), ("B", nav.depth > 0 ? "Back" : "Close")])
            }
            .foregroundStyle(.white)
            .padding(22)
            .frame(maxWidth: 400)
            .glassCard(cornerRadius: 26)
            .padding(24)
            .accessibilityAddTraits(.isModal)
        }
        .onAppear { TexelObjects.shared?.pad.push(Self.handlerID, capturesMenu: true) { finish(nav.handle($0)) } }
        .onDisappear { TexelObjects.shared?.pad.pop(Self.handlerID) }
    }

    private var rows: some View {
        VStack(spacing: 8) {
            ForEach(Array(nav.level.options.enumerated()), id: \.offset) { index, option in
                Button { finish(nav.choose(index)) } label: {
                    HStack(spacing: 12) {
                        if let image = option.systemImage {
                            Image(systemName: image).font(.body.weight(.semibold)).frame(width: 24)
                        }
                        Text(verbatim: option.shownTitle)
                            .font(Theme.display(16, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Spacer(minLength: 8)
                        if !option.children.isEmpty {
                            Image(systemName: "chevron.forward").font(.footnote.weight(.bold)).opacity(0.6)
                        } else if option.current {
                            Image(systemName: "checkmark").font(.footnote.weight(.bold))
                        }
                    }
                    .foregroundStyle(option.destructive ? Color.red : .white)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .focusRing(index == nav.level.focus, cornerRadius: 15, lift: 1.02)
                }
                .buttonStyle(.plain)
                .id(index)
                .accessibilityIdentifier("padOptions.\(index)")
                .accessibilityAddTraits(option.current ? .isSelected : [])
            }
        }
        .padding(.horizontal, 6)
    }

    private func finish(_ effect: PadOptionsNavigator.Effect) {
        switch effect {
        case .none: break
        case .close: close()
        case .run:
            let action = nav.chosen?.action
            close()
            action?()
        }
    }
}

/// The same options as the content of a system context menu, for a finger held on the item.
struct PadOptionMenuItems: View {
    let options: [PadOption]

    var body: some View {
        ForEach(Array(options.enumerated()), id: \.offset) { _, option in
            if option.children.isEmpty {
                Button(role: option.destructive ? .destructive : nil, action: option.action) { label(option) }
            } else {
                Menu { PadOptionMenuItems(options: option.children) } label: { label(option) }
            }
        }
    }

    @ViewBuilder
    private func label(_ option: PadOption) -> some View {
        if let image = option.systemImage ?? (option.current ? "checkmark" : nil) {
            Label { Text(verbatim: option.shownTitle) } icon: { Image(systemName: image) }
        } else {
            Text(verbatim: option.shownTitle)
        }
    }
}
