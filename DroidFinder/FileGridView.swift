import AppKit
import Quartz
import SwiftUI

/// Icon/thumbnail grid of the current phone folder (NSCollectionView).
struct FileGridView: NSViewRepresentable {
    @ObservedObject var model: BrowserModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 124, height: 142)
        layout.minimumInteritemSpacing = 6
        layout.minimumLineSpacing = 8
        layout.sectionInset = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)

        let cv = GridCollectionView()
        cv.collectionViewLayout = layout
        cv.isSelectable = true
        cv.allowsMultipleSelection = true
        cv.backgroundColors = [.clear]
        cv.register(GridItem.self, forItemWithIdentifier: GridItem.id)

        let c = context.coordinator
        cv.dataSource = c
        cv.delegate = c
        cv.actions = c.actions
        cv.onDoubleClick = { [weak c] ip in c?.open(ip) }
        cv.onMenu = { [weak c] menu, ip in c?.buildMenu(menu, at: ip) }

        cv.registerForDraggedTypes([.fileURL, .droidFinderPath])
        cv.setDraggingSourceOperationMask(.copy, forLocal: false)
        cv.setDraggingSourceOperationMask(.move, forLocal: true)

        let scroll = NSScrollView()
        scroll.documentView = cv
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        c.collection = cv
        c.sync()
        DispatchQueue.main.async { cv.window?.makeFirstResponder(cv) }
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.model = model
        context.coordinator.sync()
    }

    @MainActor final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        var model: BrowserModel { didSet { actions.model = model; if model !== oldValue { hookFocus() } } }
        let actions: FileActions
        weak var collection: NSCollectionView?
        private var items: [RemoteFile] = []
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
                    guard let v = self?.collection, let w = v.window else { return }
                    w.makeFirstResponder(v)
                }
            }
        }

        @MainActor func sync() {
            guard let cv = collection else { return }
            if items != model.entries || shownCut != model.cutPaths {
                items = model.entries
                shownCut = model.cutPaths
                cv.reloadData()
            }
            let wanted = Set(items.indices.filter { model.selection.contains(items[$0].path) }.map { IndexPath(item: $0, section: 0) })
            if wanted != cv.selectionIndexPaths {
                updatingSelection = true
                cv.selectionIndexPaths = wanted
                if let first = wanted.min() { cv.scrollToItems(at: [first], scrollPosition: .nearestHorizontalEdge) }
                updatingSelection = false
            }
        }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: GridItem.id, for: indexPath) as! GridItem
            let f = items[indexPath.item]
            MainActor.assumeIsolated {
                item.configure(f, cut: shownCut.contains(f.path))
            }
            return item
        }

        func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem,
                            forRepresentedObjectAt indexPath: IndexPath) {
            guard indexPath.item < items.count, let item = item as? GridItem else { return }
            let f = items[indexPath.item]
            MainActor.assumeIsolated {
                guard f.hasThumbnail, item.thumbnail == nil else { return }
                ThumbnailLoader.shared.request(f, backend: model.backend) { [weak item] img in
                    guard let item, item.file?.path == f.path, let img else { return }
                    item.setThumbnail(img)
                }
            }
        }

        func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem,
                            forRepresentedObjectAt indexPath: IndexPath) {
            guard let f = (item as? GridItem)?.file else { return }
            MainActor.assumeIsolated { ThumbnailLoader.shared.cancel(f, backend: model.backend) }
        }

        private func selectionChanged(_ cv: NSCollectionView) {
            guard !updatingSelection else { return }
            MainActor.assumeIsolated {
                model.selection = Set(cv.selectionIndexPaths.compactMap { $0.item < items.count ? items[$0.item].path : nil })
                QuickLookController.shared.selectionChanged(model)
            }
        }

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            selectionChanged(collectionView)
        }

        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
            selectionChanged(collectionView)
        }

        @MainActor func open(_ ip: IndexPath) {
            guard ip.item < items.count else { return }
            model.open(items[ip.item])
        }

        @MainActor func buildMenu(_ menu: NSMenu, at ip: IndexPath?) {
            guard let cv = collection else { return }
            if let ip, !cv.selectionIndexPaths.contains(ip) {
                cv.selectionIndexPaths = [ip]
                selectionChanged(cv)
            }
            actions.buildMenu(menu, clicked: ip.flatMap { $0.item < items.count ? items[$0.item] : nil })
        }

        // MARK: Drag & drop

        func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool { true }

        func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
            guard indexPath.item < items.count else { return nil }
            return MainActor.assumeIsolated { actions.pasteboardWriter(for: items[indexPath.item]) }
        }

        func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo,
                            proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                            dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
            MainActor.assumeIsolated {
                let i = (proposedIndexPath.pointee as IndexPath).item
                if dropOperation.pointee == .on, i < items.count, items[i].isDirectory {
                    return actions.validateDrop(draggingInfo, target: items[i])
                }
                return actions.validateDrop(draggingInfo, target: nil)
            }
        }

        func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo,
                            indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
            MainActor.assumeIsolated {
                let target = (dropOperation == .on && indexPath.item < items.count && items[indexPath.item].isDirectory)
                    ? items[indexPath.item] : nil
                return actions.acceptDrop(draggingInfo, target: target)
            }
        }
    }
}

final class GridCollectionView: NSCollectionView, FileViewResponder, NSUserInterfaceValidations {
    var actions: FileActions?
    var onDoubleClick: ((IndexPath) -> Void)?
    var onMenu: ((NSMenu, IndexPath?) -> Void)?

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2 {
            let p = convert(event.locationInWindow, from: nil)
            if let ip = indexPathForItem(at: p) { onDoubleClick?(ip) }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        onMenu?(menu, indexPathForItem(at: p))
        return menu
    }

    override func keyDown(with event: NSEvent) {
        if MainActor.assumeIsolated({ actions?.handleKey(event) }) == true { return }
        super.keyDown(with: event)
    }

    @objc func cut(_ sender: Any?) { MainActor.assumeIsolated { actions?.model.cut() } }
    @objc func paste(_ sender: Any?) { MainActor.assumeIsolated { actions?.model.paste(into: nil) } }

    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        MainActor.assumeIsolated { validateEdit(item) } ?? (item.action.map { responds(to: $0) } ?? false)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { QuickLookController.shared.beginControl(panel, from: self) }
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { QuickLookController.shared.endControl(panel) }
    }
}

/// One tile: thumbnail (or file icon) with the name underneath.
final class GridItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("GridItem")
    private(set) var file: RemoteFile?
    private(set) var thumbnail: NSImage?
    private let iconView = NSImageView()
    private let playBadge = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private let highlight = NSView()

    override func loadView() {
        let v = NSView()
        highlight.wantsLayer = true
        highlight.layer?.cornerRadius = 8
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 4
        iconView.layer?.masksToBounds = true
        playBadge.image = NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: "Video")
        playBadge.symbolConfiguration = .init(pointSize: 22, weight: .regular)
        playBadge.contentTintColor = .white
        playBadge.shadow = { let s = NSShadow(); s.shadowBlurRadius = 3; s.shadowColor = .black.withAlphaComponent(0.6); return s }()
        label.alignment = .center
        label.font = .systemFont(ofSize: 11)
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        for sub in [highlight, iconView, playBadge, label] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            highlight.topAnchor.constraint(equalTo: v.topAnchor, constant: 2),
            highlight.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            highlight.widthAnchor.constraint(equalToConstant: 108),
            highlight.heightAnchor.constraint(equalToConstant: 104),
            iconView.centerXAnchor.constraint(equalTo: highlight.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: highlight.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 96),
            iconView.heightAnchor.constraint(equalToConstant: 92),
            playBadge.centerXAnchor.constraint(equalTo: iconView.centerXAnchor),
            playBadge.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            label.topAnchor.constraint(equalTo: highlight.bottomAnchor, constant: 3),
            label.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -2),
        ])
        view = v
    }

    func configure(_ f: RemoteFile, cut: Bool) {
        file = f
        label.stringValue = f.name
        let cached = ThumbnailLoader.shared.cached(f)
        thumbnail = cached
        iconView.image = cached ?? f.icon
        iconView.layer?.cornerRadius = cached != nil ? 4 : 0
        playBadge.isHidden = !(f.isVideo && cached != nil)
        view.alphaValue = cut ? 0.45 : 1
        updateHighlight()
    }

    func setThumbnail(_ img: NSImage) {
        thumbnail = img
        iconView.image = img
        iconView.layer?.cornerRadius = 4
        playBadge.isHidden = !(file?.isVideo ?? false)
    }

    override var isSelected: Bool { didSet { updateHighlight() } }

    private func updateHighlight() {
        highlight.layer?.backgroundColor = isSelected ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.35).cgColor : nil
        label.textColor = isSelected ? .labelColor : (file?.isHidden == true ? .secondaryLabelColor : .labelColor)
        label.backgroundColor = .clear
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        file = nil
        thumbnail = nil
        iconView.image = nil
        playBadge.isHidden = true
    }
}
