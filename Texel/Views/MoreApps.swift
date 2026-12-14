import SwiftUI

/// Settings, near the end: IntraPixel's other apps in a row that drifts sideways, each opening its App Store page.
/// The same list and icons as the GTA 6 guide's "More from IntraPixel" (icons bundled in Assets.xcassets/MoreApps).
struct MoreAppsSection: View {
    struct App: Identifiable {
        let id: Int
        let name: String
        var url: URL { URL(string: "https://apps.apple.com/app/id\(id)")! }
        var icon: String { "MoreApps/app-\(id)" }
    }

    static let apps: [App] = [
        App(id: 6835128504, name: "GTA 6 Guide"),
        App(id: 6820194843, name: "DexFold"),
        App(id: 6817450309, name: "FleetFold"),
        App(id: 6826882539, name: "Faro"),
        App(id: 6791755725, name: "Grocerly"),
        App(id: 6809305101, name: "NotionShare"),
        App(id: 6794347301, name: "GradeKey"),
        App(id: 6795350733, name: "iSeating"),
        App(id: 6801885112, name: "ESMANDAU"),
    ]

    /// The row drifts left at a slow, constant speed and loops forever: the list is drawn three times side by side,
    /// and the offset wraps by one list's width, so the seam never shows. A swipe moves the row by hand; when the
    /// finger lifts, the drift carries on from there. With Reduce Motion the row stays still and only moves by swipe.
    @State private var anchorOffset: CGFloat = 0
    @State private var anchorDate = Date.now
    @State private var dragTranslation: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Points per second. About one app every four seconds.
    static let speed: CGFloat = 26
    static let itemWidth: CGFloat = 88
    static let spacing: CGFloat = 18
    /// The width of one full list, icon plus gap for each app: the loop's length.
    static var period: CGFloat { CGFloat(apps.count) * (itemWidth + spacing) }

    /// How far the row has moved at `date`, before wrapping.
    private func offset(at date: Date) -> CGFloat {
        if let dragTranslation { return anchorOffset - dragTranslation }
        let drift = reduceMotion ? 0 : CGFloat(date.timeIntervalSince(anchorDate)) * Self.speed
        return anchorOffset + drift
    }

    var body: some View {
        Section {
            TimelineView(.animation(paused: reduceMotion || dragTranslation != nil)) { context in
                let raw = offset(at: context.date)
                let wrapped = raw - (raw / Self.period).rounded(.down) * Self.period
                Color.clear
                    .frame(height: 116)
                    .overlay(alignment: .leading) {
                        HStack(alignment: .top, spacing: Self.spacing) {
                            ForEach(0..<3, id: \.self) { copy in
                                ForEach(Self.apps) { app in
                                    tile(app)
                                        // VoiceOver reads each app once.
                                        .accessibilityHidden(copy > 0)
                                }
                            }
                        }
                        .fixedSize()
                        .offset(x: -wrapped)
                    }
                    .clipped()
                    .contentShape(Rectangle())
            }
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        if dragTranslation == nil {
                            anchorOffset = offset(at: .now)
                        }
                        dragTranslation = value.translation.width
                    }
                    .onEnded { value in
                        anchorOffset -= value.translation.width
                        anchorDate = .now
                        dragTranslation = nil
                    }
            )
            .listRowInsets(EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings.moreApps")
        } header: {
            Text("More from IntraPixel")
        }
    }

    private func tile(_ app: App) -> some View {
        Link(destination: app.url) {
            VStack(spacing: 8) {
                Image(app.icon)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 76, height: 76)
                    .clipShape(.rect(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
                Text(verbatim: app.name)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(width: Self.itemWidth)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: app.name))
        .accessibilityHint(Text("Opens the App Store"))
    }
}

/// The very end of Settings: a small signature, with the light-blue Puerto Rico flag after "Love".
/// The line stays in English in every language, like a signature.
struct MadeInPuertoRico: View {
    var body: some View {
        Section {
            HStack(spacing: 6) {
                Text(verbatim: "From Puerto Rico with Love")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                Image("PuertoRicoFlag")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 13)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(verbatim: "From Puerto Rico with Love"))
            .accessibilityIdentifier("settings.puertoRico")
        }
    }
}
