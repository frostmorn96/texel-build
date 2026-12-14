import MessageUI
import SwiftUI

/// On a game's page: what Texel's own tests found for this game (when it's in the bundled list), what other players
/// reported (from the feedback server, when anyone has), and a way for the player to say how it runs on their iPhone.
/// The report goes to the feedback server with the game's ID, the console, the iPhone model and the Texel and iOS
/// versions filled in, so reports line up with the tested list; email stays as the fallback.
struct CompatibilityCard: View {
    /// Settings › Show game test results. The card's close button turns it off for every game (Hernan, 9 Dec 2026).
    static let preferenceKey = "detail.showCompatibility"

    let game: Game
    /// The game page's controller focus is on the report button.
    var reportFocused = false
    /// Bumped by the game page when A is pressed on the report button.
    var reportRequest = 0
    @Environment(LibraryStore.self) private var library
    @State private var entry: GameCompatibility?
    @State private var ids: [String] = []
    @State private var community: CommunityGameSummary?
    @State private var reporting = false
    @State private var confirmHide = false
    @AppStorage(CompatibilityCard.preferenceKey) private var shown = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let entry {
                HStack(spacing: 8) {
                    Image(systemName: entry.status == .works ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(entry.status == .works ? Theme.v : .orange)
                    Text(entry.status == .works ? "Tested: runs well" : "Tested: known issues")
                        .font(.system(.headline, design: .rounded))
                }
                .padding(.trailing, 32)
                if let note = entry.note {
                    Text(note.localized).font(.subheadline).foregroundStyle(.white.opacity(0.75))
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(entry.devices, id: \.device) { device in
                    HStack {
                        Text(device.device).font(.subheadline)
                        Spacer()
                        Text(device.result.localized).font(.subheadline.monospacedDigit()).foregroundStyle(.white.opacity(0.75))
                    }
                }
                if !entry.reports.isEmpty {
                    Text("Player reports").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
                        .padding(.top, 4)
                    ForEach(Array(entry.reports.enumerated()), id: \.offset) { _, report in
                        HStack {
                            Text(report.device).font(.subheadline)
                            Spacer()
                            Text(report.result.localized).font(.subheadline.monospacedDigit()).foregroundStyle(.white.opacity(0.75))
                        }
                    }
                }
            }
            if let community {
                VStack(alignment: .leading, spacing: 2) {
                    Label(String.localizedStringWithFormat("%lld player reports".localized, community.total), systemImage: "person.2.fill")
                        .font(.subheadline.weight(.semibold))
                    if !community.detail.isEmpty {
                        Text(community.detail).font(.subheadline.monospacedDigit()).foregroundStyle(.white.opacity(0.75))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, entry == nil ? 0 : 4)
                .accessibilityElement(children: .combine)
            }
            Button { reporting = true } label: {
                Label(entry == nil ? "Tell us how this game runs" : "How does it run for you?", systemImage: "hand.thumbsup")
                    .font(.subheadline.weight(.semibold))
                    // The ring reaches a little past the label without moving it.
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .focusRing(reportFocused, cornerRadius: 12, lift: 1.04)
                    .padding(.horizontal, -10).padding(.vertical, -6)
            }
            .accessibilityIdentifier("detail.report")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 18)
        .overlay(alignment: .topTrailing) {
            Button { confirmHide = true } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(.white.opacity(0.12), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(4)
            .accessibilityLabel("Hide test results")
            .accessibilityHint("Hides them on every game. You can show them again in Settings.")
            .accessibilityIdentifier("detail.hideCompatibility")
        }
        .alert("Hide test results on all consoles?", isPresented: $confirmHide) {
            Button("Hide") { withAnimation(.snappy) { shown = false } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Game pages will stop showing how each game ran in Texel's tests and in player reports. You can show them again in Settings.")
        }
        .task(id: game.id) {
            let file = library.fileURL(for: game), system = game.system
            let found = await Task.detached(priority: .utility) { GameCompatibility.ids(of: file, system: system) }.value
            ids = found
            entry = GameCompatibility.match(system: system, ids: found, titles: [game.title, game.originalName ?? ""])
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-openGameReport") { reporting = true }
            #endif
            // Other players' reports. Stays out of sight when there are none or the server can't be reached.
            community = try? await FeedbackAPI.live.summary(system: system, id: found.first, title: game.title)
        }
        .onChange(of: reportRequest) { _, _ in reporting = true }
        .sheet(isPresented: $reporting) { Group { CompatibilityReportSheet(game: game, ids: ids) }.texelEnvironment() }
    }
}

/// "How does it run?": three answers and an optional note, sent to the feedback server. When that fails, the same
/// report can still go out as an email the player reviews before sending.
struct CompatibilityReportSheet: View {
    enum Rating: String, CaseIterable, Identifiable {
        case great, playable, broken
        var id: String { rawValue }
        var title: String {
            switch self {
            case .great: "Runs great"
            case .playable: "Playable, with some problems"
            case .broken: "Doesn't work"
            }
        }
        var symbol: String {
            switch self {
            case .great: "checkmark.seal.fill"
            case .playable: "exclamationmark.triangle.fill"
            case .broken: "xmark.octagon.fill"
            }
        }
    }

    let game: Game
    let ids: [String]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var rating: Rating = .great
    @State private var note = ""
    @State private var sender: GameReportSender
    @State private var composing = false
    @State private var noMail = false
    @Environment(ControllerManager.self) private var pad
    /// The controller's row: the three ratings, then Send (shown once the controller moves). Nil until it moves.
    @State private var padRow: Int?
    /// How fast the game ran the last time it was played, when it played long enough to tell.
    private var frameRate: FrameRateLog.Record? { FrameRateLog.shared.record(for: game.id) }

    init(game: Game, ids: [String], sender: GameReportSender? = nil) {
        self.game = game
        self.ids = ids
        _sender = State(initialValue: sender ?? GameReportSender(api: .live))
    }

    var body: some View {
        NavigationStack {
            Group {
                if sender.phase == .sent { thanks } else { form }
            }
            .navigationTitle("How does it run?")
            .navigationBarTitleDisplayMode(.inline)
            #if DEBUG
            // Test hook: `-sendGameReport` presses Send as the sheet opens (with `-openGameReport`).
            .task { if ProcessInfo.processInfo.arguments.contains("-sendGameReport") { await sender.send(report) } }
            #endif
            .toolbar {
                if sender.phase != .sent {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        if sender.phase == .sending {
                            ProgressView()
                        } else {
                            Button("Send") { Task { await sender.send(report) } }
                                .accessibilityIdentifier("gameReport.send")
                        }
                    }
                }
            }
            .sheet(isPresented: $composing, onDismiss: { dismiss() }) { Group {
                MailComposer(subject: subject, body: body(for: rating))
            }.texelEnvironment() }
            .alert("No email account on this device", isPresented: $noMail) {
                Button("Copy details") { UIPasteboard.general.string = DeveloperContact.email + "\n\n" + body(for: rating) }
                Button("Open in another email app") { if let url = mailto { openURL(url) } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(String(format: "Write to %@. Texel can copy the address and the device details for you.".localized, DeveloperContact.email))
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { pad.push("game-report", handlePad) }
        .onDisappear { pad.pop("game-report") }
    }

    /// Up and down move between the ratings and Send, A picks the rating or sends, B cancels. On the thanks screen A
    /// and B close it.
    private func handlePad(_ command: PadCommand) {
        if composing { return }
        if noMail {
            if command == .back { noMail = false }
            return
        }
        if sender.phase == .sent {
            if command == .confirm || command == .back { dismiss() }
            return
        }
        let last = Rating.allCases.count
        switch command {
        case .back: dismiss()
        case .up: padRow = max((padRow ?? 1) - 1, 0)
        case .down: padRow = min((padRow ?? -1) + 1, last)
        case .confirm:
            guard let row = padRow, sender.phase != .sending else { return }
            if row < last {
                rating = Rating.allCases[row]
            } else {
                Task { await sender.send(report) }
            }
        default: break
        }
    }

    private var form: some View {
        Form {
            if case .failed(let message) = sender.phase {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { Task { await sender.send(report) } } label: { Label("Try again", systemImage: "arrow.clockwise") }
                    Button { sendByEmail() } label: { Label("Send by email instead", systemImage: "envelope") }
                        .accessibilityIdentifier("gameReport.email")
                }
            }
            Section {
                ForEach(Rating.allCases) { option in
                    Button { rating = option } label: {
                        HStack {
                            Label(option.title.localized, systemImage: option.symbol)
                            Spacer()
                            if rating == option { Image(systemName: "checkmark").foregroundStyle(Theme.v) }
                        }
                    }
                    .foregroundStyle(.white)
                    .listRowBackground(padRow == Rating.allCases.firstIndex(of: option) ? Theme.brand.opacity(0.3) : nil)
                }
            } header: {
                Text(game.displayTitle)
            }
            // Send is in the toolbar for touch; the controller gets it as a row it can reach.
            if padRow != nil {
                Section {
                    Button { Task { await sender.send(report) } } label: {
                        Label("Send", systemImage: "paperplane.fill")
                    }
                    .foregroundStyle(.white)
                    .listRowBackground(padRow == Rating.allCases.count ? Theme.brand.opacity(0.3) : nil)
                } footer: {
                    PadHintBar(hints: [("A", "Select"), ("B", "Cancel")]).padding(.top, 6)
                }
            }
            if let frameRate {
                Section {
                    LabeledContent("Usually", value: "\(Int(frameRate.typical.rounded())) fps")
                    LabeledContent("Lowest", value: "\(Int(frameRate.lowest.rounded())) fps")
                } header: {
                    Text("Last time you played")
                } footer: {
                    Text("Texel measured this while you played and adds it to the report.")
                }
            }
            Section {
                TextField("Speed, problems, settings you changed (optional)", text: $note, axis: .vertical)
                    .lineLimit(3...6)
            } footer: {
                Text("Texel sends your rating with the game's name and ID, the console, your iPhone model, the Texel and iOS versions, the measured frame rate and the app's language. Other players see the ratings and frame rates; your note is only read by the developer.")
            }
        }
        .disabled(sender.phase == .sending)
    }

    private var thanks: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 52))
                .foregroundStyle(Theme.brand)
            Text("Thanks! Your report is in.")
                .font(Theme.display(22))
                .multilineTextAlignment(.center)
            Text("It helps other players know what to expect from this game on their iPhone.")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.75))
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

    private var report: GameReport {
        GameReport.make(game: game, ids: ids, rating: rating.rawValue, note: note, frameRate: frameRate, voter: sender.api.voter)
    }

    private func sendByEmail() {
        if MFMailComposeViewController.canSendMail() { composing = true } else { noMail = true }
    }

    private var subject: String {
        String(format: "Texel game report: %@ (%@)".localized, game.title, game.system.name)
    }

    /// The fields first, one per line, so reports can be read into the tested list; the player's note after.
    private func body(for rating: Rating) -> String {
        let device = UIDevice.current
        var lines = [
            "Texel game report",
            "Game: \(game.title)",
            "Console: \(game.system.rawValue)",
            "ID: \(ids.first ?? "-")",
            "Rating: \(rating.rawValue)",
            "Device: \(DiagnosticReport.modelIdentifier)",
            "iOS: \(device.systemVersion)",
            "Texel: \(DiagnosticReport.appVersion)",
        ]
        if let frameRate {
            lines.append(String(format: "Frame rate: %.0f fps usually, %.0f lowest (%d s played, %@)", frameRate.typical,
                                frameRate.lowest, frameRate.seconds,
                                frameRate.date.formatted(.iso8601.year().month().day())))
        }
        lines.append("")
        if !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lines.append(note) }
        return lines.joined(separator: "\n")
    }

    private var mailto: URL? {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = DeveloperContact.email
        parts.queryItems = [URLQueryItem(name: "subject", value: subject), URLQueryItem(name: "body", value: body(for: rating))]
        return parts.url
    }
}

/// Sends a game report and tracks how it went, for `CompatibilityReportSheet`: after a failure the sheet offers email.
@MainActor @Observable
final class GameReportSender {
    enum Phase: Equatable {
        case editing, sending, sent
        case failed(String)
    }

    let api: FeedbackAPI
    private(set) var phase: Phase = .editing

    init(api: FeedbackAPI) {
        self.api = api
    }

    /// True once sending has failed: the sheet shows "Send by email instead".
    var offersEmail: Bool {
        if case .failed = phase { return true }
        return false
    }

    func send(_ report: GameReport) async {
        guard phase != .sending, phase != .sent else { return }
        phase = .sending
        do {
            try await api.send(report)
            phase = .sent
        } catch is CancellationError {
            phase = .editing
        } catch {
            phase = .failed((error as? FeedbackError ?? .offline).message)
        }
    }
}

extension GameReport {
    /// The report for a game, with the device and app details filled in.
    @MainActor
    static func make(game: Game, ids: [String], rating: String, note: String, frameRate: FrameRateLog.Record?, voter: String,
                     device: String = DiagnosticReport.modelIdentifier, os: String = UIDevice.current.systemVersion,
                     texel: String = DiagnosticReport.appVersion, lang: String = FeedbackAPI.appLanguage) -> GameReport {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        // One decimal is all the server keeps.
        func tenth(_ value: Double) -> Double { (value * 10).rounded() / 10 }
        return GameReport(game: game.title, console: game.system.rawValue, gameId: ids.first, rating: rating,
                          fps: frameRate.map { tenth($0.typical) }, fpsLow: frameRate.map { tenth($0.lowest) },
                          device: device, os: os, texel: texel, notes: trimmed.isEmpty ? nil : trimmed, lang: lang, voter: voter)
    }
}
