import AppKit
import SwiftUI

/// A tiled, horizontally looping wall. Only tiles inside the viewport are drawn.
struct FlowingAlbumWallView: View {
    @ObservedObject var controller: MusicController
    @ObservedObject private var preferences = SilverPreferences.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    @State private var baseTravel: CGFloat = 0
    @State private var pauseUntil = Date()
    @State private var isDragging = false
    @State private var dragDistance: CGFloat = 0
    @State private var lastControlActivity = Date.distantPast

    var body: some View {
        GeometryReader { geometry in
            wallContent(size: geometry.size)
        }
        .clipped()
        .onDisappear { controller.cancelWallArtworkRequests() }
        .accessibilityLabel("自动流动的专辑封面墙。拖动或使用触控板左右滚动，点按封面播放。")
    }

    private func wallContent(size: CGSize) -> some View {
        let albums = controller.filteredAlbums
        let tile = max(112, min(272, size.height / 6.25))
        let rows = max(1, Int(ceil(size.height / tile)))
        return TimelineView(.animation(minimumInterval: 1.0 / 24.0,
                                       paused: reduceMotion || albums.isEmpty || !preferences.wallAutoScrollEnabled)) { timeline in
            wallFrame(size: size, albums: albums, tile: tile, rows: rows,
                      offset: (travel(at: timeline.date) * 2).rounded() / 2)
        }
        .onChange(of: albums.count) { old, new in
            guard old == 0 || new == 0 else { return }
            baseTravel = 0
            pauseUntil = Date()
        }
        .onChange(of: preferences.wallScrollSpeed) { oldSpeed, _ in
            guard !isDragging else { return }
            let now = Date()
            baseTravel = travel(at: now, speed: CGFloat(oldSpeed))
            pauseUntil = now
        }
        .onChange(of: preferences.wallAutoScrollEnabled) { oldEnabled, _ in
            guard !isDragging else { return }
            let now = Date()
            baseTravel = travel(at: now, autoEnabled: oldEnabled)
            pauseUntil = now
        }
    }

    private func wallFrame(size: CGSize, albums: [LibraryAlbum], tile: CGFloat,
                           rows: Int, offset: CGFloat) -> some View {
        let prefetchPage = Int(floor(offset / (tile * 3)))
        let artworkPixels = min(420, max(128, Int((tile * displayScale).rounded(.up))))
        return Canvas(opaque: true, rendersAsynchronously: true) { context, canvasSize in
            drawWall(context: &context, size: canvasSize, albums: albums,
                     tile: tile, rows: rows, travel: offset)
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .gesture(wallDragGesture(albums: albums, tile: tile, rows: rows))
        .overlay {
            WallScrollMonitorView { deltaX in
                guard !isDragging else { return }
                let now = Date()
                if now.timeIntervalSince(lastControlActivity) >= 0.5 {
                    controller.noteControlInteraction()
                    lastControlActivity = now
                }
                baseTravel = travel(at: now) - deltaX
                pauseUntil = now.addingTimeInterval(2)
            }
            .frame(width: 0, height: 0)
        }
        .task(id: "\(prefetchPage):\(albums.count):\(artworkPixels)") {
            guard !albums.isEmpty else { return }
            let visible = visibleAlbums(albums, size: size, tile: tile, rows: rows, travel: offset)
            controller.requestWallArtwork(for: visible, targetPixelWidth: artworkPixels)
        }
    }

    private func wallDragGesture(albums: [LibraryAlbum], tile: CGFloat, rows: Int) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !isDragging {
                    controller.noteControlInteraction()
                    baseTravel = travel(at: Date())
                    isDragging = true
                }
                dragDistance = value.translation.width
            }
            .onEnded { value in
                let finalTravel = baseTravel - value.translation.width
                let tapped = abs(value.translation.width) < 7 && abs(value.translation.height) < 7
                baseTravel = finalTravel
                dragDistance = 0
                isDragging = false
                pauseUntil = Date().addingTimeInterval(2)
                if tapped, !albums.isEmpty {
                    controller.noteControlInteraction()
                    let column = Int(floor((value.location.x + finalTravel) / tile))
                    let row = min(rows - 1, max(0, Int(floor(value.location.y / tile))))
                    controller.playAlbum(at: albumIndex(column: column, row: row,
                                                        rows: rows, count: albums.count))
                }
            }
    }

    private func travel(at date: Date, speed: CGFloat? = nil, autoEnabled: Bool? = nil) -> CGFloat {
        if isDragging { return baseTravel - dragDistance }
        guard !reduceMotion, autoEnabled ?? preferences.wallAutoScrollEnabled else { return baseTravel }
        return baseTravel + CGFloat(max(0, date.timeIntervalSince(pauseUntil))) *
            (speed ?? CGFloat(preferences.wallScrollSpeed))
    }

    private func albumIndex(column: Int, row: Int, rows: Int, count: Int) -> Int {
        let cycleColumn = ((column % count) + count) % count
        return (cycleColumn * (rows % count) + row) % count
    }

    private func visibleAlbums(_ albums: [LibraryAlbum], size: CGSize,
                               tile: CGFloat, rows: Int, travel: CGFloat) -> [LibraryAlbum] {
        let first = Int(floor(travel / tile)) - 2
        let last = Int(ceil((travel + size.width) / tile)) + 3
        let center = (first + last) / 2
        var priorities: [String: (album: LibraryAlbum, distance: Int)] = [:]
        for column in first...last {
            for row in 0..<rows {
                let album = albums[albumIndex(column: column, row: row,
                                               rows: rows, count: albums.count)]
                let distance = abs(column - center)
                if distance < (priorities[album.id]?.distance ?? .max) {
                    priorities[album.id] = (album, distance)
                }
            }
        }
        return priorities.values.sorted { $0.distance < $1.distance }.map(\.album)
    }

    private func drawWall(context: inout GraphicsContext, size: CGSize,
                          albums: [LibraryAlbum],
                          tile: CGFloat, rows: Int, travel: CGFloat) {
        context.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .color(Color(red: 0.055, green: 0.065, blue: 0.09)))
        guard !albums.isEmpty else { return }
        let first = Int(floor(travel / tile)) - 1
        let last = Int(ceil((travel + size.width) / tile)) + 1
        for column in first...last {
            let x = CGFloat(column) * tile - travel
            for row in 0..<rows {
                let index = albumIndex(column: column, row: row, rows: rows, count: albums.count)
                let album = albums[index]
                let rect = CGRect(x: x, y: CGFloat(row) * tile, width: tile, height: tile)
                if let image = controller.artwork(for: album) {
                    context.draw(Image(nsImage: image), in: rect)
                } else {
                    let hue = Double((index * 47) % 360) / 360
                    context.fill(Path(rect), with: .color(Color(hue: hue, saturation: 0.31, brightness: 0.34)))
                    context.draw(Text(album.title)
                        .font(.system(size: max(12, tile * 0.078), weight: .semibold))
                        .foregroundColor(.white.opacity(0.85)), in: rect.insetBy(dx: 14, dy: 14))
                }
            }
        }
    }
}

private struct WallScrollMonitorView: NSViewRepresentable {
    let onScroll: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onScroll: onScroll) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.start()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onScroll = onScroll
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        var onScroll: (CGFloat) -> Void
        private var monitor: Any?
        private var pendingDelta: CGFloat = 0
        private var deliveryScheduled = false

        init(onScroll: @escaping (CGFloat) -> Void) { self.onScroll = onScroll }

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.hasPreciseScrollingDeltas,
                      event.window == NSApp.keyWindow,
                      abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.15 else { return event }
                self.pendingDelta += event.scrollingDeltaX
                if !self.deliveryScheduled {
                    self.deliveryScheduled = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30.0) { [weak self] in
                        guard let self else { return }
                        let delta = self.pendingDelta
                        self.pendingDelta = 0
                        self.deliveryScheduled = false
                        guard self.monitor != nil, delta != 0 else { return }
                        self.onScroll(delta)
                    }
                }
                return event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            pendingDelta = 0
        }
    }
}
