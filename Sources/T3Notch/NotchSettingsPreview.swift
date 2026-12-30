import SwiftUI
import T3NotchCore

/// The real views, disconnected from monitoring, persistence, mouse feedback and navigation.
struct NotchSettingsPreview: View {
    let tab: SettingsTab
    let display: NotchDisplaySettings
    @State private var completed = false
    @State private var example = NotchStore(defaults: nil)

    private var height: CGFloat {
        switch tab {
        case .panel: 254
        case .threads: 230
        case .bar: 50
        case .notifications: 94
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            NotchRootView(store: example, geometry: .init(), allowAnimations: false) { _ in }
                .environment(\.t3NotchIsStaticPreview, true)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .disabled(true)
                .frame(height: height)

            HStack {
                Text(L10n.pick("Sample preview", pl: "Przykładowy widok"))
                    .foregroundStyle(NotchTokens.textSecondary)
                Spacer()
                if tab != .threads {
                    Button { completed.toggle() } label: {
                        Label(previewAction, systemImage: "arrow.triangle.2.circlepath")
                            .foregroundStyle(NotchTokens.infoBlue)
                            .frame(height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 12)
            .frame(height: 30)
        }
        .background(Color(red: 0.14, green: 0.15, blue: 0.18))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 20)
        .onChange(of: tab, initial: true) { _, _ in
            completed = false
            updateExample()
        }
        .onChange(of: completed) { updateExample() }
        .onChange(of: display) { updateExample() }
    }

    private var previewAction: String {
        if completed {
            return tab == .notifications
                ? L10n.pick("Show a question", pl: "Pokaż pytanie")
                : L10n.pick("Show active jobs", pl: "Pokaż w trakcie pracy")
        }
        return L10n.pick("Show after completion", pl: "Pokaż po zakończeniu")
    }

    private func updateExample() {
        let now = example.now
        let showsQuestion = tab == .notifications
        let main = sampleThread(
            "active", title: L10n.pick("Prepare a demo", pl: "Przygotuj prezentację"),
            badge: completed ? .done : (showsQuestion ? .input : .working), minutes: 3
        )
        var active = [main]
        var settled: [T3ThreadSummary] = []
        if tab == .threads {
            active.append(sampleThread("done", title: L10n.pick("Update the website", pl: "Zaktualizuj stronę"), badge: .done, minutes: 12))
            active.append(sampleThread("old", title: "Archive", badge: .done, minutes: 1600))
            settled.append(sampleThread("settled", title: "Done", badge: .done, minutes: 7, settled: true))
        }
        let resources = tab == .panel || tab == .bar
        let running = resources && !completed
        let job = GPUJob(name: L10n.pick("Animation", pl: "Animacja"), startedAt: now.addingTimeInterval(-120), threadId: nil, pid: nil)
        let upload = UploadActivity(
            id: "sample", label: "Demo.mp4", pid: 0, stage: completed ? "done" : "bunny_upload",
            progress: completed ? 100 : 64, startedAt: now.addingTimeInterval(-28), updatedAt: now, progressChangedAt: now,
            completedAt: completed ? now : nil
        )
        example.snapshot = DashboardSnapshot(
            capturedAt: now, environmentId: "sample", activeThreads: active,
            recentCompletedThreads: settled, completedTodayCount: completed ? 3 : 1,
            resolve: .init(state: running
                ? .busy(owner: "sample", threadId: nil, project: "Demo", startedAt: now.addingTimeInterval(-240), pid: nil)
                : .free(lastProject: resources ? "Demo" : nil, releasedAt: nil)),
            gpu: .init(activeJob: running ? job : nil, waitingTickets: running ? ["sample"] : []),
            uploads: resources ? [upload] : []
        )
        var layout = display
        if !resources { layout.showOnlyThreads() }
        example.display = layout
        example.isClickExpanded = tab == .panel || tab == .threads
        let kind: NotchEventAlert.Kind = completed ? .threadCompleted : .needsInput
        example.isEventExpanded = tab == .notifications && display.showsBanner(for: kind)
        example.activeEventAlert = example.isEventExpanded ? NotchEventAlert(kind: kind, thread: main, triggeredAt: now) : nil
    }

    private func sampleThread(
        _ id: String, title: String, badge: ThreadBadgeKind, minutes: Int, settled: Bool = false
    ) -> T3ThreadSummary {
        let date = example.now.addingTimeInterval(-Double(minutes * 60))
        return T3ThreadSummary(
            id: id, environmentId: "sample", title: title, projectTitle: "Studio",
            modelLabel: "GPT-6.3 Astra", badge: badge, startedAt: date, updatedAt: date,
            activeDetail: L10n.pick("Reviewing files", pl: "Sprawdzam pliki"),
            backgroundTaskCount: 0, isSettled: settled,
            projectMonogram: ProjectMonogram(text: "ST", color: "pink")
        )
    }
}
