import AppKit
import Quartz
import SwiftUI

/// Finder-like list of the current phone folder (NSTableView: drag & drop, sorting, context menu, Quick Look).
struct FileTableView: NSViewRepresentable {
    @ObservedObject var model: BrowserModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = KeyTableView()
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.rowHeight = 22
        table.autosaveName = "DroidFinderFileTable2"

        func addColumn(_ id: String, _ title: String, width: CGFloat, min: CGFloat, key: SortKey?, ascending: Bool = true) {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = width
            c.minWidth = min
            if let key { c.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: ascending) }
            table.addTableColumn(c)
        }
        addColumn("name", "Name", width: 340, min: 160, key: .name)
        addColumn("where", "Location", width: 200, min: 80, key: nil)
        addColumn("date", "Date Modified", width: 170, min: 100, key: .date, ascending: false)
        addColumn("size", "Size", width: 90, min: 60, key: .size, ascending: false)
        addColumn("kind", "Kind", width: 150, min: 80, key: .kind)
        table.sortDescriptors = [NSSortDescriptor(key: model.sortKey.rawValue, ascending: model.sortAscending)]

        let c = context.coordinator
        table.delegate = c
        table.dataSource = c
        table.target = c
        table.doubleAction = #selector(Coordinator.doubleClicked(_:))
        table.actions = c.actions

        table.registerForDraggedTypes([.fileURL, .droidFinderPath])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.draggingDestinationFeedbackStyle = .regular

        let menu = NSMenu()
        menu.delegate = c
        table.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        c.table = table
        c.sync()
        DispatchQueue.main.async { table.window?.makeFirstResponder(table) }
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.model = model
        context.coordinator.sync()
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource, NSMenuDelegate {
        var model: BrowserModel { didSet { actions.model = model; if model !== oldValue { hookFocus() } } }
        let actions: FileActions
        weak var table: NSTableView?
        private var rows: [RemoteFile] = []
        private var shownCut: Set<String> = []
        private var updatingSelection = false

        init(model: BrowserModel) {
            self.model = model
            self.actions = FileActions(model: model)
            super.init()
            hookFocus()
        }

        func hookFocus() {
            model.focusFiles = { [weak self] in
                DispatchQueue.main.async {
                    guard let v = self?.table, let w = v.window else { return }
                    w.makeFirstResponder(v)
                }
            }
        }

        @MainActor func sync() {
            guard let table else { return }
            table.tableColumn(withIdentifier: .init("where"))?.isHidden = !model.isRecursiveSearch
            // Sort changed from the menu/toolbar: move the header arrow too.
            let d = table.sortDescriptors.first
            if d?.key != model.sortKey.rawValue || d?.ascending != model.sortAscending {
                table.sortDescriptors = [NSSortDescriptor(key: model.sortKey.rawValue, ascending: model.sortAscending)]
            }
            if rows != model.entries || shownCut != model.cutPaths {
                rows = model.entries
                shownCut = model.cutPaths
                table.reloadData()
            }
            let wanted = IndexSet(rows.indices.filter { model.selection.contains(rows[$0].path) })
            if wanted != table.selectedRowIndexes {
                updatingSelection = true
                table.selectRowIndexes(wanted, byExtendingSelection: false)
                if let first = wanted.first { table.scrollRowToVisible(first) }
                updatingSelection = false
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let col = tableColumn, row < rows.count else { return nil }
            let f = rows[row]
            let id = col.identifier
            let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView)
                ?? makeCell(id, withImage: id.rawValue == "name")
            switch id.rawValue {
            case "name":
                cell.textField?.stringValue = f.name
                cell.imageView?.image = f.icon
                cell.textField?.textColor = f.isHidden ? .secondaryLabelColor : .labelColor
            case "where":
                cell.textField?.stringValue = relativeFolder(f.path)
            case "date":
                cell.textField?.stringValue = Fmt.date.string(from: f.modified)
            case "size":
                cell.textField?.stringValue = f.isDirectory ? "--" : Fmt.size(f.size)
            case "kind":
                cell.textField?.stringValue = f.kind
            default: break
            }
            if id.rawValue != "name" { cell.textField?.textColor = .secondaryLabelColor }
            cell.alphaValue = shownCut.contains(f.path) ? 0.45 : 1
            return cell
        }

        private func makeCell(_ id: NSUserInterfaceItemIdentifier, withImage: Bool) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = id
            let tf = NSTextField(labelWithString: "")
            tf.lineBreakMode = .byTruncatingMiddle
            tf.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(tf)
            cell.textField = tf
            if withImage {
                let iv = NSImageView()
                iv.translatesAutoresizingMaskIntoConstraints = false
                iv.imageScaling = .scaleProportionallyUpOrDown
                cell.addSubview(iv)
                cell.imageView = iv
                NSLayoutConstraint.activate([
                    iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    iv.widthAnchor.constraint(equalToConstant: 16),
                    iv.heightAnchor.constraint(equalToConstant: 16),
                    tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
                ])
            } else {
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
            }
            NSLayoutConstraint.activate([
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }

        @MainActor func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updatingSelection, let table else { return }
            model.selection = Set(table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0].path : nil })
            QuickLookController.shared.selectionChanged(model)
        }

        @MainActor func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard let d = tableView.sortDescriptors.first, let key = d.key.flatMap(SortKey.init(rawValue:)) else { return }
            model.setSort(key, ascending: d.ascending)
        }

        @MainActor @objc func doubleClicked(_ sender: NSTableView) {
            let r = sender.clickedRow
            guard r >= 0, r < rows.count else { return }
            model.open(rows[r])
        }

        // MARK: Drag & drop

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard row < rows.count else { return nil }
            return MainActor.assumeIsolated { actions.pasteboardWriter(for: rows[row]) }
        }

        func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                       proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
            MainActor.assumeIsolated {
                if op == .on, row >= 0, row < rows.count, rows[row].isDirectory {
                    return actions.validateDrop(info, target: rows[row])
                }
                tableView.setDropRow(-1, dropOperation: .on)
                return actions.validateDrop(info, target: nil)
            }
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                       dropOperation: NSTableView.DropOperation) -> Bool {
            MainActor.assumeIsolated {
                let target = (dropOperation == .on && row >= 0 && row < rows.count && rows[row].isDirectory) ? rows[row] : nil
                return actions.acceptDrop(info, target: target)
            }
        }

        // MARK: Context menu

        @MainActor func menuNeedsUpdate(_ menu: NSMenu) {
            guard let table else { return }
            let clicked = table.clickedRow
            if clicked >= 0, !table.selectedRowIndexes.contains(clicked) {
                table.selectRowIndexes([clicked], byExtendingSelection: false)
            }
            actions.buildMenu(menu, clicked: clicked >= 0 && clicked < rows.count ? rows[clicked] : nil)
        }
    }
}

/// Folder of a phone path relative to the storage root, e.g. "DCIM/Camera".
func relativeFolder(_ path: String) -> String {
    let dir = (path as NSString).deletingLastPathComponent
    if dir == PhonePaths.root { return "Phone" }
    return dir.hasPrefix(PhonePaths.root + "/") ? String(dir.dropFirst(PhonePaths.root.count + 1)) : dir
}

final class KeyTableView: NSTableView, FileViewResponder {
    var actions: FileActions?

    override func keyDown(with event: NSEvent) {
        if MainActor.assumeIsolated({ actions?.handleKey(event) }) == true { return }
        super.keyDown(with: event)
    }

    @objc func cut(_ sender: Any?) { MainActor.assumeIsolated { actions?.model.cut() } }
    @objc func paste(_ sender: Any?) { MainActor.assumeIsolated { actions?.model.paste(into: nil) } }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        MainActor.assumeIsolated { validateEdit(item) } ?? super.validateUserInterfaceItem(item)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { QuickLookController.shared.beginControl(panel, from: self) }
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { QuickLookController.shared.endControl(panel) }
    }
}
