import SwiftUI

/// What changed in this version, shown once on the first launch after an update (not on a fresh install, where there
/// is nothing to compare with). Edit `items` and `version` for each release; the App Store notes in
/// `Config/AppStoreRelease.md` say the same in more words.
enum WhatsNew {
    struct Item: Identifiable {
        let symbol: String
        let title: String
        let detail: String
        var id: String { title }
    }

    static let version = "1.0.7"

    static let items: [Item] = [
        Item(symbol: "character.bubble.fill", title: "Texel in Arabic",
             detail: "The whole app, the help articles and game text translation now speak Arabic, laid out right to left."),
        Item(symbol: "hand.tap.fill", title: "Hold buttons",
             detail: "Tap a button once to keep it pressed and again to let go. Pick which ones in Game settings › Controller › Hold buttons."),
        Item(symbol: "arrow.up.left.and.arrow.down.right", title: "Stretch, Fit and Fill with touch controls",
             detail: "Choose how the picture fills the screen while you play with the on-screen controls, for every game or just one."),
        Item(symbol: "iphone.gen3", title: "iPhone Duo and Switch controls",
             detail: "Every skin uses the whole cover screen of the folded iPhone Duo, and the Switch touch controls gain L3 and R3."),
        Item(symbol: "pencil", title: "Rename games",
             detail: "Give any game your own name, and hide the name and size bar in the grid if you prefer."),
        Item(symbol: "speaker.wave.2.fill", title: "Game sound in Silent Mode",
             detail: "Turn it on in Settings to hear your games with Silent Mode on. Menus stay quiet."),
        Item(symbol: "gamecontroller.fill", title: "Controllers on iPad",
             detail: "A controller's buttons no longer open the game menu by accident, and the d-pad moves through the game menu the way it's laid out."),
        Item(symbol: "flask.fill", title: "Texel Labs, experimental",
             detail: "Export and import saves for Switch, Wii, Wii U, PSP and Vita, a touch screen mode for Switch, and sliding between buttons. They may not work with every game yet: tell us how they went with Report a problem or Send feedback, so they can leave Labs."),
        Item(symbol: "wrench.and.screwdriver.fill", title: "Fixes",
             detail: "PS1 games no longer close after a few minutes, Dreamcast games such as Crazy Taxi run at the right speed, and the game page fits an iPhone held sideways."),
        Item(symbol: "heart.fill", title: "Thanks",
             detail: "To u/Gecko420, u/Locow1992, u/jedels88, u/Anon_ymous1138, u/MRN1C3N1C3 and u/voeten for the ideas and reports."),
    ]

    private static let key = "whatsNew.lastShownVersion"

    /// True once per version for players who already used Texel. A fresh install records the version silently.
    @MainActor
    static func shouldShow(hasGames: Bool, defaults: UserDefaults = .standard, arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        // Device and UI test launches go straight to their game or screen.
        let testHooks = ["-openGame", "-playPath", "-importInbox", "-installSystemFile", "-forceTouchPad", "-skipWhatsNew", "-showWhatsNew"]
        if arguments.contains("-showWhatsNew") { return true }
        if arguments.contains(where: testHooks.contains) { return false }
        let shown = defaults.string(forKey: key)
        if shown == version { return false }
        if shown == nil && !hasGames {
            defaults.set(version, forKey: key)
            return false
        }
        return true
    }

    static func markShown(defaults: UserDefaults = .standard) {
        defaults.set(version, forKey: key)
    }
}

struct WhatsNewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showIdeas = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(format: "What's new in Texel %@".localized, WhatsNew.version))
                        .font(Theme.display(30))
                        .foregroundStyle(Theme.brand)
                    Text("Here's what changed in this update.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                }
                .padding(.top, 28)

                VStack(alignment: .leading, spacing: 18) {
                    ForEach(WhatsNew.items) { item in
                        HStack(alignment: .top, spacing: 14) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(Theme.v)
                                .frame(width: 40, height: 40)
                                .background(Theme.v.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title.localized)
                                    .font(.system(.headline, design: .rounded))
                                    .foregroundStyle(.white)
                                Text(item.detail.localized)
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.72))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(18)
                .glassCard(cornerRadius: 22)

                // Feature ideas: what players vote for decides what comes next (Settings › Help and feedback has it too).
                Button { showIdeas = true } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "lightbulb.max")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Theme.v)
                            .frame(width: 40, height: 40)
                            .background(Theme.v.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Have an idea for Texel?")
                                .font(.system(.headline, design: .rounded))
                                .foregroundStyle(.white)
                            Text("Vote for what comes next, or suggest a feature of your own.")
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.72))
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Suggest a feature")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.v)
                                .padding(.top, 2)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.forward").foregroundStyle(.white.opacity(0.4))
                    }
                    .padding(18)
                    .glassCard(cornerRadius: 22)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("whatsNew.suggestFeature")

                WhatsNewTips()
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 12)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        // The button sits in its own bar below the list, so the list scrolls up to it and never under it.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button {
                WhatsNew.markShown()
                dismiss()
            } label: {
                Text("Continue")
                    .font(.system(.headline, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(maxWidth: 420, minHeight: 52)
                    .background(Theme.brand, in: Capsule())
            }
            .accessibilityIdentifier("whatsNew.continue")
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity)
            .background(Theme.graphite)
            .overlay(alignment: .top) {
                LinearGradient(colors: [Theme.graphite.opacity(0), Theme.graphite], startPoint: .top, endPoint: .bottom)
                    .frame(height: 24)
                    .offset(y: -24)
                    .allowsHitTesting(false)
            }
        }
        .background(Theme.graphite.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showIdeas) { Group {
            NavigationStack {
                IdeasView()
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showIdeas = false } } }
            }
        }.texelEnvironment() }
        .onDisappear { WhatsNew.markShown() }
        // A or B is Continue; B closes Feature ideas when that is open over it.
        .onAppear {
            TexelObjects.shared?.pad.push("whats-new") { command in
                if showIdeas {
                    if command == .back { showIdeas = false }
                } else if command == .confirm || command == .back {
                    WhatsNew.markShown()
                    dismiss()
                }
            }
        }
        .onDisappear { TexelObjects.shared?.pad.pop("whats-new") }
    }
}


/// Tips, once per version under the changes: optional, never next to Texel Pro's plans (App Review read tips beside
/// the plans as subscription prices in another app), and never in the way of Continue. If the tips can't load, it
/// says so and offers Try again instead of an empty space.
private struct WhatsNewTips: View {
    @Environment(ProStore.self) private var store
    /// The thank-you (or a problem) shows only for a tip bought here, not for an older purchase's message.
    @State private var triedHere = false
    @State private var reloading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.rose)
                    .frame(width: 40, height: 40)
                    .background(Theme.rose.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Enjoying Texel?")
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(.white)
                    Text("Tips help keep Texel improving. They don't unlock anything.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.72))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if store.tips.isEmpty {
                HStack {
                    if store.didLoad && !reloading {
                        Text("Tips aren't available right now.").font(.footnote).foregroundStyle(.white.opacity(0.7))
                        Spacer()
                        Button("Try again") {
                            reloading = true
                            Task {
                                await store.loadProducts()
                                reloading = false
                            }
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.v)
                    } else {
                        ProgressView().tint(.white)
                        Text("Loading").font(.footnote).foregroundStyle(.white.opacity(0.7))
                    }
                }
                .frame(minHeight: 44)
            } else {
                HStack(spacing: 10) {
                    ForEach(store.tips, id: \.id) { tip in
                        Button {
                            triedHere = true
                            Task { await store.purchase(tip) }
                        } label: {
                            VStack(spacing: 4) {
                                Text(tip.displayName)
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.75))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                                if store.purchasing == tip.id {
                                    ProgressView().tint(.white)
                                } else {
                                    Text(tip.displayPrice)
                                        .font(.system(.headline, design: .rounded))
                                        .foregroundStyle(.white)
                                        .monospacedDigit()
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 58)
                            .background(Theme.v.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.v.opacity(0.35)))
                        }
                        .buttonStyle(.plain)
                        .disabled(store.purchasing != nil)
                        .accessibilityLabel("\(tip.displayName), \(tip.displayPrice)")
                    }
                }
            }
            if triedHere, let message = store.message {
                Text(message.localized)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.v)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .glassCard(cornerRadius: 22)
        .accessibilityIdentifier("whatsNew.tips")
    }
}
