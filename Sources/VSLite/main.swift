import AppKit
import WebKit
import SwiftTerm

func icon(_ symbol: String, _ title: String, _ target: AnyObject, _ action: Selector) -> NSButton {
    let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)!
    let button = NSButton(image: image, target: target, action: action)
    button.isBordered = false
    button.toolTip = title
    button.setAccessibilityLabel(title)
    return button
}

class FlippedView: NSView { override var isFlipped: Bool { true } }

final class PanelTitleBar: NSView {
    var onDrag: ((NSEvent, Bool) -> Void)?
    private var press: NSPoint?
    private(set) var dragging = false
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        var node: NSView? = hit
        while let view = node, view !== self {
            if view is NSButton || (view as? NSTextField)?.isEditable == true { return hit }
            node = view.superview
        }
        return self
    }
    override func mouseDown(with event: NSEvent) { press = event.locationInWindow }
    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let point = event.locationInWindow
        guard dragging || hypot(point.x - press.x, point.y - press.y) >= 4 else { return }
        dragging = true
        NSCursor.closedHand.set()
        onDrag?(event, false)
    }
    override func mouseUp(with event: NSEvent) {
        press = nil
        guard dragging else { return }
        dragging = false
        NSCursor.arrow.set()
        onDrag?(event, true)
    }
}

enum PaneKind: String { case terminal = "Terminal", browser = "Browser", finder = "Finder", agent = "Agent" }

final class Pane: FlippedView, WKNavigationDelegate, NSTextFieldDelegate {
    let heading = NSStackView()
    let toolbar = PanelTitleBar()
    private var hoverArea: NSTrackingArea?
    var terminal: LocalProcessTerminalView?
    var browser: WKWebView?
    var address: NSTextField?
    var onClose: (() -> Void)?
    var urlObservation: NSKeyValueObservation?
    let kind: PaneKind
    var files: FilePanel?
    var agent: AgentPanel?
    private var lastTerminate = Date.distantPast
    init(_ kind: PaneKind) {
        self.kind = kind
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: kind.rawValue)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.alignment = .centerY
        heading.spacing = 8
        heading.addArrangedSubview(NSImageView(image: NSImage(systemSymbolName: { switch kind { case .browser: return "globe"; case .finder: return "folder"; case .agent: return "bubble.left.and.bubble.right"; case .terminal: return "terminal" } }(), accessibilityDescription: nil)!))
        heading.addArrangedSubview(label)
        if kind == .browser {
            let config = WKWebViewConfiguration()
            config.mediaTypesRequiringUserActionForPlayback = []
            let view = WKWebView(frame: .zero, configuration: config)
            browser = view
            view.navigationDelegate = self
            addSubview(view)
            let field = NSTextField()
            field.placeholderString = "Enter URL or localhost"
            field.delegate = self
            field.target = self
            field.action = #selector(navigate)
            field.bezelStyle = .roundedBezel
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            address = field
            heading.addArrangedSubview(icon("chevron.backward", "Back", self, #selector(back)))
            heading.addArrangedSubview(field)
            heading.addArrangedSubview(icon("arrow.clockwise", "Reload (⌘R)", self, #selector(reload)))
            urlObservation = view.observe(\.url, options: [.new]) { [weak self] web, _ in
                self?.address?.stringValue = web.url?.absoluteString ?? ""
            }
        } else if kind == .agent {
            let view = AgentPanel()
            agent = view
            addSubview(view)
            heading.addArrangedSubview(NSView())
        } else if kind == .finder {
            let view = FilePanel(frame: .zero)
            files = view
            addSubview(view)
            heading.addArrangedSubview(NSView())
        } else {
            heading.addArrangedSubview(NSView())
            let view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
            terminal = view
            view.appearance = NSAppearance(named: .darkAqua)
            view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            view.nativeBackgroundColor = NSColor(srgbRed: 0.065, green: 0.081, blue: 0.10, alpha: 1)
            view.nativeForegroundColor = NSColor(white: 0.90, alpha: 1)
            addSubview(view)
        }
        heading.addArrangedSubview(icon("xmark", "Close panel (⌘W)", self, #selector(closePane)))
        toolbar.wantsLayer = true
        toolbar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        toolbar.addSubview(heading)
        toolbar.isHidden = true
        addSubview(toolbar)

    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        toolbar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 40)
        heading.frame = NSRect(x: 10, y: 0, width: max(0, bounds.width-20), height: 40)
        let rect = bounds
        terminal?.frame = rect
        browser?.frame = rect
        files?.frame = rect
        agent?.frame = rect
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let strip = visibleRect.intersection(NSRect(x: 0, y: 0, width: bounds.width, height: 40))
        guard !strip.isEmpty else { hoverArea = nil; return }
        let area = NSTrackingArea(rect: strip, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .enabledDuringMouseDrag], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }
    func updateToolbar() {
        guard !toolbar.dragging, let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let depth: CGFloat = toolbar.isHidden ? 8 : 40
        let hoverStrip = NSRect(x: 0, y: 0, width: bounds.width, height: min(depth, bounds.height))
        let hovered = window.isKeyWindow && visibleRect.intersection(hoverStrip).contains(point)
        toolbar.isHidden = !hovered && address?.currentEditor() == nil
    }
    override func mouseEntered(with event: NSEvent) { updateToolbar() }
    override func mouseMoved(with event: NSEvent) { updateToolbar() }
    override func mouseExited(with event: NSEvent) {
        if !toolbar.dragging && address?.currentEditor() == nil {
            toolbar.isHidden = true
        }
    }
    func controlTextDidEndEditing(_ obj: Notification) {
        DispatchQueue.main.async { [weak self] in self?.updateToolbar() }
    }
    private(set) var zoomLevel = 0
    private var startDirectory = NSHomeDirectory()
    private var initialAddress: URL?
    var lastAddress: URL? { browser?.url ?? initialAddress }
    func zoom(by delta: Int) {
        zoomLevel = delta == 0 ? 0 : min(8, max(-4, zoomLevel + delta))
        let scale = pow(1.15, Double(zoomLevel))
        terminal?.font = .monospacedSystemFont(ofSize: 13 * scale, weight: .regular)
        browser?.pageZoom = scale
        files?.zoom(scale)
        agent?.zoom(CGFloat(scale))
    }
    func focusContent() {
        if let files { files.focus(); return }
        if let agent { agent.focus(); return }
        if let terminal { window?.makeFirstResponder(terminal) }
        else if let browser {
            if browser.url == nil && !browser.isLoading {
                toolbar.isHidden = false
                window?.makeFirstResponder(address)
            } else { window?.makeFirstResponder(browser) }
        }
    }
    var currentDirectory: String {
        if let files { return files.directory.path }
        guard let pid = terminal?.process.shellPid, pid > 0 else { return startDirectory }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return startDirectory }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
    func start(directory: String? = nil, address restoredURL: URL? = nil, agentId: String? = nil) {
        if let terminal {
            let shell = ProcessInfo.processInfo.environment["SHELL"] ?? String(cString: getpwuid(getuid()).pointee.pw_shell)
            var environment = ProcessInfo.processInfo.environment
            environment["TERM"] = "xterm-256color"
            environment["COLORTERM"] = "truecolor"
            if environment["NO_COLOR"] == nil, environment["CLICOLOR"] == nil {
                environment["CLICOLOR"] = "1"
            }
            environment["LANG"] = environment["LANG"] ?? "en_US.UTF-8"
            environment["SHELL"] = shell
            if let directory, directory.hasPrefix("/"), access(directory, X_OK) == 0,
               (try? URL(fileURLWithPath: directory).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                startDirectory = directory
            }
            terminal.startProcess(executable: shell, args: ["-l"],
                                  environment: environment.map { "\($0.key)=\($0.value)" },
                                  currentDirectory: startDirectory)
            window?.makeFirstResponder(terminal)
        } else if let agent {
            agent.start(agentId: agentId)
            agent.focus()
        } else if let files {
            files.show(URL(fileURLWithPath: directory ?? NSHomeDirectory(), isDirectory: true))
            files.focus()
        } else if let url = restoredURL, ["http","https"].contains(url.scheme?.lowercased() ?? "") {
            initialAddress = url
            browser?.load(URLRequest(url: url))
        } else {
            toolbar.isHidden = false
            window?.makeFirstResponder(address)
        }
    }
    func stop() {
        if let terminal {
            // Interactive shells may ignore SIGTERM. Treat closing their pane as a terminal hangup.
            let pid = terminal.process.shellPid
            if pid > 0 { _ = kill(pid, SIGHUP) }
            terminal.terminate()
        }
        agent?.stop()
        urlObservation?.invalidate()
        urlObservation = nil
        browser?.navigationDelegate = nil
        browser?.stopLoading()
        browser?.loadHTMLString("", baseURL: nil)
    }
    @objc func closePane() { onClose?() }
    @objc func back() { browser?.goBack() }
    @objc func reload() { browser?.reload(); agent?.reconnect() }
    @objc func navigate() {
        guard var text = address?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        if !text.contains("://") {
            let host = text.components(separatedBy: "/")[0].lowercased()
            let local = host == "localhost" || host.hasPrefix("localhost:") || host.hasPrefix("127.") || host.hasPrefix("[::1]")
            text = (local ? "http://" : "https://") + text
        }
        guard let url = URL(string: text), ["http","https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            address?.toolTip = "Enter a valid HTTP or HTTPS address"; NSSound.beep(); return
        }
        focusContent()
        browser?.load(URLRequest(url: url))
        updateToolbar()
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard Date().timeIntervalSince(lastTerminate) > 5 else { return }
        lastTerminate = Date()
        webView.reload()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled, let window else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }
}

final class Divider: NSView {
    var onDrag: ((CGFloat) -> Void)?
    var changesHeight = false
    private var lastPosition: CGFloat = 0
    private func position(_ event: NSEvent) -> CGFloat {
        changesHeight ? -event.locationInWindow.y : event.locationInWindow.x
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: changesHeight ? .resizeUpDown : .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) { lastPosition = position(event) }
    override func mouseDragged(with event: NSEvent) {
        let current = position(event)
        onDrag?(current - lastPosition)
        lastPosition = current
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        bounds.fill()
    }
}

final class Workspace: FlippedView {
    let scroll = NSScrollView()
    let board = FlippedView()
    var panes = [Pane]()
    var dividers = [Divider]()
    private var root: LayoutNode?
    private var leaves = [ObjectIdentifier: LayoutNode]()
    private var customLayout = false
    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.documentView = board
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }
    private let dropOutline: NSView = {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.borderWidth = 3
        view.layer?.borderColor = NSColor.controlAccentColor.cgColor
        return view
    }()
    private func reorder(_ source: Pane, event: NSEvent, finished: Bool) {
        dropOutline.removeFromSuperview()
        if !finished { _ = board.autoscroll(with: event) }
        let point = board.convert(event.locationInWindow, from: nil)
        guard board.visibleRect.contains(point),
              let origin = leaves[ObjectIdentifier(source)],
              let targetPane = panes.first(where: { $0.frame.contains(point) }), targetPane !== source,
              let target = leaves[ObjectIdentifier(targetPane)] else {
            if finished { source.updateToolbar() }
            return
        }
        let rect = target.frame
        let x = (point.x - rect.minX) / rect.width, y = (point.y - rect.minY) / rect.height
        let horizontal = min(x, 1-x) <= min(y, 1-y)
        let axis: SplitAxis = horizontal ? .horizontal : .vertical
        let before = horizontal ? x < 0.5 : y < 0.5
        if finished {
            detach(origin)
            insert(origin, beside: target, axis: axis, before: before)
            customLayout = true
            rebuildDividers()
            source.focusContent()
            source.updateToolbar()
            targetPane.updateToolbar()
        } else {
            let edge: CGRectEdge = horizontal ? (before ? .minXEdge : .maxXEdge) : (before ? .minYEdge : .maxYEdge)
            dropOutline.frame = rect.divided(atDistance: axis.length(rect.size)/2, from: edge).slice
            dropOutline.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.15).cgColor
            board.addSubview(dropOutline)
        }
    }

    private func replace(_ old: LayoutNode, with new: LayoutNode) {
        new.weight = old.weight
        if let parent = old.parent {
            parent.replace(old, with: new)
        } else { root = new; new.parent = nil }
    }

    private func detach(_ node: LayoutNode) {
        guard let parent = node.parent else { root = nil; return }
        parent.remove(node)
        if parent.children.count == 1, let only = parent.children.first {
            parent.remove(only)
            replace(parent, with: only)
        }
    }

    private func insert(_ node: LayoutNode, beside target: LayoutNode, axis: SplitAxis, before: Bool) {
        if let parent = target.parent, parent.axis == axis,
           let i = parent.children.firstIndex(where: { $0 === target }) {
            parent.insert(node, at: before ? i : i+1)
        } else {
            let group = LayoutNode(axis: axis)
            replace(target, with: group)
            group.insert(target, at: 0)
            group.insert(node, at: before ? 0 : 1)
        }
    }

    private var focused: Pane? {
        if let responder = window?.firstResponder as? NSView,
           let pane = panes.first(where: { responder.isDescendant(of: $0) || $0.address?.currentEditor() === responder }) { return pane }
        return panes.last
    }
    func moveFocus(arrow: UInt16) {
        guard let current = focused else { return }
        let origin = current.frame
        let horizontal = arrow == 123 || arrow == 124
        let forward = arrow == 124 || arrow == 125
        func edges(_ rect: CGRect) -> (near: CGFloat, far: CGFloat, low: CGFloat, high: CGFloat) {
            horizontal ? (rect.minX, rect.maxX, rect.minY, rect.maxY)
                       : (rect.minY, rect.maxY, rect.minX, rect.maxX)
        }
        let from = edges(origin)
        var score: (CGFloat, CGFloat, CGFloat)?
        var target: Pane?
        for pane in panes where pane !== current {
            let to = edges(pane.frame)
            let gap = forward ? to.near - from.far : from.near - to.far
            let overlap = min(from.high, to.high) - max(from.low, to.low)
            guard gap >= -0.5, overlap > 0.5 else { continue }
            let offset = abs((from.low + from.high) - (to.low + to.high))
            let rank = (gap, -overlap, offset)
            if let best = score, best <= rank { continue }
            score = rank
            target = pane
        }
        if let target {
            target.scrollToVisible(target.bounds)
            target.focusContent()
        }
    }
    func split(_ axis: SplitAxis) {
        add(focused?.kind ?? .terminal, axis: axis)
    }

    @objc func splitEven() {
        guard let pane = focused, let group = leaves[ObjectIdentifier(pane)]?.parent else { return }
        group.equalizeChildren()
        group.arrange(in: group.frame)
    }
    func add(_ kind: PaneKind, axis: SplitAxis? = nil) {
        let anchor = focused.flatMap { leaves[ObjectIdentifier($0)] }
        let node = makeLeaf(kind)
        guard let pane = node.pane else { return }
        if let anchor, customLayout || axis != nil {
            customLayout = true
            insert(node, beside: anchor, axis: axis ?? anchor.parent?.axis ?? .horizontal, before: false)
        } else { appendDefault(node) }
        rebuildDividers()
        pane.scrollToVisible(pane.bounds)
        pane.start(directory: kind == .finder ? anchor?.pane?.currentDirectory : nil)
    }
    private func makeLeaf(_ kind: PaneKind) -> LayoutNode {
        let pane = Pane(kind)
        panes.append(pane)
        board.addSubview(pane)
        pane.toolbar.onDrag = { [weak self, weak pane] event, finished in
            guard let pane else { return }
            self?.reorder(pane, event: event, finished: finished)
        }
        let node = LayoutNode(pane)
        leaves[ObjectIdentifier(pane)] = node
        pane.onClose = { [weak self, weak pane] in
            guard let self, let pane else { return }
            pane.stop()
            pane.removeFromSuperview()
            self.panes.removeAll { $0 === pane }
            if let leaf = self.leaves.removeValue(forKey: ObjectIdentifier(pane)) { self.detach(leaf) }
            self.customLayout = !self.panes.isEmpty
            self.rebuildDividers()
            self.panes.last?.focusContent()
        }
        return node
    }

    private struct SavedWorkspace: Codable {
        let root: SavedNode?
        let customLayout: Bool
    }
    private indirect enum SavedNode: Codable {
        case pane(browser: Bool, finder: Bool?, agent: Bool?, agentId: String?, directory: String?, url: URL?, zoom: Int, active: Bool)
        case group(axis: SplitAxis, weights: [CGFloat], children: [SavedNode])
    }
    private let sessionKey = "WorkspaceSession.v1"

    func encodeState() -> Data? {
        let active = focused
        func capture(_ node: LayoutNode) -> SavedNode {
            if let pane = node.pane {
                return .pane(browser: pane.kind == .browser, finder: pane.kind == .finder ? true : nil, agent: pane.kind == .agent ? true : nil, agentId: pane.agent?.agentId, directory: pane.kind == .browser ? nil : pane.currentDirectory,
                             url: pane.lastAddress, zoom: pane.zoomLevel, active: pane === active)
            }
            return .group(axis: node.axis, weights: node.children.map(\.weight), children: node.children.map(capture))
        }
        return try? JSONEncoder().encode(SavedWorkspace(root: root.map(capture), customLayout: customLayout))
    }

    func saveSession() {
        if let data = encodeState() { UserDefaults.standard.set(data, forKey: sessionKey) }
    }

    func restore(from data: Data) -> Bool {
        guard let state = try? JSONDecoder().decode(SavedWorkspace.self, from: data) else { return false }
        var launches: [() -> Void] = []
        var active: Pane?
        func build(_ saved: SavedNode) -> LayoutNode {
            switch saved {
            case let .pane(browser, finder, agentFlag, savedAgent, directory, url, zoom, selected):
                let node = makeLeaf(agentFlag == true ? .agent : (finder == true ? .finder : (browser ? .browser : .terminal)))
                if let pane = node.pane {
                    if selected { active = pane }
                    launches.append {
                        pane.start(directory: directory, address: url, agentId: savedAgent)
                        pane.zoom(by: zoom)
                    }
                }
                return node
            case let .group(axis, weights, children):
                let group = LayoutNode(axis: axis)
                for child in children { group.insert(build(child), at: group.children.count) }
                for (child, weight) in zip(group.children, weights) where weight.isFinite && weight > 0 {
                    child.weight = weight
                }
                return group
            }
        }
        customLayout = state.customLayout
        root = state.root.map(build)
        rebuildDividers()
        launches.forEach { $0() }
        if let pane = active ?? panes.last {
            pane.scrollToVisible(pane.bounds)
            pane.focusContent()
        }
        return true
    }

    func restoreSession() -> Bool {
        guard let data = UserDefaults.standard.data(forKey: sessionKey) else { return false }
        return restore(from: data)
    }
    private func appendDefault(_ node: LayoutNode) {
        guard let root, panes.count > 1,
              let previous = leaves[ObjectIdentifier(panes[panes.count - 2])] else {
            root = node
            return
        }
        if panes.count % 3 == 1 {
            if root.axis == .vertical {
                root.insert(node, at: root.children.count)
            } else {
                let rows = LayoutNode(axis: .vertical)
                rows.insert(root, at: 0)
                rows.insert(node, at: 1)
                self.root = rows
            }
        } else if let row = previous.parent, row.axis == .horizontal {
            row.insert(node, at: row.children.count)
        } else {
            insert(node, beside: previous, axis: .horizontal, before: false)
        }
    }
    private func rebuildDividers() {
        dividers.forEach { $0.removeFromSuperview() }
        dividers.removeAll()
        func install(_ group: LayoutNode) {
            group.bars.removeAll()
            for i in group.children.indices.dropLast() {
                let bar = Divider()
                bar.changesHeight = group.axis == .vertical
                bar.onDrag = { [weak group] delta in
                    guard let group else { return }
                    group.resize(after: i, by: delta)
                    group.arrange(in: group.frame)
                }
                board.addSubview(bar)
                dividers.append(bar)
                group.bars.append(bar)
            }
            group.children.forEach(install)
        }
        if let root { install(root) }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }
    override func layout() {
        super.layout()
        scroll.frame = bounds
        let viewport = scroll.contentSize
        let minimum = root?.minimum ?? .zero
        board.setFrameSize(NSSize(width: max(viewport.width, minimum.width), height: max(viewport.height, minimum.height)))
        root?.arrange(in: board.bounds)
    }
}

final class WorkspaceWindow: NSWindow {
    private func handlePanelArrow(_ event: NSEvent) -> Bool {
        if event.type == .keyDown,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .control,
           (123...126).contains(event.keyCode), let workspace = contentView as? Workspace {
            workspace.moveFocus(arrow: event.keyCode)
            return true
        }
        return false
    }
    override func sendEvent(_ event: NSEvent) {
        if !handlePanelArrow(event) { super.sendEvent(event) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handlePanelArrow(event) { return true }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers.subtracting(.shift) == .command,
              let workspace = contentView as? Workspace,
              let focus = firstResponder as? NSView,
              let pane = workspace.panes.first(where: {
                  focus.isDescendant(of: $0) || $0.address?.currentEditor() === focus
              }) else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers {
        case "w" where modifiers == .command: pane.closePane()
        case "r" where modifiers == .command && (pane.browser != nil || pane.agent != nil): pane.reload()
        case "=", "+": pane.zoom(by: 1)
        case "-": pane.zoom(by: -1)
        case "0": pane.zoom(by: 0)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var windows: [WorkspaceWindow] = []
    private var cascadePoint: NSPoint = .zero
    private let sessionsKey = "WorkspaceSessions.v2"
    private var savedOnLastClose = false
    private var activeWorkspace: Workspace? {
        (NSApp.keyWindow ?? NSApp.mainWindow ?? windows.first)?.contentView as? Workspace
    }
    @objc func splitRight() { activeWorkspace?.split(.horizontal) }
    @objc func splitBelow() { activeWorkspace?.split(.vertical) }
    @objc func splitEven() { activeWorkspace?.splitEven() }
    @objc func addTerminal() { activeWorkspace?.add(.terminal) }
    @objc func addFinder() { activeWorkspace?.add(.finder) }
    @objc func addBrowser() { activeWorkspace?.add(.browser) }
    @objc func addAgent() { activeWorkspace?.add(.agent) }
    @objc func newWindow() { _ = openWindow() }

    @discardableResult
    private func openWindow(stateData: Data? = nil, frameString: String? = nil) -> WorkspaceWindow {
        let workspace = Workspace(frame: .zero)
        let win = WorkspaceWindow(contentRect: NSRect(x: 0,y: 0,width: 1180,height: 620), styleMask: [.titled,.closable,.miniaturizable,.resizable], backing: .buffered, defer: false)
        win.title = "VSLite"
        win.minSize = NSSize(width: 350,height: 240)
        win.contentView = workspace
        win.delegate = self
        win.isReleasedWhenClosed = false
        let picker = NSPopUpButton(frame: NSRect(x: 0,y: 0,width: 110,height: 26), pullsDown: true)
        picker.addItems(withTitles: ["＋ Panel", "Terminal", "Browser", "Finder", "Agent"])
        picker.item(at: 1)?.target = self
        picker.item(at: 1)?.action = #selector(addTerminal)
        picker.item(at: 2)?.target = self
        picker.item(at: 2)?.action = #selector(addBrowser)
        picker.item(at: 3)?.target = self
        picker.item(at: 3)?.action = #selector(addFinder)
        picker.item(at: 4)?.target = self
        picker.item(at: 4)?.action = #selector(addAgent)
        picker.menu?.addItem(.separator())
        picker.menu?.addItem(withTitle: "Split Right", action: #selector(splitRight), keyEquivalent: "").target = self
        picker.menu?.addItem(withTitle: "Split Below", action: #selector(splitBelow), keyEquivalent: "").target = self
        picker.menu?.addItem(.separator())
        picker.menu?.addItem(withTitle: "New Window", action: #selector(newWindow), keyEquivalent: "").target = self
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = picker
        accessory.layoutAttribute = .right
        win.addTitlebarAccessoryViewController(accessory)
        if let frameString, !frameString.isEmpty {
            win.setFrame(from: frameString)
        } else if windows.isEmpty {
            win.center()
            cascadePoint = win.cascadeTopLeft(from: .zero)
        } else {
            cascadePoint = win.cascadeTopLeft(from: cascadePoint)
        }
        windows.append(win)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let stateData, workspace.restore(from: stateData) { } else { workspace.add(.terminal) }
        return win
    }

    private func saveAllSessions() {
        let items: [[String: Any]] = windows.compactMap { win in
            guard let ws = win.contentView as? Workspace, let data = ws.encodeState() else { return nil }
            return ["state": data, "frame": win.frameDescriptor]
        }
        UserDefaults.standard.set(items, forKey: sessionsKey)
        if let first = items.first?["state"] as? Data {
            UserDefaults.standard.set(first, forKey: "WorkspaceSession.v1")
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        func submenu(_ name: String) -> NSMenu {
            let item = NSMenuItem()
            menu.addItem(item)
            let sub = NSMenu(title: name)
            item.submenu = sub
            return sub
        }
        submenu("VSLite").addItem(withTitle: "Quit VSLite", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let panel = submenu("Panel")
        for (name, action, key) in [("New Terminal", #selector(addTerminal), "t"), ("New Browser", #selector(addBrowser), "b")] {
            panel.addItem(withTitle: name, action: action, keyEquivalent: key).target = self
        }
        panel.addItem(withTitle: "Split Right", action: #selector(splitRight), keyEquivalent: "").target = self
        panel.addItem(withTitle: "Split Below", action: #selector(splitBelow), keyEquivalent: "").target = self
        panel.addItem(withTitle: "New Agent", action: #selector(addAgent), keyEquivalent: "n").target = self
        let finderItem = panel.addItem(withTitle: "New Finder", action: #selector(addFinder), keyEquivalent: "f")
        finderItem.keyEquivalentModifierMask = [.command, .shift]
        finderItem.target = self
        let edit = submenu("Edit")
        for (name, action, key) in [("Undo","undo:","z"),("Cut","cut:","x"),("Copy","copy:","c"),("Paste","paste:","v"),("Select All","selectAll:","a")] {
            edit.addItem(withTitle: name, action: Selector(action), keyEquivalent: key)
        }
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        let windowMenu = submenu("Window")
        let newWinItem = windowMenu.addItem(withTitle: "New Window", action: #selector(newWindow), keyEquivalent: "n")
        newWinItem.keyEquivalentModifierMask = [.command, .shift]
        newWinItem.target = self
        windowMenu.addItem(withTitle: "Split Even", action: #selector(splitEven), keyEquivalent: "e").target = self
        NSApp.mainMenu = menu
        NSApp.windowsMenu = windowMenu
        if let saved = UserDefaults.standard.array(forKey: sessionsKey) as? [[String: Any]], !saved.isEmpty {
            for entry in saved {
                _ = openWindow(stateData: entry["state"] as? Data, frameString: entry["frame"] as? String)
            }
        } else if let legacy = UserDefaults.standard.data(forKey: "WorkspaceSession.v1") {
            _ = openWindow(stateData: legacy)
        } else {
            _ = openWindow()
        }
    }
    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? WorkspaceWindow else { return }
        if windows.count == 1 {
            saveAllSessions()
            savedOnLastClose = true
        }
        (win.contentView as? Workspace)?.panes.forEach { $0.stop() }
        windows.removeAll { $0 === win }
        if !savedOnLastClose { saveAllSessions() }
    }
    func applicationWillTerminate(_ notification: Notification) {
        if !savedOnLastClose && !windows.isEmpty { saveAllSessions() }
        windows.forEach { ($0.contentView as? Workspace)?.panes.forEach { $0.stop() } }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let application = NSApplication.shared
let delegate = App()
application.setActivationPolicy(.regular)
application.delegate = delegate
application.run()
