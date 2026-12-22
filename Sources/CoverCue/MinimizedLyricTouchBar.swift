import AppKit
import Combine

@MainActor
final class MinimizedLyricTouchBar: NSObject, NSTouchBarDelegate {
    private static let lyricItemID = NSTouchBarItem.Identifier("com.codex.Silver.minimizedLyrics")
    private static let albumItemID = NSTouchBarItem.Identifier("com.codex.Silver.minimizedAlbumControls")

    let bar = NSTouchBar()
    private weak var controller: MusicController?
    private let label = NSTextField(labelWithString: "尚未播放歌曲")
    private var subscriptions = Set<AnyCancellable>()

    private lazy var previousButton = makeAlbumButton(symbol: "chevron.left", title: "上一张专辑",
                                                      action: #selector(previousAlbum))
    private lazy var nextButton = makeAlbumButton(symbol: "chevron.right", title: "下一张专辑",
                                                  action: #selector(nextAlbum))

    init(controller: MusicController) {
        self.controller = controller
        super.init()
        bar.delegate = self
        bar.defaultItemIdentifiers = [Self.lyricItemID, Self.albumItemID, .flexibleSpace]

        label.alignment = .left
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.setAccessibilityLabel("当前歌词")
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.widthAnchor.constraint(equalToConstant: 240).isActive = true
        refresh()

        Publishers.Merge(controller.$displayedLyric.map { _ in () },
                         controller.$track.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refreshLyrics() }
            .store(in: &subscriptions)

        Publishers.Merge3(controller.$albums.map { _ in () },
                          controller.$selectedAlbumIndex.map { _ in () },
                          controller.$searchText.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refreshButtons() }
            .store(in: &subscriptions)
    }

    func refresh() {
        refreshLyrics()
        refreshButtons()
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        switch identifier {
        case Self.lyricItemID:
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.view = label
            return item
        case Self.albumItemID:
            let item = NSCustomTouchBarItem(identifier: identifier)
            let controls = NSStackView(views: [previousButton, nextButton])
            controls.orientation = .horizontal
            controls.spacing = 4
            item.view = controls
            return item
        default:
            return nil
        }
    }

    private func refreshLyrics() {
        label.stringValue = controller?.touchBarDisplayText ?? "尚未播放歌曲"
    }

    private func refreshButtons() {
        previousButton.isEnabled = targetAlbumIndex(offset: -1) != nil
        nextButton.isEnabled = targetAlbumIndex(offset: 1) != nil
    }

    private func targetAlbumIndex(offset: Int) -> Int? {
        guard let controller, controller.isWindowMinimized else { return nil }
        let index = controller.selectedAlbumIndex + offset
        return controller.filteredAlbums.indices.contains(index) ? index : nil
    }

    private func makeAlbumButton(symbol: String, title: String, action: Selector) -> NSButton {
        let button: NSButton
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            button = NSButton(image: image, target: self, action: action)
        } else {
            button = NSButton(title: title, target: self, action: action)
        }
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 42).isActive = true
        return button
    }

    @objc private func previousAlbum() { switchAlbum(offset: -1) }

    @objc private func nextAlbum() { switchAlbum(offset: 1) }

    private func switchAlbum(offset: Int) {
        guard let index = targetAlbumIndex(offset: offset) else { return }
        controller?.activateAlbumFromTouchBar(at: index, showingCoverFlow: false)
    }
}
