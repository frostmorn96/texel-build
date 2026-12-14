import PhotosUI
import SwiftUI
import TipKit

struct GameDetailView: View {
    let gameID: Game.ID
    @Environment(LibraryStore.self) private var library
    @Environment(CloudSync.self) private var cloudSync
    @Environment(ControllerManager.self) private var pad
    @Environment(MappingStore.self) private var mappings
    @Environment(ProStore.self) private var pro
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var showCoreNotice = false
    @State private var showShortcutHelp = false
    @State private var confirmDelete = false
    @State private var playing: Game?
    /// The save chosen on the Saves screen, started once that screen has closed.
    @State private var saveToStart: SaveSlot?
    /// "Played …" as it read when Play was pressed, held until the game closes. Starting a game marks it played now,
    /// and "Played 1 minute ago" turning into "Played now" re-flowed the page under the finger: the rest moved up
    /// while the pressed Play button stayed, covering Controls and Picture (seen on the iPhone Duo).
    @State private var heldLastPlayed: Date??
    @State private var playbackToken = UUID()
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var coverNote: String?
    @State private var showCoverPicker = false
    @State private var showPreferences = false
    @State private var showSaveFiles = false
    @State private var showAddOns = false
    /// This Switch entry is really an update or DLC (imported as a game before 1.0.6): offered once to move to its game.
    @State private var misfiledSwitch: MisfiledSwitchAddOn?
    @State private var confirmMoveAddOn = false
    @State private var moveAddOnError: String?
    @State private var showVitaSystemFiles = false
    @State private var showVitaOptions = false
    /// A protected Vita game being decrypted on the phone before it starts (see `play`).
    @State private var decryption: VitaDecryptionJob?
    @State private var playAfterDecryption = false
    @State private var pickingPS2BIOS = false
    @State private var pickingSaturnBIOS = false
    @State private var missingSaturnBIOSAlert: String?
    @State private var biosMessage: String?
    @State private var encrypted3DS = false
    @State private var vitaFormatAlert = false
    /// The one-time Texel Pro offer after a few hours of play (PlaySessions).
    @State private var showProOffer = false
    /// An encrypted 3DS game being decrypted on the phone before it starts (see `play`).
    @State private var n3dsDecryption: N3DSDecryptionJob?
    /// Bumped when a BIOS is added, so the screen notices the file the core choice depends on.
    @State private var biosRevision = 0

    /// The page's controls in the order a game controller visits them (see `padRows`).
    enum PadFocus: Hashable {
        case play, addBIOS, moveAddOn, notNow, vitaOptions
        case controls, artwork, saveFiles, addOns, settings
        case report, favorite, rename, homeScreen, delete, close
    }
    /// The control the controller is on. Nil until the first direction press, so touch players see no ring.
    @State private var padFocus: PadFocus?
    /// Bumped by A on "How does it run for you?": the card opens its report sheet.
    @State private var reportRequest = 0
    @AppStorage(CompatibilityCard.preferenceKey) private var showsCompatibility = true
    /// Delete or Move chosen with the controller: a confirmation it can answer (the system dialog needs touch).
    @State private var padConfirm: PadConfirmation?
    /// The side-by-side layout, which has the close button.
    @State private var landscapeLayout = false
    /// A per-game mapping chosen without Pro: the paywall, opened from this page (it is itself a sheet).
    @State private var paywallFeature: ProFeature?
    /// Set while the Rename alert is open.
    @State private var renaming: Game?

    private var game: Game? { library.games.first { $0.id == gameID } }

    /// Which artwork leads the game screen: the wide art, the console's box scan, or tall (portrait) art.
    @AppStorage("detail.coverStyle") private var coverStyle = ArtKind.wide.rawValue
    /// The open iPhone Duo held sideways has room for a tall cover beside the details, so it starts with tall art and
    /// keeps its own choice: picking Wide or Box there doesn't change the iPhone and iPad layouts, and back.
    @AppStorage("detail.coverStyle.openDuo") private var openDuoCoverStyle = ArtKind.portrait.rawValue
    @State private var openDuoLandscape = false
    /// The iPhone held sideways shows the cover beside the details too, so it also starts with tall art and keeps its own
    /// choice (Hernan, 9 Dec 2026). The iPad keeps the shared one.
    @AppStorage("detail.coverStyle.phoneLandscape") private var phoneLandscapeCoverStyle = ArtKind.portrait.rawValue
    private var phoneLandscape: Bool { landscapeLayout && UIDevice.current.userInterfaceIdiom == .phone }
    private var styleChoice: Binding<String> {
        openDuoLandscape ? $openDuoCoverStyle : phoneLandscape ? $phoneLandscapeCoverStyle : $coverStyle
    }
    private var coverKind: ArtKind {
        let kind = ArtKind(rawValue: styleChoice.wrappedValue) ?? .wide
        return [.wide, .box, .portrait].contains(kind) ? kind : .wide
    }

    @State private var saveCount = 0
    @State private var latestSave: Date?

    var body: some View {
        ZStack {
            AuroraBackground(intensity: 0.7)
            if let game {
                GameBackdrop(game: game)
            }
            if let game {
                GeometryReader { geo in
                    // Landscape gets a side-by-side layout that fits on one screen; portrait keeps the single column.
                    if geo.size.width > geo.size.height && geo.size.width > 600 {
                        landscape(game, size: geo.size)
                    } else {
                        portrait(game)
                    }
                }
                .onGeometryChange(for: Bool.self) { proxy in
                    let size = proxy.size
                    return FoldingPhone.isCurrent && size.width > size.height && size.width > 600 && size.width / size.height < 1.62
                } action: { openDuoLandscape = $0 }
                .onGeometryChange(for: Bool.self) { proxy in
                    proxy.size.width > proxy.size.height && proxy.size.width > 600
                } action: { landscapeLayout = $0 }
            }
        }
        .padConfirmation($padConfirm)
        .presentationDragIndicator(.visible)
        // A box scan or tall art the game doesn't have yet is fetched when the player picks that style.
        .task(id: coverKind) {
            if let game, coverKind != .wide, !game.isDemo { await library.fetchMissingArt(for: game, kinds: [coverKind]) }
        }
        .gamePlayerCover($playing, token: playbackToken) { showProOffer = true }
        .onChange(of: playing == nil) { _, closed in if closed { heldLastPlayed = nil } }
        .sheet(isPresented: $showProOffer) { Group { PaywallView() }.texelEnvironment() }
        .sheet(item: $paywallFeature) { feature in Group { PaywallView(highlight: feature) }.texelEnvironment() }
        .alert("This Vita game is encrypted", isPresented: $vitaFormatAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Texel plays PS Vita games that are decrypted: a .vpk, or a game folder (with eboot.bin and sce_sys) that has no sce_pfs folder. This copy is encrypted: a PlayStation Store package (.pkg) or a protected dump (a folder with sce_pfs). Decrypt it on your Vita or in Vita3K on a computer and import the decrypted copy. The Vita options below show what this game has.")
        }
        .alert("This 3DS game is encrypted", isPresented: $encrypted3DS) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Add aes_keys.txt in Settings › System files › Nintendo 3DS (the keys dumped from your own 3DS). Texel then decrypts this game on your iPhone, once, and starts it.")
        }
        .sheet(isPresented: $showSaveFiles, onDismiss: startChosenSave) { Group {
            if let game {
                // A console with save states shows them first, to start from one; its files are one row further in.
                if game.system.supportsSaveStates {
                    GameSavesView(game: game) { save in
                        saveToStart = save
                        showSaveFiles = false
                    }
                } else {
                    GameSaveFilesView(game: game)
                }
            }
        }.texelEnvironment() }
        .sheet(isPresented: $showAddOns) { Group {
            if let game { GameAddOnsView(game: game) }
        }.texelEnvironment() }
        .sheet(isPresented: $showPreferences) { Group {
            if let game { GamePreferencesView(game: game) }
        }.texelEnvironment() }
        .sheet(isPresented: $showVitaSystemFiles) { Group {
            NavigationStack {
                VitaSystemSettings()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showVitaSystemFiles = false }
                        }
                    }
            }
        }.texelEnvironment() }
        .sheet(item: $decryption, onDismiss: {
            // The folder no longer has sce_pfs, so Play now starts the game normally.
            if playAfterDecryption { playAfterDecryption = false; play() }
        }) { job in Group {
            VitaDecryptionView(job: job) { decrypted in
                playAfterDecryption = decrypted
                decryption = nil
                if !decrypted { withAnimation { showVitaOptions = true; showCoreNotice = true } }
            }
        }.texelEnvironment() }
        .sheet(item: $n3dsDecryption, onDismiss: {
            // The file is decrypted now (or a .cia became its .cxi), so Play starts the game normally.
            if playAfterDecryption { playAfterDecryption = false; play() }
        }) { job in Group {
            N3DSDecryptionView(job: job) { decrypted in
                if decrypted, let game, let file = job.replacementFile {
                    library.replaceLaunchFile(of: game, with: file.lastPathComponent)
                }
                playAfterDecryption = decrypted
                n3dsDecryption = nil
            }
        }.texelEnvironment() }
        .sheet(isPresented: $showCoverPicker) { Group {
            if let game { CoverPickerSheet(game: game) }
        }.texelEnvironment() }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let cover = CoverFiles.normalized(data) {
                    library.setArt(cover, kind: .box, for: gameID)
                    coverNote = nil
                }
                pickedPhoto = nil
            }
        }
        .renameGame($renaming)
        .confirmationDialog("Delete this game and its files?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let game { library.delete(game) }
                dismiss()
            }
        }
        .sheet(isPresented: $showShortcutHelp) { Group {
            if let game { ShortcutHelpSheet(game: game) }
        }.texelEnvironment() }
        .alert("Sega Saturn BIOS needed", isPresented: Binding(get: { missingSaturnBIOSAlert != nil }, set: { if !$0 { missingSaturnBIOSAlert = nil } })) {
            Button("Add Saturn BIOS…") { missingSaturnBIOSAlert = nil; pickingSaturnBIOS = true }
            Button("OK", role: .cancel) { missingSaturnBIOSAlert = nil }
        } message: {
            Text(String(format: "This game needs %@. Dump it from your Sega Saturn, then add it here or in Settings → System files.".localized, missingSaturnBIOSAlert ?? "mpr-17933.bin"))
        }
        .onAppear { pad.push("detail", handlePad) }
        .onDisappear { pad.pop("detail") }
        // Tap to play sends a game here when one of `play`'s checks needs the player: start it so the page shows that.
        .task(id: gameID) {
            guard app.autoPlayGameID == gameID else { return }
            app.autoPlayGameID = nil
            play()
        }
        .task(id: gameID) { await findMisfiledSwitchAddOn() }
        .confirmationDialog("Move it to its game?", isPresented: $confirmMoveAddOn, titleVisibility: .visible) {
            Button("Move") { moveMisfiledSwitchAddOn() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The file moves into Texel’s updates and DLC for its game, and this entry leaves your library. The game itself isn’t touched.")
        }
        #if DEBUG
        .task {
            // Test hook: `-autoPlay` starts the game as soon as its detail screen opens.
            if ProcessInfo.processInfo.arguments.contains("-autoPlay") { play() }
            // Test hook: `-openGameSettings` opens the game's settings (Enhancements, texture packs).
            if ProcessInfo.processInfo.arguments.contains("-openGameSettings") { showPreferences = true }
            // Test hook: `-openAddOns` opens a Switch or Wii U game's Updates and DLC.
            if ProcessInfo.processInfo.arguments.contains("-openAddOns"), let game, GameAddOns.supports(game.system) { showAddOns = true }
            // Test hook: `-openSaveFiles` opens the game's Save files (through Saves on consoles with save states).
            if ProcessInfo.processInfo.arguments.contains("-openSaveFiles"), let game, hasSaveFiles(game) { showSaveFiles = true }
        }
        #endif
    }

    // MARK: - Layouts

    /// Portrait: the cover on top of the blurred artwork, then the console and title, the details as pills, Play, the
    /// game's settings as a two-by-two grid and the quick actions, so most of it fits on one screen.
    private func portrait(_ game: Game) -> some View {
        ScrollViewReader { scroll in
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GameArtwork(game: game, showsTitle: false, art: coverKind, showsSystemTag: false)
                    .aspectRatio(coverKind.aspectRatio(for: game.system), contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: coverKind == .wide ? 24 : 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: coverKind == .wide ? 24 : 14, style: .continuous)
                            .strokeBorder(.white.opacity(0.18), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.5), radius: 22, y: 10)
                    // A tall cover keeps a sensible height and sits in the middle.
                    .frame(maxHeight: coverKind == .wide ? nil : 340)
                    .frame(maxWidth: .infinity)
                    // Clear of the sheet's drag handle.
                    .padding(.top, 26)

                titleBlock(game, size: 28)
                detailChips(game)
                playButton
                notices(game)
                TwoColumns(spacing: 10) {
                    if game.system.supportsMapping { controlsMenu(game, height: 56, compact: true) }
                    artworkMenu(game, height: 56, compact: true)
                    if hasSaveFiles(game) { saveFilesButton(height: 56) }
                    if GameAddOns.supports(game.system) { addOnsButton(game, height: 56) }
                    settingsButton(height: 56)
                }
                if showsCompatibility {
                    CompatibilityCard(game: game, reportFocused: padFocus == .report, reportRequest: reportRequest)
                        .id(PadFocus.report)
                }
                GameAchievementsCard(game: game, file: library.fileURL(for: game))
                gameTip(game)
                secondaryRow(game)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) { padHints(game) }
        .onChange(of: padFocus) { _, focus in scrollToPadFocus(focus, with: scroll) }
        }
    }

    /// Keeps the control the controller is on in view.
    private func scrollToPadFocus(_ focus: PadFocus?, with scroll: ScrollViewProxy) {
        guard let focus else { return }
        withAnimation(.easeOut(duration: 0.2)) { scroll.scrollTo(focus, anchor: .center) }
    }

    /// The console as a pill above the game's title.
    private func titleBlock(_ game: Game, size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            // White on the brand colour: the gradient alone as text was too dark on the blurred artwork.
            Text(game.system.name.uppercased())
                .font(.caption.weight(.heavy))
                .latinTracking(1.2)
                .foregroundStyle(.white)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Theme.brand, in: Capsule())
            Text(game.displayTitle)
                .font(Theme.display(size))
                .lineLimit(3)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Landscape: the game's artwork blurred behind everything, the cover and quick actions on the left, and the title,
    /// details, Play and the game's settings on the right, all on one screen.
    private func landscape(_ game: Game, size: CGSize) -> some View {
        let padding: CGFloat = 24, gap: CGFloat = 24
        let wideArt = coverKind == .wide
        // A box or tall cover is as tall as the screen allows above the quick actions; its column stays wide enough
        // for those three buttons.
        let coverAspect = coverKind.aspectRatio(for: game.system)
        // The cover column stays put while the details scroll (Hernan, 9 Dec 2026: on the iPhone it sat low in the scrolling
        // page and the quick actions under it were off screen), so the cover and the quick actions fit the screen's height.
        let quickActionsHeight: CGFloat = 80
        let tallHeight = size.height - 32 - 12 - quickActionsHeight
        // The details column keeps at least 330 points (the open iPhone Duo's sheet is about 650 wide), so a tall cover
        // gives way instead of squeezing Controls and Picture down to "Im…".
        let maxArt = size.width - padding * 2 - gap - 330
        let coverWidth = min(wideArt ? min((size.width - padding * 2 - gap) * 0.46, 440, tallHeight * coverAspect)
                                     : min(tallHeight * coverAspect, 440),
                             max(maxArt, 200))
        // 320 keeps the four quick actions' Spanish labels whole ("Favori-to", "Renom-brar" at 280).
        let artWidth = min(max(coverWidth, 320), max(maxArt, 220))
        let infoWidth = min(size.width - padding * 2 - gap - artWidth, 520)
        return HStack(alignment: .center, spacing: gap) {
            VStack(spacing: 12) {
                GameArtwork(game: game, showsTitle: false, art: coverKind, showsSystemTag: false)
                    .aspectRatio(coverAspect, contentMode: .fit)
                    .frame(width: coverWidth)
                    .clipShape(RoundedRectangle(cornerRadius: wideArt ? 22 : 14, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: wideArt ? 22 : 14, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1) }
                    .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                secondaryRow(game)
            }
            .frame(width: artWidth)
            .frame(maxHeight: .infinity)

            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        titleBlock(game, size: 26)
                        detailChips(game)
                        playButton
                        notices(game)
                        TwoColumns(spacing: 10) {
                            if game.system.supportsMapping { controlsMenu(game, height: 52, compact: true) }
                            artworkMenu(game, height: 52, compact: true)
                            if hasSaveFiles(game) { saveFilesButton(height: 52) }
                            if GameAddOns.supports(game.system) { addOnsButton(game, height: 52) }
                            settingsButton(height: 52)
                        }
                        if showsCompatibility {
                            CompatibilityCard(game: game, reportFocused: padFocus == .report, reportRequest: reportRequest)
                                .id(PadFocus.report)
                        }
                        GameAchievementsCard(game: game, file: library.fileURL(for: game))
                        gameTip(game)
                    }
                    .padding(.vertical, 16)
                    .frame(width: infoWidth, alignment: .leading)
                    .frame(minHeight: size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
                .onChange(of: padFocus) { _, focus in scrollToPadFocus(focus, with: scroll) }
            }
            .frame(width: infoWidth)
        }
        .padding(.horizontal, padding)
        .frame(width: size.width, height: size.height)
        .safeAreaInset(edge: .bottom, spacing: 0) { padHints(game) }
        // A landscape sheet fills the screen and its swipe-down is easy to miss, so it gets a close button.
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 1))
                    .focusRing(padFocus == .close, cornerRadius: 19)
            }
            .buttonStyle(.plain)
            // Clear of the sheet's rounded corner, which clipped the circle on the open iPhone Duo.
            .padding(.leading, 18)
            .padding(.top, 18)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("detail.close")
            .accessibilityAddTraits(padFocus == .close ? .isSelected : [])
        }
    }

    /// Last played, saves, size and date added, as small pills.
    private func detailChips(_ game: Game) -> some View {
        ChipFlow(spacing: 6) {
            chip("clock", (heldLastPlayed ?? game.lastPlayedAt).map { String(format: "Played %@".localized, $0.formatted(.relative(presentation: .named))) } ?? "Not played yet")
            if game.system.supportsSaveStates {
                chip("square.and.arrow.down", saveCount == 0 ? "No saves" : saveCount == 1 ? "1 save" : String(format: "%lld saves".localized, saveCount))
            }
            chip("internaldrive", game.sizeText)
            chip("calendar", String(format: "Added %@".localized, game.addedAt.formatted(.dateTime.month(.abbreviated).day().year())))
        }
        .lineLimit(1)
        .task(id: game.id) {
            let slots = SaveStateStore.slots(for: game.id)
            saveCount = slots.count
            latestSave = slots.first?.date
        }
    }

    private func chip(_ symbol: String, _ text: String) -> some View {
        Label(text.localized, systemImage: symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.white.opacity(0.1), in: Capsule())
            .fixedSize()
    }

    // MARK: - Pieces shared by both layouts

    private var playButton: some View {
        Button(action: play) {
            Label("Play", systemImage: "play.fill")
                .font(Theme.display(18))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(Theme.brand, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .focusRing(padFocus == .play, cornerRadius: 18, lift: 1.03)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("detail.play")
        .accessibilityAddTraits(padFocus == .play ? .isSelected : [])
        .id(PadFocus.play)
    }

    @ViewBuilder
    private func notices(_ game: Game) -> some View {
        let _ = biosRevision
        if ScreenshotMode.isOn {
            // Invented games need no system files, so their page shows no setup notice.
            EmptyView()
        } else if game.system == .nintendoSwitch, let misfiledSwitch {
            misfiledSwitchCard(misfiledSwitch)
        } else if game.system == .vita, !game.isDemo {
            DisclosureGroup("Vita options", isExpanded: $showVitaOptions) {
                VitaLicenseView(file: library.fileURL(for: game), showLaunchMessage: showCoreNotice)
                Button {
                    showVitaSystemFiles = true
                } label: {
                    Label("Vita settings", systemImage: "slider.horizontal.3")
                }
            }
            .focusRing(padFocus == .vitaOptions, cornerRadius: 12, lift: 1.02)
            .id(PadFocus.vitaOptions)
        } else if game.system == .ps2, LibretroCore.Kind.playStation2 == .play {
            // Version 1.0 plays PS2 games on the BIOS-based core only: without a BIOS the other core is too slow to
            // enjoy (about 10–16 fps in Shadow of the Colossus). Ask for the player's own BIOS right here.
            VStack(alignment: .leading, spacing: 10) {
                Label("PlayStation 2 games need a BIOS from your own console.", systemImage: "cpu")
                    .font(.callout.weight(.semibold))
                Text((biosMessage ?? "Dump it from your PS2 (it's a 4 MB .bin file), then add it here or in Settings → System files.").localized)
                    .font(.footnote).foregroundStyle(.secondary)
                Button { pickingPS2BIOS = true } label: { Label("Add PS2 BIOS…", systemImage: "plus") }
                    .buttonStyle(.bordered)
                    .focusRing(padFocus == .addBIOS, cornerRadius: 10)
                    .accessibilityIdentifier("detail.addPS2BIOS")
                    .id(PadFocus.addBIOS)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 18)
            .texelFileImporter(isPresented: $pickingPS2BIOS, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result, !urls.isEmpty else { return }
                do {
                    try SystemFile.ps2BIOS.install(urls)
                    biosMessage = nil
                    biosRevision += 1
                } catch {
                    biosMessage = error.localizedDescription
                }
            }
        } else if game.system == .saturn, let missing = SystemFile.missingSaturnBIOS(for: library.fileURL(for: game)) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Sega Saturn games need a BIOS from your own console.", systemImage: "cpu")
                    .font(.callout.weight(.semibold))
                Text((biosMessage ?? String(format: "This game needs %@. Dump it from your Sega Saturn, then add it here or in Settings → System files.".localized, missing)).localized)
                    .font(.footnote).foregroundStyle(.secondary)
                Button { pickingSaturnBIOS = true } label: { Label("Add Saturn BIOS…", systemImage: "plus") }
                    .buttonStyle(.bordered)
                    .focusRing(padFocus == .addBIOS, cornerRadius: 10)
                    .accessibilityIdentifier("detail.addSaturnBIOS")
                    .id(PadFocus.addBIOS)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 18)
            .texelFileImporter(isPresented: $pickingSaturnBIOS, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result, !urls.isEmpty else { return }
                do {
                    try SystemFile.saturnBIOS.install(urls)
                    biosMessage = nil
                    biosRevision += 1
                } catch {
                    biosMessage = error.localizedDescription
                }
            }
        } else if showCoreNotice {
            Text("The \(game.system.name) core isn't in this build yet. \(game.displayTitle) is in your library and will run once it is added.")
                .font(.callout)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard(cornerRadius: 18)
        }
    }

    private func misfiledSwitchCard(_ misfiled: MisfiledSwitchAddOn) -> some View {
        let isUpdate = if case .update = misfiled.kind { true } else { false }
        let headline = switch (isUpdate, misfiled.gameTitle) {
        case (true, let title?): String(format: "This looks like an update for “%@”, not a game.".localized, title)
        case (false, let title?): String(format: "This looks like DLC for “%@”, not a game.".localized, title)
        case (true, nil): "This looks like an update, not a game.".localized
        case (false, nil): "This looks like DLC, not a game.".localized
        }
        return VStack(alignment: .leading, spacing: 10) {
            Label(headline, systemImage: "arrow.down.circle").font(.callout.weight(.semibold))
            Text("Texel can install it for its game, so the game starts with it. This entry then leaves your library; the game itself stays.")
                .font(.footnote).foregroundStyle(.secondary)
            if let moveAddOnError { Text(verbatim: moveAddOnError).font(.footnote).foregroundStyle(.orange) }
            HStack {
                Button("Move to its game") { confirmMoveAddOn = true }
                    .buttonStyle(.borderedProminent)
                    .focusRing(padFocus == .moveAddOn, cornerRadius: 10)
                    .accessibilityIdentifier("detail.moveSwitchAddOn")
                Button("Not now") {
                    UserDefaults.standard.set(true, forKey: MisfiledSwitchAddOn.dismissedKey(gameID))
                    misfiledSwitch = nil
                }
                .buttonStyle(.bordered)
                .focusRing(padFocus == .notNow, cornerRadius: 10)
            }
            .id(PadFocus.moveAddOn)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 18)
    }

    /// Reads, off the main thread, whether this Switch entry is an update or DLC (the engine may be asked).
    private func findMisfiledSwitchAddOn() async {
        misfiledSwitch = nil
        guard let game, game.system == .nintendoSwitch, !game.isDemo, !ScreenshotMode.isOn,
              !UserDefaults.standard.bool(forKey: MisfiledSwitchAddOn.dismissedKey(game.id)) else { return }
        let file = library.fileURL(for: game)
        // Read once per entry and launch: the engine may be asked, and the file doesn't change.
        let found: (titleID: UInt64, kind: SwitchPackage.Kind)?
        if let known = MisfiledSwitchAddOn.checked[game.id] {
            found = known
        } else {
            found = await Task.detached(priority: .utility, operation: { LibraryStore.misfiledSwitchAddOn(file) }).value
            MisfiledSwitchAddOn.checked[game.id] = .some(found)
        }
        guard let found else { return }
        let base: UInt64 = switch found.kind {
        case .update(let base), .addOn(let base): base
        case .game: 0
        }
        let others = library.games.filter { $0.system == .nintendoSwitch && $0.id != game.id && !$0.isDemo }
            .map { (id: $0.id, file: library.fileURL(for: $0)) }
        let owner = await Task.detached(priority: .utility) { LibraryStore.switchGame(withBase: base, among: others) }.value
        misfiledSwitch = MisfiledSwitchAddOn(titleID: found.titleID, kind: found.kind,
                                             gameTitle: library.games.first { $0.id == owner }?.title)
    }

    private func moveMisfiledSwitchAddOn() {
        guard let game, let misfiledSwitch else { return }
        do {
            try library.moveSwitchAddOnToItsGame(game, titleID: misfiledSwitch.titleID)
            dismiss()
        } catch {
            moveAddOnError = error.localizedDescription
        }
    }

    private func hasSaveFiles(_ game: Game) -> Bool {
        // Switch and Wii U have only their own save there (Texel Labs, `GameSaveFolder`).
        !game.usesWebPS2Core
    }

    private func artworkMenu(_ game: Game, height: CGFloat, compact: Bool = false) -> some View {
        Menu {
            Button { findCover(game) } label: { Label("Find artwork automatically", systemImage: "wand.and.stars") }
            Button { showCoverPicker = true } label: { Label("Choose artwork", systemImage: "square.grid.2x2") }
            Picker(selection: styleChoice) {
                Label("Wide art", systemImage: "rectangle").tag(ArtKind.wide.rawValue)
                Label("Box art", systemImage: "shippingbox").tag(ArtKind.box.rawValue)
                Label("Tall art", systemImage: "rectangle.portrait").tag(ArtKind.portrait.rawValue)
            } label: {
                Label("Cover style", systemImage: "rectangle.portrait.on.rectangle.portrait")
            }
            .pickerStyle(.menu)
            if game.coverUpdatedAt != nil {
                Button(role: .destructive) { library.removeArt(for: game) } label: { Label("Remove artwork", systemImage: "trash") }
            }
        } label: {
            if compact {
                compactCell("Artwork", "photo.on.rectangle", value: coverNote ?? (game.coverUpdatedAt == nil ? "None" : "Set"), height: height)
            } else {
            HStack {
                Label("Artwork", systemImage: "photo.on.rectangle")
                Spacer()
                Text((coverNote ?? (game.coverUpdatedAt == nil ? "None" : "Set")).localized).foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(height: height)
            .glassCard(cornerRadius: 18)
            }
        }
        .focusRing(padFocus == .artwork, cornerRadius: compact ? 16 : 18, lift: 1.04)
        .id(PadFocus.artwork)
    }

    /// A two-line menu cell for the landscape grid: icon, title, and the current choice underneath.
    private func compactCell(_ title: String, _ symbol: String, value: String, pro showsPro: Bool = false, height: CGFloat) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(title.localized).font(.subheadline.weight(.semibold))
                Text(value.localized).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            // The Pro badge takes the chevron's corner, so the current choice isn't cut short.
            if showsPro {
                ProBadge().scaleEffect(0.85, anchor: .trailing).fixedSize()
            } else {
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(height: height)
        .glassCard(cornerRadius: 16)
    }

    private func controlsMenu(_ game: Game, height: CGFloat, compact: Bool = false) -> some View {
        Menu {
            Button("Use the \(game.system.name) profile") { mappings.setChoice(nil, for: game) }
            ForEach(mappings.profiles(for: game.system)) { profile in
                Button(profile.name) {
                    if pro.isPro { mappings.setChoice(profile, for: game) } else { paywallFeature = .mapping }
                }
            }
        } label: {
            if compact {
                compactCell("Controls", "gamecontroller", value: mappings.active(for: game, isPro: pro.isPro)?.name ?? "Standard",
                            pro: !pro.isPro, height: height)
            } else {
            HStack {
                Label("Controls", systemImage: "gamecontroller")
                Spacer()
                if !pro.isPro { ProBadge() }
                Text(mappings.active(for: game, isPro: pro.isPro)?.name ?? "Standard").foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(height: height)
            .glassCard(cornerRadius: 18)
            }
        }
        .focusRing(padFocus == .controls, cornerRadius: compact ? 16 : 18, lift: 1.04)
        .id(PadFocus.controls)
    }

    private func saveFilesButton(height: CGFloat) -> some View {
        Button { showSaveFiles = true } label: {
            Label("Save files", systemImage: "externaldrive")
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
                .padding(.horizontal, 16)
                .glassCard(cornerRadius: 18)
                .focusRing(padFocus == .saveFiles, cornerRadius: 18, lift: 1.04)
        }
        .id(PadFocus.saveFiles)
    }

    /// One tip at a time on a game's page (TexelTips): first where save files are (for consoles that have them), then
    /// Hold sideways for the DS on the iPhone Duo, otherwise playing on a TV.
    @ViewBuilder
    private func gameTip(_ game: Game) -> some View {
        if hasSaveFiles(game), SaveFilesTip().shouldDisplay {
            TipView(SaveFilesTip()).tipBackground(.white.opacity(0.08))
        } else if game.system == .nds && FoldingPhone.isCurrent {
            TipView(SidewaysTip()).tipBackground(.white.opacity(0.08))
        } else {
            TipView(TVTip()).tipBackground(.white.opacity(0.08))
        }
    }

    /// A Switch or Wii U game's update and DLC: what is installed, and the sheet to add, replace or remove them.
    private func addOnsButton(_ game: Game, height: CGFloat) -> some View {
        let summary = GameAddOns.read(game, file: library.fileURL(for: game)).summary
        return Button { showAddOns = true } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle")
                VStack(alignment: .leading, spacing: 1) {
                    // "Actualizaciones y DLC" (Spanish) was cut off at 0.8 in the half-width button.
                    Text("Updates and DLC").lineLimit(1).minimumScaleFactor(0.6)
                    Text(verbatim: summary)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
            .padding(.horizontal, 16)
            .glassCard(cornerRadius: 18)
            .focusRing(padFocus == .addOns, cornerRadius: 18, lift: 1.04)
        }
        .accessibilityIdentifier(game.system == .wiiu ? "game.wiiuAddOns" : "game.switchAddOns")
        .accessibilityAddTraits(padFocus == .addOns ? .isSelected : [])
        .id(showAddOns) // read the installed state again after the sheet closes
        // The controller's scroll target, on a background so it doesn't replace the identity above.
        .background(Color.clear.id(PadFocus.addOns))
    }

    private func settingsButton(height: CGFloat) -> some View {
        Button { showPreferences = true } label: {
            Label("Game settings", systemImage: "slider.horizontal.3")
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
                .padding(.horizontal, 16)
                .glassCard(cornerRadius: 18)
                .focusRing(padFocus == .settings, cornerRadius: 18, lift: 1.04)
        }
        .accessibilityIdentifier("detail.gameSettings")
        .accessibilityAddTraits(padFocus == .settings ? .isSelected : [])
        .id(PadFocus.settings)
    }

    private func secondaryRow(_ game: Game) -> some View {
        HStack(spacing: 12) {
            secondary(game.isFavorite ? "Favorited" : "Favorite", game.isFavorite ? "star.fill" : "star", focus: .favorite) {
                library.toggleFavorite(game)
            }
            secondary("Rename", "pencil", focus: .rename) { renaming = game }
            secondary("Home Screen", "plus.app", focus: .homeScreen) { showShortcutHelp = true }
            secondary("Delete", "trash", focus: .delete) { confirmDelete = true }
        }
    }

    private func findCover(_ game: Game) {
        coverNote = "Searching"
        Task {
            let found = await library.fetchArt(for: game)
            coverNote = found > 0 ? nil : "No match"
        }
    }

    // MARK: - Game controller

    /// The page's controls in reading order, one array per row: up and down visit them one by one, left and right move
    /// within a row (or, on Controls and Artwork, step through their choices).
    private func padRows(_ game: Game) -> [[PadFocus]] {
        var rows: [[PadFocus]] = [[.play]]
        // The same notices `notices` shows.
        if !ScreenshotMode.isOn {
            if game.system == .nintendoSwitch, misfiledSwitch != nil {
                rows.append([.moveAddOn, .notNow])
            } else if game.system == .vita, !game.isDemo {
                rows.append([.vitaOptions])
            } else if game.system == .ps2, LibretroCore.Kind.playStation2 == .play {
                rows.append([.addBIOS])
            } else if game.system == .saturn, SystemFile.missingSaturnBIOS(for: library.fileURL(for: game)) != nil {
                rows.append([.addBIOS])
            }
        }
        var grid: [PadFocus] = []
        if game.system.supportsMapping { grid.append(.controls) }
        grid.append(.artwork)
        if hasSaveFiles(game) { grid.append(.saveFiles) }
        if GameAddOns.supports(game.system) { grid.append(.addOns) }
        grid.append(.settings)
        rows += stride(from: 0, to: grid.count, by: 2).map { Array(grid[$0..<min($0 + 2, grid.count)]) }
        if showsCompatibility { rows.append([.report]) }
        rows.append([.favorite, .rename, .homeScreen, .delete])
        if landscapeLayout { rows.append([.close]) }
        return rows
    }

    /// Something open over the page that doesn't take the controller itself: B closes it, and nothing else reaches the
    /// page under it (A used to start the game behind an open sheet).
    private var padCoveringCloser: (() -> Void)? {
        if playing != nil || decryption != nil || n3dsDecryption != nil { return {} }
        if confirmDelete { return { confirmDelete = false } }
        if renaming != nil { return { renaming = nil } }
        if confirmMoveAddOn { return { confirmMoveAddOn = false } }
        if vitaFormatAlert { return { vitaFormatAlert = false } }
        if encrypted3DS { return { encrypted3DS = false } }
        if missingSaturnBIOSAlert != nil { return { missingSaturnBIOSAlert = nil } }
        if showShortcutHelp { return { showShortcutHelp = false } }
        if showVitaSystemFiles { return { showVitaSystemFiles = false } }
        if showPhotoPicker { return { showPhotoPicker = false } }
        // These take the controller themselves while they are open; this is only the fallback.
        if showSaveFiles { return { showSaveFiles = false } }
        if showAddOns { return { showAddOns = false } }
        if showPreferences { return { showPreferences = false } }
        if showCoverPicker { return { showCoverPicker = false } }
        if showProOffer { return { showProOffer = false } }
        if paywallFeature != nil { return { paywallFeature = nil } }
        return nil
    }

    private func handlePad(_ command: PadCommand) {
        guard let game else { return }
        if let close = padCoveringCloser {
            if command == .back { close() }
            return
        }
        switch command {
        case .back: dismiss(); return
        case .favorite: library.toggleFavorite(game); return
        default: break
        }
        let rows = padRows(game)
        let order = rows.flatMap { $0 }
        guard let current = padFocus, let index = order.firstIndex(of: current) else {
            // The first direction shows the ring, on Play. A before that plays, as it always has.
            switch command {
            case .up, .down, .left, .right: padFocus = order.first
            case .confirm: play()
            default: break
            }
            return
        }
        switch command {
        case .up: padFocus = order[max(index - 1, 0)]
        case .down: padFocus = order[min(index + 1, order.count - 1)]
        case .left, .right:
            let step = command == .right ? 1 : -1
            switch current {
            case .controls: stepMapping(game, by: step)
            case .artwork: stepCoverStyle(by: step)
            default:
                guard let row = rows.first(where: { $0.contains(current) }), let at = row.firstIndex(of: current) else { break }
                padFocus = row[min(max(at + step, 0), row.count - 1)]
            }
        case .confirm: activate(current, game: game)
        default: break
        }
    }

    /// A on the focused control: what a tap on it does. The two menus get their most useful choice, since a SwiftUI menu
    /// can't be opened from code: Controls moves to the next profile, Artwork looks for artwork.
    private func activate(_ focus: PadFocus, game: Game) {
        switch focus {
        case .play: play()
        case .addBIOS:
            if game.system == .saturn { pickingSaturnBIOS = true } else { pickingPS2BIOS = true }
        case .moveAddOn:
            padConfirm = PadConfirmation(
                title: "Move it to its game?",
                message: "The file moves into Texel’s updates and DLC for its game, and this entry leaves your library. The game itself isn’t touched.",
                confirmTitle: "Move") { moveMisfiledSwitchAddOn() }
        case .notNow:
            UserDefaults.standard.set(true, forKey: MisfiledSwitchAddOn.dismissedKey(gameID))
            misfiledSwitch = nil
            padFocus = .play
        case .vitaOptions: withAnimation { showVitaOptions.toggle() }
        case .controls: stepMapping(game, by: 1)
        case .artwork: findCover(game)
        case .saveFiles: showSaveFiles = true
        case .addOns: showAddOns = true
        case .settings: showPreferences = true
        case .report: reportRequest += 1
        case .favorite: library.toggleFavorite(game)
        case .rename: renaming = game
        case .homeScreen: showShortcutHelp = true
        case .delete:
            padConfirm = PadConfirmation(title: "Delete this game and its files?", confirmTitle: "Delete", destructive: true) {
                library.delete(game)
                dismiss()
            }
        case .close: dismiss()
        }
    }

    /// The Controls menu's choices in order (the console's profile, then this console's profiles), one step at a time.
    /// A profile of its own needs Pro: without it the paywall opens, as in the menu.
    private func stepMapping(_ game: Game, by step: Int) {
        let choices: [MappingProfile?] = [nil] + mappings.profiles(for: game.system).map(Optional.some)
        guard choices.count > 1 else { return }
        let current = pro.isPro ? mappings.choice(for: game)?.id : nil
        let index = choices.firstIndex { $0?.id == current } ?? 0
        guard let next = choices[(index + step + choices.count) % choices.count] else {
            mappings.setChoice(nil, for: game)
            return
        }
        if pro.isPro { mappings.setChoice(next, for: game) } else { paywallFeature = .mapping }
    }

    /// The Artwork menu's cover styles, one step at a time: wide, box, tall.
    private func stepCoverStyle(by step: Int) {
        let kinds: [ArtKind] = [.wide, .box, .portrait]
        let index = kinds.firstIndex(of: coverKind) ?? 0
        withAnimation { styleChoice.wrappedValue = kinds[(index + step + kinds.count) % kinds.count].rawValue }
    }

    /// The controller's legend, once the controller has moved the focus: what A, the d-pad, B and Y do here.
    @ViewBuilder
    private func padHints(_ game: Game) -> some View {
        if let focus = padFocus {
            let hints: [(String, String)] = switch focus {
            case .controls: [("◀ ▶", mappings.active(for: game, isPro: pro.isPro)?.name ?? "Standard"), ("A", "Next"), ("B", "Close")]
            case .artwork:
                [("◀ ▶", coverKind == .box ? "Box art" : coverKind == .portrait ? "Tall art" : "Wide art"),
                 ("A", "Find artwork automatically"), ("B", "Close")]
            case .play: [("A", "Play"), ("Y", "Favorite"), ("B", "Close")]
            default: [("A", "Select"), ("Y", "Favorite"), ("B", "Close")]
            }
            PadHintBar(hints: hints)
                .padding(.horizontal, 16)
                .frame(height: 44)
                .glassCard(cornerRadius: 22)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("detail.padHints")
        }
    }

    private func play() { play(from: nil) }

    /// The Saves screen has closed: the game starts from the save chosen there, after the same checks as Play.
    private func startChosenSave() {
        guard let save = saveToStart else { return }
        saveToStart = nil
        play(from: save)
    }

    private func play(from save: SaveSlot?) {
        guard let game else { return }
        switch GameStart.check(game, library: library) {
        case .ready:
            GameStart.savedMoment = save
            heldLastPlayed = .some(game.lastPlayedAt)
            GameStart.begin(game, library: library, cloudSync: cloudSync, token: playbackToken)
            playing = game
        case .ps2BIOS:
            // PS2 needs the player's BIOS in this version (see `notices`): the button doesn't start the slow core.
            biosMessage = "Add your PS2 BIOS to play this game. It's a 4 MB .bin file dumped from your own PS2."
        case .n3dsDecryption:
            // Texel's 3DS engine can't open encrypted games: with the player's keys Texel decrypts the game here, once,
            // then starts it; without them it explains how to add them. It has no loader for .cia files either: a .cia
            // that isn't encrypted becomes its .cxi the same way, without keys.
            if let job = N3DSDecryptionJob.prepare(launchFile: library.fileURL(for: game), title: game.displayTitle) {
                job.start()
                n3dsDecryption = job
            } else {
                encrypted3DS = true
            }
        case .vitaDecryption:
            // A protected folder with its license and the player's keys is decrypted here, then starts. Anything
            // else (a .pkg, no license, no keys) opens the Vita options, which say what's missing.
            if let job = VitaDecryptionJob.prepare(launchFile: library.fileURL(for: game), title: game.displayTitle) {
                job.start()
                decryption = job
            } else {
                vitaFormatAlert = true
                withAnimation { showVitaOptions = true; showCoreNotice = true }
            }
        case .saturnBIOS(let missing):
            missingSaturnBIOSAlert = missing
        case .unavailable:
            // Not counted as played: the core isn't in this build, or it's a demo entry.
            withAnimation { showCoreNotice = true }
        }
    }

    private func secondary(_ title: String, _ symbol: String, focus: PadFocus, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                Text(title.localized).font(.caption).lineLimit(2).minimumScaleFactor(0.75)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 4)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 64)
            .glassCard(cornerRadius: 18)
            .focusRing(padFocus == focus, cornerRadius: 18)
        }
        .buttonStyle(.plain)
        .id(focus)
    }
}

/// Explains how to put one game on the Home Screen with its own picture, using the Shortcuts app.
private struct ShortcutHelpSheet: View {
    let game: Game
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private var link: String { "texel://game/\(game.id.uuidString)" }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("Open Shortcuts and create a new shortcut.", systemImage: "1.circle.fill")
                    Label("Add the Texel action Open Game and choose \(game.displayTitle).", systemImage: "2.circle.fill")
                    Label("Tap Share, then Add to Home Screen. Pick a name and your own image there.", systemImage: "3.circle.fill")
                } footer: {
                    Text("The icon opens \(game.displayTitle) directly.")
                }
                Section("Direct link") {
                    Text(link).font(Theme.mono(12)).textSelection(.enabled)
                    Button("Copy link") { UIPasteboard.general.string = link }
                }
                Section {
                    Button("Open Shortcuts") {
                        if let url = URL(string: "shortcuts://create-shortcut") { openURL(url) }
                    }
                }
            }
            .navigationTitle("Add to Home Screen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The game's artwork, blurred, behind the whole page, edge to edge.
private struct GameBackdrop: View {
    let game: Game

    var body: some View {
        GeometryReader { geo in
            // Oversized so the blur's soft edges fall off screen whatever the artwork's own shape.
            GameArtwork(game: game, showsTitle: false, art: .wide)
                .frame(width: geo.size.width * 1.6, height: geo.size.height * 1.6)
                .blur(radius: 44)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .opacity(0.55)
        .overlay(LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
        .clipped()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Lays chips out left to right and wraps to a new line when the row is full.
/// The game's settings two to a row, laid out with the rest of the page. A LazyVGrid here kept its old place when the
/// details above it changed height ("Played now" after a game), so on the open iPhone Duo Play slid over these buttons.
private struct TwoColumns: Layout {
    var spacing: CGFloat = 10

    private func column(_ width: CGFloat) -> CGFloat { max((width - spacing) / 2, 0) }

    private func rowHeights(width: CGFloat, subviews: Subviews) -> [CGFloat] {
        stride(from: 0, to: subviews.count, by: 2).map { start in
            subviews[start..<min(start + 2, subviews.count)]
                .map { $0.sizeThatFits(ProposedViewSize(width: column(width), height: nil)).height }
                .max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 360
        let heights = rowHeights(width: width, subviews: subviews)
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(heights.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = column(bounds.width)
        var y = bounds.minY
        for (row, height) in rowHeights(width: bounds.width, subviews: subviews).enumerated() {
            for slot in 0..<2 where row * 2 + slot < subviews.count {
                subviews[row * 2 + slot].place(at: CGPoint(x: bounds.minX + CGFloat(slot) * (width + spacing), y: y),
                                               proposal: ProposedViewSize(width: width, height: height))
            }
            y += height + spacing
        }
    }
}

private struct ChipFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].items.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width, !rows[rows.count - 1].items.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.items.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}

/// A Switch library entry that is really an update or DLC, and the title of its game when the library has it.
struct MisfiledSwitchAddOn: Equatable {
    let titleID: UInt64
    let kind: SwitchPackage.Kind
    let gameTitle: String?

    static func dismissedKey(_ id: UUID) -> String { "switch.misfiledAddOn.dismissed." + id.uuidString }
    /// What each entry turned out to be this launch (nil inside: a game, or unknown).
    @MainActor static var checked: [UUID: (titleID: UInt64, kind: SwitchPackage.Kind)?] = [:]
}
