import AppKit
import SwiftUI

/// Borderless panel that floats above the menu bar on every Space and never steals focus from the app you're in.
final class FloatingPanel: NSPanel {
    convenience init() {
        self.init(contentRect: NSRect(x: 0, y: 0, width: 200, height: 28),
                  styleMask: [.borderless, .nonactivatingPanel],
                  backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true   // only text fields make it key
        isMovable = false               // we move it ourselves, horizontally only
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false               // SwiftUI draws the paper's shadow
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Keeps the panel glued to the top edge of a screen; the user drags it left/right only.
@MainActor
final class PanelController: ObservableObject {

    let panel = FloatingPanel()
    @Published private(set) var expanded = false
    // Opening is two steps: the closed head grows into the open cat's head (headOpen), then the jaw drops (jawOpen).
    @Published var headOpen = false
    @Published var jawOpen = false
    // Single click opens the mouth until the mouse leaves the cat; a double click keeps it open.
    @Published var pinned = false
    private var hoverTimer: Timer?
    private var mouseWasInside = false
    private var outsideSince: Date?
    private var lastHeadClick: Date?
    @Published var maxPaperHeight: CGFloat = 600
    @Published private(set) var catTheme = CatTheme.current   // passed into the cat views, so they redraw on a switch

    private var centerX: CGFloat = 0          // global x of the tab's center
    private var screen: NSScreen
    private var dragOffset: CGFloat?
    private var contentHeight: CGFloat = 200

    init() {
        let d = UserDefaults.standard
        screen = NSScreen.screens.first { $0.localizedName == d.string(forKey: "screen") } ?? NSScreen.main ?? NSScreen.screens[0]
        let ratio = CGFloat(d.object(forKey: "xRatio") as? Double ?? 0.72)
        centerX = screen.frame.minX + screen.frame.width * ratio
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screensChanged() }
        }
    }

    func show<V: View>(_ root: V) {
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []   // we size the window; don't let SwiftUI resize it
        panel.contentView = host
        layout()
        panel.orderFrontRegardless()
    }

    // MARK: expand / collapse

    /// Click on the cat's head. Single: open (closes again when the mouse leaves) / close. Double: open and stay open,
    /// whatever the first click of the pair did.
    func headClicked() {
        let now = Date()
        // clickCount is only defined for mouse events (reading it on others raises)
        let clicks = NSApp.currentEvent.flatMap { [.leftMouseDown, .leftMouseUp].contains($0.type) ? $0.clickCount : nil } ?? 1
        let double = clicks >= 2
            || lastHeadClick.map { now.timeIntervalSince($0) < NSEvent.doubleClickInterval } == true
        lastHeadClick = double ? nil : now
        if double {
            pinned = true
            if !expanded || !jawOpen { expand() }
            return
        }
        if expanded && jawOpen {
            collapse()
        } else {
            expand()
            pinned = false
        }
    }

    func expand() {
        if !expanded {
            expanded = true
            layout()
        }
        watchMouse()
        // next runloop, so the open cat is already in the hierarchy (small, transparent) and animates from there
        DispatchQueue.main.async { [weak self] in
            guard let self, self.expanded else { return }
            withAnimation(.easeOut(duration: 0.2)) { self.headOpen = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                guard let self, self.headOpen else { return }
                // a yawn: quick drop with a little overshoot
                withAnimation(.spring(response: 0.5, dampingFraction: 0.62)) { self.jawOpen = true }
            }
        }
    }

    func collapse() {
        guard expanded else { return }
        pinned = false
        hoverTimer?.invalidate()
        hoverTimer = nil
        withAnimation(.easeIn(duration: 0.18)) { jawOpen = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, !self.jawOpen else { return }
            withAnimation(.easeIn(duration: 0.18)) { self.headOpen = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self, !self.jawOpen, !self.headOpen else { return }
                self.expanded = false
                self.layout()
            }
        }
    }

    // MARK: close when the mouse leaves (unless pinned)

    private func watchMouse() {
        mouseWasInside = false
        outsideSince = nil
        guard hoverTimer == nil else { return }
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.mouseTick() }
        }
    }

    private func mouseTick() {
        guard expanded, !pinned, dragOffset == nil, !(panel.firstResponder is NSText) else {
            outsideSince = nil   // pinned, dragging, or typing in a field: never close under the user
            return
        }
        if catRect().insetBy(dx: -6, dy: -6).contains(NSEvent.mouseLocation) {
            mouseWasInside = true
            outsideSince = nil
            return
        }
        // opened by itself for a new release: wait until the mouse has been over it once
        guard mouseWasInside else { return }
        let now = Date()
        if let t = outsideSince {
            if now.timeIntervalSince(t) > 0.35 { collapse() }
        } else {
            outsideSince = now
        }
    }

    /// The cat on screen: the open head and mouth, plus where the closed head sits.
    private func catRect() -> NSRect {
        let f = panel.frame
        let h = min(contentHeight, maxPaperHeight)
        let mouth = NSRect(x: f.midX - Geo.mouthWidth / 2, y: f.maxY - h, width: Geo.mouthWidth, height: h)
        let c = Geo.closed
        return mouth.union(NSRect(x: centerX - c.width / 2, y: f.maxY - c.height, width: c.width, height: c.height))
    }

    /// SwiftUI reports how tall the mouth (list + its chrome) wants to be.
    func setContentHeight(_ h: CGFloat) {
        guard abs(h - contentHeight) > 1 else { return }
        contentHeight = h
        // Resize outside the current SwiftUI update pass.
        DispatchQueue.main.async { [weak self] in
            if self?.expanded == true { self?.layout() }
        }
    }

    /// Next cat style (header button); remembered across launches.
    func switchTheme() {
        let t = CatTheme.current.next
        CatTheme.current = t
        UserDefaults.standard.set(t.id, forKey: "catTheme")
        catTheme = t
        layout()
    }

    // MARK: dragging (called from the tab's DragGesture)

    func dragChanged() {
        let mouse = NSEvent.mouseLocation
        if dragOffset == nil { dragOffset = mouse.x - centerX }
        if let s = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.screens.first(where: { $0.frame.minX <= mouse.x && mouse.x < $0.frame.maxX }) {
            screen = s
        }
        centerX = mouse.x - (dragOffset ?? 0)
        layout(avoidNotch: false)
    }

    func dragEnded() {
        dragOffset = nil
        layout()
        let d = UserDefaults.standard
        d.set(screen.localizedName, forKey: "screen")
        d.set(Double((centerX - screen.frame.minX) / screen.frame.width), forKey: "xRatio")
    }

    // MARK: geometry

    private func screensChanged() {
        if !NSScreen.screens.contains(screen) {
            let ratio = CGFloat(UserDefaults.standard.object(forKey: "xRatio") as? Double ?? 0.72)
            screen = NSScreen.main ?? NSScreen.screens[0]
            centerX = screen.frame.minX + screen.frame.width * ratio
        }
        layout()
    }

    /// The notch as a global x range, if this screen has one.
    private func notchRange(_ s: NSScreen) -> ClosedRange<CGFloat>? {
        guard s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea else { return nil }
        let lo = s.frame.minX + l.width, hi = s.frame.maxX - r.width
        return lo < hi ? lo...hi : nil
    }

    func layout(avoidNotch: Bool = true) {
        let f = screen.frame
        let tab = Geo.closed
        let maxH = max(200, screen.visibleFrame.height * 0.82)
        if abs(maxH - maxPaperHeight) > 1 { maxPaperHeight = maxH }
        // closed: the head plus a transparent margin for the badge, which pokes past the ear, and the bounce;
        // open: the cat + shadow + room for the jaw's spring overshoot (transparent pixels let clicks through)
        let width = expanded ? Geo.paperWidth : tab.width + 2 * Geo.tabMargin
        let height = expanded ? min(contentHeight, maxPaperHeight) + 48 : tab.height + Geo.tabMargin

        // Keep the tab itself on screen and out from under the notch.
        var cx = min(max(centerX, f.minX + tab.width / 2), f.maxX - tab.width / 2)
        if avoidNotch, let n = notchRange(screen), cx + tab.width / 2 > n.lowerBound, cx - tab.width / 2 < n.upperBound {
            cx = (cx < (n.lowerBound + n.upperBound) / 2) ? n.lowerBound - tab.width / 2 - 4 : n.upperBound + tab.width / 2 + 4
        }
        if dragOffset == nil { centerX = cx }   // while dragging, keep following the mouse

        // The open cat is wider than the closed head; slide it so it stays on screen while the head stays put.
        var x = cx - width / 2
        x = min(max(x, f.minX), f.maxX - width)
        panel.setFrame(NSRect(x: x, y: f.maxY - height, width: width, height: height), display: true)
        let off = cx - (x + width / 2)
        if abs(off - tabOffsetX) > 0.5 { tabOffsetX = off }
    }

    /// How far the tab sits from the panel's center (when the paper had to shift at a screen edge).
    @Published var tabOffsetX: CGFloat = 0
}
