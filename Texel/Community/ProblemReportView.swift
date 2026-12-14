import MessageUI
import SwiftUI
import UIKit

// MARK: - What a report is about

/// Everything a problem report starts with: the game, the console, the error and a log excerpt. Every way into a
/// report (Settings, the library's crash card, Settings › Crash reports, a game's error screen) makes one of these and
/// opens `ProblemReportView` with it.
struct ProblemReportContext: Identifiable, Equatable {
    var id = UUID()
    var system: GameSystem?
    var gameTitle: String?
    /// A title ID, serial or product code, when Texel could read one.
    var gameId: String?
    /// The error text. Empty from Settings, where the player can type or paste it.
    var message: String
    /// The last lines of Texel's logs, already cleaned of personal details (`ProblemLog`). Empty when there are none.
    var log: String
    /// The saved crash report this came from: the email fallback sends it whole.
    var crashReport: CrashReport?

    /// Settings › Help and feedback › Report a problem, or Help and answers: no game yet.
    static func general(system: GameSystem? = nil, message: String = "", coreLog: [String] = CoreLogBuffer.shared.snapshot) -> Self {
        ProblemReportContext(system: system, message: message,
                             log: ProblemLog.excerpt(logs: coreLog.isEmpty ? [] : [.init(name: "Texel log", text: coreLog.joined(separator: "\n"))]))
    }

    /// A saved crash or stop report (the library's card, Settings › Crash reports).
    static func crash(_ report: CrashReport) -> Self {
        let system = report.system
        let fileNames = report.file.filter { $0.label == "File" }.map(\.value)
        var header = report.engine.map { "\($0.label): \($0.value)" }
        header += report.settings.map { "\($0.label): \($0.value)" }
        if !report.systemFiles.isEmpty {
            header.append("System files: " + report.systemFiles.map { "\($0.label) \($0.value)" }.joined(separator: ", "))
        }
        if let playStarted = report.playStarted {
            header.append("Played for: \(max(0, Int(report.date.timeIntervalSince(playStarted) / 60))) min")
        }
        let message = report.kind == .unexpectedClose
            ? "Texel closed unexpectedly during a game"
            : ProblemLog.clean(report.message, fileNames: fileNames)
        return ProblemReportContext(
            system: system, gameTitle: report.gameTitle, gameId: report.identifiers.first?.value, message: message,
            log: ProblemLog.excerpt(header: header, details: report.details, logs: report.logs, fileNames: fileNames),
            crashReport: report)
    }

    /// A game's error screen (`GameProblemView`). With the crash report it saved, when it saved one.
    static func game(_ game: Game, message: String, details: String?, report: CrashReport?,
                     coreLog: [String] = CoreLogBuffer.shared.snapshot) -> Self {
        if let report {
            var context = crash(report)
            context.system = game.system
            return context
        }
        let fileNames = [game.fileName]
        return ProblemReportContext(
            system: game.system, gameTitle: game.title, message: ProblemLog.clean(message, fileNames: fileNames),
            log: ProblemLog.excerpt(details: details, logs: coreLog.isEmpty ? [] : [.init(name: "Texel log", text: coreLog.joined(separator: "\n"))],
                                    fileNames: fileNames))
    }
}

// MARK: - The log excerpt

/// The log that goes with a problem report: the last `lineLimit` lines, with the app's paths (which hold the player's
/// name on a Mac), e-mail addresses, keys, the game's file name and the player's names taken out.
enum ProblemLog {
    static let lineLimit = 200

    /// `header` lines (engine, settings) and `details` come first, then the last `lineLimit` lines of the logs.
    static func excerpt(header: [String] = [], details: String? = nil, logs: [CrashReport.Log], fileNames: [String] = [],
                        personal: [String] = ProblemLog.personalWords, home: String = NSHomeDirectory()) -> String {
        var lines = header
        if let details, !details.isEmpty {
            lines.append("Details:")
            lines += details.components(separatedBy: "\n").suffix(40)
        }
        var logLines: [String] = []
        for log in logs where !log.text.isEmpty {
            logLines.append("=== \(log.name) ===")
            logLines += log.text.components(separatedBy: "\n")
        }
        lines += logLines.suffix(lineLimit)
        let text = clean(lines.joined(separator: "\n"), fileNames: fileNames, personal: personal, home: home)
        return text.count > ProblemReport.logLimit ? String(text.suffix(ProblemReport.logLimit)) : text
    }

    /// `ReportSanitizer`'s rules, plus the game's file name (the title is sent on its own) and the player's names.
    static func clean(_ text: String, fileNames: [String] = [], personal: [String] = ProblemLog.personalWords,
                      home: String = NSHomeDirectory()) -> String {
        var result = ReportSanitizer.clean(text, home: home)
        for name in fileNames where !name.isEmpty {
            result = result.replacingOccurrences(of: name, with: "<game file>")
            let stem = (name as NSString).deletingPathExtension
            if stem.count >= 4 { result = result.replacingOccurrences(of: stem, with: "<game file>") }
        }
        for word in personal {
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 3 else { continue }
            let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: trimmed) + "(?![\\p{L}\\p{N}])"
            result = result.replacingOccurrences(of: pattern, with: "<name>", options: [.regularExpression, .caseInsensitive])
        }
        return result
    }

    /// Names the player chose in Texel: the Switch nickname and the RetroAchievements account.
    static var personalWords: [String] {
        var words: [String] = []
        if let nickname = UserDefaults.standard.string(forKey: SwitchPlayerName.key), nickname != SwitchPlayerName.fallback {
            words.append(nickname)
        }
        if let account = RetroAchievementsCredentials.read()?.username { words.append(account) }
        return words
    }
}

// MARK: - The report

extension ProblemReportContext {
    /// The request body. `note` is what the player wrote.
    func report(system: GameSystem?, message: String, note: String, voter: String,
                device: String = DiagnosticReport.modelIdentifier, os: String = UIDevice.current.systemVersion,
                texel: String = DiagnosticReport.appVersion, lang: String = FeedbackAPI.appLanguage) -> ProblemReport {
        let error = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let written = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return ProblemReport(
            console: system?.rawValue ?? "other", message: String(error.prefix(ProblemReport.messageLimit)),
            game: gameTitle, gameId: gameId,
            log: log.isEmpty ? nil : String(log.suffix(ProblemReport.logLimit)),
            note: written.isEmpty ? nil : String(written.prefix(ProblemReport.noteLimit)),
            device: device, os: os, texel: texel, lang: lang, voter: voter)
    }
}

/// The report screen's state: the known-answer check, the note, sending, and what to show.
@MainActor @Observable
final class ProblemReportModel {
    enum Phase: Equatable {
        case editing, sending
        /// `reports`: how many players reported the same problem, this one included.
        case sent(reports: Int)
        case failed(String)
    }

    enum Stage: Equatable {
        /// A known problem: the answer, "That solved it" and "Send my report anyway".
        case answer
        case form
        case thanks(reports: Int)
    }

    let api: FeedbackAPI
    let context: ProblemReportContext
    /// The console. The player picks it when the report isn't about a game.
    var system: GameSystem?
    /// The error. The player can type it when the report didn't start from one.
    var message: String
    var note = ""
    private(set) var check: ProblemCheck?
    private(set) var checking = false
    private(set) var phase: Phase = .editing
    /// The player saw the answer and wants to send the report anyway.
    private(set) var sendsAnyway = false
    /// The message the last check was for, so typing the same text again doesn't ask twice.
    @ObservationIgnored private var checkedKey: String?

    init(api: FeedbackAPI, context: ProblemReportContext) {
        self.api = api
        self.context = context
        system = context.system
        message = context.message
    }

    var known: KnownProblem? { check?.known }
    var startsWithError: Bool { !context.message.isEmpty }
    var trimmedMessage: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedNote: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canSend: Bool { phase != .sending && (!trimmedMessage.isEmpty || !trimmedNote.isEmpty) }

    var stage: Stage {
        if case .sent(let reports) = phase { return .thanks(reports: reports) }
        if known != nil, !sendsAnyway { return .answer }
        return .form
    }

    /// Asks the server whether this error has an answer. Failing is fine: the form works without it.
    func runCheck() async {
        let text = trimmedMessage
        let console = system?.rawValue ?? "other"
        let key = console + "\n" + text
        guard !text.isEmpty, key != checkedKey else { return }
        checkedKey = key
        #if DEBUG
        if let stub = Self.debugStub {
            check = stub
            return
        }
        #endif
        checking = true
        defer { checking = false }
        do {
            let result = try await api.checkProblem(console: console, message: text)
            // The player may have changed the message while the check was on its way.
            if key == (system?.rawValue ?? "other") + "\n" + trimmedMessage { check = result }
        } catch {
            checkedKey = nil
        }
    }

    func sendAnyway() { sendsAnyway = true }

    var report: ProblemReport { context.report(system: system, message: message, note: note, voter: api.voter) }

    func send() async {
        guard canSend else { return }
        phase = .sending
        do {
            let receipt = try await api.sendProblem(report)
            phase = .sent(reports: max(1, receipt.reports))
        } catch is CancellationError {
            phase = .editing
        } catch {
            phase = .failed((error as? FeedbackError ?? .offline).message)
        }
    }

    /// "Thanks! 12 players reported this."
    static func thanks(reports: Int) -> String {
        reports > 1 ? String(format: "Thanks! %lld players reported this.".localized, reports) : "Thanks! Your report is in.".localized
    }

    /// The "Texel sends:" list.
    var sentItems: [String] {
        var items: [String] = []
        if let title = context.gameTitle {
            items.append(String(format: "The game: %@".localized, title + (system.map { " (\($0.name))" } ?? "")))
        } else {
            items.append(String(format: "The console: %@".localized, system?.name ?? "Other".localized))
        }
        if !trimmedMessage.isEmpty { items.append(String(format: "The error: %@".localized, String(trimmedMessage.prefix(140)))) }
        if !context.log.isEmpty {
            let count = context.log.components(separatedBy: "\n").count
            items.append(String(format: "The last %lld lines of Texel's log, without personal details".localized, count))
        }
        items.append(String(format: "Your device: %@".localized,
                            "\(DiagnosticReport.modelIdentifier) · iOS \(UIDevice.current.systemVersion) · Texel \(DiagnosticReport.appVersion)"))
        if !trimmedNote.isEmpty { items.append("Your note".localized) }
        items.append("An anonymous ID for this install".localized)
        return items
    }

    #if DEBUG
    /// Test hook: `-problemStub known` shows a known answer without the server, `-problemStub none` shows none.
    static var debugStub: ProblemCheck? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: "-problemStub"), at + 1 < arguments.count else { return nil }
        switch arguments[at + 1] {
        case "known":
            return ProblemCheck(known: KnownProblem(
                id: 1, console: "nintendoSwitch", title: "Switch error 10", status: .fixing,
                answer: "Error 10 means the game's files couldn't be read with the keys Texel has. Add prod.keys and title.keys from the Switch that owns the game, then open the base game file, not an update.",
                faq: "switch-error-10"), reports: 37)
        default:
            return ProblemCheck(known: nil, reports: 0)
        }
    }
    #endif
}

// MARK: - Presenting

/// Holds a report request outside the view that asked for it. The library's crash card closes as soon as Send report
/// is tapped, so a sheet attached to the card went away with it (the 1.0.5 "Send report does nothing" bug).
/// RootView, which is always on screen, presents what lands here.
@MainActor @Observable
final class ProblemReportCenter {
    static let shared = ProblemReportCenter()

    var request: ProblemReportContext?

    func open(_ context: ProblemReportContext) { request = context }
}

/// A report in its own sheet, with Cancel.
struct ProblemReportSheet: View {
    let context: ProblemReportContext
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ProblemReportView(context: context)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                }
        }
        .preferredColorScheme(.dark)
    }
}

extension View {
    /// Setting `context` opens `ProblemReportView` in a sheet. Attach it to a view that stays on screen.
    func problemReport(_ context: Binding<ProblemReportContext?>) -> some View {
        sheet(item: context) { presented in Group { ProblemReportSheet(context: presented) }.texelEnvironment() }
    }
}

// MARK: - The screen

/// The one place every problem report goes through: what Texel attaches, an optional note, the known answer when
/// there is one, and the report sent to Texel's server (email only when that fails).
struct ProblemReportView: View {
    @State private var model: ProblemReportModel
    @Environment(\.dismiss) private var dismiss
    @State private var showsLog = false
    @State private var article: HelpArticleLink?
    @State private var mailing: ProblemReportEmail?
    @State private var sharing: ReportShare?
    @FocusState private var noteFocused: Bool
    /// The game whose Updates and DLC the Switch reminder opened.
    @State private var addOnsGame: Game?

    init(context: ProblemReportContext, model: ProblemReportModel? = nil) {
        _model = State(initialValue: model ?? ProblemReportModel(api: .live, context: context))
    }

    var body: some View {
        Group {
            switch model.stage {
            case .thanks(let reports): thanks(reports)
            case .answer, .form: form
            }
        }
        .navigationTitle("Report a problem")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.stage == .form {
                ToolbarItem(placement: .confirmationAction) {
                    if model.phase == .sending {
                        ProgressView()
                    } else {
                        Button("Send") { Task { await model.send() } }
                            .disabled(!model.canSend)
                            .accessibilityIdentifier("problemReport.sendToolbar")
                    }
                }
            }
        }
        .task { await model.runCheck() }
        .sheet(item: $article) { link in Group {
            NavigationStack {
                HelpView(articleID: link.id)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { article = nil } } }
            }
            .preferredColorScheme(.dark)
        }.texelEnvironment() }
        .sheet(item: $mailing) { email in Group {
            MailComposer(subject: email.subject, body: email.body, attachments: email.attachments).ignoresSafeArea()
        }.texelEnvironment() }
        .sheet(item: $sharing) { presented in Group { ReportShareSheet(share: presented).ignoresSafeArea() }.texelEnvironment() }
        .sheet(item: $addOnsGame) { game in Group { GameAddOnsView(game: game) }.texelEnvironment() }
        .accessibilityIdentifier("problemReport.screen")
    }

    private var form: some View {
        Form {
            if let known = model.known {
                Section { answerCard(known) }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            } else if model.checking {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Looking for an answer…").foregroundStyle(.secondary)
                    }
                }
            }
            if model.stage == .form { details }
        }
        .disabled(model.phase == .sending)
    }

    // MARK: Known answer

    private func answerCard(_ known: KnownProblem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("ANSWER")
                    .font(.custom("Oxanium-Bold", size: 11, relativeTo: .caption))
                    .latinTracking(1.4)
                    .foregroundStyle(Theme.v)
                Spacer()
                KnownProblemBadge(problem: known)
            }
            Text(known.title)
                .font(Theme.display(19))
                .fixedSize(horizontal: false, vertical: true)
            if let answer = known.answer {
                Text(answer)
                    .font(.callout)
                    .foregroundStyle(Theme.wafer.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let faq = known.faq {
                Button { article = HelpArticleLink(id: faq) } label: {
                    Label("Read more", systemImage: "book")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.v)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("problemReport.readMore")
            }
            if model.stage == .answer {
                VStack(spacing: 10) {
                    Button { dismiss() } label: {
                        Text("That solved it")
                            .font(Theme.display(16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(Theme.brand, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("problemReport.solved")
                    Button { withAnimation(.snappy) { model.sendAnyway() } } label: {
                        Text("Send my report anyway")
                            .font(Theme.display(15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background {
                                let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
                                shape.fill(.white.opacity(0.07)).overlay(shape.strokeBorder(.white.opacity(0.14)))
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("problemReport.sendAnyway")
                }
                .padding(.top, 4)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 22)
        .foregroundStyle(Theme.wafer)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("problemReport.answer")
    }

    // MARK: The form

    @ViewBuilder private var details: some View {
        @Bindable var model = model
        if let report = model.context.crashReport, report.system == .nintendoSwitch {
            SwitchUpdateReminderSection(report: report, opening: $addOnsGame)
        }
        Section {
            if let title = model.context.gameTitle {
                LabeledContent("Game", value: title)
                if let system = model.system { LabeledContent("Console", value: system.name) }
            } else {
                Picker("Console", selection: $model.system) {
                    Text("Other").tag(GameSystem?.none)
                    ForEach(GameSystem.allCases) { Text($0.name).tag(GameSystem?.some($0)) }
                }
                .onChange(of: model.system) { Task { await model.runCheck() } }
            }
            if model.startsWithError {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Error").font(.caption).foregroundStyle(.secondary)
                    Text(model.message)
                        .font(.callout)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            } else {
                TextField("Error message (if any)", text: $model.message, axis: .vertical)
                    .lineLimit(1...4)
                    .onSubmit { Task { await model.runCheck() } }
                    .onChange(of: model.message) { _, value in
                        if value.count > ProblemReport.messageLimit { model.message = String(value.prefix(ProblemReport.messageLimit)) }
                    }
                    .task(id: model.message) {
                        // A pasted or typed error: look for an answer once the player pauses.
                        try? await Task.sleep(for: .seconds(1))
                        if !Task.isCancelled { await model.runCheck() }
                    }
                    .accessibilityIdentifier("problemReport.message")
            }
        }

        Section {
            TextField("What happened?", text: $model.note, prompt: Text("What were you doing? Did anything help?"), axis: .vertical)
                .lineLimit(3...8)
                .focused($noteFocused)
                .onChange(of: model.note) { _, value in
                    if value.count > ProblemReport.noteLimit { model.note = String(value.prefix(ProblemReport.noteLimit)) }
                }
                .accessibilityIdentifier("problemReport.note")
        } header: {
            Text("What happened?")
        } footer: {
            Text("Optional. Don't include personal details.")
        }

        Section {
            ForEach(model.sentItems, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Theme.v)
                    Text(item).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !model.context.log.isEmpty {
                DisclosureGroup("See the log", isExpanded: $showsLog) {
                    ScrollView {
                        Text(model.context.log)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 240)
                }
                .font(.subheadline)
            }
        } header: {
            Text("Texel sends:")
        } footer: {
            Text("Reports go to Texel's developer only. They never include your keys, BIOS, game files or account details.")
        }

        if case .failed(let message) = model.phase {
            Section { failure(message) }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        } else {
            Section {
                Button { Task { await model.send() } } label: {
                    HStack(spacing: 8) {
                        if model.phase == .sending { ProgressView().tint(.white) } else { Image(systemName: "paperplane.fill") }
                        Text("Send report")
                    }
                    .font(Theme.display(16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Theme.brand, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .opacity(model.canSend ? 1 : 0.45)
                }
                .buttonStyle(.plain)
                .disabled(!model.canSend)
                .accessibilityIdentifier("problemReport.send")
            } footer: {
                if !model.canSend && model.phase != .sending {
                    Text("Write the error message or what happened.")
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        }
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 12) {
            Label(message, systemImage: "wifi.exclamationmark")
                .font(.subheadline)
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button { Task { await model.send() } } label: {
                Label("Try again", systemImage: "arrow.clockwise")
                    .font(Theme.display(16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Theme.brand, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("problemReport.retry")
            Button { email() } label: {
                Label("Send by email instead", systemImage: "envelope")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.v)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("problemReport.email")
        }
        .padding(16)
        .glassCard(cornerRadius: 20)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("problemReport.failure")
    }

    private func thanks(_ reports: Int) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 52))
                .foregroundStyle(Theme.brand)
            Text(ProblemReportModel.thanks(reports: reports))
                .font(Theme.display(22))
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("problemReport.thanks")
            Text("Your report is filed with the same problem from other players. The answer appears in Help and answers when there is one.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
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

    /// The fallback: the same report as an email, or the share sheet on a device without an email account.
    private func email() {
        let message = ProblemReportEmail(report: model.report, crash: model.context.crashReport)
        if MFMailComposeViewController.canSendMail() {
            mailing = message
        } else {
            sharing = ReportShare(subject: message.subject, body: message.body, attachments: message.attachments)
        }
    }
}

/// The badge on a known problem.
struct KnownProblemBadge: View {
    let problem: KnownProblem

    var body: some View {
        Text(problem.badge)
            .font(.caption2.weight(.bold))
            .textCase(.uppercase)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(color)
            .background(color.opacity(0.18), in: Capsule())
    }

    private var color: Color {
        switch problem.status {
        case .fixing: Theme.violet
        case .fixed: Theme.v
        case .notSupported: .gray
        case .known, .new, .other: Theme.u
        }
    }
}

/// A help article to open from a report.
struct HelpArticleLink: Identifiable, Equatable {
    let id: String
}

/// A problem report written as an email, for when the server can't be reached.
struct ProblemReportEmail: Identifiable {
    let id = UUID()
    let subject: String
    let body: String
    let attachments: [MailComposer.Attachment]

    init(report: ProblemReport, crash: CrashReport?) {
        let note = report.note.map { $0 + "\n\n" } ?? ""
        if let crash {
            subject = crash.subject
            body = note + crash.mailBody
            attachments = crash.mailAttachments
            return
        }
        subject = DeveloperContact.Kind.problem.subject
        var lines = ["— " + "Problem report".localized + " —"]
        lines.append("Console: \(report.console)")
        if let game = report.game { lines.append("Game: \(game)" + (report.gameId.map { " (\($0))" } ?? "")) }
        if !report.message.isEmpty { lines.append("Error: \(report.message)") }
        lines.append("Device: \(report.device) · iOS \(report.os) · Texel \(report.texel) · \(report.lang)")
        body = note + lines.joined(separator: "\n")
        attachments = report.log.map { [.init(data: Data($0.utf8), mimeType: "text/plain", fileName: "texel-log.txt")] } ?? []
    }
}
