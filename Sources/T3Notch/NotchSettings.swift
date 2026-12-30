import AppKit
import SwiftUI
import T3NotchCore

@MainActor
final class NotchSettingsWindow: NSWindow {
    init(store: NotchStore) {
        let availableHeight = NSScreen.main?.visibleFrame.height ?? 800
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 552, height: min(650, availableHeight - 68)),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        title = L10n.pick("T3 Notch Settings", pl: "Ustawienia T3 Notch")
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let view = NotchSettingsView(store: store) { [weak self] in self?.close() }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        contentView = host
        center()
    }

    func present() {
        makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

enum SettingsTab: CaseIterable {
    case panel, threads, bar, notifications

    var title: String {
        switch self {
        case .panel: L10n.pick("Panel", pl: "Panel")
        case .threads: L10n.pick("Threads", pl: "Wątki")
        case .bar: L10n.pick("Compact bar", pl: "Pasek")
        case .notifications: L10n.pick("Notifications", pl: "Powiadomienia")
        }
    }

    func restoringDefaults(in display: NotchDisplaySettings) -> NotchDisplaySettings {
        var result = display
        let fields: [NotchDisplaySettings.Field]
        switch self {
        case .panel:
            result.resolve = .automatic
            result.gpu = .automatic
            result.uploads = .automatic
            fields = [.queuedJobs]
        case .threads:
            fields = [.recentDone, .olderDone, .settled, .project, .model, .activity, .status, .duration]
        case .bar:
            result.barStyle = .full
            fields = [.barResources, .completionCounts, .animateIcons]
        case .notifications:
            fields = [.attentionBanner, .completionBanner]
        }
        for field in fields { result[field] = true }
        return result
    }
}

struct NotchSettingsView: View {
    @Bindable var store: NotchStore
    let close: () -> Void
    @State private var tab: SettingsTab = .panel

    var body: some View {
        VStack(spacing: 0) {
            Picker(L10n.pick("Settings", pl: "Ustawienia"), selection: $tab) {
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(.horizontal, 22)
            .padding(.vertical, 12)

            NotchSettingsPreview(tab: tab, display: store.display)

            Form {
                switch tab {
                case .panel: panelSettings
                case .threads: threadSettings
                case .bar: barSettings
                case .notifications: notificationSettings
                }
            }
            .formStyle(.grouped)
            .toggleStyle(.switch)
            .id(tab)

            Divider()
            HStack {
                let restored = tab.restoringDefaults(in: store.display)
                Button(tab == .notifications
                       ? L10n.pick("Reset banners", pl: "Przywróć banery")
                       : L10n.pick("Reset this tab", pl: "Przywróć domyślne na tej karcie")) {
                    store.display = restored
                }
                .disabled(restored == store.display)
                Spacer()
                Button(L10n.pick("Done", pl: "Gotowe"), action: close)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    @ViewBuilder
    private var panelSettings: some View {
        Section {
            visibilityPicker(L10n.pick("Resolve queue", pl: "Kolejka Resolve"), selection: $store.display.resolve)
            visibilityPicker(L10n.pick("GPU queue", pl: "Kolejka GPU"), selection: $store.display.gpu)
            visibilityPicker(L10n.pick("Uploads", pl: "Wrzuty"), selection: $store.display.uploads)
            Toggle(L10n.pick("Waiting jobs and queue counts", pl: "Oczekujące zadania i licznik kolejki"),
                   isOn: $store.display[.queuedJobs])
                .disabled(store.display.resolve == .hidden && store.display.gpu == .hidden)
        } header: {
            HStack {
                Text(L10n.pick("Queues and uploads", pl: "Kolejki i wrzuty"))
                Spacer()
                Button(L10n.pick("T3 Code only", pl: "Tylko T3 Code")) {
                    store.display.showOnlyThreads()
                }
                .buttonStyle(.link)
                .disabled(store.display.showsOnlyThreads)
            }
        } footer: {
            Text(L10n.pick(
                "Auto also shows idle queues and recent uploads. Hiding a job leaves it running.",
                pl: "Auto pokazuje też wolne kolejki i zakończone wrzuty. Ukrycie zadania nie przerywa pracy."
            ))
        }
    }

    private func visibilityPicker(_ label: String, selection: Binding<NotchDisplaySettings.Visibility>) -> some View {
        LabeledContent(label) {
            Picker(label, selection: selection) {
                Text("Auto").tag(NotchDisplaySettings.Visibility.automatic)
                Text(L10n.pick("Active only", pl: "Tylko aktywne")).tag(NotchDisplaySettings.Visibility.whenActive)
                Text(L10n.pick("Hide", pl: "Ukryj")).tag(NotchDisplaySettings.Visibility.hidden)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 304)
        }
    }

    @ViewBuilder
    private var threadSettings: some View {
        Section(L10n.pick("Completed threads", pl: "Ukończone wątki")) {
            HStack {
                Toggle(L10n.pick("Last 24 hours", pl: "Ostatnie 24 godziny"), isOn: $store.display[.recentDone])
                Spacer()
                Toggle(L10n.pick("Older done", pl: "Starsze gotowe"), isOn: $store.display[.olderDone])
                Spacer()
                Toggle("Settled", isOn: $store.display[.settled])
            }
            .toggleStyle(.checkbox)
        }
        Section {
            HStack {
                Toggle(L10n.pick("Project and host", pl: "Projekt i komputer"), isOn: $store.display[.project])
                Spacer()
                Toggle(L10n.pick("Model", pl: "Model"), isOn: $store.display[.model])
                Spacer()
                Toggle(L10n.pick("Current activity", pl: "Bieżąca czynność"), isOn: $store.display[.activity])
            }
            .toggleStyle(.checkbox)
            Toggle(L10n.pick("Status label", pl: "Nazwa statusu"), isOn: $store.display[.status])
            Toggle(L10n.pick("Elapsed time", pl: "Czas trwania"), isOn: $store.display[.duration])
        } header: {
            HStack {
                Text(L10n.pick("Thread details", pl: "Szczegóły wątku"))
                Spacer()
                Button(L10n.pick("Single line", pl: "Jeden wiersz")) {
                    store.display.useSingleLineThreads()
                }
                .buttonStyle(.link)
                .disabled(!store.display[.project] && !store.display[.model] && !store.display[.activity])
            }
        }
    }

    @ViewBuilder
    private var barSettings: some View {
        Section {
            Picker(L10n.pick("Compact bar", pl: "Zwinięty pasek"), selection: $store.display.barStyle) {
                Text(L10n.pick("Thread title", pl: "Tytuł wątku")).tag(NotchDisplaySettings.BarStyle.full)
                Text(L10n.pick("Status", pl: "Status")).tag(NotchDisplaySettings.BarStyle.status)
                Text(L10n.pick("Icon only", pl: "Sama ikona")).tag(NotchDisplaySettings.BarStyle.icon)
            }
            .pickerStyle(.segmented)
            Toggle(L10n.pick("Queue and upload indicators", pl: "Wskaźniki kolejek i wrzutów"), isOn: $store.display[.barResources])
                .disabled(store.display.showsOnlyThreads)
        } footer: {
            Text(L10n.pick(
                "On displays with a camera cutout, the compact bar always uses a status icon.",
                pl: "Na ekranie z wycięciem na kamerę zwinięty pasek zawsze ma postać ikony."
            ))
        }

        Section(L10n.pick("Bar and panel", pl: "Pasek i panel")) {
            Toggle(L10n.pick("Completion counts in the header", pl: "Liczby ukończonych wątków w nagłówku"), isOn: $store.display[.completionCounts])
            Toggle(L10n.pick("Animate status icons", pl: "Animacja ikon statusu"), isOn: $store.display[.animateIcons])
        }
    }

    @ViewBuilder
    private var notificationSettings: some View {
        Section(L10n.pick("Show banners for", pl: "Banery w notchu")) {
            Toggle(L10n.pick("Questions, approvals, limits and errors", pl: "Pytania, zgody, limity i błędy"),
                   isOn: $store.display[.attentionBanner])
            Toggle(L10n.pick("Completed threads", pl: "Ukończenie wątku"), isOn: $store.display[.completionBanner])
        }

        Section {
            Toggle(L10n.pick("Mouse haptics", pl: "Haptyka myszki"), isOn: $store.isMX4HapticsEnabled)
            waveformPicker(L10n.pick("Decision or attention", pl: "Decyzja lub uwaga"), selection: $store.decisionHapticWaveform)
            waveformPicker(L10n.pick("Thread completed", pl: "Ukończony wątek"), selection: $store.completedHapticWaveform)
            if store.hapticStatus == .inputMonitoringRequired {
                VStack(alignment: .leading, spacing: 6) {
                    Label(store.hapticStatusText, systemImage: "lock")
                        .fontWeight(.medium)
                    Text(L10n.pick(
                        "Turn on T3 Notch. If it’s missing, click + and select it in Applications. Reopen the app if macOS asks.",
                        pl: "Włącz T3 Notch na liście. Jeśli go brakuje, dodaj go przyciskiem + z Aplikacji. Otwórz ponownie, gdy macOS o to poprosi."
                    ))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button(store.inputMonitoringButtonTitle) { store.openInputMonitoringSettings() }
                        Button(L10n.pick("Check again", pl: "Sprawdź ponownie")) { store.refreshDetectedHapticDevice() }
                            .disabled(store.isCheckingMouse)
                    }
                }
                .padding(.vertical, 3)
            } else {
                HStack {
                    Text(store.hapticStatusText)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.pick("Check again", pl: "Sprawdź ponownie"), systemImage: "arrow.clockwise") {
                        store.refreshDetectedHapticDevice()
                    }
                    .labelStyle(.iconOnly)
                    .disabled(store.isCheckingMouse)
                    Button(L10n.pick("Test vibration", pl: "Testuj wibrację")) {
                        store.testHaptic()
                    }
                    .disabled(store.isCheckingMouse || store.hapticStatus?.device == nil)
                }
            }
        } header: {
            Text("Logitech")
        } footer: {
            if store.hapticStatus != .inputMonitoringRequired {
                Text(L10n.pick("Haptics work independently of banners.", pl: "Wibracje działają niezależnie od banerów."))
            }
        }
        .onAppear { store.refreshDetectedHapticDevice() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.refreshDetectedHapticDevice()
        }
    }

    private func waveformPicker(_ label: String, selection: Binding<MX4HapticWaveform?>) -> some View {
        let previewSelection = Binding(
            get: { selection.wrappedValue },
            set: { choice in
                selection.wrappedValue = choice
                if let choice { store.testHaptic(waveform: choice) }
            }
        )
        return Picker(label, selection: previewSelection) {
            Text(L10n.pick("Off", pl: "Wyłączone")).tag(nil as MX4HapticWaveform?)
            ForEach(MX4HapticWaveform.menuChoices, id: \.self) { waveform in
                Text(waveform.displayName).tag(Optional(waveform))
            }
        }
        .disabled(!store.isMX4HapticsEnabled)
    }
}
