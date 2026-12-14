import SwiftUI
import UIKit

// MARK: - The email

/// The email fallback for a crash report (`ProblemReportEmail`), when Texel's server can't be reached.
extension CrashReport {
    /// A body longer than this sends the report as an attached text file instead.
    static let inlineLimit = 12_000

    private var stamp: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    /// The report without the MetricKit diagnostic, which always goes as its own attachment.
    private var textWithoutDiagnostic: String {
        var copy = self
        copy.crashDiagnostic = nil
        return copy.text
    }

    private var opening: String {
        "Anything to add? What were you doing when it happened?".localized + "\n\n\n— " + "Crash report".localized + " —\n"
    }

    var mailBody: String {
        let full = textWithoutDiagnostic
        if full.count <= Self.inlineLimit { return opening + full }
        return opening + summary + "\n\n" + "The full report, with the logs, is attached.".localized
    }

    var mailAttachments: [MailComposer.Attachment] {
        var files: [MailComposer.Attachment] = []
        let full = textWithoutDiagnostic
        if full.count > Self.inlineLimit {
            files.append(.init(data: Data(full.utf8), mimeType: "text/plain", fileName: "texel-report-\(stamp).txt"))
        }
        if let crashDiagnostic {
            files.append(.init(data: Data(crashDiagnostic.utf8), mimeType: "application/json", fileName: "texel-crash-\(stamp).json"))
        }
        return files
    }
}

/// The line under every Send report button.
struct CrashReportConsentNote: View {
    var body: some View {
        Text("Shows what Texel sends first. Nothing is sent until you press Send.")
            .font(.caption)
            .foregroundStyle(Theme.wafer.opacity(0.6))
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - The Switch update reminder

/// For a Switch game that crashed: some games (an eShop base game such as Hollow Knight's) can't start without their
/// update, and an update can be added only when Texel can tell which game the file is.
enum SwitchUpdateReminder {
    static let text = "Some Switch games need their update to start. Add it from the game’s page › Updates and DLC. If Texel can’t tell which game a file is, keep its title ID in the file name, like [0100633007D48000]."

    /// Shown for a Switch game with no update installed, or whose title ID Texel can't read. `file` is the game's file,
    /// read only when the report has no title ID.
    static func shows(for report: CrashReport, file: URL?, data: URL = SwitchCore.dataDirectory) -> Bool {
        guard report.system == .nintendoSwitch else { return false }
        let reported = report.identifiers.first { $0.label == "Title ID" }.flatMap { UInt64($0.value, radix: 16) }
        guard let id = reported ?? file.flatMap(SwitchPackage.titleID(of:)) else { return true }
        return SwitchPackage.installedUpdate(forGame: id & ~0x1FFF, in: data) == nil
    }
}

/// The reminder as a row: opens the game's Updates and DLC when `open` is given, otherwise text only.
struct SwitchUpdateReminderRow: View {
    var open: (() -> Void)?

    var body: some View {
        if let open {
            Button(action: open) { content(chevron: true) }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Updates and DLC"))
                .accessibilityIdentifier("crashReport.switchUpdate")
        } else {
            content(chevron: false).accessibilityIdentifier("crashReport.switchUpdate")
        }
    }

    private func content(chevron: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.v)
            Text(verbatim: SwitchUpdateReminder.text.localized)
                .font(.footnote)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if chevron {
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The reminder in Report a problem, for a Switch game's crash report. The sheet it opens hangs on the screen itself,
/// not on this section.
struct SwitchUpdateReminderSection: View {
    let report: CrashReport
    @Binding var opening: Game?
    @Environment(LibraryStore.self) private var library

    var body: some View {
        let game = library.games.first { $0.id == report.gameID && $0.system == .nintendoSwitch && !$0.isDemo }
        if SwitchUpdateReminder.shows(for: report, file: game.map(library.fileURL(for:))) {
            Section { SwitchUpdateReminderRow(open: game.map { game in { opening = game } }) }
        }
    }
}

// MARK: - The library card after an unexpected close

/// Offered once after Texel closed during a game: send the report, or dismiss it (it stays in Settings).
struct CrashReportOfferCard: View {
    @Environment(LibraryStore.self) private var library

    var body: some View {
        // A ZStack, not a Group: a Group passes its modifiers to its children, so with the card gone the debug sheet
        // below had nothing to attach to.
        ZStack {
            if let offer = CrashReporter.shared.offer {
                card(offer)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: CrashReporter.shared.offer?.id)
        .sheet(item: $addOnsGame) { game in Group { GameAddOnsView(game: game) }.texelEnvironment() }
        #if DEBUG
        // Test hooks: `-showCrashReports` opens Settings' list of reports, `-showCrashReport` the newest one.
        .sheet(isPresented: $debugScreen) { Group {
            NavigationStack {
                if ProcessInfo.processInfo.arguments.contains("-showCrashReport"), let newest = CrashReporter.shared.reports.first {
                    CrashReportDetailView(reportID: newest.id)
                } else {
                    CrashReportsView()
                }
            }
        }.texelEnvironment() }
        .task {
            let arguments = ProcessInfo.processInfo.arguments
            guard arguments.contains("-showCrashReports") || arguments.contains("-showCrashReport") else { return }
            try? await Task.sleep(for: .seconds(1.5))
            debugScreen = true
        }
        #endif
    }

    #if DEBUG
    @State private var debugScreen = false
    #endif
    /// The game whose Updates and DLC the Switch reminder opened.
    @State private var addOnsGame: Game?

    /// Send report: hands the report to `ProblemReportCenter`, which RootView presents, then closes the card.
    /// The request must not live in the card. In 1.0.5 the card kept it in its own state and its sheet was attached
    /// to a `Group` whose only child was the card: closing the card in the same tap removed the sheet with it, so
    /// Send report did nothing.
    @MainActor static func send(_ report: CrashReport, reporter: CrashReporter, center: ProblemReportCenter) {
        center.open(.crash(report))
        reporter.dismissOffer(report.id)
    }

    private func card(_ report: CrashReport) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                artwork(report)
                VStack(alignment: .leading, spacing: 4) {
                    Text("TEXEL CLOSED UNEXPECTEDLY")
                        .font(.custom("Oxanium-Bold", size: 11, relativeTo: .caption))
                        .latinTracking(1.4)
                        .foregroundStyle(Theme.v)
                    Text(report.gameTitle)
                        .font(Theme.display(18))
                        .lineLimit(2)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                Button { CrashReporter.shared.dismissOffer(report.id) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.wafer.opacity(0.7))
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            Text("Texel closed while you were playing. A report with the game, console, device and recent logs is ready for the developer.")
                .font(.callout)
                .foregroundStyle(Theme.wafer.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
            switchReminder(report)
            HStack(spacing: 10) {
                Button { Self.send(report, reporter: .shared, center: .shared) } label: {
                    Label("Send report", systemImage: "paperplane.fill")
                        .font(Theme.display(15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Theme.brand, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("crashReport.offer.send")
                Button { CrashReporter.shared.dismissOffer(report.id) } label: {
                    Text("Not now")
                        .font(Theme.display(15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background {
                            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                            shape.fill(.white.opacity(0.07)).overlay(shape.strokeBorder(.white.opacity(0.14)))
                        }
                }
                .buttonStyle(.plain)
            }
            CrashReportConsentNote()
        }
        .padding(18)
        .frame(maxWidth: 460, alignment: .leading)
        .glassCard(cornerRadius: 24)
        .foregroundStyle(Theme.wafer)
        // A container, so the buttons inside keep their own identifiers (they all read "crashReport.offer" before).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("crashReport.offer")
    }

    @ViewBuilder
    private func switchReminder(_ report: CrashReport) -> some View {
        let game = library.games.first { $0.id == report.gameID && $0.system == .nintendoSwitch && !$0.isDemo }
        if SwitchUpdateReminder.shows(for: report, file: game.map(library.fileURL(for:))) {
            SwitchUpdateReminderRow(open: game.map { game in { addOnsGame = game } })
                .foregroundStyle(Theme.wafer.opacity(0.9))
                .padding(12)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func artwork(_ report: CrashReport) -> some View {
        Group {
            if let game = library.games.first(where: { $0.id == report.gameID }) {
                GameArtwork(game: game, showsTitle: false, showsSystemTag: false)
            } else {
                TexelMark().padding(6)
            }
        }
        .frame(width: 48, height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
    }
}

// MARK: - Settings

/// Settings › Help and feedback › Crash reports: the saved reports, each with Send and Delete.
struct CrashReportsView: View {
    @State private var reporting: ProblemReportContext?

    var body: some View {
        let reports = CrashReporter.shared.reports
        List {
            if reports.isEmpty {
                Section {
                    Text("No crash reports. When a game stops with an error, or Texel closes during a game, a report appears here.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(reports) { report in
                        NavigationLink { CrashReportDetailView(reportID: report.id) } label: { row(report) }
                            .swipeActions {
                                Button("Delete", role: .destructive) { CrashReporter.shared.delete(report.id) }
                                Button("Send") { reporting = .crash(report) }.tint(Theme.v)
                            }
                    }
                } footer: {
                    Text(String(format: "Texel keeps the last %lld reports on this device. They hold the game, console, device and recent engine logs, never your keys, BIOS or account details. Nothing is sent until you send a report.".localized, CrashReportStore.limit))
                }
            }
        }
        .navigationTitle("Crash reports")
        .onAppear { CrashReporter.shared.reload() }
        .problemReport($reporting)
    }

    private func row(_ report: CrashReport) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(report.gameTitle).font(.headline).lineLimit(1)
            Text("\(report.console) · \(report.date.formatted(date: .abbreviated, time: .shortened))")
                .font(.subheadline).foregroundStyle(.secondary)
            Text(report.kind == .gameStopped ? "Game stopped with an error" : "Texel closed unexpectedly")
                .font(.caption).foregroundStyle(Theme.v)
        }
        .padding(.vertical, 2)
    }
}

/// One report as it will be sent.
struct CrashReportDetailView: View {
    let reportID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var reporting: ProblemReportContext?
    @State private var confirmDelete = false

    var body: some View {
        if let report = CrashReporter.shared.reports.first(where: { $0.id == reportID }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Button { reporting = .crash(report) } label: {
                        Label("Send report", systemImage: "paperplane.fill")
                            .font(Theme.display(16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(Theme.brand, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("crashReport.detail.send")
                    CrashReportConsentNote()
                    Text(report.text)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .padding(16)
            }
            .navigationTitle(report.gameTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .destructiveAction) {
                    Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }
                        .accessibilityLabel("Delete report")
                }
            }
            .confirmationDialog("Delete this report?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    CrashReporter.shared.delete(report.id)
                    dismiss()
                }
            }
            .problemReport($reporting)
        } else {
            Text("This report was deleted.").foregroundStyle(.secondary)
        }
    }
}
