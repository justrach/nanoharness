import SwiftUI

/// Shows what CodeGraff has learned locally on this device from typing: per-key touch
/// offsets, recurring typo fixes, learned next-word bigrams, and explicitly kept words.
struct TypingInsightsView: View {
    @Environment(\.scenePhase) private var scenePhase

    @State private var adaptiveSummary = KeyboardBridge.shared.adaptiveTouchSummary
    @State private var offCenterInsights = KeyboardBridge.shared.adaptiveTouchOffCenterInsights
    @State private var topFixes: [LearnedFixInsight] = []
    @State private var topBigrams: [LearnedBigramInsight] = []
    @State private var keptWords: [String] = []
    @State private var showAllFixes = false
    @State private var confirmingReset = false

    private let collapsedFixLimit = 5

    var body: some View {
        List {
            touchSection
            if !offCenterInsights.isEmpty {
                offCenterSection
            }
            if !topFixes.isEmpty {
                fixesSection
            }
            if !topBigrams.isEmpty || !keptWords.isEmpty {
                vocabularySection
            }
            resetSection
        }
        .listStyle(.insetGrouped)
        .harnessGroupedList()
        .navigationTitle("Typing Insights")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                reload()
            }
        }
        .confirmationDialog(
            "Reset typing learning?",
            isPresented: $confirmingReset,
            titleVisibility: .visible
        ) {
            Button("Reset All Learning", role: .destructive) {
                KeyboardBridge.shared.resetTypingLearning()
                reload()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clears learned touch offsets, personal typo fixes, kept words, and next-word predictions from this iPhone.")
        }
    }

    private var touchSection: some View {
        Section {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(adaptiveSummary.active ? "Personalized touch active" : "Adapting to your taps")
                        .font(Theme.sans(15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(
                        adaptiveSummary.active
                            ? "Key target centers have adapted to where your thumbs naturally land."
                            : "\(min(adaptiveSummary.taps, AdaptiveTouchModel.activeTaps)) of \(AdaptiveTouchModel.activeTaps) validated taps across sessions needed to engage."
                    )
                    .font(Theme.sans(12.5))
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Text("\(adaptiveSummary.taps)")
                    .font(Theme.numeric(17, weight: .bold))
                    .foregroundStyle(adaptiveSummary.active ? Theme.statusCompleted : Theme.accent)
            }
            .padding(.vertical, 4)
        } header: {
            Text("Adaptive Touch")
        } footer: {
            Text("Keycap shapes stay fixed; CodeGraff adjusts invisible touch targets and spatial scoring locally on device.")
        }
    }

    private var offCenterSection: some View {
        Section("Where you tap off-center") {
            ForEach(offCenterInsights) { item in
                HStack(spacing: 12) {
                    Text(item.key.uppercased())
                        .font(Theme.sans(15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .frame(width: 28, height: 28)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Theme.border, lineWidth: 1)
                        )

                    Text(item.direction)
                        .font(Theme.sans(14))
                        .foregroundStyle(Theme.text)

                    Spacer()

                    Text(String(format: "%+.2f, %+.2f", item.dxPitch, item.dyPitch))
                        .font(Theme.numeric(12))
                        .foregroundStyle(Theme.textMuted)
                }
            }
        }
    }

    private var fixesSection: some View {
        Section {
            let visible = showAllFixes ? topFixes : Array(topFixes.prefix(collapsedFixLimit))
            ForEach(visible) { fix in
                HStack(spacing: 10) {
                    Text("\(fix.typed) → \(fix.final)")
                        .font(Theme.sans(14.5))
                        .foregroundStyle(Theme.text)

                    Spacer()

                    Text("\(fix.count)×")
                        .font(Theme.numeric(12))
                        .foregroundStyle(Theme.textMuted)

                    Button {
                        TypingLearningStore.shared.removeTypingFix(typed: fix.typed, final: fix.final)
                        reload()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.textFaint)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove fix \(fix.typed) to \(fix.final)")
                }
            }

            if topFixes.count > collapsedFixLimit {
                Button(showAllFixes ? "Show fewer" : "Show all (\(topFixes.count))") {
                    showAllFixes.toggle()
                }
                .font(Theme.sans(13.5, weight: .medium))
                .foregroundStyle(Theme.accent)
            }
        } header: {
            Text("Words you fix most")
        } footer: {
            Text("Recurring slips you erase and retype cleanly are promoted to automatic fixes.")
        }
    }

    private var vocabularySection: some View {
        Section("Phrases & kept words") {
            ForEach(topBigrams) { item in
                HStack {
                    Text(item.pair)
                        .font(Theme.sans(14.5))
                        .foregroundStyle(Theme.text)
                    Spacer()
                    Text("\(item.count)×")
                        .font(Theme.numeric(12))
                        .foregroundStyle(Theme.textMuted)
                }
            }

            if !keptWords.isEmpty {
                HStack {
                    Text("Protected words")
                        .font(Theme.sans(14.5))
                        .foregroundStyle(Theme.text)
                    Spacer()
                    Text("\(keptWords.count)")
                        .font(Theme.numeric(13))
                        .foregroundStyle(Theme.textMuted)
                }
            }
        }
    }

    private var resetSection: some View {
        Section {
            Button(role: .destructive) {
                confirmingReset = true
            } label: {
                Text("Reset All Typing Learning")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(adaptiveSummary.taps == 0 && topFixes.isEmpty && topBigrams.isEmpty && keptWords.isEmpty && offCenterInsights.isEmpty)
            .accessibilityIdentifier("typing-insights-reset-all")
        }
    }

    private func reload() {
        TypingLearningStore.shared.reloadFromDisk()
        adaptiveSummary = KeyboardBridge.shared.adaptiveTouchSummary
        offCenterInsights = KeyboardBridge.shared.adaptiveTouchOffCenterInsights
        topFixes = TypingLearningStore.shared.topTypingFixes()
        topBigrams = TypingLearningStore.shared.topBigrams()
        keptWords = LearnedWordsStore.shared.allKeptWords
    }
}
