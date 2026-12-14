import SwiftUI

/// The names on Settings › Supporters, from the server's `/texel/supporters.json`. Only people who chose to be listed.
struct SupporterList: Decodable, Equatable {
    struct Supporter: Decodable, Equatable, Identifiable {
        let name: String
        let tier: String?
        var id: String { name + (tier ?? "") }
        var highlighted: Bool { tier == PatreonTier.champion.rawValue }
    }

    let supporters: [Supporter]

    static func load(from url: URL = PatreonConfig.supportersURL, session: URLSession = .shared) async -> [Supporter]? {
        var request = URLRequest(url: url, cachePolicy: .reloadRevalidatingCacheData, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return decode(data)
    }

    static func decode(_ data: Data) -> [Supporter]? {
        guard let list = try? JSONDecoder().decode(SupporterList.self, from: data) else { return nil }
        let names = list.supporters.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        // Champions first, then everyone else, each alphabetically.
        return names.sorted { ($0.highlighted ? 0 : 1, $0.name.lowercased()) < ($1.highlighted ? 0 : 1, $1.name.lowercased()) }
    }
}

struct SupportersView: View {
    @Environment(PatreonMembership.self) private var patreon
    @State private var supporters: [SupporterList.Supporter]?
    @State private var loading = false
    @State private var updatingName = false

    var body: some View {
        Form {
            Section {
                Text("Thank you to everyone who supports Texel.")
                    .font(.headline)
                    .accessibilityIdentifier("supporters.thanks")
                if loading {
                    HStack { Text("Loading"); Spacer(); ProgressView() }
                } else if supporters?.isEmpty ?? true {
                    Button("Try again") { Task { await load() } }
                        .accessibilityIdentifier("supporters.retry")
                }
            }
            if let supporters, !supporters.isEmpty {
                Section {
                    ForEach(supporters) { supporter in
                        HStack {
                            Text(verbatim: supporter.name)
                            if supporter.highlighted {
                                Spacer()
                                Image(systemName: "star.fill").foregroundStyle(Theme.v).accessibilityLabel("Champion")
                            }
                        }
                    }
                }
            }
            if patreon.unlocksLabs {
                Section {
                    Toggle(isOn: Binding(get: { patreon.showsName }, set: { show in
                        updatingName = true
                        Task {
                            await patreon.setShowsName(show)
                            updatingName = false
                            await load()
                        }
                    })) {
                        Text("Show my name")
                    }
                    .disabled(updatingName)
                    .accessibilityIdentifier("supporters.showName")
                } footer: {
                    Text("Your name appears in this list for everyone who uses Texel. You can turn it off at any time.")
                }
            }
        }
        .navigationTitle("Supporters")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true
        supporters = await SupporterList.load() ?? []
        loading = false
    }
}
