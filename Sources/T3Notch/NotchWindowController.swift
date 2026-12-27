import AppKit
import CoreGraphics
import SwiftUI
import Synchronization
import T3NotchCore

final class NotchOverlayPanel: NSPanel {
    var onEscapePressed: (() -> Void)?

    init(frame: NSRect, floatingInMenuBar: Bool, title: String) {
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        if floatingInMenuBar {
            isFloatingPanel = true
            level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        } else {
            // Rozwinięta szuflada żyje na poziomie normalnych okien (.normal = 0) i jest zawsze ustawiana POD aktywnym oknem.
            isFloatingPanel = false
            level = .normal
        }
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovable = false
        isMovableByWindowBackground = false
        animationBehavior = .none
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        self.title = title
        setAccessibilitySubrole(.floatingWindow)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscapePressed?()
    }
}

private final class PointerGateBox: Sendable {
    let mutex = Mutex<PointerGateState>(PointerGateState())
}

@_silgen_name("CGSMainConnectionID") private func CGSMainConnectionID() -> Int32
@_silgen_name("CGSManagedDisplayGetCurrentSpace") private func CGSManagedDisplayGetCurrentSpace(_ cid: Int32, _ display: CFString) -> UInt64
@_silgen_name("CGSSpaceGetType") private func CGSSpaceGetType(_ cid: Int32, _ space: UInt64) -> Int32

@MainActor
final class NotchWindowController {
    private let store: NotchStore
    /// Górny pasek o wysokości dokładnie paska menu (`30 pt`, warstwa `26`, nigdy nie wchodzi w obszar okien).
    private let dockPanel: NotchOverlayPanel
    /// Wysuwana w dół szuflada pod paskiem menu (`level = .normal`, zawsze widoczna POD aktywnym oknem).
    private let cardPanel: NotchOverlayPanel

    private var dockHost: NSHostingView<NotchDockBarView>?
    private var cardHost: NSHostingView<NotchDrawerCardView>?
    private var globalMoveMonitor: Any?
    private var globalClickMonitor: Any?
    private var localMouseMonitor: Any?
    private var dockInteractiveRects: [CGRect] = []
    private var cardInteractiveRects: [CGRect] = []
    private var wasPointerInside = false
    private var isCardFloatingAbove = false
    private var isFullscreenActive = false
    // Fallback poll for borderless fullscreen without Space change; Space/app notifications fire in 0 ms.
    private var fullscreenTimer: Timer?
    private var cardOrderOutTask: Task<Void, Never>?
    private var primaryScreenHeight: CGFloat = 1692
    private var currentGeometry: NotchDisplayGeometry
    private let gateBox = PointerGateBox()

    private let cardCanvasHeight: CGFloat = 620

    init(store: NotchStore) {
        self.store = store
        let geom = Self.computeGeometry(for: Self.primaryScreen())
        self.currentGeometry = geom
        let cw = CGFloat(geom.canvasWidth)
        let closedH = CGFloat(geom.closedHeight)
        self.dockPanel = NotchOverlayPanel(
            frame: NSRect(x: 0, y: 0, width: cw, height: closedH),
            floatingInMenuBar: true,
            title: "T3 Notch Dock"
        )
        self.cardPanel = NotchOverlayPanel(
            frame: NSRect(x: 0, y: 0, width: cw, height: 620),
            floatingInMenuBar: false,
            title: "T3 Notch Drawer"
        )

        let dView = NotchDockBarView(store: store, geometry: geom) { [weak self] rects in
            guard let self, self.dockInteractiveRects != rects else { return }
            self.dockInteractiveRects = rects
            self.updatePointerGate()
            self.evaluatePointer()
        }
        let dHost = NSHostingView(rootView: dView)
        dHost.sizingOptions = []
        dockPanel.contentView = dHost
        self.dockHost = dHost

        let cView = NotchDrawerCardView(store: store, geometry: geom) { [weak self] rects in
            guard let self, self.cardInteractiveRects != rects else { return }
            self.cardInteractiveRects = rects
            self.updatePointerGate()
            self.evaluatePointer()
        }
        let cHost = NSHostingView(rootView: cView)
        cHost.sizingOptions = []
        cardPanel.contentView = cHost
        self.cardHost = cHost

        let escHandler: () -> Void = { [weak self] in
            self?.forceDismissAll()
        }
        dockPanel.onEscapePressed = escHandler
        cardPanel.onEscapePressed = escHandler

        store.onVisibilityChanged = { [weak self] in
            self?.syncVisibility()
        }
        store.onSleepStateChanged = { [weak self] in
            self?.syncFullscreenTimer()
        }
        store.onExpansionChanged = { [weak self] in
            self?.applyFullscreenHiding()
            self?.placeCardBelowActiveWindow()
            self?.updatePointerGate()
            self?.evaluatePointer()
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.repositionOnPrimaryScreen()
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshFullscreenState()
                self?.placeCardBelowActiveWindow()
                self?.evaluatePointer()
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshFullscreenState()
            }
        }

        syncFullscreenTimer()
    }

    // MARK: - Fullscreen (film w Safari/YouTube, podgląd Resolve): Notch znika, najechanie dalej go pokazuje

    private func startFullscreenTimerIfNeeded() {
        guard fullscreenTimer == nil, !store.isScreenSleeping, !store.isNotchHidden else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 12.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshFullscreenState()
            }
        }
        timer.tolerance = 4.0
        fullscreenTimer = timer
    }

    private func stopFullscreenTimer() {
        fullscreenTimer?.invalidate()
        fullscreenTimer = nil
    }

    private func syncFullscreenTimer() {
        if store.isScreenSleeping || store.isNotchHidden {
            stopFullscreenTimer()
        } else {
            startFullscreenTimerIfNeeded()
            refreshFullscreenState()
        }
    }

    private func refreshFullscreenState() {
        guard !store.isScreenSleeping, !store.isNotchHidden else { return }
        let active = Self.isPrimaryDisplayFullscreen()
        guard active != isFullscreenActive else { return }
        isFullscreenActive = active
        applyFullscreenHiding()
    }

    private func applyFullscreenHiding() {
        let hidden = NotchFullscreenPolicy.hidesNotch(
            isFullscreen: isFullscreenActive,
            isPointerOverNotch: wasPointerInside,
            isEventExpanded: store.isEventExpanded
        )
        if store.isFullscreenHidden != hidden {
            store.isFullscreenHidden = hidden
        }
        let alpha: CGFloat = hidden ? 0 : 1
        if dockPanel.alphaValue != alpha { dockPanel.alphaValue = alpha }
        if cardPanel.alphaValue != alpha { cardPanel.alphaValue = alpha }
    }

    /// Fullscreen na ekranie głównym: natywny Space pełnoekranowy (typ 4 w SkyLight, jak yabai/Ice)
    /// albo okno aktywnej aplikacji zakrywające cały ekran razem z paskiem menu.
    static func isPrimaryDisplayFullscreen() -> Bool {
        let mainID = CGMainDisplayID()
        if let uuid = CGDisplayCreateUUIDFromDisplayID(mainID)?.takeRetainedValue(),
           let uuidString = CFUUIDCreateString(nil, uuid) {
            let cid = CGSMainConnectionID()
            if CGSSpaceGetType(cid, CGSManagedDisplayGetCurrentSpace(cid, uuidString)) == NotchFullscreenPolicy.fullscreenSpaceType {
                return true
            }
        }

        guard let frontPid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              frontPid != getpid(),
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let screen = CGDisplayBounds(mainID)
        return list.contains { entry in
            guard (entry[kCGWindowOwnerPID as String] as? pid_t) == frontPid,
                  let layer = entry[kCGWindowLayer as String] as? Int, layer >= 0,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict)
            else { return false }
            return NotchFullscreenPolicy.coversWholeScreen(window: rect, screen: screen)
        }
    }

    func show() {
        repositionOnPrimaryScreen()
        syncVisibility()
        startPointerMonitors()
    }

    func hide() {
        stopFullscreenTimer()
        stopPointerMonitors()
        dockPanel.orderOut(nil)
        cardPanel.orderOut(nil)
    }

    func syncVisibility() {
        if store.isNotchHidden {
            stopFullscreenTimer()
            stopPointerMonitors()
            dockPanel.orderOut(nil)
            cardPanel.orderOut(nil)
        } else {
            repositionOnPrimaryScreen()
            dockPanel.orderFrontRegardless()
            placeCardBelowActiveWindow()
            startPointerMonitors()
            syncFullscreenTimer()
        }
    }

    /// Dynamicznie ustawia warstwę szuflady `cardPanel`:
    /// - gdy użytkownik najeżdża na Notch, kliknął go lub wpadł alert sesji -> nad aktywnym oknem (warstwa `statusWindow + 1`),
    /// - gdy widok jest wyłącznie przypięty w tle (bez kursora na Notchu) -> warstwa `.normal` zawsze POD aktywnym oknem.
    func placeCardBelowActiveWindow() {
        guard !store.isNotchHidden else {
            cardOrderOutTask?.cancel()
            cardOrderOutTask = nil
            cardPanel.orderOut(nil)
            return
        }

        guard store.isExpanded else {
            isCardFloatingAbove = false
            cardPanel.isFloatingPanel = false
            guard cardPanel.isVisible else { return }
            cardOrderOutTask?.cancel()
            cardOrderOutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 340_000_000)
                guard !Task.isCancelled, let self, !self.store.isExpanded else { return }
                self.cardPanel.orderOut(nil)
            }
            return
        }

        cardOrderOutTask?.cancel()
        cardOrderOutTask = nil

        let shouldFloat = NotchCardElevation.shouldFloatAboveWindows(
            isHovered: store.isHovered,
            isClickExpanded: store.isClickExpanded,
            isEventExpanded: store.isEventExpanded,
            isPinned: store.isPinned
        )

        let floatingLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)

        if shouldFloat {
            isCardFloatingAbove = true
            cardPanel.isFloatingPanel = true
            if cardPanel.level != floatingLevel {
                cardPanel.level = floatingLevel
            }
            cardPanel.orderFrontRegardless()
            dockPanel.orderFrontRegardless()
            return
        }

        isCardFloatingAbove = false
        cardPanel.isFloatingPanel = false
        if cardPanel.level != .normal {
            cardPanel.level = .normal
        }
        let cardCGRect = CGRect(
            x: cardPanel.frame.minX,
            y: primaryScreenHeight - cardPanel.frame.maxY,
            width: cardPanel.frame.width,
            height: cardPanel.frame.height
        )
        if let targetWid = Self.windowNumberToOrderCardBelow(myPid: getpid(), cardCGRect: cardCGRect) {
            cardPanel.order(.below, relativeTo: targetWid)
        } else {
            cardPanel.orderFrontRegardless()
        }
    }

    /// Zwraca ID okna, pod którym ma leżeć szuflada `cardPanel`:
    /// 1) zawsze pod oknami aktywnej aplikacji (`frontmostApplication`),
    /// 2) a jeśli aktywne okno jest na innym ekranie, także pod oknami leżącymi pod Notchem na ekranie głównym (np. Safari/Kalendarz na TV).
    static func windowNumberToOrderCardBelow(myPid: pid_t, cardCGRect: CGRect) -> Int? {
        let frontPid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        var lastTargetWid: Int? = nil
        var seenFrontGroup = false
        for entry in list {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let ownerPid = entry[kCGWindowOwnerPID as String] as? pid_t, ownerPid != myPid else { continue }
            guard let wid = entry[kCGWindowNumber as String] as? Int else { continue }

            if let frontPid, frontPid != myPid, ownerPid == frontPid {
                lastTargetWid = wid
                seenFrontGroup = true
                continue
            }

            if let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
               let rect = CGRect(dictionaryRepresentation: boundsDict),
               rect.width >= 80, rect.height >= 80,
               rect.intersects(cardCGRect) {
                lastTargetWid = wid
            } else if seenFrontGroup && lastTargetWid != nil {
                continue
            }
        }
        return lastTargetWid
    }

    func repositionOnPrimaryScreen() {
        guard let screen = Self.primaryScreen() else { return }
        let sFrame = screen.frame
        primaryScreenHeight = sFrame.height
        let geom = Self.computeGeometry(for: screen)
        currentGeometry = geom
        let closedH = CGFloat(geom.closedHeight)
        let cw = CGFloat(geom.canvasWidth)

        if let dHost = dockHost {
            dHost.rootView = NotchDockBarView(store: store, geometry: geom) { [weak self] rects in
                guard let self, self.dockInteractiveRects != rects else { return }
                self.dockInteractiveRects = rects
                self.updatePointerGate()
                self.evaluatePointer()
            }
        }
        if let cHost = cardHost {
            cHost.rootView = NotchDrawerCardView(store: store, geometry: geom) { [weak self] rects in
                guard let self, self.cardInteractiveRects != rects else { return }
                self.cardInteractiveRects = rects
                self.updatePointerGate()
                self.evaluatePointer()
            }
        }

        let scale = max(1, screen.backingScaleFactor)
        let x = round(sFrame.midX - cw * 0.5)
        let dockY = floor((sFrame.maxY - closedH) * scale) / scale
        let cardY = floor((dockY - cardCanvasHeight) * scale) / scale

        dockPanel.setFrame(NSRect(x: x, y: dockY, width: cw, height: closedH), display: true)
        cardPanel.setFrame(NSRect(x: x, y: cardY, width: cw, height: cardCanvasHeight), display: true)
        placeCardBelowActiveWindow()
        updatePointerGate()
    }

    private func updatePointerGate() {
        let dFrame = dockPanel.frame
        let cFrame = cardPanel.frame
        let unionFrame = dFrame.union(cFrame).insetBy(dx: -24, dy: -24)
        let expanded = store.isExpanded
        let trackExit = wasPointerInside
        let minY = (expanded || trackExit) ? cFrame.minY - 24 : (dFrame.minY - 28)
        let hasTransient = store.isHovered || store.isClickExpanded || store.isEventExpanded || store.activeEventAlert != nil
        let pinned = store.isPinned

        gateBox.mutex.withLock { state in
            state.combinedZone = unionFrame
            state.activeZoneMinY = minY
            state.mustTrackExit = trackExit
            state.hasTransientExpansion = hasTransient
            state.isPinned = pinned
        }
    }

    static func primaryScreen() -> NSScreen? {
        let mainID = CGMainDisplayID()
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
               CGDirectDisplayID(num.uint32Value) == mainID {
                return screen
            }
        }
        return NSScreen.screens.first
    }

    static func computeGeometry(for screen: NSScreen?) -> NotchDisplayGeometry {
        guard let screen else { return NotchDisplayGeometry() }
        let safeTop = Double(screen.safeAreaInsets.top)
        let menuBarHeight = Double(screen.frame.maxY - screen.visibleFrame.maxY)
        return NotchDisplayGeometry.resolve(
            safeAreaTop: safeTop,
            menuBarHeight: menuBarHeight,
            auxLeftMaxX: screen.auxiliaryTopLeftArea.map { Double($0.maxX) },
            auxRightMinX: screen.auxiliaryTopRightArea.map { Double($0.minX) }
        )
    }

    private func startPointerMonitors() {
        guard globalMoveMonitor == nil else { return }
        let gateBox = self.gateBox

        globalMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            let mouse = NSEvent.mouseLocation
            let relevant = gateBox.mutex.withLock { st in
                st.shouldTrackMove(at: mouse)
            }
            guard relevant else { return }
            Task { @MainActor in
                self?.evaluatePointer()
            }
        }

        let clickMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clickMask) { [weak self] _ in
            let relevant = gateBox.mutex.withLock { $0.shouldHandleExternalClick }
            guard relevant else { return }
            Task { @MainActor in
                self?.handleExternalClick()
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
                self?.handleExternalClick()
            } else {
                self?.evaluatePointer()
            }
            return event
        }

        evaluatePointer()
    }

    private func stopPointerMonitors() {
        if let globalMoveMonitor { NSEvent.removeMonitor(globalMoveMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        globalMoveMonitor = nil
        globalClickMonitor = nil
        localMouseMonitor = nil
        dockPanel.ignoresMouseEvents = true
        cardPanel.ignoresMouseEvents = true
        wasPointerInside = false
        updatePointerGate()
    }

    private func isPointInPanelRects(_ screenPoint: CGPoint, panel: NSPanel, rects: [CGRect]) -> Bool {
        let frame = panel.frame
        guard frame.insetBy(dx: -4, dy: -4).contains(screenPoint) else { return false }
        let localPoint = CGPoint(
            x: screenPoint.x - frame.minX,
            y: frame.height - (screenPoint.y - frame.minY)
        )
        return rects.contains { $0.insetBy(dx: -3, dy: -3).contains(localPoint) }
    }

    /// Sprawdza, czy w punkcie `screenPoint` nad naszą szufladą `cardPanel` leży jakiekolwiek wyższe okno aplikacji (np. aktywny Kalendarz).
    private func isOccludedByHigherNormalWindow(at screenPoint: CGPoint) -> Bool {
        let myCardWid = cardPanel.windowNumber
        guard myCardWid > 0 else { return false }

        // Konwersja z układu AppKit (Y od dołu ekranu głównego) na układ Quartz CG (Y od góry ekranu głównego)
        let cgPoint = CGPoint(x: screenPoint.x, y: primaryScreenHeight - screenPoint.y)
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else {
            return false
        }

        let myPid = getpid()
        for entry in list {
            guard let wid = entry[kCGWindowNumber as String] as? Int else { continue }
            if wid == myCardWid {
                return false
            }
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            if let ownerPid = entry[kCGWindowOwnerPID as String] as? pid_t, ownerPid == myPid { continue }
            if let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
               let rect = CGRect(dictionaryRepresentation: boundsDict),
               rect.contains(cgPoint) {
                return true
            }
        }
        return false
    }

    private func hitTestNotch(at screenPoint: CGPoint) -> (hitDock: Bool, hitCard: Bool) {
        let hitDock = isPointInPanelRects(screenPoint, panel: dockPanel, rects: dockInteractiveRects)
        var hitCard = false
        if store.isExpanded && isPointInPanelRects(screenPoint, panel: cardPanel, rects: cardInteractiveRects) {
            if isCardFloatingAbove || !isOccludedByHigherNormalWindow(at: screenPoint) {
                hitCard = true
            }
        }
        return (hitDock, hitCard)
    }

    private func handleExternalClick() {
        guard store.isExpanded || store.activeEventAlert != nil else { return }
        let mouse = NSEvent.mouseLocation
        let (hitDock, hitCard) = hitTestNotch(at: mouse)
        if !hitDock && !hitCard {
            wasPointerInside = false
            dockPanel.ignoresMouseEvents = true
            cardPanel.ignoresMouseEvents = true
            store.dismissFromOutsideClick()
            updatePointerGate()
        }
    }

    private func forceDismissAll() {
        wasPointerInside = false
        dockPanel.ignoresMouseEvents = true
        cardPanel.ignoresMouseEvents = true
        store.forceCollapseAll()
        updatePointerGate()
    }

    private func evaluatePointer() {
        guard dockPanel.isVisible, !store.isNotchHidden else {
            if !dockPanel.ignoresMouseEvents { dockPanel.ignoresMouseEvents = true }
            if !cardPanel.ignoresMouseEvents { cardPanel.ignoresMouseEvents = true }
            return
        }

        if TrackpadSwipeRouter.shared.isGestureActive {
            return
        }

        let (hitDock, hitCard) = hitTestNotch(at: NSEvent.mouseLocation)
        if dockPanel.ignoresMouseEvents == hitDock {
            dockPanel.ignoresMouseEvents = !hitDock
        }
        if cardPanel.ignoresMouseEvents == hitCard {
            cardPanel.ignoresMouseEvents = !hitCard
        }

        let anyHit = hitDock || hitCard
        if wasPointerInside != anyHit {
            wasPointerInside = anyHit
            applyFullscreenHiding()
            updatePointerGate()
            store.setPointerInside(anyHit)
        }
    }
}
