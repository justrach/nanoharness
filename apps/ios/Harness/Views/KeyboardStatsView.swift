import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct KeyboardStatsView: View {
    @Environment(\.scenePhase) private var scenePhase

    @State private var snapshot = KeyboardStatsStore.shared.snapshot(reloadFromDisk: true)
    @State private var backup = KeyboardStatsBackup.shared

    @State private var pickingBackupFolder = false
    @State private var importingBackupJSON = false
    @State private var exportingJSON = false
    @State private var exportingCSV = false
    @State private var jsonDocument = KeyboardStatsJSONDocument(data: Data())
    @State private var csvDocument = KeyboardStatsCSVDocument(data: Data())

    @State private var statusBanner: String?
    @State private var errorBanner: String?
    @State private var confirmReset = false

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    var body: some View {
        List {
            summarySection
            recentActivitySection
            saveElsewhereSection
            resetSection
        }
        .listStyle(.insetGrouped)
        .harnessGroupedList()
        .navigationTitle("Keyboard Stats")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                reload()
            }
        }
        .confirmationDialog(
            "Reset keyboard stats?",
            isPresented: $confirmReset,
            titleVisibility: .visible
        ) {
            Button("Reset All Stats", role: .destructive) {
                KeyboardStatsStore.shared.reset()
                snapshot = KeyboardStatsStore.shared.snapshot(reloadFromDisk: true)
                showStatus("Stats cleared.")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clears local counters and the 90-day daily history on this iPhone. Any folder backups already saved are kept.")
        }
    }

    // MARK: - Sections

    private var summarySection: some View {
        Section {
            LazyVGrid(columns: columns, spacing: 10) {
                metricCard(
                    title: "Total Words",
                    value: "\(snapshot.totalWords)",
                    detail: "\(snapshot.totals.wordsTyped) typed · \(snapshot.totals.wordsSwiped) swiped · \(snapshot.totals.wordsDictated) dictated"
                )
                metricCard(
                    title: "Voice Dictation",
                    value: "\(snapshot.totals.wordsDictated)",
                    detail: "\(snapshot.totals.dictationSessions) sessions · \(formattedDuration(snapshot.totals.dictationSeconds))"
                )
                metricCard(
                    title: "Swipe Typing",
                    value: "\(snapshot.totals.wordsSwiped)",
                    detail: "\(snapshot.totals.charactersTyped) keystrokes total"
                )
                metricCard(
                    title: "Est. Time Saved",
                    value: String(format: "%.1f min", snapshot.estimatedMinutesSaved),
                    detail: snapshot.totals.translationsCount > 0
                        ? "\(snapshot.totals.translationsCount) translations"
                        : "vs. tap typing"
                )
                metricCard(
                    title: "Active Streak",
                    value: "\(snapshot.currentStreakDays())d",
                    detail: "\(snapshot.activeDays) active \(snapshot.activeDays == 1 ? "day" : "days")"
                )
                metricCard(
                    title: "Autocorrect Kept",
                    value: snapshot.autocorrectAcceptRate.map { "\(Int(($0 * 100).rounded()))%" } ?? "-",
                    detail: "\(snapshot.totals.autocorrectionsApplied) applied · \(snapshot.totals.autocorrectionsReverted) reverted"
                )
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0))
            .listRowBackground(Color.clear)
        } header: {
            Text("Overview")
                .font(Theme.sans(12, weight: .semibold))
                .foregroundStyle(Theme.textMuted)
        }
    }

    @ViewBuilder
    private var recentActivitySection: some View {
        let keys = Array(snapshot.sortedDailyKeysDescending().prefix(7))
        Section {
            if keys.isEmpty {
                Text("Type, swipe, or dictate with the CodeGraff keyboard to see daily activity here.")
                    .font(Theme.sans(13))
                    .foregroundStyle(Theme.textMuted)
                    .harnessListRow()
            } else {
                ForEach(keys, id: \.self) { day in
                    if let bucket = snapshot.daily[day] {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(day)
                                    .font(Theme.numeric(14, weight: .medium))
                                    .foregroundStyle(Theme.text)
                                Text("\(bucket.wordsDictated) dictated · \(bucket.wordsSwiped) swiped · \(bucket.wordsTyped) typed")
                                    .font(Theme.numeric(12))
                                    .foregroundStyle(Theme.textMuted)
                            }
                            Spacer()
                            Text("\(bucket.totalWords) words")
                                .font(Theme.numeric(14, weight: .semibold))
                                .foregroundStyle(Theme.text)
                        }
                        .harnessListRow()
                    }
                }
            }
        } header: {
            Text("Recent 7 Days")
                .font(Theme.sans(12, weight: .semibold))
                .foregroundStyle(Theme.textMuted)
        }
    }

    private var saveElsewhereSection: some View {
        Section {
            if let statusBanner {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.statusCompleted)
                    Text(statusBanner)
                        .font(Theme.sans(13, weight: .medium))
                        .foregroundStyle(Theme.text)
                }
                .harnessListRow()
            }

            if let errorBanner = errorBanner ?? backup.lastBackupError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                    Text(errorBanner)
                        .font(Theme.sans(13))
                        .foregroundStyle(Theme.warning)
                }
                .harnessListRow()
            }

            // 1. Linked Folder (Files / iCloud Drive / Local Storage)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: backup.isFolderLinked ? "folder.fill.badge.gearshape" : "folder.badge.plus")
                        .foregroundStyle(Theme.accent)
                    Text(backup.linkedFolderName ?? "No Backup Folder Linked")
                        .font(Theme.sans(15, weight: .medium))
                        .foregroundStyle(Theme.text)
                    Spacer()
                }
                if backup.isFolderLinked, backup.lastBackupAt > 0 {
                    Text("Last saved \(Date(timeIntervalSince1970: backup.lastBackupAt).formatted(date: .abbreviated, time: .shortened))")
                        .font(Theme.numeric(12))
                        .foregroundStyle(Theme.textMuted)
                } else {
                    Text("Writes \(KeyboardStatsBackup.jsonFilename) and \(KeyboardStatsBackup.csvFilename) into your chosen Files or iCloud Drive folder.")
                        .font(Theme.sans(12))
                        .foregroundStyle(Theme.textMuted)
                }
            }
            .harnessListRow()

            Button {
                pickingBackupFolder = true
            } label: {
                Label(
                    backup.isFolderLinked ? "Change Backup Folder…" : "Choose Folder in Files…",
                    systemImage: "folder"
                )
                .font(Theme.sans(15, weight: .medium))
                .foregroundStyle(Theme.text)
            }
            .harnessListRow()
            .background(
                Color.clear
                    .fileImporter(
                        isPresented: $pickingBackupFolder,
                        allowedContentTypes: [.folder],
                        allowsMultipleSelection: false
                    ) { result in
                        handleFolderPick(result)
                    }
            )

            if backup.isFolderLinked {
                Button {
                    saveToLinkedFolder()
                } label: {
                    Label("Save Backup Now", systemImage: "arrow.down.doc")
                        .font(Theme.sans(15))
                        .foregroundStyle(Theme.text)
                }
                .harnessListRow()

                Toggle("Auto-backup when opening CodeGraff", isOn: $backup.autoBackupEnabled)
                    .font(Theme.sans(15))
                    .foregroundStyle(Theme.text)
                    .tint(Theme.accent)
                    .harnessListRow()

                Button(role: .destructive) {
                    backup.unlinkFolder()
                    showStatus("Backup folder unlinked.")
                } label: {
                    Label("Unlink Folder", systemImage: "folder.badge.minus")
                        .font(Theme.sans(15))
                        .foregroundStyle(Theme.danger)
                }
                .harnessListRow()
            }

            // 2. One-off Export / Share / Copy
            Button {
                prepareExportJSON()
            } label: {
                Label("Export JSON…", systemImage: "curlybraces")
                    .font(Theme.sans(15))
                    .foregroundStyle(Theme.text)
            }
            .harnessListRow()
            .background(
                Color.clear
                    .fileExporter(
                        isPresented: $exportingJSON,
                        document: jsonDocument,
                        contentType: .json,
                        defaultFilename: "codegraff-keyboard-stats.json"
                    ) { result in
                        handleExportResult(result, label: "JSON")
                    }
            )

            Button {
                prepareExportCSV()
            } label: {
                Label("Export CSV…", systemImage: "tablecells")
                    .font(Theme.sans(15))
                    .foregroundStyle(Theme.text)
            }
            .harnessListRow()
            .background(
                Color.clear
                    .fileExporter(
                        isPresented: $exportingCSV,
                        document: csvDocument,
                        contentType: .commaSeparatedText,
                        defaultFilename: "codegraff-keyboard-stats.csv"
                    ) { result in
                        handleExportResult(result, label: "CSV")
                    }
            )

            ShareLink(
                item: KeyboardStatsStore.shared.exportMarkdownSummary(),
                subject: Text("CodeGraff Keyboard Stats")
            ) {
                Label("Share Summary…", systemImage: "square.and.arrow.up")
                    .font(Theme.sans(15))
                    .foregroundStyle(Theme.text)
            }
            .harnessListRow()

            Button {
                UIPasteboard.general.string = KeyboardStatsStore.shared.exportMarkdownSummary()
                showStatus("Copied Markdown summary to clipboard.")
            } label: {
                Label("Copy Markdown Summary", systemImage: "doc.on.doc")
                    .font(Theme.sans(15))
                    .foregroundStyle(Theme.text)
            }
            .harnessListRow()

            // 3. Restore / Merge from JSON
            Button {
                importingBackupJSON = true
            } label: {
                Label("Restore & Merge from JSON…", systemImage: "arrow.triangle.merge")
                    .font(Theme.sans(15))
                    .foregroundStyle(Theme.text)
            }
            .harnessListRow()
            .background(
                Color.clear
                    .fileImporter(
                        isPresented: $importingBackupJSON,
                        allowedContentTypes: [.json],
                        allowsMultipleSelection: false
                    ) { result in
                        handleImportJSON(result)
                    }
            )
        } header: {
            Text("Save Elsewhere & Backups")
                .font(Theme.sans(12, weight: .semibold))
                .foregroundStyle(Theme.textMuted)
        } footer: {
            Text("Link a folder in Files or iCloud Drive to mirror JSON + CSV stats automatically, export snapshots anytime, or merge an older backup back in.")
                .font(Theme.sans(12))
                .foregroundStyle(Theme.textMuted)
        }
    }

    private var resetSection: some View {
        Section {
            Button(role: .destructive) {
                confirmReset = true
            } label: {
                Text("Reset Local Stats")
                    .font(Theme.sans(15))
                    .foregroundStyle(Theme.danger)
            }
            .harnessListRow()
        }
    }

    // MARK: - Helpers

    private func metricCard(title: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(Theme.sans(12, weight: .medium))
                .foregroundStyle(Theme.textMuted)
            Text(value)
                .font(Theme.numeric(22, weight: .bold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(detail)
                .font(Theme.numeric(11))
                .foregroundStyle(Theme.textFaint)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
        .padding(12)
        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
    }

    private func reload() {
        snapshot = KeyboardStatsStore.shared.snapshot(reloadFromDisk: true)
    }

    private func showStatus(_ message: String) {
        errorBanner = nil
        statusBanner = message
    }

    private func showError(_ message: String) {
        statusBanner = nil
        errorBanner = message
    }

    private func handleFolderPick(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            do {
                try backup.linkFolder(url: url)
                showStatus("Linked and saved to \(backup.linkedFolderName ?? url.lastPathComponent).")
            } catch {
                showError(error.localizedDescription)
            }
        case .failure(let error):
            showError(error.localizedDescription)
        }
    }

    private func saveToLinkedFolder() {
        do {
            let folder = try backup.saveBackupNow()
            showStatus("Saved JSON & CSV to \(folder.lastPathComponent).")
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func prepareExportJSON() {
        do {
            let data = try KeyboardStatsStore.shared.exportJSONData(reloadFromDisk: true)
            jsonDocument = KeyboardStatsJSONDocument(data: data)
            exportingJSON = true
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func prepareExportCSV() {
        let data = Data(KeyboardStatsStore.shared.exportCSVString(reloadFromDisk: true).utf8)
        csvDocument = KeyboardStatsCSVDocument(data: data)
        exportingCSV = true
    }

    private func handleExportResult(_ result: Result<URL, Error>, label: String) {
        switch result {
        case .success(let url):
            showStatus("Saved \(label) to \(url.lastPathComponent).")
        case .failure(let error):
            showError(error.localizedDescription)
        }
    }

    private func handleImportJSON(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let didStart = url.startAccessingSecurityScopedResource()
            defer {
                if didStart { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try Data(contentsOf: url)
                snapshot = try KeyboardStatsStore.shared.importJSONData(data, merge: true)
                backup.autoBackupIfNeeded()
                showStatus("Merged stats from \(url.lastPathComponent).")
            } catch {
                showError(error.localizedDescription)
            }
        case .failure(let error):
            showError(error.localizedDescription)
        }
    }

    private func formattedDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total)s audio" }
        let mins = total / 60
        let secs = total % 60
        return "\(mins)m \(secs)s audio"
    }
}

private struct KeyboardStatsJSONDocument: FileDocument, Sendable {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct KeyboardStatsCSVDocument: FileDocument, Sendable {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
