import SwiftUI

/// Settings › Texel Labs: features still being tested, unlocked by Texel Pro (and, on the US App Store, by a Patreon
/// membership, which is the only place the app mentions Patreon).
struct TexelLabsView: View {
    @Environment(ProStore.self) private var pro
    @Environment(PatreonMembership.self) private var patreon
    @State private var enabled: Set<TexelLabs.Feature> = Set(TexelLabs.Feature.allCases.filter { TexelLabs.isEnabled($0) })
    @State private var showPaywall = false
    @State private var report: DeveloperContact.Kind?

    private var unlocked: Bool { TexelLabs.isUnlocked(isPro: pro.isPro, isPatron: patreon.unlocksLabs) }

    var body: some View {
        Form {
            Section {
                banner
                if !unlocked {
                    Button { showPaywall = true } label: {
                        Label("Unlock with Texel Pro", systemImage: "sparkles")
                    }
                    .accessibilityIdentifier("labs.unlockPro")
                }
            } footer: {
                Text("These features are still being tested. They may change, move into Texel for everyone, or go away.")
            }
            if patreon.showsPatreon {
                Section { PatreonRows() }
            }
            Section("Features") {
                ForEach(TexelLabs.listed) { feature in row(feature) }
            }
            Section {
                Button { report = .labs } label: { Label("Report a problem", systemImage: "ladybug") }
                    .accessibilityIdentifier("labs.report")
            } footer: {
                Text("Opens an email to the developer with your device details and which Labs features are on. Nothing is sent until you send it.")
            }
        }
        .modifier(DeveloperContactActions(request: $report))
        .sheet(isPresented: $showPaywall) { PaywallView(highlight: .labs) }
        .navigationTitle("Texel Labs")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("labs.form")
    }

    private var banner: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "flask.fill")
                .font(.title2)
                .foregroundStyle(Theme.v)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Texel Labs").font(.headline)
                Group {
                    if unlocked {
                        Text("Labs is unlocked. Thank you for supporting Texel.")
                    } else if patreon.showsPatreon {
                        Text("Texel Pro or a Patreon membership unlocks Labs")
                    } else {
                        Text("Texel Pro unlocks Labs")
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("labs.banner")
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func row(_ feature: TexelLabs.Feature) -> some View {
        let text = VStack(alignment: .leading, spacing: 3) {
            // Titles wrap instead of being cut off (the PS2 Metal row in Japanese).
            Text(feature.title.localized).fixedSize(horizontal: false, vertical: true)
            Text(feature.detail.localized).font(.caption).foregroundStyle(.secondary)
            if feature.appliesAtLaunch {
                Text("Takes effect the next time Texel opens.").font(.caption).foregroundStyle(Theme.v)
            }
        }
        if unlocked {
            Toggle(isOn: Binding(get: { enabled.contains(feature) }, set: { on in
                TexelLabs.setEnabled(feature, on)
                if on { enabled.insert(feature) } else { enabled.remove(feature) }
            })) {
                Label { text } icon: { Image(systemName: feature.symbol) }
            }
            .accessibilityIdentifier("labs.toggle." + feature.rawValue)
        } else {
            Button { showPaywall = true } label: {
                HStack {
                    Label { text } icon: { Image(systemName: feature.symbol) }
                    Spacer()
                    ProBadge()
                }
            }
            .foregroundStyle(.primary)
            .accessibilityIdentifier("labs.locked." + feature.rawValue)
        }
    }
}

/// The Patreon part of Texel Labs: a card that opens Support Texel while signed out, the membership and sign-out once
/// signed in. Only ever shown on the US storefront (`PatreonMembership.showsPatreon`).
struct PatreonRows: View {
    @Environment(PatreonMembership.self) private var patreon
    @State private var showJoin = Self.openAtLaunch

    /// Test hook: `-showSettings -openLabs -openPatreonJoin` opens Support Texel (screenshots, UI checks).
    #if DEBUG
    private static let openAtLaunch = ProcessInfo.processInfo.arguments.contains("-openPatreonJoin")
    #else
    private static let openAtLaunch = false
    #endif

    var body: some View {
        Group {
            switch patreon.state {
            case .active(let tier):
                LabeledContent {
                    Label(tier.title.localized, systemImage: "checkmark.seal.fill")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(Theme.v)
                } label: {
                    Label("Patreon membership", systemImage: "heart.fill")
                }
                .accessibilityIdentifier("labs.patreonActive")
                Button("Sign out of Patreon", role: .destructive) { patreon.signOut() }
            case .inactive:
                LabeledContent("Patreon membership", value: "Not active".localized)
                PatreonJoinCard { showJoin = true }
                Button("Sign out of Patreon", role: .destructive) { patreon.signOut() }
            case .signedOut:
                PatreonJoinCard { showJoin = true }
            }
            if let message = patreon.message, !showJoin {
                Text(message.localized).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $showJoin) { PatreonJoinView() }
    }
}

/// Settings › Become a Patron: opens Support Texel. US storefront only; callers check `PatreonMembership.showsPatreon`.
struct BecomePatronButton: View {
    @State private var showJoin = false

    var body: some View {
        Button { showJoin = true } label: {
            Label("Become a Patron", systemImage: "heart.fill")
        }
        .accessibilityIdentifier("patreon.become")
        .sheet(isPresented: $showJoin) { PatreonJoinView() }
    }
}
