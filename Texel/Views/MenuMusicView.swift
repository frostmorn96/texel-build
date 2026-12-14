import SwiftUI

/// The vote on which piece of menu music should be Texel's default, as Settings › Menu music shows it. The count
/// lives on the feedback server; every call can fail, so the screen always has something to show and a way to retry.
@Observable
@MainActor
final class MusicVoteBoard {
    enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    private(set) var state = LoadState.loading
    private(set) var votes: MusicVotes?
    /// The piece a vote is being sent for.
    private(set) var sending: MenuTrack?
    /// Why the last vote didn't go through.
    private(set) var voteFailure: String?
    @ObservationIgnored private let api: FeedbackAPI

    init(api: FeedbackAPI) {
        self.api = api
    }

    func load() async {
        if votes == nil { state = .loading }
        do {
            votes = try await api.musicVotes()
            state = .loaded
        } catch is CancellationError {
        } catch {
            if votes == nil { state = .failed(Self.message(error)) }
        }
    }

    /// Votes for `track`. The count moves at once and goes back if the server refuses.
    func vote(_ track: MenuTrack) async {
        guard sending == nil, let before = votes, before.mine != track else { return }
        sending = track
        voteFailure = nil
        votes = Self.moved(before, to: track)
        do {
            votes = try await api.voteMusic(track)
        } catch is CancellationError {
            votes = before
        } catch {
            votes = before
            voteFailure = Self.message(error)
        }
        sending = nil
    }

    /// `votes` with this install's vote on `track`: one more there, one fewer on the piece it left.
    static func moved(_ votes: MusicVotes, to track: MenuTrack) -> MusicVotes {
        var next = votes
        if let old = votes.mine {
            next.tracks[old.rawValue] = max(0, votes.votes(for: old) - 1)
        } else {
            next.total += 1
        }
        next.tracks[track.rawValue] = next.votes(for: track) + 1
        next.voted = track.rawValue
        return next
    }

    private static func message(_ error: Error) -> String {
        (error as? FeedbackError)?.message ?? FeedbackError.unreadable.message
    }
}

/// Settings › Menu music: on or off and how loud, which piece plays, and the vote for Texel's default.
struct MenuMusicView: View {
    @Environment(MenuAudio.self) private var audio
    @State private var board: MusicVoteBoard

    init(board: MusicVoteBoard? = nil) {
        _board = State(initialValue: board ?? MusicVoteBoard(api: .live))
    }

    var body: some View {
        @Bindable var audio = audio
        Form {
            Section {
                Toggle("Menu music", isOn: $audio.musicOn)
                    .accessibilityIdentifier("menuMusic.on")
                if audio.musicOn {
                    LabeledContent("Volume") {
                        Slider(value: $audio.musicLevel, in: 0.05...1)
                            .accessibilityIdentifier("menuMusic.volume")
                    }
                }
            } footer: {
                Text("Plays in Texel's menus and stops when a game starts. It follows the silent switch and stays quiet while your own music is playing.")
            }

            Section {
                ForEach(MenuTrack.allCases) { track in pieceRow(track) }
            } header: {
                Text("Music")
            } footer: {
                Text("Tap a piece to use it in the menus. Press play to hear it first.")
            }

            Section {
                voteRows
            } header: {
                Text("Vote for the default")
            } footer: {
                Text("Which piece should Texel start with? Listen to all three, then vote. You can change your vote. Votes are anonymous.")
            }
        }
        .navigationTitle("Menu music")
        .navigationBarTitleDisplayMode(.inline)
        .task { await board.load() }
        .onDisappear { audio.preview(nil) }
    }

    // MARK: Pieces

    private func pieceRow(_ track: MenuTrack) -> some View {
        HStack(spacing: 12) {
            listenButton(track)
            Button {
                audio.preview(nil)
                audio.track = track
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(verbatim: track.title).font(.body.weight(.semibold))
                            if track == MenuTrack.standard {
                                Text("Texel's default")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(.white.opacity(0.12), in: Capsule())
                            }
                        }
                        Text(track.summary.localized).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if audio.track == track {
                        Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.tint)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("menuMusic.choose.\(track.rawValue)")
            .accessibilityAddTraits(audio.track == track ? .isSelected : [])
        }
    }

    /// Plays the piece, or stops it if it is the one being listened to.
    private func listenButton(_ track: MenuTrack) -> some View {
        let playing = audio.previewing == track
        return Button {
            audio.preview(playing ? nil : track)
        } label: {
            Image(systemName: playing ? "stop.circle.fill" : "play.circle.fill")
                .font(.system(size: 30))
                .symbolRenderingMode(.hierarchical)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(playing ? "Stop".localized : String(format: "Listen to %@".localized, track.title))
        .accessibilityIdentifier("menuMusic.listen.\(track.rawValue)")
    }

    // MARK: Vote

    @ViewBuilder
    private var voteRows: some View {
        switch board.state {
        case .loading:
            HStack(spacing: 12) {
                ProgressView()
                Text("Loading votes…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 60)
        case .failed(let message):
            VStack(spacing: 10) {
                Label { Text(verbatim: message) } icon: { Image(systemName: "wifi.exclamationmark") }
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Try again") { Task { await board.load() } }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("menuMusic.retry")
            }
            .frame(maxWidth: .infinity).padding(.vertical, 6)
        case .loaded:
            if let votes = board.votes {
                ForEach(MenuTrack.allCases) { track in voteRow(track, votes) }
                LabeledContent("Total votes") { Text(verbatim: "\(votes.total)").monospacedDigit() }
                    .font(.footnote)
                if let failure = board.voteFailure {
                    Text(verbatim: failure).font(.footnote).foregroundStyle(.red)
                }
            }
        }
    }

    private func voteRow(_ track: MenuTrack, _ votes: MusicVotes) -> some View {
        let mine = votes.mine == track
        let count = votes.votes(for: track)
        return HStack(spacing: 12) {
            listenButton(track)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(verbatim: track.title).font(.body.weight(.semibold))
                    Spacer(minLength: 8)
                    // The count itself, not only a share: with a handful of votes a percentage says little.
                    Text(verbatim: String(format: "Votes: %lld".localized, count)
                         + (votes.total > 0 ? " · \(Int((votes.share(of: track) * 100).rounded()))%" : ""))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                ProgressView(value: votes.share(of: track))
                    .tint(mine ? Color.accentColor : Color.white.opacity(0.5))
            }
            Button {
                Task { await board.vote(track) }
            } label: {
                Text(mine ? "Your vote" : "Vote")
                    .font(.footnote.weight(.semibold))
                    .frame(minWidth: 64)
            }
            .buttonStyle(.borderedProminent)
            .tint(mine ? Color.green : Color.accentColor)
            // "Your vote" stays lit: pressing it again does nothing.
            .disabled(board.sending != nil)
            .allowsHitTesting(!mine)
            .accessibilityIdentifier("menuMusic.vote.\(track.rawValue)")
        }
        .padding(.vertical, 2)
    }
}
