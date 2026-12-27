import SwiftUI
import T3NotchCore

enum NotchStageSpace {
    static let dockName = "T3NotchDockStage"
    static let drawerName = "T3NotchDrawerStage"
}

struct InteractiveBoundsPreferenceKey: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

enum NotchLayoutMetrics {
    static let topEarRadius: CGFloat = 10
    static let hardwareWingTopEarRadius: CGFloat = 6
    static let closedBottomRadius: CGFloat = 13
    static let hardwareWingBottomRadius: CGFloat = 10
    static let expandedBottomRadius: CGFloat = 18
}

/// Górny pasek w obszarze systemowego paska menu (`closedHeight`, warstwa nad Menubar, zero wchodzenia na aktywne okna).
/// Na ekranach z fizycznym notchem (MacBook Pro) w stanie zwiniętym pokazuje wyłącznie zminimalizowane kółeczko statusu
/// po lewej stronie fizycznego notcha i rozwija się po najechaniu na kółeczko lub w sam fizyczny notch.
struct NotchDockBarView: View {
    @Bindable var store: NotchStore
    let geometry: NotchDisplayGeometry
    var allowAnimations: Bool = true
    let onInteractiveRectsChange: ([CGRect]) -> Void

    private var closedHeight: CGFloat { CGFloat(geometry.closedHeight) }
    private var expandedWidth: CGFloat { CGFloat(geometry.expandedWidth) }
    private var hardwareNotchWidth: CGFloat { CGFloat(geometry.hardwareNotchWidth) }
    private var wingWidth: CGFloat { CGFloat(geometry.compactLeftWingWidth) }

    var body: some View {
        let expanded = store.isExpanded
        let animateIcons = allowAnimations && !store.isScreenSleeping && !store.isNotchHidden && !store.isFullscreenHidden

        ZStack(alignment: .top) {
            Color.clear

            if geometry.hasHardwareNotch && !expanded {
                hardwareNotchCompactLeftWing(animateIcons: animateIcons)
            } else {
                standardOrExpandedBar(expanded: expanded, animateIcons: animateIcons)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: closedHeight, alignment: .top)
        .coordinateSpace(name: NotchStageSpace.dockName)
        .onPreferenceChange(InteractiveBoundsPreferenceKey.self, perform: onInteractiveRectsChange)
    }

    /// Minimalistyczne lewe ucho przy fizycznym notchu MacBooka Pro: samo kółeczko statusu po lewej + strefa hovera na fizycznym notchu.
    private func hardwareNotchCompactLeftWing(animateIcons: Bool) -> some View {
        let ear = NotchLayoutMetrics.hardwareWingTopEarRadius
        let rightInset = min(14, hardwareNotchWidth * 0.08)
        let totalWidth = ear + wingWidth + hardwareNotchWidth
        let xOffset = -((ear + wingWidth) * 0.5)

        return Button {
            store.expandByClick()
        } label: {
            HStack(spacing: 0) {
                Color.clear
                    .frame(width: ear, height: closedHeight)

                ZStack {
                    compactLeadingBadge(animateIcons: animateIcons, size: 14.5)

                    if let dotColor = compactActivityDotColor {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 5.0, height: 5.0)
                            .overlay(
                                Circle()
                                    .stroke(NotchTokens.surfaceTop, lineWidth: 1.2)
                            )
                            .offset(x: 5.5, y: 5.2)
                    }
                }
                .offset(x: 0.75)
                .frame(width: wingWidth, height: closedHeight)

                Color.clear
                    .frame(width: hardwareNotchWidth, height: closedHeight)
            }
            .frame(width: totalWidth, height: closedHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            HardwareLeftWingNotchShape(
                topCornerRadius: ear,
                bottomCornerRadius: NotchLayoutMetrics.hardwareWingBottomRadius,
                rightInset: rightInset
            )
            .fill(NotchTokens.surfaceTop)
        )
        .clipShape(
            HardwareLeftWingNotchShape(
                topCornerRadius: ear,
                bottomCornerRadius: NotchLayoutMetrics.hardwareWingBottomRadius,
                rightInset: rightInset
            )
        )
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: InteractiveBoundsPreferenceKey.self,
                    value: [proxy.frame(in: .named(NotchStageSpace.dockName))]
                )
            }
        )
        .offset(x: xOffset)
    }

    private func standardOrExpandedBar(expanded: Bool, animateIcons: Bool) -> some View {
        let bottomRadius: CGFloat = expanded ? 0 : NotchLayoutMetrics.closedBottomRadius

        return Group {
            if expanded {
                if geometry.hasHardwareNotch {
                    hardwareNotchExpandedHeaderBar(animateIcons: animateIcons)
                        .frame(width: expandedWidth, height: closedHeight)
                } else {
                    expandedHeaderBar(animateIcons: animateIcons)
                        .frame(width: expandedWidth, height: closedHeight)
                }
            } else {
                compactContent(animateIcons: animateIcons)
                    .frame(height: closedHeight)
            }
        }
        .padding(.horizontal, NotchLayoutMetrics.topEarRadius)
        .background(
            TopNotchShape(topCornerRadius: NotchLayoutMetrics.topEarRadius, bottomCornerRadius: bottomRadius)
                .fill(NotchTokens.surfaceTop)
        )
        .overlay(
            TopNotchRimShape(
                topCornerRadius: NotchLayoutMetrics.topEarRadius,
                bottomCornerRadius: bottomRadius,
                includeBottomEdge: !expanded
            )
            .stroke(NotchTokens.hairline, lineWidth: 1)
        )
        .clipShape(TopNotchShape(topCornerRadius: NotchLayoutMetrics.topEarRadius, bottomCornerRadius: bottomRadius))
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: InteractiveBoundsPreferenceKey.self,
                    value: [proxy.frame(in: .named(NotchStageSpace.dockName))]
                )
            }
        )
    }

    private var compactActivityDotColor: Color? {
        let activeUploads = store.displayedActiveUploads
        if activeUploads.contains(where: { $0.isStalled(at: store.now) }) { return NotchTokens.warningAmber }
        if store.snapshot.resolve.isBusyOrReserved { return NotchTokens.resolveAccent }
        if store.snapshot.gpu.isBusy { return NotchTokens.gpuCyan }
        if !activeUploads.isEmpty { return NotchTokens.infoBlue }
        if store.snapshot.totalQueuedItemsCount > 0 { return NotchTokens.warningAmber }
        if !store.displayedCompletedUploads.isEmpty { return NotchTokens.successEmerald }
        return nil
    }

    private func hardwareNotchExpandedHeaderBar(animateIcons: Bool) -> some View {
        let sideWidth = max(110, (expandedWidth - hardwareNotchWidth) * 0.5)
        return HStack(spacing: 0) {
            HStack(spacing: 8) {
                if let alert = store.activeEventAlert {
                    Button {
                        store.dismissFromOutsideClick()
                        T3Navigator.openThread(alert.thread)
                    } label: {
                        HStack(spacing: 8) {
                            T3StatusBadgeIcon(kind: alert.kind.badgeKind, size: 13.5, allowAnimation: animateIcons)
                            Text(alert.kind.shortHeadlinePL)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(NotchTokens.color(for: alert.kind.badgeKind))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(ImmediatePressButtonStyle())
                } else {
                    compactLeadingBadge(animateIcons: animateIcons, size: 13.5)
                    Text(shortExpandedSideTitle)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(NotchTokens.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .frame(width: sideWidth, height: closedHeight)

            Color.clear
                .frame(width: hardwareNotchWidth, height: closedHeight)

            HStack(spacing: 5) {
                Spacer(minLength: 0)
                HeaderIconButton(
                    helpText: store.isPinned ? L10n.pick("Unpin panel", pl: "Odepnij stały podgląd na ekranie") : L10n.pick("Pin panel (keeps it open above other windows)", pl: "Przypnij widok (aktywne okna pozostaną zawsze nad nim)"),
                    isActive: store.isPinned
                ) {
                    store.togglePin()
                } icon: {
                    PinGlyphShape(pinned: store.isPinned)
                        .stroke(
                            store.isPinned ? NotchTokens.infoBlue : NotchTokens.textSecondary,
                            style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                        )
                        .frame(width: 12, height: 12)
                }

                HeaderIconButton(helpText: L10n.pick("Show T3 Code window", pl: "Pokaż okno T3 Code"), isActive: false) {
                    store.dismissFromOutsideClick()
                    T3Navigator.activateT3Code()
                } icon: {
                    HStack(spacing: 3) {
                        Text("T3 Code")
                            .font(.system(size: 11, weight: .medium))
                        ExternalJumpArrowShape()
                            .stroke(NotchTokens.textSecondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                            .frame(width: 9, height: 9)
                    }
                    .foregroundStyle(NotchTokens.textSecondary)
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .frame(width: sideWidth, height: closedHeight)
        }
    }

    private var shortExpandedSideTitle: String {
        switch store.snapshot.glanceMode {
        case .needsYou(let count, _):
            return count == 1 ? L10n.pick("Needs you", pl: "Czeka na Ciebie") : L10n.pick("Waiting (\(count))", pl: "Czeka (\(count))")
        case .working:
            let runningCount = store.snapshot.runningThreads.count
            return runningCount <= 1 ? L10n.pick("Working", pl: "Praca w toku") : L10n.pick("\(runningCount) running", pl: "\(runningCount) w toku")
        case .allClear:
            let unsettled = store.unsettledDoneThreads.count
            return unsettled > 0 ? L10n.pick("\(unsettled) to settle", pl: "\(unsettled) do Settle") : L10n.pick("Done", pl: "Gotowe")
        }
    }

    private func compactContent(animateIcons: Bool) -> some View {
        Button {
            store.expandByClick()
        } label: {
            HStack(spacing: 8) {
                compactLeadingBadge(animateIcons: animateIcons, size: 13.5)
                compactTitleText
                compactResourceDots
            }
            .padding(.horizontal, 12)
            .frame(height: closedHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func expandedHeaderBar(animateIcons: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            if let alert = store.activeEventAlert {
                Button {
                    store.dismissFromOutsideClick()
                    T3Navigator.openThread(alert.thread)
                } label: {
                    HStack(alignment: .center, spacing: 8) {
                        T3StatusBadgeIcon(kind: alert.kind.badgeKind, size: 13.5, allowAnimation: animateIcons)
                        Text("\(alert.kind.headlinePL) · \(DashboardSnapshot.compactTitle(alert.thread.title, maxLength: 26))")
                            .font(.system(size: 12.5, weight: .semibold))
                            .tracking(-0.15)
                            .foregroundStyle(NotchTokens.color(for: alert.kind.badgeKind))
                            .lineLimit(1)
                        Spacer(minLength: 6)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ImmediatePressButtonStyle())
            } else {
                compactLeadingBadge(animateIcons: animateIcons, size: 13.5)
                Text(expandedHeadlineTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .tracking(-0.15)
                    .foregroundStyle(NotchTokens.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 6)
            }

            if store.snapshot.totalQueuedItemsCount > 0 {
                Text(L10n.pick("Queue \(store.snapshot.totalQueuedItemsCount)", pl: "Kolejka \(store.snapshot.totalQueuedItemsCount)"))
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(NotchTokens.warningAmber)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(NotchTokens.warningAmber.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            }

            HeaderIconButton(
                helpText: store.isPinned ? L10n.pick("Unpin panel", pl: "Odepnij stały podgląd na ekranie") : L10n.pick("Pin panel (keeps it open above other windows)", pl: "Przypnij widok (aktywne okna pozostaną zawsze nad nim)"),
                isActive: store.isPinned
            ) {
                store.togglePin()
            } icon: {
                PinGlyphShape(pinned: store.isPinned)
                    .stroke(
                        store.isPinned ? NotchTokens.infoBlue : NotchTokens.textSecondary,
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                    )
                    .frame(width: 12, height: 12)
            }

            HeaderIconButton(helpText: L10n.pick("Show T3 Code window", pl: "Pokaż okno T3 Code"), isActive: false) {
                store.dismissFromOutsideClick()
                T3Navigator.activateT3Code()
            } icon: {
                HStack(spacing: 3.5) {
                    Text("T3 Code")
                        .font(.system(size: 11, weight: .medium))
                    ExternalJumpArrowShape()
                        .stroke(NotchTokens.textSecondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .frame(width: 9.5, height: 9.5)
                }
                .foregroundStyle(NotchTokens.textSecondary)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: closedHeight)
    }

    @ViewBuilder
    private func compactLeadingBadge(animateIcons: Bool, size: CGFloat) -> some View {
        switch store.snapshot.glanceMode {
        case .needsYou:
            let topKind = store.snapshot.attentionThreads.first?.badge ?? .approval
            T3StatusBadgeIcon(kind: topKind, size: size, allowAnimation: animateIcons)
        case .working:
            let hasRunning = store.snapshot.runningThreads.contains { $0.badge == .working || $0.badge == .preparing }
            T3StatusBadgeIcon(kind: hasRunning ? .working : .waiting, size: size, allowAnimation: animateIcons)
        case .allClear:
            T3StatusBadgeIcon(kind: .done, size: size, allowAnimation: false)
        }
    }

    @ViewBuilder
    private var compactTitleText: some View {
        switch store.snapshot.glanceMode {
        case .needsYou(let count, let title):
            HStack(spacing: 5) {
                Text(count > 1 ? L10n.pick("Waiting (\(count))", pl: "Czeka (\(count))") : L10n.pick("Needs you", pl: "Czeka na Ciebie"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(NotchTokens.warningAmber)
                Text("·")
                    .foregroundStyle(NotchTokens.textMuted)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(NotchTokens.textPrimary)
                    .lineLimit(1)
            }
        case .working(let activeCount, let summary):
            HStack(spacing: 5) {
                if activeCount > 1 {
                    Text(L10n.pick("\(activeCount) running", pl: "\(activeCount) w toku"))
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(NotchTokens.infoBlue)
                    Text("·")
                        .foregroundStyle(NotchTokens.textMuted)
                }
                Text(summary)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(NotchTokens.textPrimary)
                    .lineLimit(1)
            }
        case .allClear(let doneToday):
            let unsettledCount = store.unsettledDoneThreads.count
            HStack(spacing: 5) {
                Text(L10n.pick("All done", pl: "Wszystko gotowe"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(NotchTokens.textPrimary)
                if unsettledCount > 0 {
                    Text("· \(unsettledCount) do Settle")
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(NotchTokens.successEmerald)
                } else if doneToday > 0 {
                    Text(L10n.pick("· \(doneToday) today", pl: "· \(doneToday) dziś"))
                        .font(.system(size: 11.5, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(NotchTokens.textSecondary)
                }
            }
        }
    }

    @ViewBuilder
    private var compactResourceDots: some View {
        let resBusy = store.snapshot.resolve.isBusyOrReserved
        let resQueue = store.snapshot.resolve.tickets.count
        let gpuBusy = store.snapshot.gpu.isBusy
        let gpuQueue = store.snapshot.gpu.waitingTickets.count
        let activeUploads = store.displayedActiveUploads
        let completedUploads = store.displayedCompletedUploads
        let upCount = activeUploads.count + store.snapshot.resolve.activeExports.filter(\.resolveReleased).count

        if resBusy || resQueue > 0 || gpuBusy || gpuQueue > 0 || upCount > 0 || !completedUploads.isEmpty {
            HStack(spacing: 6) {
                Rectangle()
                    .fill(NotchTokens.divider)
                    .frame(width: 1, height: 12)

                if resBusy || resQueue > 0 {
                    HStack(spacing: 3.5) {
                        Circle()
                            .fill(resBusy ? NotchTokens.resolveAccent : NotchTokens.warningAmber)
                            .frame(width: 6, height: 6)
                        Text(resQueue > 0 ? "R+\(resQueue)" : "Resolve")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(NotchTokens.textSecondary)
                    }
                }

                if gpuBusy || gpuQueue > 0 {
                    HStack(spacing: 3.5) {
                        Circle()
                            .fill(NotchTokens.gpuCyan)
                            .frame(width: 6, height: 6)
                        Text(gpuQueue > 0 ? "GPU+\(gpuQueue)" : "GPU")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(NotchTokens.textSecondary)
                    }
                }

                if upCount > 0 {
                    let primaryUpload = activeUploads.first
                    let anyStalled = activeUploads.contains { $0.isStalled(at: store.now) }
                    HStack(spacing: 3.5) {
                        Circle()
                            .fill(anyStalled ? NotchTokens.warningAmber : NotchTokens.infoBlue)
                            .frame(width: 6, height: 6)
                        Text(compactUploadChipText(primary: primaryUpload, uploadCount: activeUploads.count, stalled: anyStalled))
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(anyStalled ? NotchTokens.warningAmber : NotchTokens.textSecondary)
                    }
                } else if !completedUploads.isEmpty {
                    HStack(spacing: 3.5) {
                        Circle()
                            .fill(NotchTokens.successEmerald)
                            .frame(width: 6, height: 6)
                        Text(completedUploads.count > 1
                             ? L10n.pick("Uploaded ×\(completedUploads.count)", pl: "Wrzut ×\(completedUploads.count)")
                             : L10n.pick("Upload ready", pl: "Wrzut gotowy"))
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(NotchTokens.successEmerald)
                    }
                }
            }
        }
    }

    private func compactUploadChipText(primary: UploadActivity?, uploadCount: Int, stalled: Bool) -> String {
        let base = L10n.pick("Upload", pl: "Wrzut")
        if stalled {
            let word = L10n.pick("stalled", pl: "stoi")
            if let pct = primary?.progress {
                return "\(base) \(pct)% · \(word)"
            }
            return "\(base) · \(word)"
        }
        if uploadCount > 1 {
            if let pct = primary?.progress {
                return "\(base) \(pct)% +\(uploadCount - 1)"
            }
            return "\(base) ×\(uploadCount)"
        }
        if let pct = primary?.progress {
            return "\(base) \(pct)%"
        }
        return base
    }

    private var expandedHeadlineTitle: String {
        switch store.snapshot.glanceMode {
        case .needsYou(let count, _):
            return count == 1 ? L10n.pick("1 thread needs your decision", pl: "1 wątek czeka na Twoją decyzję") : L10n.pick("\(count) threads need your decision", pl: "\(count) wątki czekają na Twoją decyzję")
        case .working:
            let runningCount = store.snapshot.runningThreads.count
            if runningCount == 0 {
                return "Zadania produkcyjne w tle"
            }
            return runningCount == 1 ? L10n.pick("Working · 1 active thread", pl: "Praca w toku · 1 aktywny wątek") : L10n.pick("Working · \(runningCount) active threads", pl: "Praca w toku · \(runningCount) aktywne wątki")
        case .allClear(let doneToday):
            let unsettledCount = store.unsettledDoneThreads.count
            if unsettledCount > 0 {
                return L10n.pick("All done · \(unsettledCount) to settle", pl: "Wszystko gotowe · \(unsettledCount) do Settle")
            }
            return doneToday > 0 ? L10n.pick("All done · \(doneToday) completed today", pl: "Wszystko gotowe · \(doneToday) ukończone dziś") : L10n.pick("All done · machine idle", pl: "Wszystko gotowe · maszyna wolna")
        }
    }
}

/// Wysuwana w dół szuflada pod paskiem menu (żyje na warstwie `.normal` zawsze POD aktywnym oknem).
struct NotchDrawerCardView: View {
    @Bindable var store: NotchStore
    let geometry: NotchDisplayGeometry
    var allowAnimations: Bool = true
    var previewSwipeOffsets: [String: CGFloat] = [:]
    let onInteractiveRectsChange: ([CGRect]) -> Void

    var body: some View {
        let expanded = store.isExpanded
        let animateIcons = allowAnimations && !store.isScreenSleeping && !store.isNotchHidden && !store.isFullscreenHidden

        ZStack(alignment: .top) {
            Color.clear

            if expanded {
                drawerBody(animateIcons: animateIcons)
                    .frame(width: CGFloat(geometry.expandedWidth))
                    .background(
                        BottomDrawerShape(bottomCornerRadius: NotchLayoutMetrics.expandedBottomRadius)
                            .fill(
                                LinearGradient(
                                    colors: [NotchTokens.surfaceTop, NotchTokens.surfaceBottom],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .shadow(color: Color.black.opacity(0.50), radius: 22, x: 0, y: 12)
                    )
                    .overlay(
                        BottomDrawerRimShape(bottomCornerRadius: NotchLayoutMetrics.expandedBottomRadius)
                            .stroke(NotchTokens.hairline, lineWidth: 1)
                    )
                    .clipShape(BottomDrawerShape(bottomCornerRadius: NotchLayoutMetrics.expandedBottomRadius))
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: InteractiveBoundsPreferenceKey.self,
                                value: [proxy.frame(in: .named(NotchStageSpace.drawerName))]
                            )
                        }
                    )
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .top).combined(with: .opacity),
                            removal: .move(edge: .top).combined(with: .opacity)
                        )
                    )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .coordinateSpace(name: NotchStageSpace.drawerName)
        .onPreferenceChange(InteractiveBoundsPreferenceKey.self) { rects in
            onInteractiveRectsChange(expanded ? rects : [])
        }
    }

    private func drawerBody(animateIcons: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            DividerLine()

            if let alert = store.activeEventAlert {
                eventAlertBanner(alert)
            }

            // Alert sam z siebie = tylko ten jeden wątek; pełna lista dopiero po najechaniu/kliknięciu.
            if !store.showsAlertOnly {
                if store.activeEventAlert != nil {
                    DividerLine()
                }

                if Self.hasLocalQueues || store.snapshot.hasResourceQueuesToDisplay {
                    studioResourcesSection(animateIcons: animateIcons)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)

                    DividerLine()
                }

                threadsSection(animateIcons: animateIcons)
                    .padding(.top, 8)
                    .padding(.bottom, 12)
            }
        }
    }

    private func eventAlertBanner(_ alert: NotchEventAlert) -> some View {
        EventAlertBannerRow(
            alert: alert,
            canSettle: store.canSettle(alert.thread),
            onOpen: {
                store.dismissFromOutsideClick()
                T3Navigator.openThread(alert.thread)
            },
            onSettle: {
                store.settleThread(alert.thread)
            }
        )
    }

    // MARK: - Studio Resources

    /// Opcjonalne kolejki Resolve/GPU: sekcja widoczna tylko na maszynach, które ich używają.
    private static let hasLocalQueues = StudioQueuesReader().hasConfiguredLocalQueues

    private func studioResourcesSection(animateIcons: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            resolveRow(animateIcons: animateIcons)
            gpuRow()
            if !store.displayedUploads.isEmpty {
                uploadsSection(animateIcons: animateIcons)
            }
        }
    }

    @ViewBuilder
    private func resolveRow(animateIcons: Bool) -> some View {
        let resolve = store.snapshot.resolve
        let targetThreadId = resolve.activeThreadId
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(resolveIndicatorColor(resolve))
                .frame(width: 7, height: 7)
                .frame(width: 13.5, alignment: .center)
                .offset(y: -1)

            Text("Resolve")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NotchTokens.textPrimary)
                .frame(width: 54, alignment: .leading)

            Group {
                switch resolve.state {
                case .free(let lastProject, _):
                    if let lastProject, !lastProject.isEmpty {
                        Text(L10n.pick("Free · last \(DashboardSnapshot.compactTitle(lastProject, maxLength: 24))", pl: "Wolny · ostatnio \(DashboardSnapshot.compactTitle(lastProject, maxLength: 24))"))
                            .foregroundStyle(NotchTokens.textSecondary)
                    } else {
                        Text(L10n.pick("Free", pl: "Wolny do pracy"))
                            .foregroundStyle(NotchTokens.successEmerald)
                    }
                case .reserved(_, _, let project, let rem):
                    Text(L10n.pick("Reserved · \(project) (\(rem)s)", pl: "Rezerwacja · \(project) (\(rem)s)"))
                        .foregroundStyle(NotchTokens.warningAmber)
                case .busy(_, _, let project, let startedAt, _):
                    HStack(spacing: 5) {
                        Text(project.isEmpty ? L10n.pick("Busy", pl: "Zajęty") : project)
                            .foregroundStyle(NotchTokens.textPrimary)
                            .lineLimit(1)
                        if let elapsed = DurationFormatter.short(from: startedAt, now: store.now) {
                            Text(elapsed)
                                .foregroundStyle(NotchTokens.textMuted)
                                .monospacedDigit()
                        }
                    }
                }
            }
            .font(.system(size: 12, weight: .regular))

            Spacer(minLength: 4)

            if let targetThreadId {
                Button {
                    store.dismissFromOutsideClick()
                    T3Navigator.openThread(environmentId: store.snapshot.effectiveResolveEnvironmentId, threadId: targetThreadId)
                } label: {
                    Text(L10n.pick("Thread", pl: "Wątek"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(NotchTokens.infoBlue)
                }
                .buttonStyle(.plain)
            }
        }

        if !resolve.tickets.isEmpty {
            HStack(spacing: 6) {
                Spacer().frame(width: 62)
                Text(L10n.pick("Queued:", pl: "W kolejce:"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(NotchTokens.textMuted)
                HStack(spacing: 5) {
                    ForEach(Array(resolve.tickets.prefix(3).enumerated()), id: \.element.id) { idx, ticket in
                        Button {
                            if let tid = ticket.threadId {
                                store.dismissFromOutsideClick()
                                T3Navigator.openThread(environmentId: store.snapshot.effectiveResolveEnvironmentId, threadId: tid)
                            }
                        } label: {
                            Text("\(idx + 1). \(DashboardSnapshot.compactTitle(ticket.project, maxLength: 20)) · P\(ticket.priority)")
                                .font(.system(size: 11, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(NotchTokens.warningAmber)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(NotchTokens.elevatedRow, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                    }
                    if resolve.tickets.count > 3 {
                        Text("+\(resolve.tickets.count - 3)")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(NotchTokens.textMuted)
                    }
                }
                Spacer(minLength: 0)
            }
        }

        ForEach(resolve.activeExports) { exp in
            HStack(spacing: 6) {
                Spacer().frame(width: 62)
                T3StatusBadgeIcon(kind: .working, size: 11, allowAnimation: animateIcons)
                Text("\(DashboardSnapshot.compactTitle(exp.name, maxLength: 22)) · \(exp.phaseLabelPL)")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(NotchTokens.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder
    private func gpuRow() -> some View {
        let gpu = store.snapshot.gpu

        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(gpu.isBusy ? NotchTokens.gpuCyan : NotchTokens.successEmerald.opacity(0.85))
                .frame(width: 7, height: 7)
                .frame(width: 13.5, alignment: .center)
                .offset(y: -1)

            Text("GPU")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NotchTokens.textPrimary)
                .frame(width: 54, alignment: .leading)

            if let job = gpu.activeJob {
                HStack(spacing: 5) {
                    Text(job.name)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(NotchTokens.textPrimary)
                        .lineLimit(1)
                    if let elapsed = DurationFormatter.short(from: job.startedAt, now: store.now) {
                        Text(elapsed)
                            .font(.system(size: 12, weight: .regular))
                            .monospacedDigit()
                            .foregroundStyle(NotchTokens.textMuted)
                    }
                    if !gpu.waitingTickets.isEmpty {
                        Text(L10n.pick("+\(gpu.waitingTickets.count) waiting", pl: "+\(gpu.waitingTickets.count) czeka"))
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(NotchTokens.warningAmber)
                    }
                }
            } else {
                Text(L10n.pick("Free", pl: "Wolne"))
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(NotchTokens.textSecondary)
            }

            Spacer(minLength: 4)
        }
    }

    @ViewBuilder
    private func uploadsSection(animateIcons: Bool) -> some View {
        let uploads = store.displayedUploads
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(uploads.prefix(3).enumerated()), id: \.element.id) { idx, upload in
                UploadProcessRow(
                    upload: upload,
                    showSectionLabel: idx == 0,
                    now: store.now,
                    animateIcons: animateIcons,
                    allowLocalReveal: store.isLocalUpload(upload),
                    onStepAction: { action in
                        store.dismissFromOutsideClick()
                        T3Navigator.performUploadAction(action)
                    },
                    onOpenThread: upload.threadId.map { tid in
                        {
                            let envId = upload.environmentId ?? store.snapshot.environmentId
                            store.dismissFromOutsideClick()
                            T3Navigator.openThread(environmentId: envId, threadId: tid)
                        }
                    },
                    onDismiss: upload.isCompleted ? {
                        store.dismissCompletedUpload(upload)
                    } : nil
                )
            }
            if uploads.count > 3 {
                HStack(spacing: 8) {
                    Color.clear.frame(width: 13.5, height: 1)
                    Color.clear.frame(width: 54, height: 1)
                    Text(L10n.pick("+\(uploads.count - 3) more uploads", pl: "+\(uploads.count - 3) kolejne wrzuty"))
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(NotchTokens.textMuted)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func resolveIndicatorColor(_ resolve: ResolveQueueSnapshot) -> Color {
        switch resolve.state {
        case .free: NotchTokens.successEmerald.opacity(0.85)
        case .reserved: NotchTokens.warningAmber
        case .busy: NotchTokens.resolveAccent
        }
    }

    // MARK: - T3 Code Threads Section (Active + Settled 1:1 z T3 Code)

    private func threadsSection(animateIcons: Bool) -> some View {
        let active = store.displayedPrimaryActiveThreads
        let olderDone = store.displayedOlderDoneThreads
        let settled = store.displayedSettledThreads
        let doneUnsettledCount = store.unsettledDoneThreads.count
        let settleableOlderCount = store.settleableOlderDoneThreads.count

        return VStack(alignment: .leading, spacing: 2) {
            if !active.isEmpty {
                HStack(spacing: 6) {
                    Text(L10n.pick("Active in T3 Code", pl: "Aktywne w T3 Code"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NotchTokens.textMuted)
                    Text("\(active.count)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(NotchTokens.textMuted)
                    Spacer()
                    if doneUnsettledCount >= 2 {
                        Button {
                            store.settleAllDoneThreads()
                        } label: {
                            HStack(spacing: 4) {
                                SettleCheckGlyphShape()
                                    .stroke(NotchTokens.textSecondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                                    .frame(width: 10, height: 10)
                                Text(L10n.pick("Settle done (\(doneUnsettledCount))", pl: "Settle gotowe (\(doneUnsettledCount))"))
                                    .font(.system(size: 11, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(NotchTokens.textSecondary)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(NotchTokens.elevatedRow, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(ImmediatePressButtonStyle())
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 2)
                .padding(.bottom, 3)

                if active.count > 7 {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(active.prefix(16)) { thread in
                                activeThreadRow(thread, animateIcons: animateIcons)
                            }
                        }
                    }
                    .frame(maxHeight: (store.showSettledSection || store.showOlderDoneSection) ? 270 : 376)
                } else {
                    ForEach(active) { thread in
                        activeThreadRow(thread, animateIcons: animateIcons)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    T3StatusBadgeIcon(kind: .done, size: 13.5, allowAnimation: false)
                    Text(
                        olderDone.isEmpty
                            ? L10n.pick("All threads settled - safe to step away.", pl: "Wszystkie wątki rozliczone (Settled) - możesz spokojnie odejść.")
                            : L10n.pick("No recent active threads - older done are folded below.", pl: "Brak bieżących wątków - starsze gotowe są zwinięte poniżej.")
                    )
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(NotchTokens.textSecondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }

            if !olderDone.isEmpty {
                HStack(spacing: 6) {
                    Button {
                        store.toggleOlderDoneSection()
                    } label: {
                        HStack(spacing: 8) {
                            ChevronRightGlyphShape()
                                .stroke(NotchTokens.textMuted, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                                .frame(width: 10, height: 10)
                                .rotationEffect(.degrees(store.showOlderDoneSection ? 90 : 0))
                                .frame(width: 13.5, alignment: .center)
                            HStack(spacing: 5) {
                                Text(L10n.pick("Older done", pl: "Starsze gotowe"))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(NotchTokens.textMuted)
                                Text("\(olderDone.count)")
                                    .font(.system(size: 11, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(NotchTokens.textMuted.opacity(0.8))
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if settleableOlderCount >= 1 {
                        Button {
                            store.settleAllOlderDoneThreads()
                        } label: {
                            HStack(spacing: 4) {
                                SettleCheckGlyphShape()
                                    .stroke(NotchTokens.textSecondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                                    .frame(width: 10, height: 10)
                                Text(settleableOlderCount == 1 ? "Settle" : "Settle (\(settleableOlderCount))")
                                    .font(.system(size: 11, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(NotchTokens.textSecondary)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(NotchTokens.elevatedRow, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(ImmediatePressButtonStyle())
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, active.isEmpty ? 4 : 7)
                .padding(.bottom, 3)

                if store.showOlderDoneSection {
                    if olderDone.count > 5 {
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(olderDone) { thread in
                                    activeThreadRow(thread, animateIcons: false)
                                }
                            }
                        }
                        .frame(maxHeight: 220)
                    } else {
                        ForEach(olderDone) { thread in
                            activeThreadRow(thread, animateIcons: false)
                        }
                    }
                }
            }

            if !settled.isEmpty {
                Button {
                    store.toggleSettledSection()
                } label: {
                    HStack(spacing: 8) {
                        ChevronRightGlyphShape()
                            .stroke(NotchTokens.textMuted, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                            .frame(width: 10, height: 10)
                            .rotationEffect(.degrees(store.showSettledSection ? 90 : 0))
                            .frame(width: 13.5, alignment: .center)
                        HStack(spacing: 5) {
                            Text("Settled")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(NotchTokens.textMuted)
                            Text("\(settled.count)")
                                .font(.system(size: 11, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(NotchTokens.textMuted.opacity(0.8))
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, (active.isEmpty && olderDone.isEmpty) ? 4 : 7)
                    .padding(.bottom, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if store.showSettledSection {
                    ForEach(settled.prefix(active.isEmpty ? 5 : 4)) { thread in
                        ThreadRowItem(
                            thread: thread,
                            now: store.now,
                            animateIcons: false,
                            isSettledRow: true,
                            isQueuedForEndSettle: false,
                            canSettle: store.canSettle(thread),
                            onOpenThread: {
                                store.dismissFromOutsideClick()
                                T3Navigator.openThread(thread)
                            },
                            onToggleSettle: {
                                store.unsettleThread(thread)
                            }
                        )
                    }
                }
            }
        }
    }

    private func activeThreadRow(_ thread: T3ThreadSummary, animateIcons: Bool) -> some View {
        let willSettleAtEnd = (thread.isSettled && !store.optimisticallyUnsettledIds.contains(thread.id))
            || store.queuedSettleAtTurnEndIds.contains(thread.id)
        return ThreadRowItem(
            thread: thread,
            now: store.now,
            animateIcons: animateIcons,
            isSettledRow: false,
            isQueuedForEndSettle: willSettleAtEnd,
            canSettle: store.canSettle(thread),
            previewSwipeOffset: previewSwipeOffsets[thread.id] ?? 0,
            onOpenThread: {
                store.dismissFromOutsideClick()
                T3Navigator.openThread(thread)
            },
            onToggleSettle: {
                if willSettleAtEnd {
                    store.unsettleThread(thread)
                } else {
                    store.settleThread(thread)
                }
            }
        )
    }
}

/// Złożony widok podglądu (używany przez `--render-preview`).
struct NotchRootView: View {
    @Bindable var store: NotchStore
    let geometry: NotchDisplayGeometry
    var allowAnimations: Bool = true
    var previewSwipeOffsets: [String: CGFloat] = [:]
    let onInteractiveRectsChange: ([CGRect]) -> Void

    var body: some View {
        VStack(spacing: 0) {
            NotchDockBarView(
                store: store,
                geometry: geometry,
                allowAnimations: allowAnimations,
                onInteractiveRectsChange: onInteractiveRectsChange
            )
            NotchDrawerCardView(
                store: store,
                geometry: geometry,
                allowAnimations: allowAnimations,
                previewSwipeOffsets: previewSwipeOffsets,
                onInteractiveRectsChange: { _ in }
            )
        }
    }
}

// MARK: - Subviews & Button Styles

private struct UploadProcessRow: View {
    let upload: UploadActivity
    let showSectionLabel: Bool
    let now: Date
    let animateIcons: Bool
    let allowLocalReveal: Bool
    let onStepAction: (UploadStepAction) -> Void
    let onOpenThread: (() -> Void)?
    let onDismiss: (() -> Void)?

    @State private var isTitleHovered = false
    @State private var isThreadHovered = false
    @State private var isDestHovered = false
    @State private var isDismissHovered = false

    var body: some View {
        let completed = upload.isCompleted
        let stalled = upload.isStalled(at: now)
        let projectAction = upload.action(for: .finalize, allowLocalReveal: allowLocalReveal)
        let fallbackFileAction = upload.pipelineStep == nil ? upload.action(for: .prepare, allowLocalReveal: allowLocalReveal) : nil
        let titleAction: (() -> Void)? = {
            if completed, let projectAction {
                return { onStepAction(projectAction) }
            }
            return onOpenThread
        }()

        HStack(alignment: .top, spacing: 8) {
            Group {
                if completed {
                    T3StatusBadgeIcon(kind: .done, size: 11.5, allowAnimation: false)
                } else if stalled {
                    T3StatusBadgeIcon(kind: .approval, size: 11.5, allowAnimation: false)
                } else {
                    T3StatusBadgeIcon(kind: .working, size: 11.5, allowAnimation: animateIcons)
                }
            }
            .frame(width: 13.5, alignment: .center)
            .padding(.top, 1)

            Group {
                if showSectionLabel {
                    Text(L10n.pick("Upload", pl: "Wrzut"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NotchTokens.textPrimary)
                } else {
                    Color.clear.frame(height: 1)
                }
            }
            .frame(width: 54, alignment: .leading)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 5) {
                    if let titleAction {
                        Button(action: titleAction) {
                            Text(upload.label)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(isTitleHovered ? Color.white : NotchTokens.textPrimary)
                                .lineLimit(1)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(ImmediatePressButtonStyle())
                        .onHover { isTitleHovered = $0 }
                        .help(completed && projectAction != nil
                              ? (upload.helpText(for: .finalize, allowLocalReveal: allowLocalReveal) ?? upload.tooltipText(at: now))
                              : upload.tooltipText(at: now))
                    } else {
                        Text(upload.label)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(NotchTokens.textPrimary)
                            .lineLimit(1)
                            .help(upload.tooltipText(at: now))
                    }

                    Spacer(minLength: 4)

                    if !completed, let elapsed = DurationFormatter.short(from: upload.startedAt, now: now) {
                        Text(elapsed)
                            .font(.system(size: 11, weight: .regular))
                            .monospacedDigit()
                            .foregroundStyle(NotchTokens.textMuted)
                    }

                    if let onOpenThread {
                        Button(action: onOpenThread) {
                            Text(L10n.pick("Thread", pl: "Wątek"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(isThreadHovered ? Color.white : NotchTokens.infoBlue)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(isThreadHovered ? NotchTokens.rowHover : Color.clear)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(ImmediatePressButtonStyle())
                        .padding(.trailing, onDismiss == nil ? -4 : 0)
                        .onHover { isThreadHovered = $0 }
                        .help(L10n.pick("Open thread in T3 Code", pl: "Otwórz wątek w T3 Code"))
                    }

                    if let onDismiss {
                        Button(action: onDismiss) {
                            DismissCrossGlyphShape()
                                .stroke(
                                    isDismissHovered ? NotchTokens.textPrimary : NotchTokens.textMuted,
                                    style: StrokeStyle(lineWidth: 1.4, lineCap: .round)
                                )
                                .frame(width: 8, height: 8)
                                .frame(width: 16, height: 16)
                                .background(
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(isDismissHovered ? NotchTokens.rowHover : Color.clear)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(ImmediatePressButtonStyle())
                        .padding(.trailing, -4)
                        .onHover { isDismissHovered = $0 }
                        .help(L10n.pick("Dismiss", pl: "Ukryj"))
                    }
                }

                HStack(alignment: .center, spacing: 5) {
                    Text(upload.summaryDetail(at: now))
                        .font(.system(size: 11, weight: stalled ? .medium : .regular))
                        .monospacedDigit()
                        .foregroundStyle(stalled ? NotchTokens.warningAmber : NotchTokens.textSecondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if completed, let projectAction {
                        Button {
                            onStepAction(projectAction)
                        } label: {
                            HStack(spacing: 3) {
                                Text(upload.destinationLabel)
                                    .font(.system(size: 10.5, weight: .semibold))
                                ExternalJumpArrowShape()
                                    .stroke(
                                        isDestHovered ? Color.white : NotchTokens.successEmerald,
                                        style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
                                    )
                                    .frame(width: 7.5, height: 7.5)
                            }
                            .foregroundStyle(isDestHovered ? Color.white : NotchTokens.successEmerald)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(isDestHovered ? NotchTokens.successEmerald.opacity(0.18) : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(ImmediatePressButtonStyle())
                        .padding(.trailing, -4)
                        .onHover { isDestHovered = $0 }
                        .help(upload.helpText(for: .finalize, allowLocalReveal: allowLocalReveal) ?? "")
                    } else if let fallbackFileAction {
                        Button {
                            onStepAction(fallbackFileAction)
                        } label: {
                            HStack(spacing: 3) {
                                Text("Finder")
                                    .font(.system(size: 10.5, weight: .medium))
                                ExternalJumpArrowShape()
                                    .stroke(NotchTokens.textSecondary, style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                                    .frame(width: 7, height: 7)
                            }
                            .foregroundStyle(NotchTokens.textSecondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(NotchTokens.elevatedRow, in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(ImmediatePressButtonStyle())
                        .help(upload.helpText(for: .prepare, allowLocalReveal: allowLocalReveal) ?? "")
                    } else if let pct = upload.progress {
                        Text("\(pct)%")
                            .font(.system(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(stalled ? NotchTokens.warningAmber : NotchTokens.infoBlue)
                    }
                }

                if let activeStep = upload.pipelineStep {
                    UploadPipelineBar(
                        upload: upload,
                        activeStep: activeStep,
                        stalled: stalled,
                        allowLocalReveal: allowLocalReveal,
                        onStepAction: onStepAction
                    )
                    .padding(.top, 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
    }
}

private struct UploadPipelineBar: View {
    let upload: UploadActivity
    let activeStep: UploadPipelineStep
    let stalled: Bool
    let allowLocalReveal: Bool
    let onStepAction: (UploadStepAction) -> Void

    var body: some View {
        let completedRow = upload.isCompleted
        HStack(spacing: 4) {
            ForEach(UploadPipelineStep.allCases, id: \.rawValue) { step in
                let isDone = completedRow || step.rawValue < activeStep.rawValue
                let isCurrent = !completedRow && step == activeStep
                let action = upload.action(for: step, allowLocalReveal: allowLocalReveal)
                let help = upload.helpText(for: step, allowLocalReveal: allowLocalReveal)

                UploadPipelineStepView(
                    step: step,
                    isCompletedRow: completedRow,
                    isDone: isDone,
                    isCurrent: isCurrent,
                    progress: upload.progress,
                    stalled: stalled,
                    isInteractive: action != nil,
                    helpText: help,
                    onTap: {
                        if let action {
                            onStepAction(action)
                        }
                    }
                )
            }
        }
    }
}

private struct UploadPipelineStepView: View {
    let step: UploadPipelineStep
    let isCompletedRow: Bool
    let isDone: Bool
    let isCurrent: Bool
    let progress: Int?
    let stalled: Bool
    let isInteractive: Bool
    let helpText: String?
    let onTap: () -> Void

    @State private var isHovered = false

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 2.5) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.09))

                    if isCompletedRow {
                        Capsule()
                            .fill(NotchTokens.successEmerald.opacity(isHovered ? 1.0 : (step == .finalize ? 0.95 : 0.62)))
                    } else if isDone {
                        Capsule()
                            .fill(NotchTokens.infoBlue.opacity(isHovered ? 0.92 : 0.56))
                    } else if isCurrent {
                        let ratio: CGFloat = progress.map { max(0.08, CGFloat($0) / 100.0) } ?? 0.48
                        Capsule()
                            .fill(stalled ? NotchTokens.warningAmber : NotchTokens.infoBlue)
                            .frame(width: max(3, geo.size.width * ratio))
                    }
                }
            }
            .frame(height: 3)
            .allowsHitTesting(false)

            HStack(spacing: 2.5) {
                Text(step.shortLabel)
                    .font(.system(size: 9.5, weight: (isCurrent || (isCompletedRow && step == .finalize)) ? .semibold : .regular))
                    .foregroundStyle(stepLabelColor)
                    .lineLimit(1)

                if isInteractive && (isHovered || (isCompletedRow && step == .finalize)) {
                    ExternalJumpArrowShape()
                        .stroke(
                            isHovered ? NotchTokens.textPrimary : NotchTokens.successEmerald.opacity(0.85),
                            style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round)
                        )
                        .frame(width: 6.5, height: 6.5)
                }
            }
        }
        .padding(.horizontal, 3)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(isInteractive && isHovered ? NotchTokens.rowHover : Color.clear)
        )
        .padding(.horizontal, -3)
        .contentShape(Rectangle())

        if isInteractive {
            Button(action: onTap) {
                content
            }
            .buttonStyle(ImmediatePressButtonStyle())
            .onHover { isHovered = $0 }
            .help(helpText ?? "")
        } else {
            content
        }
    }

    private var stepLabelColor: Color {
        if isInteractive && isHovered {
            return NotchTokens.textPrimary
        }
        if isCompletedRow {
            return step == .finalize ? NotchTokens.successEmerald : NotchTokens.textSecondary
        }
        if isCurrent {
            return stalled ? NotchTokens.warningAmber : NotchTokens.textPrimary
        }
        if isDone {
            return NotchTokens.textSecondary
        }
        return NotchTokens.textMuted
    }
}

private struct DividerLine: View {
    var body: some View {
        Rectangle()
            .fill(NotchTokens.divider)
            .frame(height: 1)
    }
}

private struct EventAlertBannerRow: View {
    let alert: NotchEventAlert
    let canSettle: Bool
    let onOpen: () -> Void
    let onSettle: () -> Void

    @State private var isRowHovered = false

    private var canSwipeToSettle: Bool {
        canSettle && alert.kind == .threadCompleted && !alert.thread.isSettled
    }

    var body: some View {
        let accent = NotchTokens.color(for: alert.kind.badgeKind)
        SwipeToSettleContainer(
            isEnabled: canSwipeToSettle,
            cornerRadius: 0,
            surfaceColor: NotchTokens.surfaceTop,
            onSettle: onSettle
        ) { isSwiping in
            HStack(spacing: 8) {
                Button {
                    guard !isSwiping else { return }
                    onOpen()
                } label: {
                    HStack(spacing: 8) {
                        T3StatusBadgeIcon(kind: alert.kind.badgeKind, size: 13.5, allowAnimation: false)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(alert.kind.headlinePL)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(accent)
                                if let monogram = alert.thread.projectMonogram {
                                    ProjectMonogramBadge(monogram: monogram, size: 14)
                                }
                                if let host = alert.thread.sourceHostLabel, !host.isEmpty {
                                    Text(alert.thread.projectMonogram == nil ? "· \(host)" : host)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(alert.thread.projectMonogram == nil ? NotchTokens.infoBlue.opacity(0.85) : NotchTokens.textSecondary)
                                        .lineLimit(1)
                                }
                            }
                            Text(alert.thread.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(NotchTokens.textPrimary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 6)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ImmediatePressButtonStyle())

                if canSwipeToSettle && !isSwiping {
                    Button(action: onSettle) {
                        HStack(spacing: 4) {
                            SettleCheckGlyphShape()
                                .stroke(NotchTokens.textPrimary, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                                .frame(width: 11, height: 11)
                            Text("Settle")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(NotchTokens.textPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(NotchTokens.elevatedRow, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(ImmediatePressButtonStyle())
                }

                if !isSwiping {
                    Button(action: onOpen) {
                        Text((alert.kind == .needsInput || alert.kind == .needsApproval) ? L10n.pick("Reply", pl: "Odpowiedz") : L10n.pick("Open", pl: "Otwórz"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(accent.opacity(isRowHovered ? 0.22 : 0.14), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(ImmediatePressButtonStyle())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(accent.opacity(isRowHovered && !isSwiping ? 0.12 : 0.06))
        }
        .onHover { isRowHovered = $0 }
    }
}

private struct ThreadRowItem: View {
    let thread: T3ThreadSummary
    let now: Date
    let animateIcons: Bool
    let isSettledRow: Bool
    let isQueuedForEndSettle: Bool
    let canSettle: Bool
    var previewSwipeOffset: CGFloat = 0
    let onOpenThread: () -> Void
    let onToggleSettle: () -> Void

    @State private var isRowHovered = false
    @State private var isActionHovered = false

    private var canSwipeToSettle: Bool {
        SwipeToSettlePhysics.isEligible(badge: thread.badge, isSettledRow: isSettledRow, canSettle: canSettle)
    }

    var body: some View {
        SwipeToSettleContainer(
            isEnabled: canSwipeToSettle,
            cornerRadius: 6,
            surfaceColor: NotchTokens.surfaceTop,
            previewOffset: previewSwipeOffset,
            onSettle: onToggleSettle
        ) { isSwiping in
            HStack(spacing: 4) {
                Button {
                    guard !isSwiping else { return }
                    onOpenThread()
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .center, spacing: 8) {
                            T3StatusBadgeIcon(kind: thread.badge, size: 13.5, allowAnimation: animateIcons)

                            Text(thread.title)
                                .font(.system(size: 12.5, weight: isSettledRow ? .regular : .medium))
                                .foregroundStyle(isSettledRow ? NotchTokens.textSecondary : NotchTokens.textPrimary)
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            if !isRowHovered || !canToggleSettle || isSwiping {
                                trailingStatusAndTime
                            }
                        }

                        HStack(alignment: .center, spacing: 5) {
                            if let monogram = thread.projectMonogram {
                                ProjectMonogramBadge(monogram: monogram, size: 15)
                            }
                            if let host = thread.sourceHostLabel, !host.isEmpty {
                                Text(host)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(thread.projectMonogram == nil ? NotchTokens.infoBlue.opacity(0.85) : NotchTokens.textSecondary)
                                    .lineLimit(1)
                                if host.caseInsensitiveCompare(thread.projectTitle) != .orderedSame {
                                    Text("·")
                                        .foregroundStyle(NotchTokens.textMuted.opacity(0.6))
                                    Text(thread.projectTitle)
                                        .font(.system(size: 11, weight: .regular))
                                        .foregroundStyle(NotchTokens.textMuted)
                                        .lineLimit(1)
                                }
                            } else {
                                Text(thread.projectTitle)
                                    .font(.system(size: 11, weight: .regular))
                                    .foregroundStyle(NotchTokens.textMuted)
                                    .lineLimit(1)
                            }

                            if !thread.modelLabel.isEmpty {
                                Text("·")
                                    .foregroundStyle(NotchTokens.textMuted.opacity(0.6))
                                Text(thread.modelLabel)
                                    .font(.system(size: 11, weight: .regular))
                                    .foregroundStyle(NotchTokens.textMuted)
                                    .lineLimit(1)
                            }

                            if let detail = thread.activeDetail, !detail.isEmpty, !isSettledRow, thread.badge != .done {
                                Text("·")
                                    .foregroundStyle(NotchTokens.textMuted.opacity(0.6))
                                Text(detail)
                                    .font(.system(size: 11, weight: .regular))
                                    .foregroundStyle(NotchTokens.textSecondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.leading, 21.5)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ImmediatePressButtonStyle())

                if isRowHovered && canToggleSettle && !isSwiping {
                    Button(action: onToggleSettle) {
                        HStack(spacing: 4) {
                            if isSettledRow || isQueuedForEndSettle {
                                UnsettleUndoGlyphShape()
                                    .stroke(
                                        isActionHovered ? NotchTokens.textPrimary : NotchTokens.textSecondary,
                                        style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
                                    )
                                    .frame(width: 12, height: 12)
                                Text("Un-settle")
                                    .font(.system(size: 11, weight: .medium))
                            } else {
                                SettleCheckGlyphShape()
                                    .stroke(
                                        isActionHovered ? NotchTokens.textPrimary : NotchTokens.textSecondary,
                                        style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round)
                                    )
                                    .frame(width: 12, height: 12)
                                Text("Settle")
                                    .font(.system(size: 11, weight: .medium))
                            }
                        }
                        .foregroundStyle(isActionHovered ? NotchTokens.textPrimary : NotchTokens.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(isActionHovered ? NotchTokens.rowPressed : NotchTokens.elevatedRow)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(ImmediatePressButtonStyle())
                    .help(settleHelpText)
                    .onHover { isActionHovered = $0 }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isRowHovered && !isSwiping ? NotchTokens.rowHover : Color.clear)
            )
        }
        .padding(.horizontal, 6)
        .onHover { hovering in
            isRowHovered = hovering
            if !hovering { isActionHovered = false }
        }
    }

    @ViewBuilder
    private var trailingStatusAndTime: some View {
        HStack(spacing: 5) {
            if isQueuedForEndSettle {
                Text("Settle po turze")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(NotchTokens.successEmerald)
            } else if !isSettledRow {
                Text(thread.badgeLabel)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(NotchTokens.color(for: thread.badge))
            }
            if let dur = DurationFormatter.short(from: thread.startedAt ?? thread.updatedAt, now: now) {
                Text(dur)
                    .font(.system(size: 11, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(NotchTokens.textMuted)
            }
        }
    }

    private var canToggleSettle: Bool {
        guard canSettle else { return false }
        return isSettledRow || isQueuedForEndSettle || (thread.badge != .approval && thread.badge != .preparing)
    }

    private var settleHelpText: String {
        if isSettledRow || isQueuedForEndSettle {
            return L10n.pick("Un-settle thread - move back to active in T3 Code", pl: "Un-settle thread - przywróć do aktywnych w T3 Code")
        }
        if thread.badge.isActivelyRunning {
            return L10n.pick("Settle thread - auto-settle when the turn ends", pl: "Settle thread - rozlicz automatycznie po zakończeniu tury")
        }
        return "Settle thread - oznacz jako rozliczony w T3 Code"
    }
}

private struct HeaderIconButton<Icon: View>: View {
    let helpText: String
    let isActive: Bool
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            icon()
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isActive ? NotchTokens.infoBlue.opacity(0.14) : (hovered ? NotchTokens.rowHover : Color.clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(ImmediatePressButtonStyle())
        .help(helpText)
        .onHover { hovered = $0 }
    }
}

private struct ImmediatePressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.986 : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

private struct SettleCheckGlyphShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        p.move(to: CGPoint(x: rect.minX + w * (20.0 / 24.0), y: rect.minY + h * (6.0 / 24.0)))
        p.addLine(to: CGPoint(x: rect.minX + w * (9.0 / 24.0), y: rect.minY + h * (17.0 / 24.0)))
        p.addLine(to: CGPoint(x: rect.minX + w * (4.0 / 24.0), y: rect.minY + h * (12.0 / 24.0)))
        return p
    }
}

private struct UnsettleUndoGlyphShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        p.move(to: CGPoint(x: rect.minX + w * (9.0 / 24.0), y: rect.minY + h * (14.0 / 24.0)))
        p.addLine(to: CGPoint(x: rect.minX + w * (4.0 / 24.0), y: rect.minY + h * (9.0 / 24.0)))
        p.addLine(to: CGPoint(x: rect.minX + w * (9.0 / 24.0), y: rect.minY + h * (4.0 / 24.0)))

        p.move(to: CGPoint(x: rect.minX + w * (4.0 / 24.0), y: rect.minY + h * (9.0 / 24.0)))
        p.addLine(to: CGPoint(x: rect.minX + w * (14.5 / 24.0), y: rect.minY + h * (9.0 / 24.0)))
        p.addArc(
            center: CGPoint(x: rect.minX + w * (14.5 / 24.0), y: rect.minY + h * (14.5 / 24.0)),
            radius: min(w, h) * (5.5 / 24.0),
            startAngle: .degrees(-90),
            endAngle: .degrees(90),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: rect.minX + w * (11.0 / 24.0), y: rect.minY + h * (20.0 / 24.0)))
        return p
    }
}

private struct ChevronRightGlyphShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        p.move(to: CGPoint(x: rect.minX + w * (9.0 / 24.0), y: rect.minY + h * (6.0 / 24.0)))
        p.addLine(to: CGPoint(x: rect.minX + w * (15.0 / 24.0), y: rect.minY + h * (12.0 / 24.0)))
        p.addLine(to: CGPoint(x: rect.minX + w * (9.0 / 24.0), y: rect.minY + h * (18.0 / 24.0)))
        return p
    }
}

private struct PinGlyphShape: Shape {
    let pinned: Bool

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        p.move(to: CGPoint(x: rect.minX + w * 0.30, y: rect.minY + h * 0.16))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.70, y: rect.minY + h * 0.16))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.64, y: rect.minY + h * 0.50))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.78, y: rect.minY + h * 0.64))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.22, y: rect.minY + h * 0.64))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.36, y: rect.minY + h * 0.50))
        p.closeSubpath()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY + h * 0.64))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.minY + h * 0.92))
        return p
    }
}

private struct ExternalJumpArrowShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        p.move(to: CGPoint(x: rect.minX + w * 0.22, y: rect.minY + h * 0.78))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.78, y: rect.minY + h * 0.22))
        p.move(to: CGPoint(x: rect.minX + w * 0.35, y: rect.minY + h * 0.22))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.78, y: rect.minY + h * 0.22))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.78, y: rect.minY + h * 0.65))
        return p
    }
}

private struct DismissCrossGlyphShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        p.move(to: CGPoint(x: rect.minX + w * 0.18, y: rect.minY + h * 0.18))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.82, y: rect.minY + h * 0.82))
        p.move(to: CGPoint(x: rect.minX + w * 0.82, y: rect.minY + h * 0.18))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.18, y: rect.minY + h * 0.82))
        return p
    }
}
