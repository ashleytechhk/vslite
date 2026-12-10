import AppKit
import WebKit

// MARK: - helpers

private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: AgentPanel?
    init(_ target: AgentPanel) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.handleScript(message.body)
    }
}

private final class ChatInputTextView: NSTextView {
    var onSend: (() -> Void)?
    var onFiles: (([URL]) -> Void)?

    override func insertNewline(_ sender: Any?) {
        if NSEvent.modifierFlags.contains(.shift) { super.insertNewline(sender) } else { onSend?() }
    }

    private static let jpegType = NSPasteboard.PasteboardType("public.jpeg")
    private static let heicType = NSPasteboard.PasteboardType("public.heic")
    private static let webpType = NSPasteboard.PasteboardType("org.webmproject.webp")
    private static let gifType = NSPasteboard.PasteboardType("com.compuserve.gif")
    private static let mediaTypes: [NSPasteboard.PasteboardType] = [.fileURL, .png, jpegType, .tiff, heicType, webpType, gifType]

    private func hasPasteableMedia(_ pb: NSPasteboard) -> Bool {
        pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            || pb.availableType(from: Self.mediaTypes) != nil
            || pb.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        super.readablePasteboardTypes + Self.mediaTypes
    }

    // A plain-text NSTextView disables Paste when the clipboard has no text. Image-only clipboards
    // (e.g. Shottr) must still enable it.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) || item.action == #selector(pasteAsPlainText(_:)),
           hasPasteableMedia(NSPasteboard.general) { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func keyDown(with event: NSEvent) {
        let m = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if m == .control, event.keyCode == 9 || event.charactersIgnoringModifiers?.lowercased() == "v" {
            paste(nil); return
        }
        super.keyDown(with: event)
    }

    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }

    private static func png(from data: Data) -> Data? {
        NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
    }

    static func extractMedia(from pb: NSPasteboard) -> [URL]? {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return urls
        }
        var ext = "png"
        var bytes: Data?
        if let d = pb.data(forType: .png) { bytes = d }
        else if let d = pb.data(forType: jpegType) { bytes = d; ext = "jpg" }
        else if let d = pb.data(forType: gifType) { bytes = d; ext = "gif" }
        else if let d = pb.data(forType: webpType) { bytes = d; ext = "webp" }
        else if let d = pb.data(forType: heicType) { bytes = png(from: d) ?? d; if bytes == d { ext = "heic" } }
        else if let d = pb.data(forType: .tiff) { bytes = png(from: d) }
        if bytes == nil, let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation { bytes = png(from: tiff) }
        guard let data = bytes else { return nil }
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vslite-paste", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("paste-\(UUID().uuidString.prefix(8)).\(ext)")
        guard (try? data.write(to: file)) != nil else { return nil }
        return [file]
    }

    override func paste(_ sender: Any?) {
        if let files = Self.extractMedia(from: NSPasteboard.general) { onFiles?(files); return }
        super.paste(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            onFiles?(urls); return true
        }
        return super.performDragOperation(sender)
    }
}

// MARK: - panel

final class AgentPanel: FlippedView, WKNavigationDelegate, NSTextViewDelegate {
    static let bridge = "http://127.0.0.1:8820"
    private static let defaults: [(String, String)] = [
        ("e0", "Java Chan"), ("e1", "Sheh"), ("e2", "Ivy"), ("e3", "Fiona"), ("e4", "Karoline"),
        ("c0", "Codex Java"), ("g4", "Grok Karoline")
    ]

    private(set) var agentId: String
    private let header = FlippedView()
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private static var avatarCache: [String: NSImage] = [:]
    private static let avatarNames = ["java", "sheh", "ivy", "fiona", "karoline"]

    private static func avatarImage(for id: String) -> NSImage? {
        guard let d = id.last, let n = d.wholeNumberValue, avatarNames.indices.contains(n) else { return nil }
        let name = avatarNames[n]
        if let c = avatarCache[name] { return c }
        var img: NSImage?
        if let r = Bundle.main.resourceURL?.appendingPathComponent("avatars/\(name).jpeg") { img = NSImage(contentsOf: r) }
        if img == nil { img = NSImage(contentsOf: URL(fileURLWithPath: "/Users/shumkwan/Desktop/agent_img/\(name).jpeg")) }
        if let img { avatarCache[name] = img }
        return img
    }

    private static func circularThumb(_ img: NSImage, size: CGFloat) -> NSImage {
        let out = NSImage(size: NSSize(width: size, height: size))
        out.lockFocus()
        let rect = NSRect(x: 0, y: 0, width: size, height: size)
        NSBezierPath(ovalIn: rect).addClip()
        img.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        out.unlockFocus()
        return out
    }

    private let statusLabel = NSTextField(labelWithString: "⚪️ …")
    private var statusDot = "⚪️"
    private var statusText = "…"
    private var statusCompact = false
    private lazy var thinkButton: NSButton = {
        let b = icon("brain", "Show / hide thinking", self, #selector(toggleThinking))
        b.setButtonType(.pushOnPushOff)
        b.state = .on
        return b
    }()
    private lazy var reloadButton = icon("arrow.clockwise", "Reload (⌘R)", self, #selector(reconnect))
    private let modelEffortPopup = NSPopUpButton(frame: .zero, pullsDown: true)
    private lazy var quotaButton: NSButton = {
        let b = NSButton(title: "", target: self, action: #selector(refreshQuota))
        b.isBordered = false
        b.font = .systemFont(ofSize: 11, weight: .medium)
        b.lineBreakMode = .byTruncatingTail
        b.toolTip = "Click to refresh /usage"
        return b
    }()
    private var currentAgent: [String: Any] = [:]
    private var catalog: [String: Any] = [:]
    private var web: WKWebView!
    private let composer = FlippedView()
    private let inputScroll = NSScrollView()
    private let input = ChatInputTextView()
    private lazy var attachButton = icon("paperclip", "Attach image / video / file", self, #selector(pickFiles))
    private lazy var sendButton = icon("paperplane.fill", "Send (Enter)", self, #selector(sendTapped))
    private let chips = NSStackView()
    private var pending: [URL] = []

    private var socket: URLSessionWebSocketTask?
    private var pingTimer: Timer?
    private var stopped = false
    private var pageReady = false
    private var queuedScripts: [String] = []
    private var lastTerminate = Date.distantPast
    private var generation = 0
    private var scale: CGFloat = 1

    init(agentId: String = "e1") {
        self.agentId = agentId
        super.init(frame: .zero)
        buildHeader()
        buildWeb()
        buildComposer()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: build
    private func buildHeader() {
        wantsLayer = true
        header.wantsLayer = true
        header.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        popup.controlSize = .small
        popup.font = .systemFont(ofSize: 11)
        popup.target = self
        popup.action = #selector(agentChanged)
        (popup.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        modelEffortPopup.controlSize = .small
        modelEffortPopup.font = .systemFont(ofSize: 11)
        modelEffortPopup.autoenablesItems = false
        modelEffortPopup.menu?.autoenablesItems = false
        modelEffortPopup.toolTip = "Model, effort & actions"
        (modelEffortPopup.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
        modelEffortPopup.addItem(withTitle: "—")
        setQuotaTitle("5h -- · 7d --", color: .secondaryLabelColor)
        for v in [popup, statusLabel, modelEffortPopup, quotaButton, thinkButton, reloadButton] { header.addSubview(v) }
        addSubview(header)
        populatePopup(agents: nil)
    }

    private func buildWeb() {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(WeakScriptHandler(self), name: "vslite")
        web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        addSubview(web)
    }

    private func buildComposer() {
        composer.wantsLayer = true
        composer.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        input.onSend = { [weak self] in self?.sendTapped() }
        input.onFiles = { [weak self] urls in self?.attach(urls) }
        input.delegate = self
        input.isRichText = false
        input.allowsUndo = true
        input.font = .systemFont(ofSize: 13)
        input.drawsBackground = false
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.textContainerInset = NSSize(width: 4, height: 5)
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.textContainer?.widthTracksTextView = true
        input.registerForDraggedTypes([.fileURL])
        inputScroll.documentView = input
        inputScroll.hasVerticalScroller = true
        inputScroll.autohidesScrollers = true
        inputScroll.drawsBackground = false
        inputScroll.wantsLayer = true
        inputScroll.layer?.cornerRadius = 8
        inputScroll.layer?.borderWidth = 1
        inputScroll.layer?.borderColor = NSColor.separatorColor.cgColor
        chips.orientation = .horizontal
        chips.spacing = 6
        chips.alignment = .centerY
        for v in [chips, inputScroll, attachButton, sendButton] { composer.addSubview(v) }
        addSubview(composer)
    }

    // MARK: layout
    private func inputContentHeight() -> CGFloat {
        guard let lm = input.layoutManager, let tc = input.textContainer else { return 22 }
        lm.ensureLayout(for: tc)
        return lm.usedRect(for: tc).height + 10
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let headerH: CGFloat = 44
        header.frame = NSRect(x: 0, y: 0, width: w, height: headerH)
        reloadButton.frame = NSRect(x: w - 32, y: 9, width: 26, height: 26)
        thinkButton.frame = NSRect(x: w - 60, y: 9, width: 26, height: 26)

        let gap: CGFloat = 6
        let contentAvail = max(0, (w - 66) - 8 - gap * 3)
        let quotaDesired = min(116, max(76, ceil(quotaButton.attributedTitle.size().width) + 4))
        let popupW: CGFloat
        let statusW: CGFloat
        let modelW: CGFloat
        let quotaW: CGFloat

        if contentAvail >= 360 {
            popupW = min(170, max(100, contentAvail * 0.30))
            quotaW = quotaDesired
            let rem = contentAvail - popupW - quotaW
            statusW = min(120, max(54, rem * 0.35))
            modelW = max(60, rem - statusW)
        } else if contentAvail >= 220 {
            popupW = min(130, max(76, contentAvail * 0.30))
            quotaW = min(quotaDesired, max(66, contentAvail * 0.28))
            let rem = max(0, contentAvail - popupW - quotaW)
            statusW = rem >= 140 ? 54 : 20
            modelW = max(44, rem - statusW)
        } else {
            statusW = min(20, contentAvail)
            quotaW = max(0, min(quotaDesired, contentAvail * 0.30))
            popupW = max(0, (contentAvail - statusW - quotaW) * 0.50)
            modelW = max(0, contentAvail - statusW - quotaW - popupW)
        }

        let compact = statusW <= 28
        if compact != statusCompact {
            statusCompact = compact
            updateStatusDisplay()
        }

        var x: CGFloat = 8
        popup.frame = NSRect(x: x, y: 9, width: popupW, height: 26)
        x += popupW + gap
        statusLabel.frame = NSRect(x: x, y: 14, width: statusW, height: 16)
        x += statusW + gap
        modelEffortPopup.frame = NSRect(x: x, y: 9, width: modelW, height: 26)
        x += modelW + gap
        quotaButton.frame = NSRect(x: x, y: 9, width: quotaW, height: 26)

        let chipsH: CGFloat = pending.isEmpty ? 0 : (pending.contains(where: { Self.isImageURL($0) }) ? 64 : 30)
        let textH = min(max(inputContentHeight(), 24), 110)
        let composerH = textH + 18 + chipsH
        composer.frame = NSRect(x: 0, y: h - composerH, width: w, height: composerH)
        chips.frame = NSRect(x: 8, y: 4, width: max(0, w - 16), height: chipsH > 0 ? chipsH - 4 : 0)
        inputScroll.frame = NSRect(x: 40, y: chipsH + 8, width: max(0, w - 40 - 44), height: textH + 2)
        attachButton.frame = NSRect(x: 8, y: chipsH + 8 + (textH + 2 - 26) / 2, width: 28, height: 26)
        sendButton.frame = NSRect(x: w - 38, y: chipsH + 8 + (textH + 2 - 26) / 2, width: 28, height: 26)
        web.frame = NSRect(x: 0, y: headerH, width: w, height: max(0, h - headerH - composerH))
    }

    func textDidChange(_ notification: Notification) { needsLayout = true }

    // MARK: lifecycle
    func start(agentId requested: String?) {
        if let requested, !requested.isEmpty { agentId = requested }
        selectCurrent()
        loadShell()
        connect()
        fetchAgents()
        fetchCatalog()
    }

    func stop() {
        stopped = true
        pingTimer?.invalidate(); pingTimer = nil
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        web.configuration.userContentController.removeScriptMessageHandler(forName: "vslite")
        web.navigationDelegate = nil
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
    }

    func focus() { window?.makeFirstResponder(input) }

    func zoom(_ factor: CGFloat) {
        scale = factor
        web.pageZoom = factor
        input.font = .systemFont(ofSize: 13 * factor)
        needsLayout = true
    }

    private func loadShell() {
        pageReady = false
        web.loadHTMLString(AgentPanel.shellHTML, baseURL: URL(string: AgentPanel.bridge + "/"))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageReady = true
        let pending = queuedScripts
        queuedScripts.removeAll()
        pending.forEach { webView.evaluateJavaScript($0) }
        web.pageZoom = scale
        hydrate()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard Date().timeIntervalSince(lastTerminate) > 5 else { return }
        lastTerminate = Date()
        loadShell()
    }

    private func hydrate() {
        request("/api/agents/\(agentId)/messages?limit=200") { [weak self] json in
            guard let self, let dict = json as? [String: Any] else { return }
            if let a = dict["agent"] as? [String: Any] { self.applyAgent(a) }
            guard let data = try? JSONSerialization.data(withJSONObject: ["event": "snapshot", "agent": dict["agent"] ?? [:], "messages": dict["messages"] ?? []]),
                  let text = String(data: data, encoding: .utf8) else { return }
            self.deliver(text)
        }
    }

    private func js(_ script: String) {
        if pageReady { web.evaluateJavaScript(script) } else { queuedScripts.append(script) }
    }

    private func deliver(_ raw: String) {
        let safe = raw.replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        js("window.vsEvent(\(safe))")
    }

    // MARK: network
    private func request(_ path: String, method: String = "GET", body: [String: Any]? = nil, completion: @escaping (Any?) -> Void) {
        guard let url = URL(string: AgentPanel.bridge + path) else { return }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = method
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        URLSession.shared.dataTask(with: req) { data, _, _ in
            let obj = data.flatMap { try? JSONSerialization.jsonObject(with: $0) }
            DispatchQueue.main.async { completion(obj) }
        }.resume()
    }

    private func fetchAgents() {
        request("/api/agents") { [weak self] json in
            guard let self, let dict = json as? [String: Any], let list = dict["agents"] as? [[String: Any]] else { return }
            self.populatePopup(agents: list)
        }
    }

    private func populatePopup(agents: [[String: Any]]?) {
        popup.removeAllItems()
        if let agents {
            for a in agents {
                guard let id = a["id"] as? String, let name = a["name"] as? String else { continue }
                let online = a["online"] as? Bool ?? false
                let family = a["family"] as? String ?? ""
                guard online || id == agentId || AgentPanel.defaults.contains(where: { $0.0 == id }) else { continue }
                let item = NSMenuItem(title: "\(online ? "●" : "○") \(name) (\(id) · \(family))", action: nil, keyEquivalent: "")
                item.representedObject = id
                if let im = AgentPanel.avatarImage(for: id) { item.image = AgentPanel.circularThumb(im, size: 18) }
                popup.menu?.addItem(item)
            }
        } else {
            for (id, name) in AgentPanel.defaults {
                let item = NSMenuItem(title: "\(name) (\(id))", action: nil, keyEquivalent: "")
                item.representedObject = id
                if let im = AgentPanel.avatarImage(for: id) { item.image = AgentPanel.circularThumb(im, size: 18) }
                popup.menu?.addItem(item)
            }
        }
        selectCurrent()
    }

    private func selectCurrent() {
        if let idx = popup.itemArray.firstIndex(where: { ($0.representedObject as? String) == agentId }) {
            popup.selectItem(at: idx)
        }
    }

    private func connect() {
        socket?.cancel(with: .goingAway, reason: nil)
        pingTimer?.invalidate()
        generation += 1
        let mine = generation
        guard let url = URL(string: "ws://127.0.0.1:8820/ws/agents/\(agentId)") else { return }
        let task = URLSession.shared.webSocketTask(with: url)
        socket = task
        task.resume()
        listen(task, mine)
        pingTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self, weak task] _ in
            guard let self, self.generation == mine else { return }
            task?.send(.string("ping")) { _ in }
        }
    }

    private func listen(_ task: URLSessionWebSocketTask, _ mine: Int) {
        task.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self, !self.stopped, self.generation == mine else { return }
                switch result {
                case .success(let message):
                    if case .string(let text) = message { self.handleFrame(text); self.deliver(text) }
                    self.listen(task, mine)
                case .failure:
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        guard let self, !self.stopped, self.generation == mine else { return }
                        self.connect()
                        self.hydrate()
                    }
                }
            }
        }
    }

    // MARK: actions
    @objc private func agentChanged() {
        guard let id = popup.selectedItem?.representedObject as? String else { return }
        switchAgent(id)
    }

    private func switchAgent(_ id: String) {
        guard id != agentId else { selectCurrent(); return }
        agentId = id
        currentAgent = [:]
        js("window.vsEvent({event:'reset'})")
        selectCurrent()
        connect()
        hydrate()
        fetchAgents()
    }

    @objc private func modelEffortItemPicked(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String: String],
              let kind = info["kind"],
              let value = info["value"] else { return }
        switch kind {
        case "model": control(["action": "set_model", "model": value])
        case "effort": control(["action": "set_effort", "effort": value])
        case "slash": control(["action": "slash", "cmd": value])
        default: break
        }
    }

    @objc private func refreshQuota() {
        let id = agentId
        request("/api/agents/\(id)/quota/refresh", method: "POST") { [weak self] json in
            guard let self, self.agentId == id else { return }
            guard let d = json as? [String: Any] else { self.toast("Quota refresh failed: bridge offline?"); return }
            if let a = d["agent"] as? [String: Any] { self.applyAgent(a) }
            if d["ok"] as? Bool != true { self.toast(d["error"] as? String ?? "Quota refresh failed") }
            else if let n = d["note"] as? String { self.toast(n) }
        }
    }

    private func toast(_ text: String) {
        if let data = try? JSONSerialization.data(withJSONObject: [text], options: []), let arr = String(data: data, encoding: .utf8) {
            js("window.vsToast(\(arr)[0])")
        }
    }

    private func control(_ body: [String: Any], on id: String? = nil, done: ((Bool) -> Void)? = nil) {
        let target = id ?? agentId
        request("/api/agents/\(target)/control", method: "POST", body: body) { [weak self] json in
            guard let self else { return }
            let d = json as? [String: Any]
            let ok = d?["ok"] as? Bool == true
            if let a = d?["agent"] as? [String: Any], self.agentId == target { self.applyAgent(a) }
            if !ok {
                self.toast(d?["error"] as? String ?? d?["detail"] as? String ?? "Control failed: bridge offline?")
                self.applyAgent(self.currentAgent)
            }
            done?(ok)
        }
    }

    private func fetchCatalog() {
        request("/api/catalog") { [weak self] json in
            guard let self, let d = json as? [String: Any] else { return }
            self.catalog = d
            self.applyAgent(self.currentAgent)
        }
    }

    private func handleFrame(_ text: String) {
        guard let data = text.data(using: .utf8), let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ev = d["event"] as? String, ev == "snapshot" || ev == "agent_state",
              let a = d["agent"] as? [String: Any] else { return }
        applyAgent(a)
    }

    private func pct(_ v: Any?) -> Int? {
        if let q = v as? [String: Any], let n = q["remaining_pct"] as? NSNumber { return Int(n.doubleValue.rounded()) }
        return nil
    }

    private func setQuotaTitle(_ text: String, color: NSColor) {
        quotaButton.attributedTitle = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: color
            ]
        )
    }

    private func updateStatusDisplay() {
        let full = statusText.isEmpty ? statusDot : "\(statusDot) \(statusText)"
        statusLabel.toolTip = full
        statusLabel.stringValue = statusCompact ? statusDot : full
    }

    private func applyAgent(_ a: [String: Any]) {
        guard !a.isEmpty else { return }
        if let id = a["id"] as? String, id != agentId { return }
        currentAgent = a
        let family = a["family"] as? String ?? ""
        let cat = catalog[family] as? [String: Any] ?? [:]
        let online = a["online"] as? Bool ?? true

        // model + effort + actions
        let model = (a["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let effort = (a["effort"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let titleParts = [model, effort].compactMap { $0 }
        let buttonTitle = titleParts.isEmpty ? "—" : titleParts.joined(separator: " · ")

        modelEffortPopup.removeAllItems()
        modelEffortPopup.addItem(withTitle: buttonTitle)
        modelEffortPopup.autoenablesItems = false
        modelEffortPopup.menu?.autoenablesItems = false

        var models = (cat["models"] as? [String]) ?? []
        if let model, !models.contains(model) { models.insert(model, at: 0) }
        let modelHeader = NSMenuItem(title: "Model", action: nil, keyEquivalent: "")
        modelHeader.isEnabled = false
        modelEffortPopup.menu?.addItem(modelHeader)
        for m in models {
            let item = NSMenuItem(title: m, action: #selector(modelEffortItemPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = ["kind": "model", "value": m]
            item.state = (m == model) ? .on : .off
            item.isEnabled = online
            modelEffortPopup.menu?.addItem(item)
        }

        let switchable = cat["effort_switchable"] as? Bool ?? true
        var efforts = (cat["efforts"] as? [String]) ?? []
        if let m = model, let by = cat["efforts_by_model"] as? [String: [String]],
           let e = by[m.lowercased().replacingOccurrences(of: " ", with: "-")], !e.isEmpty {
            efforts = e
        }
        if let effort, !efforts.contains(effort) { efforts.insert(effort, at: 0) }
        if !efforts.isEmpty || !switchable {
            modelEffortPopup.menu?.addItem(.separator())
            let effortHeader = NSMenuItem(title: switchable ? "Effort" : "Effort (restart required)", action: nil, keyEquivalent: "")
            effortHeader.isEnabled = false
            modelEffortPopup.menu?.addItem(effortHeader)
            for e in efforts {
                let item = NSMenuItem(title: e, action: #selector(modelEffortItemPicked(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = ["kind": "effort", "value": e]
                item.state = (e == effort) ? .on : .off
                item.isEnabled = switchable && online
                modelEffortPopup.menu?.addItem(item)
            }
        }

        let skills = (cat["skills"] as? [[String: Any]]) ?? []
        if !skills.isEmpty {
            modelEffortPopup.menu?.addItem(.separator())
            let actionsItem = NSMenuItem(title: "Actions", action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: "Actions")
            submenu.autoenablesItems = false
            for s in skills {
                guard let label = s["label"] as? String, let cmd = s["cmd"] as? String else { continue }
                let item = NSMenuItem(title: label, action: #selector(modelEffortItemPicked(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = ["kind": "slash", "value": cmd]
                item.isEnabled = online
                submenu.addItem(item)
            }
            actionsItem.submenu = submenu
            actionsItem.isEnabled = online && !submenu.items.isEmpty
            modelEffortPopup.menu?.addItem(actionsItem)
        }
        modelEffortPopup.isEnabled = online
        modelEffortPopup.toolTip = switchable ? "Model, effort & actions" : "Model, effort (restart required) & actions"

        // quota
        let q5 = pct(a["quota_5h"]), q7 = pct(a["quota_7d"])
        let quotaText = "5h \(q5.map { "\($0)%" } ?? "--") · 7d \(q7.map { "\($0)%" } ?? "--")"
        let quotaColor: NSColor
        if q5 == nil && q7 == nil {
            quotaColor = .secondaryLabelColor
        } else {
            let low = min(q5 ?? 100, q7 ?? 100)
            quotaColor = low > 50 ? .systemGreen : (low >= 20 ? .systemOrange : .systemRed)
        }
        setQuotaTitle(quotaText, color: quotaColor)
        var tip: [String] = []
        if let c = a["context_pct"] as? NSNumber { tip.append("Context: \(Int(c.doubleValue.rounded()))%") }
        if let n = a["quota_note"] as? String, !n.isEmpty { tip.append(n) }
        if let t = a["quota_updated_at"] as? NSNumber, t.doubleValue > 0 {
            let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
            tip.append("Updated: " + f.string(from: Date(timeIntervalSince1970: t.doubleValue)))
        } else if let t = a["quota_updated_at"] as? String, !t.isEmpty { tip.append("Updated: " + t) }
        tip.append("Click to refresh /usage")
        quotaButton.toolTip = tip.joined(separator: "\n")
        needsLayout = true
    }

    @objc private func toggleThinking() { js("window.vsSetThinking(\(thinkButton.state == .on))") }
    @objc func reconnect() { connect(); fetchAgents(); loadShell() }

    @objc private func pickFiles() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.attach(panel.urls) }
            self?.focus()
        }
    }

    private func attach(_ urls: [URL]) {
        for url in urls where url.isFileURL && !pending.contains(url) { pending.append(url) }
        refreshChips()
        focus()
    }

    private static func isImageURL(_ url: URL) -> Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"].contains(url.pathExtension.lowercased())
    }

    private func refreshChips() {
        chips.arrangedSubviews.forEach { chips.removeArrangedSubview($0); $0.removeFromSuperview() }
        chips.distribution = .gravityAreas
        chips.alignment = .centerY
        for (i, url) in pending.enumerated() {
            if Self.isImageURL(url) {
                let card = NSView()
                card.translatesAutoresizingMaskIntoConstraints = false
                card.wantsLayer = true
                card.layer?.cornerRadius = 8
                card.layer?.masksToBounds = true
                card.layer?.borderWidth = 1
                card.layer?.borderColor = NSColor.separatorColor.cgColor
                card.widthAnchor.constraint(equalToConstant: 56).isActive = true
                card.heightAnchor.constraint(equalToConstant: 56).isActive = true
                let iv = NSImageView(frame: NSRect(x: 0, y: 0, width: 56, height: 56))
                iv.image = NSImage(contentsOf: url)
                iv.imageScaling = .scaleProportionallyUpOrDown
                iv.autoresizingMask = [.width, .height]
                card.addSubview(iv)
                let x = NSButton(title: "✕", target: self, action: #selector(removeChip(_:)))
                x.isBordered = false
                x.wantsLayer = true
                x.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
                x.layer?.cornerRadius = 9
                x.attributedTitle = NSAttributedString(string: "✕", attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 9, weight: .bold)])
                x.tag = i
                x.toolTip = url.lastPathComponent
                x.frame = NSRect(x: 56 - 20, y: 2, width: 18, height: 18)
                card.addSubview(x)
                chips.addArrangedSubview(card)
            } else {
                let b = NSButton(title: "📎 \(url.lastPathComponent)  ✕", target: self, action: #selector(removeChip(_:)))
                b.bezelStyle = .inline
                b.tag = i
                chips.addArrangedSubview(b)
            }
        }
        needsLayout = true
    }

    @objc private func removeChip(_ sender: NSButton) {
        guard pending.indices.contains(sender.tag) else { return }
        pending.remove(at: sender.tag)
        refreshChips()
    }

    @objc private func sendTapped() {
        if input.hasMarkedText() { return }
        let text = input.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !pending.isEmpty else { return }
        let files = pending
        let body: [String: Any] = ["text": text, "attachments": files.map { ["local_path": $0.path] }]
        sendButton.isEnabled = false
        request("/api/agents/\(agentId)/send", method: "POST", body: body) { [weak self] json in
            guard let self else { return }
            self.sendButton.isEnabled = true
            guard let dict = json as? [String: Any], dict["ok"] as? Bool == true else {
                self.js("window.vsToast('Send failed: bridge offline?')")
                return
            }
            self.input.string = ""
            self.pending.removeAll()
            self.refreshChips()
            for key in ["user_message", "assistant_message"] {
                if let m = dict[key],
                   let data = try? JSONSerialization.data(withJSONObject: ["event": "message_upsert", "message": m]),
                   let s = String(data: data, encoding: .utf8) { self.deliver(s) }
            }
        }
        _ = files
    }

    // MARK: JS → Swift
    func handleScript(_ body: Any) {
        guard let d = body as? [String: Any], let type = d["type"] as? String else { return }
        switch type {
        case "openExternal":
            if let s = d["url"] as? String, let url = URL(string: s), ["http", "https", "file"].contains(url.scheme ?? "") {
                NSWorkspace.shared.open(url)
            }
        case "openFile":
            if let p = d["path"] as? String { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
        case "copy":
            if let t = d["text"] as? String {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(t, forType: .string)
            }
        case "state":
            let state = d["state"] as? String ?? "idle"
            let text = d["text"] as? String ?? ""
            statusDot = ["idle": "🟢", "thinking": "🟡", "working": "🔵", "offline": "🔴"][state] ?? "⚪️"
            statusText = text
            updateStatusDisplay()
        default: break
        }
    }

    // MARK: web shell
    static let shellHTML = #"""
    <!doctype html><html><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <style>
    :root{color-scheme:light dark;--bg:#efeae2;--me:#d9fdd3;--ag:#fff;--tx:#111b21;--sub:#667781;--bd:#0000001a;--code:#f0f2f5;--acc:#00a884}
    @media(prefers-color-scheme:dark){:root{--bg:#0b141a;--me:#005c4b;--ag:#202c33;--tx:#e9edef;--sub:#8696a0;--bd:#ffffff1a;--code:#111b21;--acc:#00a884}}
    *{box-sizing:border-box}
    html,body{margin:0;height:100%;background:var(--bg);color:var(--tx);font:14px/1.45 -apple-system,BlinkMacSystemFont,"PingFang HK","Helvetica Neue",sans-serif}
    #chat{height:100%;overflow-y:auto;padding:12px 12px 16px}
    .row{display:flex;margin:4px 0}.row.user{justify-content:flex-end}
    .bubble{max-width:86%;padding:7px 10px 5px;border-radius:12px;background:var(--ag);box-shadow:0 1px 1px var(--bd);word-wrap:break-word;overflow-wrap:anywhere;min-width:44px}
    .row.user .bubble{background:var(--me);border-top-right-radius:3px}.row.agent .bubble{border-top-left-radius:3px}
    .bubble.error{outline:1px solid #e5484d}
    .row.agent .bubble{position:relative}
    .rz{position:absolute;top:6px;right:-4px;bottom:6px;width:10px;cursor:ew-resize;touch-action:none}
    .rz::after{content:"";position:absolute;left:4px;top:50%;width:2px;height:24px;margin-top:-12px;border-radius:1px;background:var(--sub);opacity:0;transition:opacity .15s}
    .bubble:hover .rz::after,body.resizing .rz::after{opacity:.45}
    .rz:hover::after{opacity:1;background:var(--acc)}
    body.resizing{user-select:none;cursor:ew-resize}
    body.resizing iframe.htmlframe{pointer-events:none}
    .time{font-size:10.5px;color:var(--sub);text-align:right;margin-top:2px}
    .bubble p{margin:.25em 0}.bubble h1,.bubble h2,.bubble h3,.bubble h4{margin:.5em 0 .25em;line-height:1.25}
    .bubble h1{font-size:1.3em}.bubble h2{font-size:1.15em}.bubble h3,.bubble h4{font-size:1.05em}
    .bubble ul,.bubble ol{margin:.25em 0;padding-left:1.4em}
    .bubble blockquote{margin:.3em 0;padding:.1em .7em;border-left:3px solid var(--acc);color:var(--sub)}
    .bubble code{background:var(--code);padding:1px 4px;border-radius:4px;font:12.5px ui-monospace,Menlo,monospace}
    .code{position:relative;margin:.4em 0}.code pre{margin:0;background:var(--code);padding:8px 10px;border-radius:8px;overflow-x:auto}
    .code pre code{background:none;padding:0}.copy{position:absolute;top:4px;right:4px;font-size:11px;opacity:.6;border:0;border-radius:5px;background:var(--bd);color:var(--tx);cursor:pointer}
    .copy:hover{opacity:1}
    table{border-collapse:collapse;margin:.4em 0;display:block;overflow-x:auto}th,td{border:1px solid var(--bd);padding:3px 8px}th{background:var(--code)}
    a{color:#53bdeb;text-decoration:none}a:hover{text-decoration:underline}hr{border:0;border-top:1px solid var(--bd)}
    .mdimg,.att.img{max-width:100%;max-height:360px;border-radius:10px;display:block;margin:4px 0;cursor:zoom-in}
    video.att{max-width:100%;max-height:360px;border-radius:10px;display:block;margin:4px 0;background:#000}
    .att.file{display:inline-block;margin:4px 0;padding:4px 8px;background:var(--code);border-radius:8px;color:var(--tx)}
    .htmlframe{width:100%;border:0;border-radius:8px;min-height:40px;background:transparent;display:block;margin:4px 0}
    .typing{display:inline-flex;gap:4px;align-items:center;padding:4px 0}.typing i{width:7px;height:7px;border-radius:50%;background:var(--sub);animation:b 1.2s infinite}
    .typing i:nth-child(2){animation-delay:.2s}.typing i:nth-child(3){animation-delay:.4s}
    @keyframes b{0%,60%,100%{opacity:.25;transform:translateY(0)}30%{opacity:1;transform:translateY(-3px)}}
    .pill{display:inline-block;font-size:12px;color:var(--sub);margin-left:6px}
    .cursor{display:inline-block;width:7px;height:1em;background:var(--acc);vertical-align:text-bottom;animation:c 1s steps(1) infinite}@keyframes c{50%{opacity:0}}
    details.think{font-size:12px;color:var(--sub);margin-bottom:4px}details.think summary{cursor:pointer}
    details.think .st{padding:2px 0 2px 8px;border-left:2px solid var(--bd);margin:2px 0;white-space:pre-wrap;max-height:140px;overflow:auto}
    .voice{display:inline-flex;align-items:center;padding:2px}
    .voice .pp{width:34px;height:34px;border-radius:50%;border:0;background:var(--acc);color:#fff;font-size:14px;cursor:pointer;flex:none}
    .voice .bar{flex:1;height:4px;border-radius:2px;background:var(--bd);cursor:pointer;position:relative}.voice .fill{position:absolute;left:0;top:0;bottom:0;width:0;background:var(--acc);border-radius:2px}
    .voice .tm{font-size:11px;color:var(--sub);min-width:62px;text-align:right}.voice .spd{font-size:11px;border:0;border-radius:8px;background:var(--bd);color:var(--tx);cursor:pointer;padding:2px 6px}
    .cap{font-size:12.5px;color:var(--sub);margin-top:2px}
    #lb{position:fixed;inset:0;background:#000c;display:none;align-items:center;justify-content:center;z-index:9;cursor:zoom-out}#lb img{max-width:94%;max-height:94%}
    #toast{position:fixed;left:50%;bottom:14px;transform:translateX(-50%);background:#000c;color:#fff;padding:6px 12px;border-radius:14px;display:none;z-index:10}
    </style></head><body><div id="chat"></div><div id="lb"><img></div><div id="toast"></div>
    <script>
    const chat=document.getElementById('chat');const widths=new Map();let msgs=new Map(),agent={},showThink=true,pinBottomUntil=0;const openSet=new Set();
    const isNearBottom=(th=140)=>chat.scrollHeight-chat.scrollTop-chat.clientHeight<th;
    function scrollBottom(force){if(!force&&Date.now()>=pinBottomUntil&&!isNearBottom())return;chat.scrollTop=chat.scrollHeight;requestAnimationFrame(()=>{chat.scrollTop=chat.scrollHeight})}
    chat.addEventListener('wheel',e=>{if(e.deltaY<0)pinBottomUntil=0},{passive:true});
    chat.addEventListener('pointerdown',e=>{const r=chat.getBoundingClientRect();if(e.clientX-r.left>=chat.clientWidth)pinBottomUntil=0});
    const onMediaResize=e=>{const t=e.target;if(!t||(t.tagName!=='IMG'&&t.tagName!=='VIDEO'))return;if(Date.now()<pinBottomUntil||isNearBottom(140))scrollBottom(true)};
    chat.addEventListener('load',onMediaResize,true);
    chat.addEventListener('loadedmetadata',onMediaResize,true);
    if(typeof ResizeObserver!=='undefined'){new ResizeObserver(()=>{if(Date.now()<pinBottomUntil)scrollBottom(true)}).observe(chat)}
    const post=o=>webkit.messageHandlers.vslite.postMessage(o);
    const esc=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
    function inl(s){const codes=[];s=s.replace(/`([^`\n]+)`/g,(m,c)=>{codes.push(c);return '\u0000'+(codes.length-1)+'\u0000'});
      s=esc(s);
      s=s.replace(/!\[([^\]]*)\]\(([^)\s]+)\)/g,'<img class="mdimg" alt="$1" src="$2">');
      s=s.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g,'<a href="$2">$1</a>');
      s=s.replace(/\*\*([^*]+)\*\*/g,'<b>$1</b>').replace(/(^|[^*])\*([^*\n]+)\*/g,'$1<i>$2</i>').replace(/~~([^~]+)~~/g,'<s>$1</s>');
      s=s.replace(/(^|[\s(])((?:https?|file):\/\/[^\s<)]+)/g,'$1<a href="$2">$2</a>');
      return s.replace(/\u0000(\d+)\u0000/g,(m,i)=>'<code>'+esc(codes[i])+'</code>')}
    function htmlFrame(code){const w='<meta name="color-scheme" content="light dark"><style>body{margin:6px;font:14px -apple-system,sans-serif}</style>'+code+'<script>const s=()=>parent.postMessage({vsh:document.documentElement.scrollHeight},"*");addEventListener("load",s);new ResizeObserver(s).observe(document.documentElement);<\/script>';
      return '<iframe class="htmlframe" sandbox="allow-scripts" srcdoc="'+esc(w)+'"></iframe>'}
    const isBlock=l=>/^(```|#{1,6}\s|>|\s*([-*+]|\d+\.)\s|\s*\|)/.test(l);
    function md(src){const L=src.replace(/\r\n/g,'\n').split('\n');const out=[];let i=0,m;
      while(i<L.length){const l=L[i];
        if((m=l.match(/^```\s*([\w-]*)\s*$/))){const lang=m[1];const b=[];i++;while(i<L.length&&!/^```\s*$/.test(L[i]))b.push(L[i++]);i++;const code=b.join('\n');
          out.push(lang==='vslite-html'?htmlFrame(code):'<div class="code"><button class="copy">Copy</button><pre><code>'+esc(code)+'</code></pre></div>');continue}
        if(/^\s*$/.test(l)){i++;continue}
        if((m=l.match(/^(#{1,6})\s+(.*)$/))){out.push('<h'+m[1].length+'>'+inl(m[2])+'</h'+m[1].length+'>');i++;continue}
        if(/^\s*([-*_])\1\1+\s*$/.test(l)){out.push('<hr>');i++;continue}
        if(/^>/.test(l)){const b=[];while(i<L.length&&/^>/.test(L[i]))b.push(L[i++].replace(/^>\s?/,''));out.push('<blockquote>'+md(b.join('\n'))+'</blockquote>');continue}
        if(/^\s*\|.*\|\s*$/.test(l)&&i+1<L.length&&/^\s*\|?\s*:?-{2,}/.test(L[i+1])){
          const row=r=>r.trim().replace(/^\||\|$/g,'').split('|').map(c=>c.trim());const h=row(l);i+=2;const body=[];
          while(i<L.length&&/^\s*\|.*\|\s*$/.test(L[i]))body.push(row(L[i++]));
          out.push('<table><thead><tr>'+h.map(c=>'<th>'+inl(c)+'</th>').join('')+'</tr></thead><tbody>'+body.map(r=>'<tr>'+r.map(c=>'<td>'+inl(c)+'</td>').join('')+'</tr>').join('')+'</tbody></table>');continue}
        if(/^\s*([-*+]|\d+\.)\s+/.test(l)){const ord=/^\s*\d+\./.test(l);const items=[];
          while(i<L.length&&/^\s*([-*+]|\d+\.)\s+/.test(L[i]))items.push('<li>'+inl(L[i++].replace(/^\s*([-*+]|\d+\.)\s+/,''))+'</li>');
          out.push((ord?'<ol>':'<ul>')+items.join('')+(ord?'</ol>':'</ul>'));continue}
        const p=[];while(i<L.length&&!/^\s*$/.test(L[i])&&(p.length===0||!isBlock(L[i])))p.push(L[i++]);out.push('<p>'+p.map(inl).join('<br>')+'</p>')}
      return out.join('')}
    const fmtT=t=>{const d=new Date(t*1000);return d.getHours().toString().padStart(2,'0')+':'+d.getMinutes().toString().padStart(2,'0')};
    const fmtD=s=>{if(!isFinite(s))return '0:00';s=Math.floor(s);return Math.floor(s/60)+':'+String(s%60).padStart(2,'0')};
    function att(a){const u=esc(a.url);
      if(a.kind==='image')return '<img class="att img" src="'+u+'">';
      if(a.kind==='video')return '<video class="att" controls playsinline preload="metadata" src="'+u+'"></video>';
      if(a.kind==='audio')return '<div class="voice"><button class="pp">▶</button><audio preload="metadata" src="'+u+'"></audio></div>';
      return '<a class="att file" href="#" data-path="'+esc(a.local_path||'')+'">📎 '+esc(a.filename||'file')+'</a>'}
    function body(m){const p=[];const active=m.status==='thinking'||m.status==='working'||m.status==='streaming';
      if(m.role==='assistant'&&showThink&&(m.thinking||[]).length){const o=openSet.has(m.id)?' open':'';
        p.push('<details class="think" data-id="'+m.id+'"'+o+'><summary>Thinking · '+m.thinking.length+' step'+(m.thinking.length>1?'s':'')+'</summary>'+m.thinking.map(t=>'<div class="st">'+(t.kind==='tool'?'🔧 ':'💭 ')+esc(t.text)+'</div>').join('')+'</details>')}
      if(!m.content&&(m.status==='thinking'||m.status==='working'||m.status==='queued'))p.push('<span class="typing"><i></i><i></i><i></i></span><span class="pill">'+esc(m.status_text||'Thinking...')+'</span>');
      if(m.content){p.push(m.format==='html'&&m.status==='done'?htmlFrame(m.content):m.format==='html'?'<span class="typing"><i></i><i></i><i></i></span><span class="pill">Rendering...</span>':(m.role==='user'?'<p>'+esc(m.content).replace(/\n/g,'<br>')+'</p>':md(m.content)+(m.status==='streaming'?'<span class="cursor"></span>':'')))}
      (m.attachments||[]).forEach(a=>p.push(att(a)));
      p.push('<div class="time">'+fmtT(m.updated_at||m.created_at)+'</div>');return p.join('')}
    function upsert(m){const near=chat.scrollHeight-chat.scrollTop-chat.clientHeight<80||m.role==='user';
      msgs.set(m.id,m);let row=chat.querySelector('[data-mid="'+m.id+'"]');
      if(!row){row=document.createElement('div');row.dataset.mid=m.id;row.className='row '+(m.role==='user'?'user':'agent');row.innerHTML='<div class="bubble"></div>';chat.appendChild(row)}
      const b=row.firstChild;const sig=JSON.stringify([m.status,m.status_text,m.content,m.thinking&&m.thinking.length,(m.attachments||[]).length,m.format,showThink]);
      if(row.dataset.sig!==sig){row.dataset.sig=sig;b.className='bubble'+(m.status==='error'?' error':'');b.innerHTML=body(m);if(m.role!=='user'){const rz=document.createElement('div');rz.className='rz';b.appendChild(rz)}}
      if(m.role!=='user'&&widths.has(m.id)){b.style.maxWidth='100%';b.style.width=widths.get(m.id)}
      if(near){if(Date.now()<pinBottomUntil||m.role==='user')pinBottomUntil=Math.max(pinBottomUntil,Date.now()+600);scrollBottom(true)}report()}
    document.addEventListener('pointerdown',e=>{const rz=e.target.closest&&e.target.closest('.rz');if(!rz||e.button>0)return;e.preventDefault();
      const b=rz.parentNode,row=b.closest('[data-mid]');if(!row)return;const id=row.dataset.mid,startX=e.clientX,startW=b.getBoundingClientRect().width,max=Math.max(180,chat.clientWidth-24);
      document.body.classList.add('resizing');
      const mv=ev=>{const w=Math.min(max,Math.max(180,startW+ev.clientX-startX));b.style.maxWidth='100%';b.style.width=w+'px';widths.set(id,w+'px')};
      const up=()=>{document.body.classList.remove('resizing');removeEventListener('pointermove',mv);removeEventListener('pointerup',up);removeEventListener('pointercancel',up)};
      addEventListener('pointermove',mv);addEventListener('pointerup',up);addEventListener('pointercancel',up)});
    document.addEventListener('dblclick',e=>{const rz=e.target.closest&&e.target.closest('.rz');if(!rz)return;const b=rz.parentNode,row=b.closest('[data-mid]');if(!row)return;const id=row.dataset.mid;
      if(widths.get(id)==='100%'){widths.delete(id);b.style.width='';b.style.maxWidth=''}else{widths.set(id,'100%');b.style.maxWidth='100%';b.style.width='100%'}});
    function report(){let st='idle',tx='Idle';const all=[...msgs.values()].filter(m=>m.role==='assistant'&&!['done','error'].includes(m.status));
      if(all.length){const m=all[all.length-1];st=m.status==='working'?'working':'thinking';tx=m.status_text||(st==='working'?'Running...':'Thinking...');if(m.status==='streaming'){st='thinking';tx='Replying...'}}
      else if(agent&&agent.online===false){st='offline';tx='Offline'}
      post({type:'state',state:st,text:tx})}
    window.vsEvent=ev=>{if(ev.event==='snapshot'){msgs=new Map();chat.innerHTML='';agent=ev.agent||{};pinBottomUntil=Date.now()+2500;(ev.messages||[]).forEach(upsert);scrollBottom(true);setTimeout(()=>{if(Date.now()<pinBottomUntil)scrollBottom(true)},50);setTimeout(()=>{if(Date.now()<pinBottomUntil)scrollBottom(true)},250);report()}
      else if(ev.event==='message_upsert')upsert(ev.message);else if(ev.event==='cleared'||ev.event==='reset'){msgs=new Map();chat.innerHTML='';pinBottomUntil=0;report()}};
    window.vsSetThinking=v=>{showThink=v;msgs.forEach(m=>{const r=chat.querySelector('[data-mid="'+m.id+'"]');if(r)r.dataset.sig=''});msgs.forEach(upsert)};
    window.vsToast=t=>{const e=document.getElementById('toast');e.textContent=t;e.style.display='block';setTimeout(()=>e.style.display='none',2500)};
    addEventListener('message',e=>{if(e.data&&e.data.vsh){const shouldPin=Date.now()<pinBottomUntil||isNearBottom(140);let resized=false;document.querySelectorAll('iframe.htmlframe').forEach(f=>{if(f.contentWindow===e.source){f.style.height=(e.data.vsh+4)+'px';resized=true}});if(resized&&shouldPin){if(Date.now()<pinBottomUntil)pinBottomUntil=Math.max(pinBottomUntil,Date.now()+400);scrollBottom(true)}}});
    document.addEventListener('toggle',e=>{const d=e.target;if(d.classList&&d.classList.contains('think')){d.open?openSet.add(d.dataset.id):openSet.delete(d.dataset.id)}},true);
    const lb=document.getElementById('lb');lb.onclick=()=>lb.style.display='none';
    function vp(el){return el.closest('.voice')}
    document.addEventListener('click',e=>{const t=e.target;
      if(t.matches('.copy')){post({type:'copy',text:t.parentElement.querySelector('code').textContent});t.textContent='Copied';setTimeout(()=>t.textContent='Copy',1200);return}
      if(t.matches('.att.img,.mdimg')){lb.firstChild.src=t.src;lb.style.display='flex';return}
      const a=t.closest('a');if(a){e.preventDefault();if(a.dataset.path)post({type:'openFile',path:a.dataset.path});else if(a.getAttribute('href')&&a.getAttribute('href')!=='#')post({type:'openExternal',url:a.href});return}
      if(t.matches('.pp')){const v=vp(t),au=v.querySelector('audio');document.querySelectorAll('audio').forEach(x=>{if(x!==au)x.pause()});au.paused?au.play():au.pause();return}
      if(t.matches('.spd')){const au=vp(t).querySelector('audio');const n=au.playbackRate===1?1.5:au.playbackRate===1.5?2:1;au.playbackRate=n;t.textContent=n+'x';return}
      if(t.matches('.bar,.fill')){const v=vp(t),au=v.querySelector('audio'),bar=v.querySelector('.bar'),r=bar.getBoundingClientRect();if(au.duration)au.currentTime=au.duration*Math.min(1,Math.max(0,(e.clientX-r.left)/r.width))}});
    function tick(au){const v=au.closest('.voice');if(!v)return;const f=v.querySelector('.fill'),tm=v.querySelector('.tm'),pp=v.querySelector('.pp');if(f)f.style.width=(au.duration?au.currentTime/au.duration*100:0)+'%';if(tm)tm.textContent=fmtD(au.currentTime)+' / '+fmtD(au.duration);if(pp)pp.textContent=(au.paused||au.ended)?'▶':'❚❚'}
    ['timeupdate','loadedmetadata','play','pause','ended'].forEach(n=>document.addEventListener(n,e=>{if(e.target.tagName==='AUDIO')tick(e.target)},true));
    </script></body></html>
    """#
}
