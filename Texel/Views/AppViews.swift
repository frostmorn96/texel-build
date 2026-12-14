import SwiftUI

/// An App Store icon with the system's rounded-square shape and a lettered placeholder while it loads.
struct AppIconView: View {
    let app: StoreApp
    var size: CGFloat = 64

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        AsyncImage(url: app.artworkURL) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    Theme.brand
                    Text(String(app.name.prefix(1)))
                        .font(Theme.display(size * 0.42))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.14)))
    }
}

/// Search the App Store for a game and pin it to the launcher.
struct AddAppSheet: View {
    @Environment(LauncherStore.self) private var launcher
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [StoreApp] = []
    @State private var isSearching = false
    @State private var searched = false

    var body: some View {
        NavigationStack {
            List {
                if results.isEmpty && !isSearching {
                    Section {
                        Text(searched
                            ? "No games matched. Check the spelling or try the developer's name."
                            : "Search for a game you have installed and pin it. Texel opens it from the launcher.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                ForEach(results) { app in
                    HStack(spacing: 12) {
                        AppIconView(app: app, size: 52)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name).font(.headline).lineLimit(1)
                            Text(app.developer).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button(launcher.isPinned(app) ? "Pinned" : "Pin") { launcher.togglePin(app) }
                            .buttonStyle(.bordered)
                            .tint(launcher.isPinned(app) ? .secondary : Theme.v)
                    }
                }
            }
            .overlay { if isSearching { ProgressView() } }
            .softScrollEdges()
            .navigationTitle("Add an iOS game")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Game name")
            .onSubmit(of: .search) { runSearch() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func runSearch() {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
        isSearching = true
        Task {
            results = await launcher.search(term)
            isSearching = false
            searched = true
        }
    }
}

struct SettingsView: View {
    /// "1.0.6 (21)": the version and the build, so a tester can tell builds of the same version apart.
    static var versionAndBuild: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        guard let build = info?["CFBundleVersion"] as? String, !build.isEmpty else { return version }
        return "\(version) (\(build))"
    }

    @Environment(AppModel.self) private var app
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var coverStatus: String?
    @State private var showPaywall = false
    /// The Pro feature the paywall opens on: nil from the Texel Pro row, Screen effects from a locked effect.
    @State private var paywallHighlight: ProFeature?
    @Environment(ProStore.self) private var pro
    @Environment(PatreonMembership.self) private var patreon
    @AppStorage(PadHaptics.preference) private var controlHaptics = true
    @AppStorage("showClockInGame") private var showClockInGame = false
    @AppStorage(GameSound.silentModeKey) private var gameSoundInSilentMode = false
    @AppStorage(LibraryTap.preferenceKey) private var tapToPlay = false
    @AppStorage(AppStorePicks.preferenceKey) private var showAppStorePicks = true
    @AppStorage(CompatibilityCard.preferenceKey) private var showGameTestResults = true
    @AppStorage(GameInfoBar.preferenceKey) private var showGameInfoBar = true
    @AppStorage(FrameRate.showKey) private var showFrameRate = false
    @AppStorage(PerformanceProfile.preferenceKey) private var performanceProfile = PerformanceProfile.balanced
    /// Empty is Automatic: the iPhone's language.
    @AppStorage(GameLanguage.preferenceKey) private var gameLanguage = ""
    @AppStorage(SwitchPlayerName.key) private var switchPlayerName = ""
    @AppStorage(ScreenEffect.handheldPreferenceKey) private var handheldEffect = ScreenEffect.none
    @AppStorage(ScreenEffect.tvPreferenceKey) private var tvEffect = ScreenEffect.none
    @AppStorage(ControllerPicture.preferenceKey) private var controllerPicture = ControllerPicture.fit
    @AppStorage(ControllerPicture.touchPreferenceKey) private var touchPicture = ControllerPicture.fit
    @AppStorage(MenuTrigger.preferenceKey) private var menuTrigger = MenuTrigger.menuButton
    @AppStorage(OnScreenButtonMode.menuKey) private var onScreenMenu = OnScreenButtonMode.show
    @AppStorage(OnScreenButtonMode.rewindKey) private var onScreenRewind = OnScreenButtonMode.show
    @State private var searchingCovers = false
    @State private var showOnboarding = false
    /// Test hook: `-openFeatureIdeas` opens Settings › Help and feedback › Feature ideas at launch.
    @State private var showIdeas = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-openFeatureIdeas")
        #else
        false
        #endif
    }()
    #if DEBUG
    // Test hooks: `-openProblemReport` opens Report a problem, `-openHelp` Help and answers, and
    // `-openHelpArticle <id>` Help and answers on that article (screenshots, UI checks).
    @State private var openProblemReport = ProcessInfo.processInfo.arguments.contains("-openProblemReport")
    @State private var openHelp = ProcessInfo.processInfo.arguments.contains("-openHelp")
        || ProcessInfo.processInfo.arguments.contains("-openHelpArticle")
    // Test hooks: `-showSettings -openLabs` or `-showSettings -openSupporters` open those pages (screenshots, UI checks).
    @State private var openLabs = ProcessInfo.processInfo.arguments.contains("-openLabs")
    @State private var openSupporters = ProcessInfo.processInfo.arguments.contains("-openSupporters")
    // `-showSettings -openMenuMusic` opens Menu music.
    @State private var openMenuMusic = ProcessInfo.processInfo.arguments.contains("-openMenuMusic")
    // `-showSettings -openCloudSync` opens Cloud Sync (two-simulator sync checks).
    @State private var openCloudSync = ProcessInfo.processInfo.arguments.contains("-openCloudSync")
    #endif

    var body: some View {
        @Bindable var app = app
        NavigationStack {
            Form {
                Section {
                    Button { paywallHighlight = nil; showPaywall = true } label: {
                        HStack {
                            Label("Texel Pro", systemImage: "sparkles")
                            Spacer()
                            Text(pro.isPro ? "Active" : "See plans").foregroundStyle(.secondary)
                        }
                    }
                    #if DEBUG && TEXEL_PRO_PREVIEW
                    Toggle("Unlock Pro for testing", isOn: Bindable(pro).previewUnlock)
                    #elseif DEBUG
                    // Debug builds only, never in the App Store build: see the free app on a phone that owns Pro.
                    Toggle(isOn: Bindable(pro).debugForceFree) {
                        Label { Text(verbatim: "Test as free (no Pro)") } icon: { Image(systemName: "ladybug") }
                    }
                    .accessibilityIdentifier("settings.debugForceFree")
                    // Debug builds only: Pro on a test phone, whose real purchase the test store doesn't see.
                    Toggle(isOn: Bindable(pro).debugForcePro) {
                        Label { Text(verbatim: "Test with Pro") } icon: { Image(systemName: "ladybug") }
                    }
                    .accessibilityIdentifier("settings.debugForcePro")
                    Toggle(isOn: Binding(get: { UserDefaults.standard.bool(forKey: "debug.ps2Overlay") },
                                         set: { UserDefaults.standard.set($0, forKey: "debug.ps2Overlay") })) {
                        Label { Text(verbatim: "Show PS2 resolution and FPS") } icon: { Image(systemName: "ladybug") }
                    }
                    #endif
                    NavigationLink { TexelLabsView() } label: { Label("Texel Labs", systemImage: "flask") }
                        .accessibilityIdentifier("settings.labs")
                    NavigationLink { SupportersView() } label: { Label("Supporters", systemImage: "heart") }
                        .accessibilityIdentifier("settings.supporters")
                    // The US App Store only; elsewhere Settings doesn't mention Patreon.
                    if patreon.showsPatreon { BecomePatronButton() }
                }
                Section {
                    Picker("Home layout", selection: $app.layoutMode) {
                        ForEach(AppModel.LayoutMode.allCases) { Text($0.label.localized).tag($0) }
                    }
                    NavigationLink { AppIconPicker() } label: {
                        HStack {
                            Label("App icon", systemImage: "app.badge")
                            Spacer()
                            if !pro.isPro { ProBadge() }
                        }
                    }
                    .accessibilityIdentifier("settings.appIcon")
                    NavigationLink { MenuMusicView() } label: { Label("Menu music", systemImage: "music.note") }
                        .accessibilityIdentifier("settings.menuMusic")
                } footer: {
                    Text("Automatic switches to the grid when a controller connects and back to touch when it disconnects.")
                }
                Section {
                    Toggle("Tap a game to play", isOn: $tapToPlay)
                        .accessibilityIdentifier("settings.tapToPlay")
                } footer: {
                    Text("Starts the game right away. Touch and hold a game for its page.")
                }
                Section {
                    Toggle("Show App Store picks", isOn: $showAppStorePicks)
                        .accessibilityIdentifier("settings.appStorePicks")
                } footer: {
                    Text(String(format: "“Great on %@” on Home and in the iOS tab. Games you pinned stay.".localized, UIDevice.current.model))
                }
                Section {
                    Toggle("Show game test results", isOn: $showGameTestResults)
                        .accessibilityIdentifier("settings.gameTestResults")
                } footer: {
                    Text("How each game ran in Texel's tests and in player reports, on every game's page.")
                }
                Section {
                    Toggle("Show game info bar", isOn: $showGameInfoBar)
                        .accessibilityIdentifier("settings.gameInfoBar")
                } footer: {
                    Text("In the Grid layout, the bar at the bottom with the selected game’s name, console and size.")
                }
                Section {
                    Button {
                        searchingCovers = true
                        coverStatus = nil
                        Task {
                            let found = await library.findMissingArt()
                            coverStatus = found == 0 ? "Nothing new found" : found == 1 ? "Updated 1 game" : String(format: "Updated %lld games".localized, found)
                            searchingCovers = false
                        }
                    } label: {
                        HStack {
                            Text("Find missing artwork")
                            Spacer()
                            if searchingCovers { ProgressView() } else if let coverStatus { Text(coverStatus.localized).foregroundStyle(.secondary) }
                        }
                    }
                    .disabled(searchingCovers)
                    Button {
                        searchingCovers = true
                        coverStatus = nil
                        Task {
                            let found = await library.refreshAllArt()
                            coverStatus = String(format: "Updated %lld of %lld".localized, found, library.games.count)
                            searchingCovers = false
                        }
                    } label: {
                        Text("Fetch all artwork again")
                    }
                    .disabled(searchingCovers)
                } header: {
                    Text("Artwork")
                } footer: {
                    Text("Each game keeps wide art for an upright phone, portrait art for landscape grids, and its console's box scan for when one system is selected.")
                }
                Section {
                    NavigationLink { CloudSyncView() } label: { Label("Cloud Sync", systemImage: "icloud") }
                    NavigationLink { BackupView() } label: { Label("Backup", systemImage: "archivebox") }
                        .accessibilityIdentifier("settings.backup")
                    NavigationLink { RetroAchievementsSettingsView() } label: { Label("RetroAchievements", systemImage: "trophy") }
                        .accessibilityIdentifier("settings.retroAchievements")
                }
                Section {
                    Button { showOnboarding = true } label: { Label("Welcome tour", systemImage: "hand.wave") }
                        .accessibilityIdentifier("settings.welcomeTour")
                    NavigationLink { AddingGamesGuide() } label: { Label("Adding games", systemImage: "questionmark.circle") }
                        .accessibilityIdentifier("settings.addingGames")
                    NavigationLink { SystemFilesView() } label: { Label("System files", systemImage: "key") }
                        .accessibilityIdentifier("settings.systemFiles")
                    NavigationLink { VitaSystemSettings() } label: { Label("PlayStation Vita", systemImage: "gamecontroller") }
                } footer: {
                    Text("Keys, BIOS and firmware from your own consoles. Most games don't need them.")
                }
                Section {
                    NavigationLink { SkinPickerView() } label: { Label("Controller skins", systemImage: "paintpalette") }
                    Toggle("Touch control haptics", isOn: $controlHaptics)
                    NavigationLink { MappingListView() } label: { Label("Controller mapping", systemImage: "gamecontroller") }
                    Picker("With a controller", selection: $controllerPicture) {
                        ForEach(ControllerPicture.allCases) { Text($0.title.localized).tag($0) }
                    }
                    .accessibilityIdentifier("settings.controllerPicture")
                    Picker("With touch controls", selection: $touchPicture) {
                        ForEach(ControllerPicture.touchCases) { Text($0.title.localized).tag($0) }
                    }
                    .accessibilityIdentifier("settings.touchPicture")
                } footer: {
                    Text(verbatim: ControllerPicture.footer.localized + " " + ControllerPicture.touchFooter.localized + " "
                         + ControllerPicture.touchScreenFooter.localized)
                }
                Section {
                    Picker("Open the game menu with", selection: $menuTrigger) {
                        ForEach(MenuTrigger.allCases) { Text($0.title.localized).tag($0) }
                    }
                    .accessibilityIdentifier("settings.menuTrigger")
                    Picker("On-screen menu button", selection: $onScreenMenu) {
                        ForEach(OnScreenButtonMode.menuChoices) { Text($0.title.localized).tag($0) }
                    }
                    .accessibilityIdentifier("settings.onScreenMenu")
                    Picker("On-screen rewind button", selection: $onScreenRewind) {
                        ForEach(OnScreenButtonMode.rewindChoices) { Text($0.title.localized).tag($0) }
                    }
                    .accessibilityIdentifier("settings.onScreenRewind")
                } header: {
                    Text("Game menu with a controller")
                } footer: {
                    Text(verbatim: menuTrigger.summary.localized + " " + onScreenMenu.menuSummary.localized + " "
                         + "The on-screen buttons are for play with a controller, when the touch controls are hidden. A controller profile and each game can choose their own.".localized)
                }
                Section {
                    Picker("Performance profile", selection: $performanceProfile) {
                        ForEach(PerformanceProfile.allCases) { profile in
                            Text(profile.title.localized).tag(profile)
                        }
                    }
                    .accessibilityIdentifier("settings.performanceProfile")
                } footer: {
                    Text(verbatim: performanceProfile.summary.localized + " "
                         + "Applies to GameCube, Wii, 3DS, Nintendo 64, PSP and PS2 games the next time you start one. Each game can choose its own in its settings.".localized)
                }
                Section {
                    Picker("Game language", selection: $gameLanguage) {
                        Text(String(format: "Automatic (%@)".localized, GameLanguage.automatic().title)).tag("")
                        ForEach(GameLanguage.allCases) { Text(verbatim: $0.title).tag($0.rawValue) }
                    }
                    .accessibilityIdentifier("settings.gameLanguage")
                } footer: {
                    Text("The language consoles tell games to use, where both offer it (DS, 3DS, GameCube, Wii, Wii U, Switch, PSP, Vita, Dreamcast, Sega Saturn). Automatic follows your iPhone's language. Each game can choose its own in its settings.")
                }
                Section {
                    LabeledContent("Player name") {
                        TextField("Player name", text: $switchPlayerName, prompt: Text(verbatim: SwitchPlayerName.fallback))
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onChange(of: switchPlayerName) { _, value in
                                let limited = SwitchPlayerName.limited(value)
                                if limited != value { switchPlayerName = limited }
                            }
                            .accessibilityIdentifier("settings.switchPlayerName")
                    }
                } footer: {
                    Text("The name Nintendo Switch games call you, up to 10 characters. A change applies the next time you start a game, and your saves stay.")
                }
                Section {
                    Picker("Handhelds", selection: effectSelection($handheldEffect)) {
                        ForEach(ScreenEffect.choices(forGroup: ScreenEffect.handhelds)) { effectOption($0) }
                    }
                    .accessibilityIdentifier("settings.screenEffect.handheld")
                    Picker("TV consoles", selection: effectSelection($tvEffect)) {
                        ForEach(ScreenEffect.choices(forGroup: ScreenEffect.tvConsoles)) { effectOption($0) }
                    }
                    .accessibilityIdentifier("settings.screenEffect.tv")
                } header: {
                    Text("Screen effect")
                } footer: {
                    Text("LCD grid shows the lines between a handheld screen's pixels; CRT adds a tube TV's scanlines, colour mask, glow and curve; Scanlines is a lighter CRT look. With Texel Pro: Game Boy green turns Game Boy, Game Boy Color and Game Boy Advance games into the original Game Boy's greens; Soft LCD adds an early handheld screen's trails; Arcade CRT is a curved arcade monitor. Handhelds are Game Boy, Game Boy Color, Game Boy Advance, DS and PSP; TV consoles are NES, Super NES, Genesis, Sega Saturn, Nintendo 64 and PlayStation. Each game can choose its own in its settings.")
                }
                Section {
                    DualScreenPicker(system: .nds)
                    DualScreenPicker(system: .n3ds)
                }
                Section {
                    Toggle("Play game sound in Silent Mode", isOn: $gameSoundInSilentMode)
                        .accessibilityIdentifier("settings.gameSoundInSilentMode")
                        .onChange(of: gameSoundInSilentMode) { GameSound.apply() }
                } footer: {
                    Text("Games play their sound even when your iPhone or iPad is set to Silent. Menu music and interface sounds still follow Silent Mode.")
                }
                Section {
                    Toggle("Show the time while playing", isOn: $showClockInGame)
                    Toggle("Show the frame rate while playing", isOn: $showFrameRate)
                } footer: {
                    Text("A faint clock and a frames-per-second counter in the corner of the game screen. Most games run at 60 or 30 fps when at full speed.")
                }
                ContactDeveloperSection()
                TipJarSection()
                Section("Controller") {
                    LabeledContent("Move", value: "D-pad or left stick")
                    if tapToPlay {
                        LabeledContent("Play", value: "A")
                        LabeledContent("Game details", value: "X")
                    } else {
                        LabeledContent("Open", value: "A")
                    }
                    LabeledContent("Back", value: "B")
                    LabeledContent("Favorite", value: "Y")
                    LabeledContent("Switch tab", value: "L1 / R1")
                    LabeledContent("Quick menu", value: "Menu")
                }
                Section {
                    LabeledContent("Archives", value: "ZIP, 7z, RAR, tar, gzip, xz, bzip2")
                    LabeledContent("Version", value: Self.versionAndBuild)
                    NavigationLink { LicensesView() } label: {
                        Label("Open-source licenses", systemImage: "doc.text")
                    }
                    .accessibilityIdentifier("settings.licenses")
                } header: {
                    Text("About")
                } footer: {
                    Text("Texel plays games you own. Add files from the Files app or open an archive with Texel.")
                }
                MoreAppsSection()
                MadeInPuertoRico()
            }
            .sheet(isPresented: $showPaywall, onDismiss: { paywallHighlight = nil }) { Group { PaywallView(highlight: paywallHighlight) }.texelEnvironment() }
            .fullScreenCover(isPresented: $showOnboarding) { Group {
                OnboardingView { addGames in
                    guard addGames else { return }
                    // Add games opens from the library, so Settings closes first.
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { app.showAddGames = true }
                }
            }.texelEnvironment() }
            .navigationDestination(isPresented: $showIdeas) { IdeasView() }
            #if DEBUG
            .navigationDestination(isPresented: $openLabs) { TexelLabsView() }
            .navigationDestination(isPresented: $openProblemReport) { GeneralProblemReport() }
            .navigationDestination(isPresented: $openHelp) {
                let arguments = ProcessInfo.processInfo.arguments
                HelpView(articleID: arguments.firstIndex(of: "-openHelpArticle").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil })
            }
            .navigationDestination(isPresented: $openSupporters) { SupportersView() }
            .navigationDestination(isPresented: $openMenuMusic) { MenuMusicView() }
            .navigationDestination(isPresented: $openCloudSync) { CloudSyncView() }
            #endif
            .softScrollEdges()
            .accessibilityIdentifier("settings.form")
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    /// A screen effect choice in Settings' menus, with a lock on the Pro ones when Pro isn't active.
    @ViewBuilder private func effectOption(_ effect: ScreenEffect) -> some View {
        if effect.isPro && !pro.isPro {
            Label(effect.title.localized + " · Pro", systemImage: "lock.fill").tag(effect)
        } else {
            Text(effect.title.localized).tag(effect)
        }
    }

    /// Choosing a Pro effect without Pro opens the paywall instead.
    private func effectSelection(_ value: Binding<ScreenEffect>) -> Binding<ScreenEffect> {
        Binding {
            value.wrappedValue
        } set: { effect in
            if effect.isPro && !pro.isPro {
                paywallHighlight = .screenEffects
                showPaywall = true
            } else {
                value.wrappedValue = effect
            }
        }
    }
}

/// Sets up one-tap launching for a pinned iOS game. iOS will not let Texel open another app by itself,
/// but it will run a shortcut by name, and a shortcut can open any app.
struct DirectLaunchSheet: View {
    let app: StoreApp
    @Environment(LauncherStore.self) private var launcher
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var name = ""
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        AppIconView(app: app, size: 52)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name).font(.headline)
                            Text("Open it from Texel in one tap").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    Label("In Shortcuts, tap + to make a new shortcut.", systemImage: "1.circle.fill")
                    Label("Add the action Open App and choose \(app.name).", systemImage: "2.circle.fill")
                    Label("Rename the shortcut to the exact name below.", systemImage: "3.circle.fill")
                    Button("Open Shortcuts") {
                        if let url = URL(string: "shortcuts://create-shortcut") { openURL(url) }
                    }
                } header: {
                    Text("One-time setup")
                }
                Section {
                    TextField("Shortcut name", text: $name)
                        .autocorrectionDisabled()
                    Button(copied ? "Copied" : "Copy name") {
                        UIPasteboard.general.string = name
                        copied = true
                    }
                    Button("Test") {
                        if let url = StoreOpener.shortcutURL(named: name) { openURL(url) }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                } header: {
                    Text("Shortcut name")
                } footer: {
                    Text("Test runs the shortcut. If Shortcuts says it can't find it, the names don't match.")
                }
                if app.shortcutName != nil {
                    Section {
                        Button("Remove direct launch", role: .destructive) {
                            launcher.setShortcut(nil, for: app)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("Direct launch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        launcher.setShortcut(name, for: app)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { name = app.shortcutName ?? String(format: "Open %@".localized, app.name) }
        }
    }
}
