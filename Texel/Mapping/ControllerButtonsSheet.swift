import SwiftUI

/// Pause menu › Controller buttons: the mapping for the running game, changed without leaving it (the owner, Dec 2026:
/// "while playing there is no way to edit what the controller buttons do"). The player picks the profile this game uses,
/// remaps a console button by pressing the controller button that should press it, and chooses what opens the game menu.
/// Works with the controller alone (d-pad, A, B) and by touch. The player applies the result when the sheet closes.
struct ControllerButtonsSheet: View {
    let game: Game

    @Environment(MappingStore.self) private var mappings
    @Environment(ProStore.self) private var pro
    @Environment(ControllerManager.self) private var pad
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MenuTrigger.preferenceKey) private var globalTrigger = MenuTrigger.menuButton
    @State private var focus = Row.profile
    @State private var picker: Row?
    @State private var optionFocus = ""
    /// The console button waiting for a controller button press.
    @State private var capturing: RetroPad?
    @State private var captureTimeout: Task<Void, Never>?
    @State private var paywallFeature: ProFeature?

    enum Row: Hashable, Identifiable {
        case profile, menuTrigger, button(RetroPad), reset
        var id: String {
            switch self {
            case .profile: "profile"
            case .menuTrigger: "menuTrigger"
            case .button(let button): "button.\(button.rawValue)"
            case .reset: "reset"
            }
        }
    }

    private struct Choice: Identifiable {
        let id: String
        let title: String
        var detail: String?
        var pro = false
    }

    private var system: GameSystem { game.system }
    private var active: MappingProfile? { mappings.active(for: game, isPro: pro.isPro) }
    private var rows: [Row] { [.profile, .menuTrigger] + system.padButtons.map { .button($0.button) } + (active == nil ? [] : [.reset]) }
    private var trigger: MenuTrigger { active?.menuTrigger(global: globalTrigger) ?? globalTrigger }

    private var needsProForNewProfile: Bool {
        !pro.isPro && mappings.profiles(for: system).count >= MappingStore.freeProfilesPerSystem
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                List {
                    Section {
                        choiceRow(.profile, "Profile")
                        choiceRow(.menuTrigger, "Open the game menu with")
                    } footer: {
                        Text(verbatim: trigger.summary.localized + " " + (active == nil
                            ? "Saved for every game, as in Settings."
                            : String(format: "Saved in the profile %@.".localized, active!.name)))
                    }
                    Section {
                        ForEach(system.padButtons, id: \.button) { entry in buttonRow(entry.button, entry.name) }
                    } header: {
                        Text(verbatim: String(format: "%@ button ← controller button".localized, system.name))
                    } footer: {
                        Text("Choose a button, then press the controller button that should press it. The d-pad and sticks keep their jobs.")
                    }
                    if let active {
                        Section {
                            Button("Reset to the standard layout", role: .destructive) { reset(active) }
                                .disabled(active.isStandard)
                                .listRowBackground(isFocused(.reset) ? Theme.brand.opacity(0.16) : nil)
                                .id(Row.reset.id)
                        }
                    }
                }
                .onChange(of: focus) { _, row in
                    if pad.isConnected { withAnimation { scroll.scrollTo(row.id, anchor: .center) } }
                }
            }
            .overlay { if let capturing { captureCard(capturing) } }
            .navigationTitle("Controller buttons")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .navigationDestination(item: $picker) { row in choiceList(row) }
            .sheet(item: $paywallFeature) { presented in Group { PaywallView(highlight: presented) }.texelEnvironment() }
        }
        .accessibilityIdentifier("controllerButtons.sheet")
        .onAppear { pad.push("controller-buttons", handle) }
        .onDisappear {
            stopCapture()
            pad.pop("controller-buttons")
        }
    }

    // MARK: Rows

    private func isFocused(_ row: Row) -> Bool { pad.isConnected && focus == row && picker == nil }

    private func choiceRow(_ row: Row, _ title: String) -> some View {
        let current = choices(row).first { $0.id == selected(row) }?.title ?? ""
        return Button { open(row) } label: {
            HStack {
                Text(title.localized)
                Spacer()
                Text(current.localized).foregroundStyle(.secondary)
                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title.localized)
        .accessibilityValue(current.localized)
        .accessibilityIdentifier("controllerButtons.\(row.id)")
        .listRowBackground(isFocused(row) ? Theme.brand.opacity(0.16) : nil)
        .id(row.id)
    }

    private func buttonRow(_ button: RetroPad, _ name: String) -> some View {
        let profile = active
        let sources = profile.map { $0.sources(for: button) } ?? PadSource.allCases.filter { $0.standardTarget(for: system) == button }
        var presses = sources.map { $0.title.localized }
        // Menu presses Start: a quick press with Hold Menu, as long as it is held with another trigger.
        if button == menuTarget { presses.append("Menu".localized) }
        let notes = sources.compactMap { source in trigger.note(for: source).map { "\(source.glyph): \($0.localized)" } }
        let row = Row.button(button)
        return Button { startCapture(button) } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name.localized)
                    ForEach(notes, id: \.self) { Text($0).font(.footnote).foregroundStyle(.orange) }
                }
                Spacer()
                Text(presses.isEmpty ? "—" : presses.joined(separator: ", "))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("controllerButtons.\(row.id)")
        .listRowBackground(isFocused(row) ? Theme.brand.opacity(0.16) : nil)
        .id(row.id)
    }

    /// The console button the controller's Menu button presses when something else opens the menu.
    private var menuTarget: RetroPad { system == .wii ? .r : .start }

    // MARK: Choices

    private func choices(_ row: Row) -> [Choice] {
        switch row {
        case .profile:
            let profiles = mappings.profiles(for: system)
            var list: [Choice]
            if pro.isPro {
                let console = mappings.defaultProfile(for: system)?.name ?? "Standard layout".localized
                list = [Choice(id: "", title: String(format: "Console default (%@)".localized, console))]
            } else {
                list = [Choice(id: "", title: "Standard layout", detail: "Buttons by position")]
            }
            list += profiles.map { Choice(id: $0.id.uuidString, title: $0.name) }
            list.append(Choice(id: "new", title: "New profile", pro: needsProForNewProfile))
            return list
        case .menuTrigger:
            let available = pad.isConnected ? MenuTriggerButton.available(on: pad.boundExtendedGamepad) : Set(MenuTriggerButton.allCases)
            var list: [Choice] = []
            if active != nil {
                list.append(Choice(id: "", title: String(format: "Use default (%@)".localized, globalTrigger.title.localized)))
            }
            list += MenuTrigger.allCases.map { option in
                let missing = pad.boundExtendedGamepad != nil && !option.buttons.isSubset(of: available)
                return Choice(id: option.rawValue, title: option.title,
                              detail: missing ? "This controller doesn't have it, so Hold Menu is used." : option.summary)
            }
            return list
        default:
            return []
        }
    }

    private func selected(_ row: Row) -> String {
        switch row {
        case .profile:
            if pro.isPro { return mappings.choice(for: game)?.id.uuidString ?? "" }
            return mappings.defaultProfile(for: system)?.id.uuidString ?? ""
        case .menuTrigger:
            if let active { return active.menuTrigger?.rawValue ?? "" }
            return globalTrigger.rawValue
        default:
            return ""
        }
    }

    private func open(_ row: Row) {
        focus = row
        let options = choices(row)
        optionFocus = options.first { $0.id == selected(row) }?.id ?? options.first?.id ?? ""
        picker = row
    }

    private func choose(_ id: String, for row: Row) {
        switch row {
        case .profile:
            if id == "new" { addProfile(); return }
            let profile = mappings.profile(UUID(uuidString: id))
            if pro.isPro { mappings.setChoice(profile, for: game) } else { mappings.setDefault(profile, for: system) }
        case .menuTrigger:
            if var profile = active {
                profile.menuTrigger = MenuTrigger(rawValue: id)
                mappings.update(profile)
            } else if let choice = MenuTrigger(rawValue: id) {
                globalTrigger = choice
            }
        default:
            break
        }
    }

    private func choiceList(_ row: Row) -> some View {
        ScrollViewReader { scroll in
            List(choices(row)) { option in
                Button {
                    choose(option.id, for: row)
                    picker = nil
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.title.localized)
                            if let detail = option.detail { Text(detail.localized).font(.footnote).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if option.pro && !pro.isPro { ProBadge().accessibilityLabel(Text("Texel Pro")) }
                        if option.id == selected(row) { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .id(option.id)
                .listRowBackground(pad.isConnected && option.id == optionFocus ? Theme.brand.opacity(0.16) : nil)
                .accessibilityAddTraits(option.id == selected(row) ? .isSelected : [])
            }
            .onChange(of: optionFocus, initial: true) { _, id in
                if pad.isConnected { scroll.scrollTo(id, anchor: .center) }
            }
        }
        .navigationTitle(row == .profile ? "Profile".localized : "Open the game menu with".localized)
    }

    // MARK: Profiles

    /// A new profile, starting from the one in use. Unlimited profiles are part of Pro; one per console is free.
    @discardableResult
    private func addProfile() -> MappingProfile? {
        guard !needsProForNewProfile else {
            paywallFeature = .mapping
            return nil
        }
        let count = mappings.profiles(for: system).count
        let name = count == 0 ? String(format: "My %@ layout".localized, system.name) : String(format: "Layout %lld".localized, count + 1)
        let profile = mappings.add(name: name, system: system, copying: active)
        // The console's first profile becomes its default; with Pro, a later one is this game's own.
        if pro.isPro && count > 0 { mappings.setChoice(profile, for: game) }
        return mappings.profile(profile.id)
    }

    /// The profile a remap changes: the one in use, else a new one, else (free, with one profile not in use) that one.
    private func editableProfile() -> MappingProfile? {
        if let active { return active }
        if !needsProForNewProfile { return addProfile() }
        guard let existing = mappings.profiles(for: system).first else { return nil }
        mappings.setDefault(existing, for: system)
        return existing
    }

    private func reset(_ profile: MappingProfile) {
        var copy = profile
        copy.assignments = [:]
        mappings.update(copy)
    }

    // MARK: Press to assign

    private func startCapture(_ button: RetroPad) {
        focus = .button(button)
        capturing = button
        captureTimeout?.cancel()
        pad.onCaptureSource = { source in assign(source, to: button) }
        captureTimeout = Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { stopCapture() }
        }
    }

    private func stopCapture() {
        captureTimeout?.cancel()
        captureTimeout = nil
        pad.onCaptureSource = nil
        capturing = nil
    }

    private func assign(_ source: PadSource, to button: RetroPad) {
        stopCapture()
        guard var profile = editableProfile() else { return }
        profile.capture(source, for: button)
        mappings.update(profile)
    }

    private func captureCard(_ button: RetroPad) -> some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea().onTapGesture { stopCapture() }
            VStack(spacing: 14) {
                Image(systemName: "gamecontroller.fill").font(.system(size: 30)).foregroundStyle(Theme.v)
                Text(verbatim: String(format: "Press the controller button for %@".localized, system.padButtonName(button).localized))
                    .font(Theme.display(17, weight: .semibold))
                    .multilineTextAlignment(.center)
                Text("Or choose it here:").font(.footnote).foregroundStyle(.secondary)
                // Touch fallback: the same choice without pressing.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                    ForEach(PadSource.allCases) { source in
                        Button(source.title.localized) { assign(source, to: button) }
                            .buttonStyle(.bordered)
                            .font(.footnote)
                            .accessibilityIdentifier("controllerButtons.capture.\(source.rawValue)")
                    }
                }
                Button("Cancel", role: .cancel) { stopCapture() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(20)
            .frame(maxWidth: 420)
            .glassCard(cornerRadius: 22)
            .padding(20)
        }
        .accessibilityIdentifier("controllerButtons.capture")
    }

    // MARK: Controller

    private func handle(_ command: PadCommand) {
        if paywallFeature != nil {
            if command == .back { paywallFeature = nil }
            return
        }
        if let picker {
            let ids = choices(picker).map(\.id)
            guard let index = ids.firstIndex(of: optionFocus) else { self.picker = nil; return }
            switch command {
            case .up, .left: optionFocus = ids[max(0, index - 1)]
            case .down, .right: optionFocus = ids[min(index + 1, ids.count - 1)]
            case .confirm: choose(optionFocus, for: picker); self.picker = nil
            case .back: self.picker = nil
            default: break
            }
            return
        }
        let rows = rows
        guard let index = rows.firstIndex(of: focus) else { focus = .profile; return }
        switch command {
        case .up: focus = rows[max(0, index - 1)]
        case .down: focus = rows[min(index + 1, rows.count - 1)]
        case .back: dismiss()
        case .confirm:
            switch focus {
            case .profile, .menuTrigger: open(focus)
            case .button(let button): startCapture(button)
            case .reset: if let active { reset(active) }
            }
        case .left, .right:
            guard focus == .profile || focus == .menuTrigger else { return }
            let ids = choices(focus).filter { !$0.pro || pro.isPro }.map(\.id).filter { $0 != "new" }
            if let at = ids.firstIndex(of: selected(focus)) {
                choose(ids[min(max(at + (command == .right ? 1 : -1), 0), ids.count - 1)], for: focus)
            }
        default: break
        }
    }
}
