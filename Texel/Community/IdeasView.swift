import SwiftUI

/// The feature-ideas board, shared by the list and the Suggest sheet: loading, votes and new ideas.
@MainActor @Observable
final class IdeasBoard {
    enum LoadState: Equatable {
        case loading, loaded
        case failed(String)
    }

    let api: FeedbackAPI
    private(set) var ideas: [Idea] = []
    private(set) var state: LoadState = .loading
    /// Ideas whose vote is on its way to the server.
    private(set) var voting: Set<Int> = []
    /// A vote that didn't go through, for an alert.
    var problem: String?

    init(api: FeedbackAPI) {
        self.api = api
    }

    func load(_ sort: FeedbackAPI.Sort) async {
        if ideas.isEmpty { state = .loading }
        do {
            ideas = try await api.ideas(sort: sort)
            state = .loaded
        } catch is CancellationError {
            // A newer load (another sort, pull to refresh) replaced this one.
        } catch {
            state = .failed((error as? FeedbackError ?? .offline).message)
        }
    }

    /// Adds this player's vote, or takes it back. The count changes at once and goes back if the server says no.
    @discardableResult
    func toggleVote(_ idea: Idea) async -> Bool {
        guard idea.status.takesVotes, !voting.contains(idea.id) else { return false }
        let adding = !idea.voted
        voting.insert(idea.id)
        defer { voting.remove(idea.id) }
        update(idea.id) { $0.voted = adding; $0.votes = max(0, $0.votes + (adding ? 1 : -1)) }
        do {
            let result = try await api.vote(idea.id, on: adding)
            update(idea.id) { $0.voted = result.voted; $0.votes = result.votes }
            return true
        } catch {
            update(idea.id) { $0.voted = idea.voted; $0.votes = idea.votes }
            if case .server(404, _)? = error as? FeedbackError {
                problem = "This idea isn't taking votes any more.".localized
            } else {
                problem = (error as? FeedbackError ?? .offline).message
            }
            return false
        }
    }

    func suggest(title: String, body: String) async throws {
        try await api.suggest(title: title, body: body)
    }

    func idea(_ id: Int) -> Idea? { ideas.first { $0.id == id } }

    private func update(_ id: Int, _ change: (inout Idea) -> Void) {
        guard let index = ideas.firstIndex(where: { $0.id == id }) else { return }
        change(&ideas[index])
    }
}

/// Settings › Help and feedback › Feature ideas: what players asked for, with votes, and a way to suggest one.
struct IdeasView: View {
    @State private var board: IdeasBoard
    @State private var sort: FeedbackAPI.Sort = .trending
    @State private var suggesting = false
    private let openSuggest: Bool
    private let draftTitle: String

    /// `startsSuggesting`: Settings › Send feedback opens the board with the Suggest sheet up.
    init(board: IdeasBoard? = nil, startsSuggesting: Bool = false) {
        _board = State(initialValue: board ?? IdeasBoard(api: .live))
        var open = startsSuggesting, title = ""
        #if DEBUG
        // Test hooks: `-openSuggestIdea` opens the Suggest sheet, `-suggestIdeaTitle <text>` types a title into it.
        let arguments = ProcessInfo.processInfo.arguments
        open = open || arguments.contains("-openSuggestIdea")
        if let at = arguments.firstIndex(of: "-suggestIdeaTitle"), at + 1 < arguments.count { title = arguments[at + 1] }
        #endif
        openSuggest = open
        draftTitle = title
    }

    var body: some View {
        List {
            Section {
                Picker("Sort", selection: $sort) {
                    ForEach(FeedbackAPI.Sort.allCases) { Text($0.title.localized).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("ideas.sort")
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))

            switch board.state {
            case .loading where board.ideas.isEmpty:
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Loading ideas…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 80)
                }
            case .failed(let message) where board.ideas.isEmpty:
                Section { notice(symbol: "wifi.exclamationmark", text: message, retry: true) }
                    .listRowBackground(Color.clear)
            default:
                if board.ideas.isEmpty {
                    Section { notice(symbol: "lightbulb", text: "No ideas here yet. Suggest the first one.".localized, retry: false) }
                        .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(board.ideas) { idea in
                            IdeaRow(idea: idea, voting: board.voting.contains(idea.id)) {
                                Task { await board.toggleVote(idea) }
                            }
                        }
                    } footer: {
                        Text("Vote for the ideas you want most. New ideas appear after a quick review. Votes are anonymous.")
                    }
                }
            }
        }
        .refreshable { await board.load(sort) }
        .task(id: sort) { await board.load(sort) }
        .softScrollEdges()
        .navigationTitle("Feature ideas")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                ShareLink(item: FeedbackAPI.shareURL) { Label("Share", systemImage: "square.and.arrow.up") }
                Button { suggesting = true } label: { Label("Suggest an idea", systemImage: "plus") }
                    .accessibilityIdentifier("ideas.suggest")
            }
        }
        .sheet(isPresented: $suggesting) { Group {
            SuggestIdeaSheet(board: board, title: draftTitle)
        }.texelEnvironment() }
        .alert("Couldn't vote", isPresented: Binding(get: { board.problem != nil }, set: { if !$0 { board.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(board.problem ?? "")
        }
        .onAppear { if openSuggest { suggesting = true } }
    }

    /// The loading-failed and empty states: never an empty screen.
    private func notice(symbol: String, text: String, retry: Bool) -> some View {
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Theme.brand)
            Text(text)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            if retry {
                Button { Task { await board.load(sort) } } label: {
                    Label("Try again", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(Theme.v)
                .accessibilityIdentifier("ideas.retry")
            } else {
                Button { suggesting = true } label: {
                    Label("Suggest an idea", systemImage: "plus").font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(Theme.v)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .glassCard(cornerRadius: 20)
    }
}

/// One idea: its status, title, a little of its description, the developer's answer and the vote button.
struct IdeaRow: View {
    let idea: Idea
    var voting = false
    let vote: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                if let badge = idea.status.badge { IdeaStatusBadge(status: idea.status, text: badge) }
                Text(idea.title).font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if let body = idea.body, !body.isEmpty {
                    Text(body).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                if let response = idea.response, !response.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "text.bubble.fill")
                        Text(response)
                    }
                        .font(.caption)
                        .foregroundStyle(Theme.v)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VoteButton(idea: idea, voting: voting, action: vote)
        }
        .padding(.vertical, 4)
    }
}

/// The count with an arrow: filled once this player voted. Ideas that are done or not planned don't take votes.
struct VoteButton: View {
    let idea: Idea
    var voting = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: idea.voted ? "arrowtriangle.up.fill" : "arrowtriangle.up")
                    .font(.system(size: 14, weight: .bold))
                Text("\(idea.votes)").font(Theme.mono(15, weight: .semibold))
            }
            .foregroundStyle(idea.voted ? Theme.graphite : .white)
            .frame(width: 50, height: 52)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(idea.voted ? AnyShapeStyle(Theme.v) : AnyShapeStyle(.white.opacity(0.1)))
            }
            .opacity(idea.status.takesVotes ? 1 : 0.45)
        }
        .buttonStyle(.borderless)
        .disabled(!idea.status.takesVotes || voting)
        .accessibilityLabel(idea.voted ? "Remove your vote" : "Vote")
        .accessibilityValue(String(format: "%lld votes".localized, idea.votes))
        .accessibilityIdentifier("ideas.vote.\(idea.id)")
    }
}

struct IdeaStatusBadge: View {
    let status: Idea.Status
    let text: String

    var body: some View {
        Text(text.localized)
            .font(.caption2.weight(.bold))
            .textCase(.uppercase)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(color)
            .background(color.opacity(0.18), in: Capsule())
    }

    private var color: Color {
        switch status {
        case .planned: Theme.u
        case .inProgress: Theme.violet
        case .done: Theme.v
        case .declined, .open, .other: .gray
        }
    }
}

/// "Suggest an idea": a title and details. While the player types, it lists similar ideas to vote for instead.
struct SuggestIdeaSheet: View {
    let board: IdeasBoard
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var details = ""
    @State private var sending = false
    @State private var problem: String?
    /// What the thank-you screen says, once the idea or a vote went in.
    @State private var thanks: String?
    /// The list to compare with when the board itself has none (it failed to load, or the sheet opened first).
    @State private var fetched: [Idea] = []
    @FocusState private var titleFocused: Bool

    static let titleLimit = 120
    static let detailsLimit = 1000

    init(board: IdeasBoard, title: String = "") {
        self.board = board
        _title = State(initialValue: title)
    }

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSubmit: Bool { trimmedTitle.count >= 4 && !sending }
    private var similar: [Idea] { IdeaMatcher.similar(title: title, body: details, in: board.ideas.isEmpty ? fetched : board.ideas) }

    var body: some View {
        NavigationStack {
            Group {
                if let thanks { thankYou(thanks) } else { form }
            }
            .navigationTitle("Suggest an idea")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if thanks == nil {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        if sending {
                            ProgressView()
                        } else {
                            Button("Submit") { Task { await submit() } }
                                .disabled(!canSubmit)
                                .accessibilityIdentifier("suggest.submit")
                        }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        // The Suggest sheet can open before the list has loaded (or after it failed): similar ideas need a list.
        .task { if board.ideas.isEmpty { fetched = (try? await board.api.ideas(sort: .top)) ?? [] } }
    }

    private var form: some View {
        Form {
            Section {
                TextField("Title", text: $title, prompt: Text("A few words, like “Apple TV version”"))
                    .focused($titleFocused)
                    .submitLabel(.next)
                    .onChange(of: title) { _, value in
                        if value.count > Self.titleLimit { title = String(value.prefix(Self.titleLimit)) }
                    }
                    .accessibilityIdentifier("suggest.title")
                TextField("Details (optional)", text: $details, axis: .vertical)
                    .lineLimit(3...8)
                    .onChange(of: details) { _, value in
                        if value.count > Self.detailsLimit { details = String(value.prefix(Self.detailsLimit)) }
                    }
                    .accessibilityIdentifier("suggest.details")
            } footer: {
                Text("Ideas are public once reviewed. Don't include personal details.")
            }
            if !similar.isEmpty {
                Section {
                    ForEach(similar) { idea in similarRow(board.idea(idea.id) ?? idea) }
                } header: {
                    Text("Similar ideas")
                } footer: {
                    Text("If one of these is your idea, a vote helps it more than a second copy.")
                }
            }
            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .disabled(sending)
        .onAppear { if title.isEmpty { titleFocused = true } }
    }

    private func similarRow(_ idea: Idea) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    if let badge = idea.status.badge { IdeaStatusBadge(status: idea.status, text: badge) }
                    Text(idea.title).font(.subheadline.weight(.semibold))
                }
                Spacer()
                HStack(spacing: 3) {
                    Image(systemName: "arrowtriangle.up.fill")
                    Text(verbatim: "\(idea.votes)")
                }
                    .font(Theme.mono(13))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(String(format: "%lld votes".localized, idea.votes))
            }
            if idea.voted {
                Label("You voted for this", systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.v)
            } else if idea.status.takesVotes {
                Button {
                    Task {
                        if await board.toggleVote(idea) { thanks = "Thanks! Your vote is in.".localized }
                    }
                } label: {
                    Label("Vote for this instead", systemImage: "arrowtriangle.up")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(Theme.v)
                .disabled(board.voting.contains(idea.id))
            }
        }
        .padding(.vertical, 2)
    }

    private func thankYou(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "lightbulb.max.fill")
                .font(.system(size: 52))
                .foregroundStyle(Theme.brand)
            Text(message)
                .font(Theme.display(22))
                .multilineTextAlignment(.center)
            Button { dismiss() } label: {
                Text("Done")
                    .font(Theme.display(16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: 280, minHeight: 48)
                    .background(Theme.brand, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func submit() async {
        guard canSubmit else { return }
        sending = true
        problem = nil
        defer { sending = false }
        do {
            try await board.suggest(title: trimmedTitle, body: details)
            thanks = "Thanks! Your idea will appear after a quick review.".localized
        } catch is CancellationError {
        } catch {
            problem = (error as? FeedbackError ?? .offline).message
        }
    }
}
