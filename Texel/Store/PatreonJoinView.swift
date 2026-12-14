import SwiftUI

/// Support Texel: what a Patreon membership gives, a link to join on Patreon, Texel Pro as the in-app alternative,
/// and sign-in for people who are already patrons. Opened from Settings › Texel Labs and Settings on the US App Store
/// only; callers check `PatreonMembership.showsPatreon`.
struct PatreonJoinView: View {
    @Environment(ProStore.self) private var pro
    @Environment(PatreonMembership.self) private var patreon
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 40
    @State private var showPaywall = false
    @State private var height: CGFloat = 900

    /// "$3", in the US dollars Patreon charges on the US storefront.
    static func dollars(_ tier: PatreonTier) -> String {
        (Decimal(tier.cents) / 100).formatted(.currency(code: "USD").precision(.fractionLength(0)))
    }

    /// "7 days free, then $3 a month": the Supporter tier's free trial and price.
    static var trialLine: String {
        String(format: "%lld days free, then %@ a month".localized, PatreonConfig.trialDays, dollars(.supporter))
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            LinearGradient(colors: [Color(hex: 0x1C1A3D), Color(hex: 0x0F1322), Theme.graphite],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    PatreonHero()
                        .frame(height: heroHeight)
                    intro
                    perks
                    tiers
                    // At accessibility sizes the buttons would cover most of the screen, so they scroll with the rest.
                    if typeSize.isAccessibilitySize { actions }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !typeSize.isAccessibilitySize {
                    actions
                        .frame(maxWidth: 560)
                        .padding(.horizontal, 20)
                        .padding(.top, 14)
                        .padding(.bottom, 6)
                        .frame(maxWidth: .infinity)
                        .background {
                            Rectangle().fill(Color(hex: 0x0B0E19).opacity(0.86)).background(.ultraThinMaterial)
                                .overlay(alignment: .top) { Divider().overlay(.white.opacity(0.08)) }
                                .ignoresSafeArea()
                        }
                }
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .background(.ultraThinMaterial, in: Circle())
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .padding(.top, 20)
            .padding(.trailing, 26)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .foregroundStyle(Theme.wafer)
        .preferredColorScheme(.dark)
        // On iPad the default form sheet is too short for the hero, the perks and the buttons together.
        .presentationSizing(.page)
        .onAppear { patreon.message = nil }
        .sheet(isPresented: $showPaywall) { PaywallView(highlight: .labs) }
        .accessibilityIdentifier("patreon.join.view")
    }

    /// A shorter hero on short screens (the open iPhone Duo, landscape) so the perks start above the buttons.
    private var heroHeight: CGFloat {
        typeSize.isAccessibilitySize || height < 760 ? 140 : 210
    }

    // MARK: Text

    private var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Support Texel")
                .font(.system(size: titleSize, weight: .bold, design: .rounded))
                .latinTracking(-1.2)
                .accessibilityAddTraits(.isHeader)
            Text("Become a patron to keep Texel growing, try new features first and help choose what Texel fixes next.")
                .font(.body)
                .foregroundStyle(Theme.wafer.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private struct Perk: Identifiable {
        let symbol: String
        let color: Color
        let title: String
        let detail: String
        var id: String { title }
    }

    private let perkList = [
        Perk(symbol: "flask.fill", color: Theme.v, title: "New features first",
             detail: "Try new features while they are still being tested, like PS2 speed-ups for any game."),
        Perk(symbol: "checklist", color: Color(hex: 0x7FA2FF), title: "Vote on what's next",
             detail: "Help choose the next game Texel fixes."),
        Perk(symbol: "heart.text.square.fill", color: Theme.rose, title: "Your name in Supporters",
             detail: "Only if you turn it on. You can hide it at any time."),
        Perk(symbol: "sparkles", color: Color(hex: 0xB59BFF), title: "Texel Pro included",
             detail: "Insider and Champion memberships also unlock Texel Pro."),
    ]

    private var perks: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(perkList.enumerated()), id: \.element.id) { index, perk in
                if index > 0 { Divider().overlay(.white.opacity(0.08)).padding(.leading, 58) }
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: perk.symbol)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(perk.color)
                        .frame(width: 40, height: 40)
                        .background(perk.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(perk.title.localized).font(.headline)
                        Text(perk.detail.localized).font(.subheadline).foregroundStyle(Theme.wafer.opacity(0.72))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 4)
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: Tiers

    private var tiers: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Memberships")
                .font(.title3.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                ForEach(PatreonTier.allCases, id: \.self) { tier in tierTile(tier) }
            }
            Text("Payment and cancellation are handled by Patreon, not Apple.")
                .font(.footnote)
                .foregroundStyle(Theme.wafer.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tierTile(_ tier: PatreonTier) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let current = patreon.state.tier == tier
        return VStack(alignment: .leading, spacing: 4) {
            Text(tier.title.localized)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(String(format: "%@ a month".localized, Self.dollars(tier)))
                .font(.headline.monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.7)
            Text((tier.unlocksPro ? "Labs and Texel Pro" : "Texel Labs").localized)
                .font(.footnote)
                .foregroundStyle(tier.unlocksPro ? Color(hex: 0xB59BFF) : Theme.v)
                .fixedSize(horizontal: false, vertical: true)
            if tier == .supporter {
                Text(String(format: "%lld days free".localized, PatreonConfig.trialDays))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.graphite)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Theme.v, in: Capsule())
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(shape.fill(.white.opacity(current ? 0.1 : 0.045)))
        .overlay { shape.strokeBorder(current ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(.white.opacity(0.13)), lineWidth: current ? 1.7 : 1) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    // MARK: Buttons

    @ViewBuilder private var actions: some View {
        VStack(spacing: 10) {
            if case .active(let tier) = patreon.state {
                thanks(tier)
            } else {
                joinButton
                if !pro.isPro { proButton }
                signIn
            }
            if let message = patreon.message {
                Text(message.localized)
                    .font(.footnote)
                    .foregroundStyle(Theme.wafer.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("patreon.message")
            }
        }
    }

    private var joinButton: some View {
        Button { openURL(PatreonConfig.pageURL) } label: {
            pill(symbol: "heart.fill", title: "Join on Patreon", detail: Self.trialLine, trailing: "arrow.up.forward")
                .foregroundStyle(.white)
                .background(Theme.brand, in: Capsule())
                .overlay { Capsule().strokeBorder(.white.opacity(0.22)) }
                .shadow(color: Theme.u.opacity(0.35), radius: 14, y: 6)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens Texel's Patreon page in Safari.")
        .accessibilityIdentifier("patreon.join")
    }

    private var proButton: some View {
        Button { showPaywall = true } label: {
            pill(symbol: "sparkles", title: "Texel Pro in the app", detail: proDetail, trailing: "chevron.forward")
                .foregroundStyle(Theme.graphite)
                .background(Theme.wafer, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("patreon.pro")
    }

    /// The real App Store price of the monthly plan, once StoreKit has it.
    private var proDetail: String {
        if let monthly = pro.monthly { return String(format: "%@ a month".localized, monthly.displayPrice) }
        return "Monthly, yearly or lifetime".localized
    }

    private func pill(symbol: String, title: LocalizedStringKey, detail: String, trailing: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(verbatim: detail).font(.subheadline).opacity(0.8)
            }
            .lineLimit(2)
            .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            Image(systemName: trailing)
                .font(.body.weight(.bold))
                .opacity(0.75)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, minHeight: 62)
        .contentShape(Capsule())
    }

    @ViewBuilder private var signIn: some View {
        if patreon.signInAvailable {
            Button {
                Task { await patreon.signIn() }
            } label: {
                HStack(spacing: 8) {
                    if patreon.signingIn { ProgressView().controlSize(.small) }
                    Text("Already a patron? Sign in")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.v)
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.plain)
            .disabled(patreon.signingIn)
            .accessibilityIdentifier("patreon.signIn")
        }
    }

    private func thanks(_ tier: PatreonTier) -> some View {
        VStack(spacing: 12) {
            Label {
                Text(String(format: "Thank you! Your %@ membership is active.".localized, tier.title.localized))
            } icon: {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.v)
            }
            .font(.headline)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { dismiss() } label: {
                Text("Done")
                    .font(.headline)
                    .foregroundStyle(Theme.graphite)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(Theme.v, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("patreon.done")
        }
    }
}

/// The top of Support Texel: the Texel mark on the brand sweep, held in rings of light, with a heart beside it.
struct PatreonHero: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        ZStack {
            Theme.brand
            // Darken the sweep so the mark's own colours stand out against it.
            LinearGradient(colors: [Theme.graphite.opacity(0.15), Theme.graphite.opacity(0.55)],
                           startPoint: .top, endPoint: .bottom)
            GeometryReader { proxy in
                let side = min(proxy.size.width, proxy.size.height)
                ZStack {
                    ForEach(0..<4) { ring in
                        Circle()
                            .strokeBorder(.white.opacity(0.16 - Double(ring) * 0.035), lineWidth: 1)
                            .frame(width: side * (0.78 + CGFloat(ring) * 0.42), height: side * (0.78 + CGFloat(ring) * 0.42))
                    }
                    RadialGradient(colors: [.white.opacity(0.32), .white.opacity(0)], center: .center,
                                   startRadius: 0, endRadius: side * 0.42)
                    TexelMark()
                        .frame(width: side * 0.52, height: side * 0.52)
                        .shadow(color: Theme.graphite.opacity(0.35), radius: 12, y: 6)
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "heart.fill")
                                .font(.system(size: side * 0.1, weight: .bold))
                                .foregroundStyle(.white)
                                .symbolEffect(.breathe, options: .repeat(.continuous))
                                .frame(width: side * 0.21, height: side * 0.21)
                                .background(Theme.rose, in: Circle())
                                .overlay { Circle().strokeBorder(.white, lineWidth: 3) }
                                .shadow(color: Theme.rose.opacity(0.6), radius: 12)
                                .offset(x: side * 0.07, y: side * 0.04)
                        }
                }
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.14)) }
        .accessibilityHidden(true)
    }
}

/// Settings › Texel Labs: the card that opens Support Texel. Shown only on the US storefront.
struct PatreonJoinCard: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: "heart.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(Theme.brand, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Support Texel on Patreon").font(.headline).foregroundStyle(.primary)
                    Group {
                        Text(verbatim: PatreonJoinView.trialLine)
                        Text("Every tier unlocks Labs.")
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("labs.patreonJoin")
    }
}
