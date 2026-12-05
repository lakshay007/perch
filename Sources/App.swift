import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: PerchController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: kBundleID)
            .filter { $0.processIdentifier != getpid() }
        if !others.isEmpty {
            NSApp.terminate(nil)
            return
        }
        let c = PerchController()
        c.start()
        controller = c
    }
}

/// A floating panel that never takes focus away from whatever you're doing.
final class PerchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class PerchHostingView: NSHostingView<PerchRootView> {
    var onHover: ((Bool) -> Void)?
    var onMouseDown: (() -> Void)?
    private var hoverArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea === hoverArea { onHover?(true) }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea === hoverArea { onHover?(false) }
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        super.mouseDown(with: event)
    }
}

@MainActor
final class PerchController: NSObject, NSMenuDelegate {
    let model = PerchModel()
    private var panel: PerchPanel!
    private var hosting: PerchHostingView!
    private var statusItem: NSStatusItem!
    private var dirSource: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()

    private var frontBundleId = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    private var acked = Set<String>()        // "id@statusSince" of finished sessions you've seen
    private var interrupted = Set<String>()  // "id@updatedAt" of sessions stopped with Esc
    private var lastStatuses: [String: SessionStatus] = [:]
    private var firstLoad = true
    private var isShown = false
    private var reloadPending = false
    private var hoverWork: DispatchWorkItem?
    private var tickCount = 0
    private var spring: FrameSpring!

    // Placement. Floating: `anchor` is the top-center point of the pill.
    // Docked: the tab hugs the left/right edge of `dockScreenID`, its top at `dockTop`.
    private var anchor = NSPoint.zero
    private var dockTop: CGFloat = 0
    private var dockScreenID: UInt32?

    // Dragging. `freeAnchor` is where the floating pill would be if nothing snapped it.
    private var mouseDownMouse = NSPoint.zero
    private var freeAnchorAtDown = NSPoint.zero
    private var isDragging = false
    private var didDrag = false

    /// How close (pt) the pill must get to an edge to dock, and how far you pull to undock.
    private let dockDistance: CGFloat = 6
    private let undockDistance: CGFloat = 40

    static let knownTerminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
        "com.github.wez.wezterm", "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty",
        "dev.warp.Warp-Stable", "dev.warp.Warp", "co.zeit.hyper", "org.tabby",
        "com.raphaelamorim.rio",
    ]

    // MARK: Preferences

    private let defaults = UserDefaults.standard
    private func pref(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
    private var hideWhenTerminalFocused: Bool {
        get { pref("hideWhenTerminalFocused", true) }
        set { defaults.set(newValue, forKey: "hideWhenTerminalFocused") }
    }
    private var soundsEnabled: Bool {
        get { pref("soundsEnabled", false) }
        set { defaults.set(newValue, forKey: "soundsEnabled") }
    }
    private var userHidden: Bool {
        get { pref("userHidden", false) }
        set { defaults.set(newValue, forKey: "userHidden") }
    }

    // MARK: Setup

    func start() {
        setupPanel()
        setupStatusItem()
        watchSessionsDirectory()
        observeWorkspace()

        model.onTap = { [weak self] s in self?.handleTap(s) }
        model.onDragChanged = { [weak self] in self?.dragChanged() }
        model.onDragEnded = { [weak self] in self?.dragEnded() }

        // Any change in what's shown → spring the window to its new shape.
        model.$isExpanded.combineLatest(model.$sessions, model.$dock, model.$now)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.spring.set(self.targetFrame(), animated: true)
                    }
                }
            }
            .store(in: &cancellables)

        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        reload()
    }

    private func setupPanel() {
        panel = PerchPanel(contentRect: NSRect(x: 0, y: 0, width: 120, height: Pill.height),
                           styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.animationBehavior = .none

        hosting = PerchHostingView(rootView: PerchRootView(model: model))
        hosting.sizingOptions = []
        hosting.onHover = { [weak self] inside in self?.hoverChanged(inside) }
        hosting.onMouseDown = { [weak self] in self?.mouseDown() }
        hosting.menu = buildMenu()
        panel.contentView = hosting

        restorePlacement()
        panel.setFrame(targetFrame(), display: false)
        spring = FrameSpring(window: panel)
        spring.onSettle = { [weak self] in self?.panel.invalidateShadow() }
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let image = NSImage(systemSymbolName: "asterisk", accessibilityDescription: "Perch")
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.menu = buildMenu()
    }

    private func watchSessionsDirectory() {
        try? FileManager.default.createDirectory(at: Paths.sessions, withIntermediateDirectories: true)
        let fd = Darwin.open(Paths.sessions.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                                                            eventMask: [.write, .rename, .delete, .extend],
                                                            queue: .main)
        src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scheduleReload() } }
        src.setCancelHandler { close(fd) }
        src.resume()
        dirSource = src
    }

    private func observeWorkspace() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bid = app?.bundleIdentifier
            MainActor.assumeIsolated { self?.frontmostChanged(bid) }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.savedAnchor() == nil { self.anchor = self.defaultAnchor() }
                self.spring.set(self.targetFrame(), animated: false)
            }
        }
    }

    // MARK: State

    private func scheduleReload() {
        guard !reloadPending else { return }
        reloadPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            MainActor.assumeIsolated {
                self.reloadPending = false
                self.reload()
            }
        }
    }

    private func reload() {
        let now = Date().timeIntervalSince1970
        var list: [SessionRecord] = []

        for var r in SessionFiles.loadAll() {
            // Drop sessions whose claude process is gone (closed terminal, crash, …).
            if (r.pid > 0 && !isAlive(r.pid)) || (r.pid == 0 && now - r.updatedAt > 12 * 3600) {
                SessionFiles.remove(id: r.id)
                continue
            }
            if interrupted.contains("\(r.id)@\(r.updatedAt)") {
                r.status = .idle
                r.detail = "Interrupted"
                r.workStartedAt = nil
            }
            if r.status == .done {
                let key = "\(r.id)@\(r.statusSince)"
                // Finished while you were looking at its terminal: nothing to tell you.
                if !firstLoad, lastStatuses[r.id] != .done, r.appBundleId != nil, r.appBundleId == frontBundleId {
                    acked.insert(key)
                }
                r.seen = acked.contains(key)
            }
            list.append(r)
        }

        list.sort { a, b in
            let pa = priority(a), pb = priority(b)
            return pa != pb ? pa < pb : a.updatedAt > b.updatedAt
        }

        // Announce sessions that just started needing you.
        if !firstLoad {
            for r in list where lastStatuses[r.id] != r.status {
                if r.status == .needsInput || (r.status == .done && !r.isSeen) { attention(r) }
            }
        }
        lastStatuses = Dictionary(list.map { ($0.id, $0.status) }, uniquingKeysWith: { a, _ in a })
        firstLoad = false

        if list != model.sessions { model.sessions = list }
        if list.isEmpty { model.isExpanded = false }
        updateVisibility()
        updateStatusItem()
    }

    private func priority(_ r: SessionRecord) -> Int {
        switch r.status {
        case .needsInput: return 0
        case .done: return r.isSeen ? 3 : 1
        case .working: return 2
        case .idle: return 4
        }
    }

    private func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    private func tick() {
        tickCount += 1
        if model.sessions.contains(where: { $0.status == .working || $0.status == .needsInput }) {
            model.now = Date()
        }
        // No hook fires when you press Esc, so peek at the transcript of quiet sessions.
        if tickCount % 2 == 0 {
            let now = Date().timeIntervalSince1970
            var changed = false
            for r in model.sessions where r.status == .working || r.status == .needsInput {
                let key = "\(r.id)@\(r.updatedAt)"
                guard now - r.updatedAt > 1.5, !interrupted.contains(key), let tp = r.transcriptPath else { continue }
                if Transcript.wasInterrupted(tp) {
                    interrupted.insert(key)
                    changed = true
                }
            }
            if changed { reload() }
        }
        if tickCount % 5 == 0 { reload() } // liveness sweep / missed fs events
    }

    private func frontmostChanged(_ bid: String?) {
        frontBundleId = bid
        if let bid {
            for r in model.sessions where r.status == .done && r.appBundleId == bid {
                acked.insert("\(r.id)@\(r.statusSince)")
            }
        }
        reload()
    }

    private func isTerminal(_ bid: String?) -> Bool {
        guard let bid else { return false }
        return Self.knownTerminals.contains(bid) || model.sessions.contains { $0.appBundleId == bid }
    }

    private func attention(_ r: SessionRecord) {
        model.flashStatus = r.status
        model.flashToken &+= 1
        guard soundsEnabled, r.appBundleId == nil || r.appBundleId != frontBundleId else { return }
        NSSound(named: r.status == .needsInput ? "Ping" : "Glass")?.play()
    }

    // MARK: Visibility & layout

    private func updateVisibility() {
        let terminalInFront = hideWhenTerminalFocused && isTerminal(frontBundleId)
        let shouldShow = !userHidden && !model.sessions.isEmpty && !terminalInFront

        if shouldShow, !isShown {
            isShown = true
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                panel.animator().alphaValue = 1
            }
        } else if !shouldShow, isShown {
            isShown = false
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.15
                panel.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated {
                    guard !self.isShown else { return }
                    self.panel.orderOut(nil)
                    self.model.isExpanded = false
                }
            })
        }
    }

    /// Where the window should be for the current content and placement.
    private func targetFrame() -> NSRect {
        let size = model.contentSize
        switch model.dock {
        case .none:
            var origin = NSPoint(x: anchor.x - size.width / 2, y: anchor.y - size.height)
            let f = screen(containing: NSPoint(x: anchor.x, y: anchor.y - 1)).frame
            origin.x = min(max(origin.x, f.minX + 4), f.maxX - size.width - 4)
            origin.y = min(max(origin.y, f.minY + 4), f.maxY - size.height)
            return NSRect(origin: origin, size: size)
        case .left, .right:
            let s = dockScreen()
            let x = model.dock == .left ? s.frame.minX : s.frame.maxX - size.width
            // Grow downward from the tab; slide up only if it would run off the bottom.
            let top = max(min(dockTop, s.visibleFrame.maxY), s.visibleFrame.minY + size.height)
            return NSRect(x: x, y: top - size.height, width: size.width, height: size.height)
        }
    }

    private func screen(containing p: NSPoint) -> NSScreen {
        if let s = NSScreen.screens.first(where: { $0.frame.contains(p) }) { return s }
        // Off every screen: pick the nearest one.
        func distance(_ s: NSScreen) -> CGFloat {
            let f = s.frame
            let dx = max(f.minX - p.x, 0, p.x - f.maxX), dy = max(f.minY - p.y, 0, p.y - f.maxY)
            return dx * dx + dy * dy
        }
        return NSScreen.screens.min { distance($0) < distance($1) } ?? NSScreen.main!
    }

    private func displayID(_ s: NSScreen) -> UInt32? {
        (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func dockScreen() -> NSScreen {
        if let id = dockScreenID, let s = NSScreen.screens.first(where: { displayID($0) == id }) { return s }
        return NSScreen.screens.first ?? NSScreen.main!
    }

    /// No docking on an edge that another display continues past (you're just moving between screens).
    private func canDock(_ edge: DockEdge, on s: NSScreen, at y: CGFloat) -> Bool {
        let x = edge == .left ? s.frame.minX - 2 : s.frame.maxX + 2
        return !NSScreen.screens.contains { $0 !== s && $0.frame.contains(NSPoint(x: x, y: y)) }
    }

    private func defaultAnchor() -> NSPoint {
        guard let screen = NSScreen.screens.first ?? NSScreen.main else { return NSPoint(x: 600, y: 800) }
        return NSPoint(x: screen.frame.midX, y: screen.visibleFrame.maxY - 6)
    }

    private func savedAnchor() -> NSPoint? {
        guard defaults.object(forKey: "anchorX") != nil else { return nil }
        let p = NSPoint(x: defaults.double(forKey: "anchorX"), y: defaults.double(forKey: "anchorY"))
        let probe = NSPoint(x: p.x, y: p.y - 1)
        return NSScreen.screens.contains { $0.frame.contains(probe) } ? p : nil
    }

    private func restorePlacement() {
        anchor = savedAnchor() ?? defaultAnchor()
        if let raw = defaults.string(forKey: "dock"), let edge = DockEdge(rawValue: raw), edge != .none {
            model.dock = edge
            dockTop = defaults.double(forKey: "dockTop")
            let id = defaults.integer(forKey: "dockScreen")
            dockScreenID = id == 0 ? nil : UInt32(id)
        }
    }

    private func savePlacement() {
        defaults.set(model.dock.rawValue, forKey: "dock")
        if model.dock == .none {
            let f = targetFrame()
            anchor = NSPoint(x: f.midX, y: f.maxY) // remember where it ended up after clamping
            defaults.set(anchor.x, forKey: "anchorX")
            defaults.set(anchor.y, forKey: "anchorY")
        } else {
            defaults.set(Double(dockTop), forKey: "dockTop")
            defaults.set(Int(dockScreenID ?? 0), forKey: "dockScreen")
        }
    }

    // MARK: Mouse

    private func hoverChanged(_ inside: Bool) {
        hoverWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isDragging else { return }
                if !inside, NSEvent.pressedMouseButtons != 0 { return }
                if self.model.isExpanded != inside, !self.model.sessions.isEmpty {
                    self.model.isExpanded = inside
                }
            }
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (inside ? 0.12 : 0.35), execute: work)
    }

    private func mouseDown() {
        let m = NSEvent.mouseLocation
        mouseDownMouse = m
        isDragging = false
        didDrag = false
        let pill = model.pillSize
        let pillRect = NSRect(x: anchor.x - pill.width / 2, y: anchor.y - pill.height, width: pill.width, height: pill.height)
        if model.dock == .none, pillRect.insetBy(dx: -2, dy: -2).contains(m) {
            freeAnchorAtDown = anchor                                   // keep the spot you grabbed
        } else {
            freeAnchorAtDown = NSPoint(x: m.x, y: m.y + pill.height / 2) // pick the pill up under the cursor
        }
    }

    private func dragChanged() {
        let m = NSEvent.mouseLocation
        let firstEvent = !isDragging
        if firstEvent {
            isDragging = true
            didDrag = true
            hoverWork?.cancel()
            model.isExpanded = false // you drag the compact pill, not the whole list
        }

        // Where the floating pill would be if nothing snapped it.
        let free = NSPoint(x: freeAnchorAtDown.x + m.x - mouseDownMouse.x,
                           y: freeAnchorAtDown.y + m.y - mouseDownMouse.y)
        let pill = model.pillSize
        let freeRect = NSRect(x: free.x - pill.width / 2, y: free.y - pill.height, width: pill.width, height: pill.height)
        let s = screen(containing: m)
        let f = s.frame

        var edge = model.dock
        switch edge {
        case .none:
            if freeRect.minX <= f.minX + dockDistance, canDock(.left, on: s, at: m.y) { edge = .left }
            else if freeRect.maxX >= f.maxX - dockDistance, canDock(.right, on: s, at: m.y) { edge = .right }
        case .left:
            if freeRect.minX > f.minX + undockDistance || !canDock(.left, on: s, at: m.y) { edge = .none }
        case .right:
            if freeRect.maxX < f.maxX - undockDistance || !canDock(.right, on: s, at: m.y) { edge = .none }
        }

        if edge == .none {
            anchor = free
        } else {
            dockScreenID = displayID(s)
            dockTop = freeRect.midY + model.tabSize.height / 2 // tab centred where the pill is
        }
        let morph = edge != model.dock
        if morph { model.dock = edge }

        // Follow the cursor directly; spring only when the shape changes (pick-up, dock, undock).
        spring.set(targetFrame(), animated: firstEvent || morph)
    }

    private func dragEnded() {
        guard isDragging else { return }
        isDragging = false
        savePlacement()
        spring.set(targetFrame(), animated: true)
        hoverChanged(spring.targetFrame.contains(NSEvent.mouseLocation))
    }

    private func handleTap(_ s: SessionRecord) {
        guard !didDrag else { return }
        if s.status == .done { acked.insert("\(s.id)@\(s.statusSince)") }
        TerminalFocuser.focus(s)
        reload()
    }

    // MARK: Menu

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let n = model.sessions.count
        let header = NSMenuItem(title: n == 0 ? "No active Claude sessions" : "\(n) Claude session\(n == 1 ? "" : "s")",
                                action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for s in model.sessions.prefix(8) {
            let item = NSMenuItem(title: "\(s.project) — \(s.statusLabel)", action: #selector(focusSession(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = s.id
            item.indentationLevel = 1
            menu.addItem(item)
        }
        menu.addItem(.separator())
        addToggle(menu, "Show Widget", !userHidden, #selector(toggleShown))
        addToggle(menu, "Hide While Terminal Is Focused", hideWhenTerminalFocused, #selector(toggleHideInTerminal))
        addToggle(menu, "Play Sounds", soundsEnabled, #selector(toggleSounds))
        menu.addItem(.separator())
        addItem(menu, "Reset Position", #selector(resetPosition))
        addItem(menu, "Clear Finished Sessions", #selector(clearFinished))
        menu.addItem(.separator())
        addItem(menu, "Quit Perch", #selector(quit), key: "q")
    }

    private func addToggle(_ menu: NSMenu, _ title: String, _ on: Bool, _ action: Selector) {
        let item = addItem(menu, title, action)
        item.state = on ? .on : .off
    }

    @discardableResult
    private func addItem(_ menu: NSMenu, _ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func focusSession(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let s = model.sessions.first(where: { $0.id == id }) else { return }
        didDrag = false
        handleTap(s)
    }

    @objc private func toggleShown() { userHidden.toggle(); updateVisibility() }
    @objc private func toggleHideInTerminal() { hideWhenTerminalFocused.toggle(); updateVisibility() }
    @objc private func toggleSounds() { soundsEnabled.toggle() }

    @objc private func resetPosition() {
        for key in ["anchorX", "anchorY", "dock", "dockTop", "dockScreen"] { defaults.removeObject(forKey: key) }
        anchor = defaultAnchor()
        model.dock = .none
        spring.set(targetFrame(), animated: true)
    }

    @objc private func clearFinished() {
        for s in model.sessions where s.status == .done || s.status == .idle {
            SessionFiles.remove(id: s.id)
        }
        reload()
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func updateStatusItem() {
        guard let button = statusItem?.button, let p = model.primary else {
            statusItem?.button?.contentTintColor = nil
            return
        }
        switch p.status {
        case .needsInput: button.contentTintColor = NSColor(Palette.amber)
        case .working: button.contentTintColor = NSColor(Palette.coral)
        case .done where !p.isSeen: button.contentTintColor = NSColor(Palette.green)
        default: button.contentTintColor = nil
        }
    }
}

/// Brings the terminal running a session to the front — the exact tab for Terminal and iTerm2.
enum TerminalFocuser {
    static func focus(_ s: SessionRecord) {
        let bid = s.appBundleId ?? "com.apple.Terminal"
        if let tty = s.tty, let script = tabScript(bid: bid, tty: tty) {
            run("/usr/bin/osascript", ["-e", script]) { ok in
                if !ok { run("/usr/bin/open", ["-b", bid]) }
            }
        } else {
            run("/usr/bin/open", ["-b", bid])
        }
    }

    private static func tabScript(bid: String, tty: String) -> String? {
        switch bid {
        case "com.apple.Terminal":
            return """
            tell application id "com.apple.Terminal"
              repeat with w in windows
                repeat with t in tabs of w
                  if tty of t is "\(tty)" then
                    set miniaturized of w to false
                    set selected of t to true
                    set index of w to 1
                    activate
                    return
                  end if
                end repeat
              end repeat
              activate
            end tell
            """
        case "com.googlecode.iterm2":
            return """
            tell application id "com.googlecode.iterm2"
              repeat with w in windows
                repeat with t in tabs of w
                  repeat with s in sessions of t
                    if tty of s is "\(tty)" then
                      select w
                      select t
                      select s
                      activate
                      return
                    end if
                  end repeat
                end repeat
              end repeat
              activate
            end tell
            """
        default:
            return nil
        }
    }

    private static func run(_ path: String, _ args: [String], completion: (@Sendable (Bool) -> Void)? = nil) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { proc in completion?(proc.terminationStatus == 0) }
        do { try p.run() } catch { completion?(false) }
    }
}
