import AppKit

private final class FileTable: NSTableView {
    var openSelected: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { openSelected?(); return }
        super.keyDown(with: event)
    }
}

final class FilePanel: FlippedView, NSTableViewDataSource, NSTableViewDelegate {
    private struct Entry {
        let url: URL
        let folder: Bool
    }
    private let table = FileTable()
    private let scroll = NSScrollView()
    private let location = NSButton()
    private let status = NSTextField(labelWithString: "")
    private lazy var up = icon("arrow.up", "Parent folder", self, #selector(parentFolder))
    private lazy var refresh = icon("arrow.clockwise", "Refresh folder", self, #selector(refreshFolder))
    private var entries: [Entry] = []
    private var generation = 0
    private var scale: CGFloat = 1
    private(set) var directory = FileManager.default.homeDirectoryForCurrentUser

    override init(frame: NSRect) {
        super.init(frame: frame)
        location.isBordered = false
        location.alignment = .left
        location.cell?.lineBreakMode = .byTruncatingMiddle
        location.target = self
        location.action = #selector(chooseFolder)
        location.setAccessibilityLabel("Choose folder")
        let column = NSTableColumn(identifier: .init("name"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.delegate = self
        table.dataSource = self
        table.rowHeight = 26
        table.target = self
        table.doubleAction = #selector(doubleClick)
        table.openSelected = { [weak self] in
            guard let self else { return }
            open(row: table.selectedRow)
        }
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        for view in [scroll, location, up, refresh, status] { addSubview(view) }
        status.isHidden = true
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byWordWrapping
        status.maximumNumberOfLines = 3
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        up.frame = NSRect(x: 5, y: 0, width: 28, height: 36)
        location.frame = NSRect(x: 36, y: 0, width: max(0,bounds.width-76), height: 36)
        refresh.frame = NSRect(x: bounds.width-34, y: 0, width: 29, height: 36)
        scroll.frame = NSRect(x: 0, y: 36, width: bounds.width, height: max(0,bounds.height-36))
        status.frame = NSRect(x: 12, y: 50, width: bounds.width-24, height: 58)
    }
    func focus() { window?.makeFirstResponder(table) }
    func zoom(_ factor: CGFloat) {
        scale = factor
        table.rowHeight = max(22, 26 * factor)
        table.reloadData()
    }
    func show(_ url: URL) {
        generation += 1
        let request = generation
        directory = url.standardizedFileURL
        let folder = directory
        location.title = (folder.path as NSString).abbreviatingWithTildeInPath
        location.toolTip = "Choose folder · " + folder.path
        up.isEnabled = folder.path != "/"
        entries = []
        table.reloadData()
        table.deselectAll(nil)
        status.isHidden = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                let keys: Set<URLResourceKey> = [.isDirectoryKey,.isPackageKey]
                return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]).map { url in
                    let values = try? url.resourceValues(forKeys: keys)
                    return Entry(url: url, folder: values?.isDirectory == true && values?.isPackage != true)
                }.sorted {
                    if $0.folder != $1.folder { return $0.folder }
                    return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == request else { return }
                switch result {
                case .success(let items):
                    entries = items
                    status.stringValue = "This folder is empty."
                    status.isHidden = !items.isEmpty
                case .failure(let error):
                    status.stringValue = error.localizedDescription
                    status.isHidden = false
                }
                table.reloadData()
            }
        }
    }
    @objc private func parentFolder() { show(directory.deletingLastPathComponent()); focus() }
    @objc private func refreshFolder() { show(directory); focus() }
    @objc private func chooseFolder() {
        guard let window else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.directoryURL = directory
        picker.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = picker.url { self?.show(url) }
            self?.focus()
        }
    }
    @objc private func doubleClick() { open(row: table.clickedRow) }
    private func open(row: Int) {
        guard entries.indices.contains(row) else { return }
        let entry = entries[row]
        if entry.folder { show(entry.url) }
        else if !NSWorkspace.shared.open(entry.url), let window {
            let alert = NSAlert()
            alert.messageText = "Could not open " + entry.url.lastPathComponent
            alert.beginSheetModal(for: window)
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = entries[row]
        let id = NSUserInterfaceItemIdentifier("fileRow")
        let cell: NSTableCellView
        if let existing = table.makeView(withIdentifier: id, owner: nil) as? NSTableCellView { cell = existing }
        else {
            cell = NSTableCellView()
            cell.identifier = id
            let image = NSImageView()
            let label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingMiddle
            for view in [image, label] {
                view.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(view)
            }
            cell.imageView = image
            cell.textField = label
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 18),image.heightAnchor.constraint(equalToConstant: 18),
                label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 8),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        cell.imageView?.image = NSWorkspace.shared.icon(forFile: entry.url.path)
        cell.textField?.stringValue = entry.url.lastPathComponent
        cell.textField?.font = .systemFont(ofSize: 13 * scale)
        return cell
    }
}
