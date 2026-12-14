import SwiftUI
import UIKit

/// Texel's Home Screen icons: the main one, and five colours of it with Texel Pro. The alternates are app icon sets in
/// Assets.xcassets/AppIcons, listed in project.yml's ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES; they and their
/// previews are made by Tools/make_alternate_icons.swift.
enum AppIconChoice: String, CaseIterable, Identifiable {
    case texel, sunset, forest, graphite, rose, daylight

    var id: Self { self }

    /// The name `setAlternateIconName` takes; nil for the main icon.
    var iconName: String? {
        switch self {
        case .texel: nil
        case .sunset: "TexelSunset"
        case .forest: "TexelForest"
        case .graphite: "TexelGraphite"
        case .rose: "TexelRose"
        case .daylight: "TexelDaylight"
        }
    }

    var title: String {
        switch self {
        case .texel: "Texel"
        case .sunset: "Sunset"
        case .forest: "Forest"
        case .graphite: "Graphite"
        case .rose: "Rose"
        case .daylight: "Daylight"
        }
    }

    /// The image set with this icon's rounded preview.
    var previewName: String { "AppIconPreview" + (iconName ?? "Texel") }

    /// The alternates come with Texel Pro.
    var isPro: Bool { self != .texel }

    /// The choice for the icon iOS shows now (`UIApplication.alternateIconName`).
    static func current(_ alternateIconName: String?) -> Self {
        allCases.first { $0.iconName == alternateIconName } ?? .texel
    }
}

/// Settings › App icon: previews of every icon; choosing one changes the Home Screen icon. Without Pro the
/// alternates carry a Pro badge and open the paywall.
struct AppIconPicker: View {
    @Environment(ProStore.self) private var pro
    @State private var current = AppIconChoice.current(UIApplication.shared.alternateIconName)
    @State private var showPaywall = false
    @State private var failure: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 16)], spacing: 22) {
                    ForEach(AppIconChoice.allCases) { choice in
                        tile(choice)
                    }
                }
                Text((pro.isPro ? "iOS confirms the change with a message." : "The colours come with Texel Pro. iOS confirms the change with a message.").localized)
                    .font(.footnote).foregroundStyle(.secondary)
                if let failure { Text(verbatim: failure).font(.footnote).foregroundStyle(.red) }
            }
            .padding(20)
        }
        .softScrollEdges()
        .navigationTitle("App icon")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showPaywall) { PaywallView(highlight: .appIcons) }
        .onAppear { current = AppIconChoice.current(UIApplication.shared.alternateIconName) }
    }

    private func tile(_ choice: AppIconChoice) -> some View {
        let selected = choice == current
        let locked = choice.isPro && !pro.isPro
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return Button { choose(choice) } label: {
            VStack(spacing: 8) {
                Image(choice.previewName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 80, height: 80)
                    .padding(4)
                    .overlay(shape.strokeBorder(Theme.brand, lineWidth: selected ? 3 : 0))
                    .overlay(alignment: .topTrailing) {
                        if locked { ProBadge().offset(x: 6, y: -6) }
                    }
                HStack(spacing: 4) {
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.v) }
                    Text(choice.title.localized).font(.footnote.weight(selected ? .semibold : .regular))
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(choice.title.localized))
        .accessibilityValue(locked ? Text("Texel Pro") : Text(""))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("appIcon." + choice.rawValue)
    }

    private func choose(_ choice: AppIconChoice) {
        if choice.isPro && !pro.isPro {
            showPaywall = true
            return
        }
        guard choice != current else { return }
        guard UIApplication.shared.supportsAlternateIcons else {
            failure = "This device can't change Texel's icon.".localized
            return
        }
        failure = nil
        Task { @MainActor in
            do {
                try await UIApplication.shared.setAlternateIconName(choice.iconName)
                current = choice
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
