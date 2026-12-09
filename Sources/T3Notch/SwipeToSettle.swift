import AppKit
import SwiftUI
import T3NotchCore

private struct T3NotchStaticPreviewKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var t3NotchIsStaticPreview: Bool {
        get { self[T3NotchStaticPreviewKey.self] }
        set { self[T3NotchStaticPreviewKey.self] = newValue }
    }
}

/// Routes two-finger horizontal trackpad scroll gestures inside the notch drawer to the exact swipeable row under the pointer.
/// Uses a single shared local `.scrollWheel` monitor while at least one swipeable row is mounted, so idle cost is zero.
@MainActor
final class TrackpadSwipeRouter {
    static let shared = TrackpadSwipeRouter()

    /// True while a trackpad swipe or mouse drag-to-settle is actively in progress, so pointer exit does not collapse the drawer mid-gesture.
    var isMouseDragActive: Bool = false
    var isGestureActive: Bool {
        axisLock == .horizontal || isMouseDragActive
    }

    fileprivate final class Registration {
        let id: UUID
        weak var view: NSView?
        var isEnabled: Bool
        var onBegan: () -> Void
        var onDelta: (CGFloat, Double) -> Void // (dx, velocityPxPerSec)
        var onEnded: (Double, Bool) -> Void   // (velocityPxPerSec, cancelled)

        init(
            id: UUID,
            view: NSView,
            isEnabled: Bool,
            onBegan: @escaping () -> Void,
            onDelta: @escaping (CGFloat, Double) -> Void,
            onEnded: @escaping (Double, Bool) -> Void
        ) {
            self.id = id
            self.view = view
            self.isEnabled = isEnabled
            self.onBegan = onBegan
            self.onDelta = onDelta
            self.onEnded = onEnded
        }
    }

    private enum AxisLock {
        case undecided
        case horizontal
        case vertical
    }

    private var registrations: [UUID: Registration] = [:]
    private var monitor: Any?

    private var activeTargetId: UUID?
    private var axisLock: AxisLock = .undecided
    private var accumulatedX: CGFloat = 0
    private var accumulatedY: CGFloat = 0
    private var smoothedVelocityX: Double = 0
    private var lastEventTimestamp: TimeInterval = 0

    private init() {}

    fileprivate func upsert(_ reg: Registration) {
        registrations[reg.id] = reg
        ensureMonitorIfNeeded()
    }

    fileprivate func remove(id: UUID) {
        if activeTargetId == id {
            resetGesture()
        }
        registrations.removeValue(forKey: id)
        if registrations.isEmpty, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func ensureMonitorIfNeeded() {
        guard monitor == nil, !registrations.isEmpty else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handleScrollWheel(event)
        }
    }

    private func resetGesture() {
        activeTargetId = nil
        axisLock = .undecided
        accumulatedX = 0
        accumulatedY = 0
        smoothedVelocityX = 0
        lastEventTimestamp = 0
    }

    private func findTarget(for event: NSEvent) -> Registration? {
        guard let window = event.window else { return nil }
        let loc = event.locationInWindow
        for reg in registrations.values where reg.isEnabled {
            guard let view = reg.view, view.window === window, !view.isHiddenOrHasHiddenAncestor else {
                continue
            }
            let localPt = view.convert(loc, from: nil)
            if view.visibleRect.contains(localPt) {
                return reg
            }
        }
        return nil
    }

    private func handleScrollWheel(_ event: NSEvent) -> NSEvent? {
        // Only handle continuous trackpad / Magic Mouse gestures; ignore stepped wheel clicks and post-lift inertia.
        guard event.hasPreciseScrollingDeltas else { return event }
        if !event.momentumPhase.isEmpty {
            return event
        }

        // Physical finger direction: dragging two fingers left always yields negative dx regardless of scroll inversion.
        let dx = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let phase = event.phase

        if phase.contains(.began) || phase.contains(.mayBegin) {
            if let prevId = activeTargetId, let prev = registrations[prevId], axisLock == .horizontal {
                prev.onEnded(smoothedVelocityX, true)
            }
            resetGesture()
            if let target = findTarget(for: event) {
                activeTargetId = target.id
                lastEventTimestamp = event.timestamp
            }
            return event
        }

        if phase.contains(.ended) || phase.contains(.cancelled) {
            defer { resetGesture() }
            if axisLock == .horizontal, let targetId = activeTargetId, let target = registrations[targetId] {
                let cancelled = phase.contains(.cancelled)
                target.onEnded(smoothedVelocityX, cancelled)
                return nil
            }
            return event
        }

        // Fallback start when macOS delivers `.changed` without a preceding `.began`
        if activeTargetId == nil && phase.contains(.changed) {
            if let target = findTarget(for: event) {
                activeTargetId = target.id
                lastEventTimestamp = event.timestamp
            } else {
                return event
            }
        }

        guard let targetId = activeTargetId, let target = registrations[targetId], target.isEnabled else {
            return event
        }

        if axisLock == .vertical {
            return event
        }

        if axisLock == .undecided {
            accumulatedX += dx
            accumulatedY += dy
            let absX = abs(accumulatedX)
            let absY = abs(accumulatedY)
            if absX < 3 && absY < 3 {
                return event
            }
            if absY > absX * 1.15 {
                axisLock = .vertical
                return event
            }
            // Only engage horizontal swipe on leftward intent (don't block right-only horizontal scrolls elsewhere)
            if accumulatedX >= 0 {
                axisLock = .vertical
                return event
            }
            axisLock = .horizontal
            target.onBegan()
            updateVelocity(dx: accumulatedX, timestamp: event.timestamp)
            target.onDelta(accumulatedX, smoothedVelocityX)
            return nil
        }

        // axisLock == .horizontal
        updateVelocity(dx: dx, timestamp: event.timestamp)
        target.onDelta(dx, smoothedVelocityX)
        return nil
    }

    private func updateVelocity(dx: CGFloat, timestamp: TimeInterval) {
        let dt = timestamp - lastEventTimestamp
        lastEventTimestamp = timestamp
        guard dt > 0.0005 && dt < 0.25 else { return }
        let instant = Double(dx) / dt
        smoothedVelocityX = smoothedVelocityX == 0 ? instant : (smoothedVelocityX * 0.55 + instant * 0.45)
    }
}

/// Transparent hit-test-passing NSView anchor used to locate a SwiftUI row in window coordinates.
private struct TrackpadSwipeAnchorView: NSViewRepresentable {
    let isEnabled: Bool
    let onBegan: () -> Void
    let onDelta: (CGFloat, Double) -> Void
    let onEnded: (Double, Bool) -> Void

    final class PassthroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class Coordinator {
        let id = UUID()
        var view: PassthroughView?

        deinit {
            let id = self.id
            Task { @MainActor in
                TrackpadSwipeRouter.shared.remove(id: id)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PassthroughView {
        let v = PassthroughView(frame: .zero)
        context.coordinator.view = v
        sync(view: v, coordinator: context.coordinator)
        return v
    }

    func updateNSView(_ nsView: PassthroughView, context: Context) {
        sync(view: nsView, coordinator: context.coordinator)
    }

    private func sync(view: PassthroughView, coordinator: Coordinator) {
        if isEnabled {
            let reg = TrackpadSwipeRouter.Registration(
                id: coordinator.id,
                view: view,
                isEnabled: true,
                onBegan: onBegan,
                onDelta: onDelta,
                onEnded: onEnded
            )
            TrackpadSwipeRouter.shared.upsert(reg)
        } else {
            TrackpadSwipeRouter.shared.remove(id: coordinator.id)
        }
    }
}

/// Wraps a completed thread row or completion alert banner with fluid macOS swipe-left-to-settle
/// (both two-finger trackpad scroll and mouse click-drag), haptic detent, and emerald Settle reveal.
struct SwipeToSettleContainer<Content: View>: View {
    let isEnabled: Bool
    let cornerRadius: CGFloat
    let surfaceColor: Color
    var previewOffset: CGFloat = 0
    let onSettle: () -> Void
    @ViewBuilder let content: (_ isSwiping: Bool) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.t3NotchIsStaticPreview) private var isStaticPreview
    @State private var rawOffset: CGFloat = 0
    @State private var visualOffset: CGFloat = 0
    @State private var isSwiping = false
    @State private var isArmed = false
    @State private var isCommitting = false
    @State private var suppressTap = false
    @State private var rowWidth: CGFloat = 460
    @State private var mouseDragActive = false
    @State private var mouseLastX: CGFloat = 0
    @State private var mouseLastTime: TimeInterval = 0
    @State private var mouseVelocityX: Double = 0

    private var activeOffset: CGFloat {
        previewOffset != 0 ? previewOffset : visualOffset
    }

    private var revealProgress: CGFloat {
        SwipeToSettlePhysics.progress(offset: activeOffset)
    }

    private var effectiveArmed: Bool {
        previewOffset != 0 ? SwipeToSettlePhysics.isArmed(offset: previewOffset) : isArmed
    }

    var body: some View {
        let isDraggingOrRevealed = isSwiping || suppressTap || abs(activeOffset) > 1.0
        content(isDraggingOrRevealed)
            .background {
                if abs(activeOffset) > 0.5 {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(surfaceColor)
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5)
                        )
                }
            }
            .offset(x: activeOffset)
            .opacity(isCommitting ? 0 : 1)
            .background {
                if activeOffset < -0.5 {
                    settleRevealTray
                }
            }
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { rowWidth = max(240, proxy.size.width) }
                        .onChange(of: proxy.size.width) { _, w in rowWidth = max(240, w) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .background {
                if isEnabled && !isCommitting && !isStaticPreview {
                    TrackpadSwipeAnchorView(
                        isEnabled: true,
                        onBegan: handleTrackpadBegan,
                        onDelta: handleTrackpadDelta,
                        onEnded: handleTrackpadEnded
                    )
                }
            }
            .simultaneousGesture(mouseDragGesture, isEnabled: isEnabled && !isCommitting && !isStaticPreview)
            .onChange(of: isEnabled) { _, enabled in
                if !enabled && !isCommitting {
                    resetImmediately()
                }
            }
            .onDisappear {
                if mouseDragActive {
                    mouseDragActive = false
                    TrackpadSwipeRouter.shared.isMouseDragActive = false
                }
            }
    }

    private var settleRevealTray: some View {
        let p = revealProgress
        let armed = effectiveArmed
        let revealWidth = max(0, -activeOffset)
        let bgColor = armed
            ? NotchTokens.successEmerald.opacity(0.92)
            : NotchTokens.successEmerald.opacity(0.14 + 0.14 * Double(p))
        let fgColor = armed ? Color.black.opacity(0.88) : NotchTokens.successEmerald
        let contentScale: CGFloat = armed ? 1.03 : (0.90 + 0.10 * p)

        return HStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 5) {
                SwipeSettleCheckShape()
                    .stroke(fgColor, style: StrokeStyle(lineWidth: armed ? 2.1 : 1.75, lineCap: .round, lineJoin: .round))
                    .frame(width: 11.5, height: 11.5)
                if revealWidth >= 70 {
                    Text("Settle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(fgColor)
                        .lineLimit(1)
                }
            }
            .frame(width: max(28, min(revealWidth, 112)))
            .scaleEffect(contentScale)
            .opacity(Double(min(1, p * 1.45)))
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.22, dampingFraction: 0.78), value: armed)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(bgColor)
                .animation(.easeOut(duration: 0.12), value: armed)
        )
    }

    // MARK: - Trackpad 2-Finger Swipe Handlers

    private func handleTrackpadBegan() {
        guard isEnabled, !isCommitting else { return }
        isSwiping = true
        rawOffset = visualOffset
    }

    private func handleTrackpadDelta(_ dx: CGFloat, _ velocity: Double) {
        guard isEnabled, !isCommitting else { return }
        if !isSwiping { isSwiping = true }
        rawOffset += dx
        let nextVisual = SwipeToSettlePhysics.rubberBand(rawOffset)
        visualOffset = nextVisual
        updateArmedState(for: nextVisual)
    }

    private func handleTrackpadEnded(_ velocity: Double, _ cancelled: Bool) {
        guard !isCommitting else { return }
        finishSwipe(velocityPxPerSec: velocity, cancelled: cancelled)
    }

    // MARK: - Mouse / Trackpad Click-Drag Fallback

    private var mouseDragGesture: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .local)
            .onChanged { value in
                guard isEnabled, !isCommitting else { return }
                let tx = value.translation.width
                let ty = value.translation.height
                if !mouseDragActive {
                    guard tx < -10, abs(tx) > abs(ty) * 1.4 else { return }
                    mouseDragActive = true
                    TrackpadSwipeRouter.shared.isMouseDragActive = true
                    isSwiping = true
                    mouseLastX = tx
                    mouseLastTime = value.time.timeIntervalSinceReferenceDate
                    mouseVelocityX = 0
                }
                let nowT = value.time.timeIntervalSinceReferenceDate
                let dt = nowT - mouseLastTime
                if dt > 0.001 && dt < 0.25 {
                    let inst = Double(tx - mouseLastX) / dt
                    mouseVelocityX = mouseVelocityX == 0 ? inst : (mouseVelocityX * 0.55 + inst * 0.45)
                }
                mouseLastX = tx
                mouseLastTime = nowT
                rawOffset = tx
                let nextVisual = SwipeToSettlePhysics.rubberBand(tx)
                visualOffset = nextVisual
                updateArmedState(for: nextVisual)
            }
            .onEnded { _ in
                guard mouseDragActive else { return }
                mouseDragActive = false
                TrackpadSwipeRouter.shared.isMouseDragActive = false
                finishSwipe(velocityPxPerSec: mouseVelocityX, cancelled: false)
            }
    }

    // MARK: - Shared Commit / Spring-Back State Machine

    private func updateArmedState(for offset: CGFloat) {
        let nextArmed = SwipeToSettlePhysics.isArmed(offset: offset)
        if nextArmed != isArmed {
            isArmed = nextArmed
            if nextArmed {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
    }

    private func finishSwipe(velocityPxPerSec: Double, cancelled: Bool) {
        suppressTap = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 220_000_000)
            suppressTap = false
        }

        let shouldCommit = SwipeToSettlePhysics.shouldCommit(
            offset: visualOffset,
            velocityPxPerSec: velocityPxPerSec,
            cancelled: cancelled
        )

        if shouldCommit {
            isCommitting = true
            isArmed = true
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)

            if reduceMotion {
                withAnimation(.easeOut(duration: 0.14)) {
                    visualOffset = 0
                }
                onSettle()
            } else {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
                    visualOffset = -(rowWidth + 24)
                }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 145_000_000)
                    onSettle()
                    // Safety recovery if optimistic settle is rolled back while row stays mounted
                    try? await Task.sleep(nanoseconds: 650_000_000)
                    if isCommitting {
                        resetImmediately()
                    }
                }
            }
        } else {
            let anim: Animation = reduceMotion
                ? .easeOut(duration: 0.14)
                : .spring(response: 0.28, dampingFraction: 0.86)
            withAnimation(anim) {
                rawOffset = 0
                visualOffset = 0
                isArmed = false
                isSwiping = false
            }
        }
    }

    private func resetImmediately() {
        rawOffset = 0
        visualOffset = 0
        isArmed = false
        isSwiping = false
        isCommitting = false
        if mouseDragActive {
            mouseDragActive = false
            TrackpadSwipeRouter.shared.isMouseDragActive = false
        }
    }
}

private struct SwipeSettleCheckShape: Shape {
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
