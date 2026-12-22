import AppKit
import Combine

/// A Touch Bar scrubber with the actual covers from the current Apple Music library.
@MainActor
final class CoverCueWindow: NSWindow, NSTouchBarDelegate, NSScrubberDataSource, NSScrubberDelegate {
    private static let albumItemID = NSTouchBarItem.Identifier("com.codex.CoverCue.albumCovers")
    private static let coverViewID = NSUserInterfaceItemIdentifier("com.codex.CoverCue.cover")

    weak var musicController: MusicController?
    private var coverTouchBar: NSTouchBar?
    private var albumScrubber: NSScrubber?
    private var albumTouchBarItem: NSCustomTouchBarItem?
    private var coverIdleTask: Task<Void, Never>?
    private var isCoverTouchBarClosed = false
    private var shownAlbums: [LibraryAlbum] = []
    private var visibleRange = NSRange(location: 0, length: 0)
    private var isTouchInteracting = false
    private var isUpdatingScrubber = false
    private var pendingSelection: Int?
    private var subscriptions = Set<AnyCancellable>()

    func configureTouchBar(for controller: MusicController) {
        musicController = controller
        controller.$selectedAlbumIndex.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshAlbumScrubber() }
            .store(in: &subscriptions)
        controller.$albums.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshAlbumScrubber() }
            .store(in: &subscriptions)
        controller.$albumArtwork.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshVisibleImages() }
            .store(in: &subscriptions)
        SilverPreferences.shared.$touchBarCoverIdleSeconds.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleCoverIdle() }
            .store(in: &subscriptions)
    }

    override func makeTouchBar() -> NSTouchBar? {
        let bar = NSTouchBar()
        bar.delegate = self
        bar.defaultItemIdentifiers = isCoverTouchBarClosed ? [] : [Self.albumItemID]
        bar.customizationAllowedItemIdentifiers = [Self.albumItemID]
        bar.customizationIdentifier = NSTouchBar.CustomizationIdentifier("com.codex.CoverCue.coverTouchBar.v2")
        coverTouchBar = bar
        return bar
    }

    override func sendEvent(_ event: NSEvent) {
        if isCoverTouchBarClosed {
            switch event.type {
            case .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel:
                restoreTouchBarCovers()
            default:
                break
            }
        }
        super.sendEvent(event)
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        guard identifier == Self.albumItemID else { return nil }
        let item = NSCustomTouchBarItem(identifier: identifier)
        item.customizationLabel = "专辑封面滑动条"

        let scrubber = NSScrubber(frame: NSRect(x: 0, y: 0, width: 400, height: 30))
        let layout = NSScrubberFlowLayout()
        layout.itemSize = NSSize(width: 38, height: 30)
        layout.itemSpacing = 3
        scrubber.scrubberLayout = layout
        scrubber.register(NSScrubberImageItemView.self, forItemIdentifier: Self.coverViewID)
        scrubber.mode = .free
        scrubber.isContinuous = true
        scrubber.itemAlignment = .center
        scrubber.selectionBackgroundStyle = nil
        scrubber.selectionOverlayStyle = WhiteCoverSelectionStyle()
        scrubber.floatsSelectionViews = true
        scrubber.showsAdditionalContentIndicators = true
        scrubber.dataSource = self
        scrubber.delegate = self
        scrubber.translatesAutoresizingMaskIntoConstraints = false
        scrubber.widthAnchor.constraint(equalToConstant: 400).isActive = true
        item.view = scrubber
        albumScrubber = scrubber
        albumTouchBarItem = item
        refreshAlbumScrubber()
        scheduleCoverIdle()
        return item
    }

    override func keyDown(with event: NSEvent) {
        let blockedModifiers: NSEvent.ModifierFlags = [.command, .control, .option]
        guard !event.isARepeat,
              event.modifierFlags.intersection(blockedModifiers).isEmpty,
              !(firstResponder is NSTextView),
              !(firstResponder is NSTextField),
              let controller = musicController else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 123:
            controller.noteControlInteraction()
            controller.skipToPreviousTrack()
        case 124:
            controller.noteControlInteraction()
            controller.nextTrack()
        default:
            super.keyDown(with: event)
        }
    }

    func numberOfItems(for scrubber: NSScrubber) -> Int { shownAlbums.count }

    func scrubber(_ scrubber: NSScrubber, viewForItemAt index: Int) -> NSScrubberItemView {
        let item = scrubber.makeItem(withIdentifier: Self.coverViewID, owner: self) as! NSScrubberImageItemView
        let album = shownAlbums[index]
        item.image = musicController?.artwork(for: album) ??
            (NSImage(systemSymbolName: "music.note", accessibilityDescription: album.title) ??
             NSImage(size: NSSize(width: 30, height: 30)))
        item.imageView.imageScaling = .scaleProportionallyUpOrDown
        item.toolTip = "\(album.title) · \(album.artist)"
        return item
    }

    func scrubber(_ scrubber: NSScrubber, didChangeVisibleRange range: NSRange) {
        visibleRange = range
        guard let controller = musicController, range.location != NSNotFound,
              range.location < shownAlbums.count else { return }
        let end = min(shownAlbums.count, range.location + range.length + 3)
        let start = max(0, range.location - 3)
        controller.requestTouchBarArtwork(for: Array(shownAlbums[start..<end]))
    }

    func didBeginInteracting(with scrubber: NSScrubber) {
        scheduleCoverIdle()
        musicController?.noteControlInteraction()
        isTouchInteracting = true
        pendingSelection = nil
    }

    func scrubber(_ scrubber: NSScrubber, didSelectItemAt index: Int) {
        guard !isUpdatingScrubber else { return }
        scheduleCoverIdle()
        musicController?.noteControlInteraction()
        pendingSelection = index
        if !isTouchInteracting { commitSelection(index) }
    }

    func didFinishInteracting(with scrubber: NSScrubber) {
        scheduleCoverIdle()
        musicController?.noteControlInteraction()
        isTouchInteracting = false
        let index = pendingSelection ?? scrubber.selectedIndex
        pendingSelection = nil
        commitSelection(index)
    }

    func didCancelInteracting(with scrubber: NSScrubber) {
        isTouchInteracting = false
        pendingSelection = nil
        refreshAlbumScrubber()
    }

    private func commitSelection(_ index: Int) {
        guard let controller = musicController,
              shownAlbums.indices.contains(index) else { return }
        controller.activateAlbumFromTouchBar(at: index)
        if isMiniaturized { deminiaturize(nil) }
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func scheduleCoverIdle() {
        coverIdleTask?.cancel()
        guard albumTouchBarItem != nil else { return }
        coverIdleTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(SilverPreferences.shared.touchBarCoverIdleSeconds)) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.hideTouchBarCovers()
        }
    }

    private func hideTouchBarCovers() {
        guard !isTouchInteracting, albumTouchBarItem != nil else {
            scheduleCoverIdle()
            return
        }
        isCoverTouchBarClosed = true
        coverIdleTask = nil
        coverTouchBar?.defaultItemIdentifiers = []
    }

    func restoreTouchBarCovers() {
        guard isCoverTouchBarClosed else { return }
        isCoverTouchBarClosed = false
        coverTouchBar?.defaultItemIdentifiers = [Self.albumItemID]
        refreshAlbumScrubber()
        scheduleCoverIdle()
    }

    private func refreshAlbumScrubber() {
        guard let controller = musicController, let scrubber = albumScrubber else { return }
        let albums = controller.filteredAlbums
        if albums.map(\.id) != shownAlbums.map(\.id) {
            shownAlbums = albums
            scrubber.reloadData()
        }
        guard !isTouchInteracting, albums.indices.contains(controller.selectedAlbumIndex) else { return }
        isUpdatingScrubber = true
        scrubber.selectedIndex = controller.selectedAlbumIndex
        scrubber.scrollItem(at: controller.selectedAlbumIndex, to: .center)
        isUpdatingScrubber = false
        let start = max(0, controller.selectedAlbumIndex - 8)
        let end = min(albums.count, controller.selectedAlbumIndex + 9)
        controller.requestTouchBarArtwork(for: Array(albums[start..<end]))
    }

    private func refreshVisibleImages() {
        guard let scrubber = albumScrubber, !shownAlbums.isEmpty else { return }
        let start = visibleRange.location == NSNotFound ? 0 : min(visibleRange.location, shownAlbums.count - 1)
        let end = min(shownAlbums.count, start + max(visibleRange.length, 12))
        scrubber.reloadItems(at: IndexSet(integersIn: start..<end))
    }
}

@MainActor
private final class WhiteCoverSelectionStyle: NSScrubberSelectionStyle {
    override func makeSelectionView() -> NSScrubberSelectionView? {
        let view = NSScrubberSelectionView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 5
        view.layer?.borderWidth = 2
        view.layer?.borderColor = NSColor.white.cgColor
        return view
    }
}
