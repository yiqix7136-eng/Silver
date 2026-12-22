import AppKit
import SwiftUI

struct LibraryWindowView: View {
    @ObservedObject var controller: MusicController
    @ObservedObject private var preferences = SilverPreferences.shared
    @Namespace private var modeSelection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var hoveringPlayer = false
    @State private var draggingProgress = false
    @State private var controlsVisible = true
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var lyricSeekDraft: Double?
    @State private var settledMotionAlbumID: String?

    var body: some View {
        Group {
            if controller.isCoverFullscreen {
                fullscreenCover
            } else {
                libraryWindow
            }
        }
        .frame(minWidth: 720, maxWidth: .infinity, minHeight: 440, maxHeight: .infinity)
        .background(backdrop)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .onAppear { revealControls() }
        .task(id: controller.selectedAlbum?.id) {
            settledMotionAlbumID = nil
            do { try await Task.sleep(for: .milliseconds(650)) }
            catch { return }
            guard !Task.isCancelled else { return }
            settledMotionAlbumID = controller.selectedAlbum?.id
        }
        .onDisappear { hideControlsTask?.cancel() }
        .onChange(of: controller.track?.id) { _, _ in lyricSeekDraft = nil }
        .onChange(of: controller.controlActivity) { _, _ in revealControls() }
        .onChange(of: controller.selectedAlbumIndex) { _, _ in revealControls() }
        .onChange(of: preferences.controlsAutoHideEnabled) { _, _ in revealControls() }
        .onChange(of: preferences.controlsFadeSeconds) { _, _ in revealControls() }
        .onContinuousHover { phase in
            if case .active = phase { revealControls() }
        }
        .onExitCommand {
            if controller.lyricsShowcaseAlbumID != nil {
                controller.closeLyricsShowcase()
            } else if controller.isCoverFullscreen {
                controller.toggleCoverFullscreen()
            }
        }
        .overlay {
            TrackpadSwipeMonitorView { direction in
                guard controller.displayMode == .coverFlow else { return }
                controller.noteControlInteraction()
                controller.swipeAlbums(by: direction)
            }
            .frame(width: 0, height: 0)
        }
        .overlay(alignment: .topLeading) {
            if !controller.albums.isEmpty, let issue = controller.libraryAccessIssue {
                HStack {
                    Text(issue.message)
                    Button("打开系统设置") { controller.openMediaPrivacySettings() }
                    if issue == .invite {
                        Button("请求授权") { controller.requestLibraryAccess() }
                    }
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding()
            }
        }
        .alert("无法播放", isPresented: Binding(
            get: { controller.playbackMessage != nil },
            set: { if !$0 { controller.clearPlaybackMessage() } }
        )) {
            Button("重试") { controller.retryPlayback() }
            if controller.track != nil {
                Button("打开 Apple Music 官方版") { controller.openOfficialRecording() }
            }
            Button("下一张专辑") { controller.swipeAlbums(by: 1) }
            Button("关闭", role: .cancel) { controller.clearPlaybackMessage() }
        } message: {
            Text(controller.playbackMessage ?? "")
        }
    }

    private var libraryWindow: some View {
        Group {
            if controller.lyricsShowcaseAlbumID != nil {
                lyricsNowPlaying
            } else {
                regularLibraryWindow
            }
        }
    }

    private var regularLibraryWindow: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Group {
                    if controller.displayMode == .albumWall {
                        FlowingAlbumWallView(controller: controller)
                            .overlay {
                                if controller.albums.isEmpty { emptyLibrary }
                            }
                    } else {
                        coverFlow
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                LinearGradient(colors: [.clear, .black.opacity(0.38)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 165)
                    .opacity(controlsVisible ? 1 : 0)
                    .allowsHitTesting(false)
                nowPlayingBar
                    .frame(width: min(496, geometry.size.width - 40))
                    .padding(.bottom, max(18, geometry.safeAreaInsets.bottom + 14))
                    .opacity(controlsVisible ? 1 : 0)
                    .offset(y: controlsVisible ? 0 : 12)
                    .allowsHitTesting(controlsVisible)
                modeIsland
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, max(18, geometry.safeAreaInsets.top + 14))
                    .opacity(controlsVisible ? 1 : 0)
                    .offset(y: controlsVisible ? 0 : -10)
                    .allowsHitTesting(controlsVisible)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var lyricsNowPlaying: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.height * 0.52, geometry.size.width * 0.38)
            let leftInset = max(28, geometry.size.width * 0.115)
            let columnGap = max(36, geometry.size.width * 0.075)
            ZStack(alignment: .topLeading) {
                lyricsBackdrop(size: geometry.size)
                HStack(alignment: .center, spacing: columnGap) {
                    lyricsAlbumColumn(side: side)
                        .frame(width: side)
                    lyricsScrollColumn(height: geometry.size.height)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.leading, leftInset)
                .padding(.trailing, max(25, geometry.size.width * 0.04))
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Button {
                    controller.closeLyricsShowcase()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(.black.opacity(0.25), in: Circle())
                }
                .buttonStyle(.plain)
                .help("返回专辑封面")
                .padding(26)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
    }

    @ViewBuilder
    private func lyricsBackdrop(size: CGSize) -> some View {
        if let image = controller.currentArtwork ?? controller.selectedAlbum.flatMap({ controller.artwork(for: $0) }) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: size.height)
                .blur(radius: 75)
                .overlay(.black.opacity(0.48))
                .overlay(LinearGradient(colors: [.black.opacity(0.35), .clear, .black.opacity(0.15)],
                                        startPoint: .top, endPoint: .bottom))
                .clipped()
        } else {
            Color(red: 0.17, green: 0.08, blue: 0.10)
                .frame(width: size.width, height: size.height)
        }
    }

    private func lyricsAlbumColumn(side: CGFloat) -> some View {
        VStack(spacing: 0) {
            if let album = controller.selectedAlbum {
                Button(action: controller.togglePlayback) {
                    CoverTile(album: album, image: controller.artwork(for: album) ?? controller.currentArtwork,
                              size: side)
                        .overlay {
                            AlbumMotionArtworkView(album: album,
                                                   knownPageURL: controller.motionArtworkPageURL(for: album),
                                                   isPlaying: controller.isPlaying(album))
                                .frame(width: side, height: side)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .allowsHitTesting(false)
                        }
                }
                .buttonStyle(.plain)
                .help(controller.isPlaying ? "暂停" : "播放")
            }

            HStack {
                Text(timeString(controller.position))
                Spacer()
                Text("-" + timeString(max(0, (controller.track?.duration ?? 0) - controller.position)))
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.68))
            .padding(.top, 20)

            Slider(value: Binding(
                get: { lyricSeekDraft ?? controller.position },
                set: { lyricSeekDraft = $0 }
            ), in: 0...max(1, controller.track?.duration ?? 1)) { editing in
                if !editing {
                    controller.seek(to: lyricSeekDraft ?? controller.position)
                    lyricSeekDraft = nil
                }
            }
            .tint(.white)
            .disabled(controller.track == nil)

            HStack(spacing: 26) {
                Menu {
                    ForEach(PlaybackOrder.allCases, id: \.self) { order in
                        Button(order.title) { controller.setPlaybackOrder(order) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 18, weight: .bold))
                }
                .menuStyle(.borderlessButton)
                Spacer()
                Button(action: controller.previousTrack) {
                    Image(systemName: "backward.end.fill")
                }
                Button(action: controller.togglePlayback) {
                    Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                }
                Button(action: controller.nextTrack) {
                    Image(systemName: "forward.end.fill")
                }
                Spacer()
                Image(systemName: controller.playbackOrder.symbol)
                    .foregroundStyle(.white.opacity(0.55))
            }
            .buttonStyle(.plain)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.white.opacity(0.86))
            .padding(.top, 8)
        }
    }

    private func lyricsScrollColumn(height: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 50) {
                    Color.clear.frame(height: height * 0.25)
                    if controller.lyricLines.isEmpty {
                        Text("暂无可同步的歌词")
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.9))
                        Text(controller.touchBarDisplayText)
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(.white.opacity(0.45))
                    } else {
                        ForEach(controller.lyricLines.indices, id: \.self) { index in
                            let active = controller.currentLyricIndex ?? 0
                            Text(controller.lyricLines[index])
                                .font(.system(size: min(40, max(25, height * 0.031)),
                                              weight: index == active ? .bold : .semibold,
                                              design: .rounded))
                                .foregroundStyle(.white.opacity(controller.lyricsAreTimed
                                    ? (index == active ? 1 : index < active ? 0.18 : 0.30)
                                    : 0.82))
                                .lineLimit(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                    Color.clear.frame(height: height * 0.30)
                }
                .padding(.horizontal, 8)
            }
            .scrollIndicators(.visible)
            .onChange(of: controller.currentLyricIndex) { _, index in
                guard controller.lyricsAreTimed, let index else { return }
                withAnimation(.easeInOut(duration: 0.5)) { proxy.scrollTo(index, anchor: .center) }
            }
            .onAppear {
                if let index = controller.currentLyricIndex { proxy.scrollTo(index, anchor: .center) }
            }
        }
    }

    private func revealControls() {
        hideControlsTask?.cancel()
        if !controlsVisible {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { controlsVisible = true }
        }
        guard preferences.controlsAutoHideEnabled else { return }
        hideControlsTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(preferences.controlsFadeSeconds)) }
            catch { return }
            guard !Task.isCancelled, !hoveringPlayer, !draggingProgress, lyricSeekDraft == nil else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { controlsVisible = false }
        }
    }

    private var modeIsland: some View {
        HStack(spacing: 3) {
            modeButton(.coverFlow, symbol: "square.stack.3d.up.fill", label: "封面流")
            modeButton(.albumWall, symbol: "square.grid.3x3.fill", label: "封面墙")
        }
        .padding(5)
        .modifier(SilverSurface(shape: Capsule()))
    }

    private func modeButton(_ mode: CoverDisplayMode, symbol: String, label: String) -> some View {
        Button {
            controller.noteControlInteraction()
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.26)) { controller.setDisplayMode(mode) }
        } label: {
            Label(label, systemImage: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(controller.displayMode == mode ? 1 : 0.72))
                .frame(width: 99, height: 32)
                .background {
                    if controller.displayMode == mode {
                        Capsule().fill(.white.opacity(0.23))
                            .overlay(Capsule().strokeBorder(.white.opacity(0.26), lineWidth: 0.75))
                            .matchedGeometryEffect(id: "selectedMode", in: modeSelection)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(controller.displayMode == mode ? .isSelected : [])
        .help(mode == .albumWall ? "铺满屏幕的流动封面墙" : "经典 Cover Flow")
    }

    private var backdrop: some View {
        ZStack {
            Color(red: 0.055, green: 0.065, blue: 0.09)
            LinearGradient(
                colors: [.clear, Color(red: 0.035, green: 0.04, blue: 0.06).opacity(0.66)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }

    private var fullscreenCover: some View {
        libraryWindow.ignoresSafeArea()
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.98, green: 0.43, blue: 0.30), Color(red: 0.72, green: 0.22, blue: 0.34)], startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "opticaldisc")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                Text("Silver")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Text("APPLE MUSIC LIBRARY")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(1.35)
                    .foregroundStyle(.white.opacity(0.46))
            }

            if !controller.albums.isEmpty {
                Text("\(controller.filteredAlbums.count) 张专辑  ·  \(controller.totalTrackCount) 首歌曲")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.48))
                    .padding(.leading, 6)
            }

            Spacer()

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.42))
                TextField("搜索专辑或艺人", text: Binding(
                    get: { controller.searchText },
                    set: controller.updateSearch
                ))
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .frame(width: 150)
                if !controller.searchText.isEmpty {
                    Button { controller.updateSearch("") } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(.white.opacity(0.06), lineWidth: 1))

            Button { controller.loadLibrary() } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 42, height: 42)
                    .background(.white.opacity(0.07), in: Circle())
            }
            .buttonStyle(.plain)
            .help("重新读取 Apple Music 资料库")
            .disabled(controller.libraryLoading)

            Button { controller.toggleCoverFullscreen() } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 42, height: 42)
                    .background(.white.opacity(0.07), in: Circle())
            }
            .buttonStyle(.plain)
            .help("全屏显示专辑封面")
        }
        .padding(.horizontal, 30)
        .frame(height: 62)
        .background(.black.opacity(0.17))
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.07)).frame(height: 1) }
    }

    private var coverFlow: some View {
        GeometryReader { geometry in
            let albums = controller.filteredAlbums
            let selectedIndex = min(max(controller.selectedAlbumIndex, 0), max(0, albums.count - 1))
            let showsLyrics = albums.indices.contains(selectedIndex) &&
                albums[selectedIndex].id == controller.lyricsShowcaseAlbumID
            let lyricsWidth = min(440, max(250, geometry.size.width * 0.30))
            let firstIndex = showsLyrics ? selectedIndex : max(0, selectedIndex - 2)
            let lastIndex = showsLyrics ? selectedIndex : min(albums.count - 1, selectedIndex + 2)
            let availableCoverWidth = max(220, geometry.size.width - lyricsWidth - 95)
            let topInset = max(18, geometry.safeAreaInsets.top + 14) + 56
            let bottomInset = max(18, geometry.safeAreaInsets.bottom + 14) + 92
            let browsingSize = min(showsLyrics ? availableCoverWidth * 0.84 : geometry.size.width * 0.58,
                                   max(160, geometry.size.height - topInset - bottomInset))
            let idleSize = min(showsLyrics ? availableCoverWidth * 0.88 : geometry.size.width * 0.68,
                               geometry.size.height * (showsLyrics ? 0.70 : 0.83))
            let coverSize = controlsVisible ? browsingSize : idleSize
            let gap = min(geometry.size.width * 0.29, coverSize * 0.58)
            let coverTop = showsLyrics ? (geometry.size.height - coverSize * 1.38) / 2 :
                (controlsVisible ? topInset + max(0, geometry.size.height - topInset - bottomInset - coverSize) / 2 : (geometry.size.height - coverSize) / 2)
            let coverCenterX = showsLyrics ? (geometry.size.width - lyricsWidth) * 0.48 : geometry.size.width / 2
            ZStack {
                Color(red: 0.045, green: 0.052, blue: 0.075)
                if !reduceTransparency, let artwork = controller.selectedAlbum.flatMap({ controller.artwork(for: $0) }) {
                    Image(nsImage: artwork)
                        .resizable().scaledToFill()
                        .frame(width: 96, height: 64).clipped()
                        .blur(radius: 14).drawingGroup()
                        .scaleEffect(x: geometry.size.width / 96, y: geometry.size.height / 64)
                        .opacity(0.34)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                if albums.isEmpty {
                    emptyLibrary
                } else {
                    ForEach(firstIndex...lastIndex, id: \.self) { index in
                        let distance = index - selectedIndex
                        CoverReflectionTile(
                            album: albums[index],
                            image: controller.artwork(for: albums[index]),
                            size: coverSize,
                            showsReflection: distance == 0 && !controller.isCoverTransitioning,
                            motionArtworkPageURL: distance == 0 ? controller.motionArtworkPageURL(for: albums[index]) : nil,
                            showsMotionArtwork: distance == 0 && settledMotionAlbumID == albums[index].id,
                            isPlaying: controller.isPlaying(albums[index]) ||
                                controller.lyricsShowcaseAlbumID == albums[index].id
                        )
                            .scaleEffect(distance == 0 ? 1 : (abs(distance) == 1 ? 0.78 : 0.60))
                            .rotation3DEffect(.degrees(Double(distance) * -54), axis: (x: 0, y: 1, z: 0), perspective: 0.48)
                            .opacity(abs(distance) > 1 ? 0.56 : 1)
                            .shadow(color: .black.opacity(distance == 0 && !controller.isCoverTransitioning ? 0.30 : 0),
                                    radius: distance == 0 && !controller.isCoverTransitioning ? 18 : 0, x: 0, y: 12)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                controller.noteControlInteraction()
                                controller.playAlbum(at: index, animatedCoverTransition: true)
                            }
                            .position(
                                x: coverCenterX + CGFloat(distance) * gap,
                                y: coverTop + coverSize * 0.69 + CGFloat(abs(distance)) * coverSize * 0.025
                            )
                            .zIndex(Double(10 - abs(distance)))
                    }
                    if showsLyrics {
                        lyricsPanel
                            .frame(width: lyricsWidth, height: min(geometry.size.height * 0.72, 520))
                            .position(x: geometry.size.width - lyricsWidth / 2 - 28,
                                      y: geometry.size.height / 2)
                            .zIndex(20)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.30), value: controller.selectedAlbumIndex)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: controlsVisible)
            .animation(.easeInOut(duration: 0.3), value: albums.count)
        }
        .clipped()
    }

    private var lyricsPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(controller.track?.title ?? controller.selectedAlbum?.title ?? "歌词")
                .font(.system(size: 17, weight: .semibold))
                .lineLimit(1)
            Text(controller.track?.artist ?? controller.selectedAlbum?.artist ?? "")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
            Spacer(minLength: 8)
            if controller.lyricsAreTimed {
                let index = controller.currentLyricIndex
                if let index, controller.lyricLines.indices.contains(index) {
                    if index > 0 {
                        Text(controller.lyricLines[index - 1])
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.white.opacity(0.42))
                            .lineLimit(3)
                    }
                    Text(controller.lyricLines[index])
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(4)
                        .id(index)
                        .transition(.opacity.combined(with: .offset(y: 8)))
                    if controller.lyricLines.indices.contains(index + 1) {
                        Text(controller.lyricLines[index + 1])
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.white.opacity(0.48))
                            .lineLimit(3)
                    }
                } else if let first = controller.lyricLines.first {
                    Text(first)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
            } else if !controller.lyricLines.isEmpty {
                ScrollView {
                    Text(controller.lyricLines.joined(separator: "\n"))
                        .font(.system(size: 17, weight: .medium))
                        .lineSpacing(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text("暂无可同步的歌词")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                Text(controller.touchBarDisplayText)
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
        }
        .padding(25)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 25, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 25, style: .continuous)
            .strokeBorder(.white.opacity(0.22), lineWidth: 1))
        .animation(.easeInOut(duration: 0.3), value: controller.currentLyricIndex)
    }

    private var emptyLibrary: some View {
        VStack(spacing: 12) {
            if controller.libraryLoading || controller.checkingCovers {
                ProgressView().controlSize(.large).tint(.white.opacity(0.8))
                Text(controller.checkingCovers ? "正在检查专辑封面…" : "正在读取 Apple Music 资料库…")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
            } else {
                Image(systemName: "opticaldisc")
                    .font(.system(size: 38, weight: .ultraLight))
                    .foregroundStyle(.white.opacity(0.45))
                Text(controller.libraryAccessIssue?.message ?? controller.libraryMessage ?? "没有找到专辑")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.77))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
                HStack(spacing: 10) {
                    if controller.filteredCoverCount > 0 && controller.albums.isEmpty {
                        Button("显示无封面专辑") { controller.setOnlyWithCovers(false) }
                            .buttonStyle(AccentCapsuleButtonStyle())
                    }
                    if controller.hiddenTrackCount > 0 && controller.albums.isEmpty {
                        Button("恢复已隐藏歌曲") { controller.restoreHiddenTracks() }
                            .buttonStyle(AccentCapsuleButtonStyle())
                    }
                    if controller.libraryAccessIssue == .invite {
                        Button("请求授权") { controller.requestLibraryAccess() }
                            .buttonStyle(AccentCapsuleButtonStyle())
                    }
                    if controller.libraryAccessIssue != nil {
                        Button("打开系统设置") { controller.openMediaPrivacySettings() }
                            .buttonStyle(AccentCapsuleButtonStyle())
                    }
                    Button("重新读取资料库") { controller.loadLibrary() }
                        .buttonStyle(AccentCapsuleButtonStyle())
                }
                .padding(.top, 3)
            }
        }
    }

    private var selectedAlbumDetails: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 7) {
                if let album = controller.selectedAlbum {
                    Text(album.title)
                        .font(.system(size: 23, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        Text(album.artist)
                        if album.year > 0 {
                            Circle().fill(.white.opacity(0.38)).frame(width: 3, height: 3)
                            Text(String(album.year))
                        }
                        Circle().fill(.white.opacity(0.38)).frame(width: 3, height: 3)
                        Text("\(album.tracks.count) 首歌曲")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.57))
                } else {
                    Text("浏览你的音乐")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                    Text("Apple Music 资料库中的专辑会显示在这里")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.52))
                }
            }
            Spacer(minLength: 10)
            if controller.selectedAlbum != nil {
                Button { controller.playSelectedAlbum() } label: {
                    Label("播放专辑", systemImage: "play.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                }
                .buttonStyle(AccentCapsuleButtonStyle())
            }
        }
        .frame(height: 68)
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.085)).frame(height: 1) }
    }

    private var trackList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("专辑曲目")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(0.7)
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
                if controller.selectedAlbum != nil {
                    Text("点击歌曲即可播放")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.32))
                }
            }
            .padding(.bottom, 9)

            if let album = controller.selectedAlbum {
                ForEach(Array(album.tracks.prefix(100).enumerated()), id: \.element.id) { index, track in
                    Button { controller.play(track) } label: {
                        HStack(spacing: 12) {
                            Text(String(format: "%02d", track.trackNumber > 0 ? track.trackNumber : index + 1))
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.38))
                                .frame(width: 24, alignment: .trailing)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(track.title)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.91))
                                    .lineLimit(1)
                                if track.artist != album.artist {
                                    Text(track.artist)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.white.opacity(0.45))
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            Text(timeString(track.duration))
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.4))
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 39)
                        .contentShape(Rectangle())
                        .background(RoundedRectangle(cornerRadius: 7).fill(.white.opacity(0.0001)))
                    }
                    .buttonStyle(TrackRowButtonStyle())
                }
            } else if !controller.searchText.isEmpty {
                Text("没有找到匹配的专辑")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(maxWidth: .infinity, minHeight: 55)
            }
        }
    }

    private var nowPlayingBar: some View {
        let expanded = !preferences.progressOnHover || hoveringPlayer || draggingProgress
        return VStack(spacing: 4) {
            transportRow
            if expanded {
                let duration = max(1, controller.track?.duration ?? 1)
                HStack(spacing: 9) {
                    Text(timeString(lyricSeekDraft ?? controller.position))
                    Slider(value: Binding(
                        get: { min(duration, max(0, lyricSeekDraft ?? controller.position)) },
                        set: { lyricSeekDraft = $0 }
                    ), in: 0...duration) { editing in
                        draggingProgress = editing
                        if !editing, let position = lyricSeekDraft {
                            controller.seek(to: position)
                            lyricSeekDraft = nil
                        }
                        revealControls()
                    }
                    .controlSize(.small)
                    .tint(.white)
                    .accessibilityLabel("播放进度")
                    .disabled((controller.track?.duration ?? 0) <= 0 || controller.isStartingPlayback)
                    Text(timeString(controller.track?.duration ?? 0))
                }
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.84))
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 9)
        .frame(height: expanded ? 82 : 60, alignment: .top)
        .modifier(SilverSurface(shape: RoundedRectangle(cornerRadius: 26, style: .continuous)))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: expanded)
        .frame(height: 82, alignment: .top)
        .contentShape(Rectangle())
        .onHover { inside in
            hoveringPlayer = inside
            revealControls()
        }
        .onDisappear {
            hoveringPlayer = false
            draggingProgress = false
            lyricSeekDraft = nil
        }
    }

    private var transportRow: some View {
        HStack(spacing: 10) {
            Button {
                controller.showCurrentAlbumLyrics()
                revealControls()
            } label: {
                artworkThumb
            }
            .buttonStyle(.plain)
            .disabled(controller.selectedAlbum == nil)
            .help("显示当前专辑封面与歌词")
            .accessibilityLabel("显示当前专辑封面与歌词")
            VStack(alignment: .leading, spacing: 4) {
                Text(controller.track?.title ?? "尚未播放歌曲")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text(controller.isStartingPlayback ? "正在连接音乐…" : (controller.track?.artist ?? playbackHint))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.76))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Menu {
                ForEach(PlaybackOrder.allCases, id: \.self) { order in
                    Button {
                        controller.setPlaybackOrder(order)
                    } label: {
                        Label(order.title,
                              systemImage: controller.playbackOrder == order ? "checkmark" : order.symbol)
                    }
                }
            } label: {
                Image(systemName: controller.playbackOrder.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .frame(width: 25, height: 34)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("播放顺序：\(controller.playbackOrder.title)")
            .accessibilityLabel("播放顺序：\(controller.playbackOrder.title)")

            Button(action: controller.previousTrack) {
                Image(systemName: "backward.end.fill").font(.system(size: 14))
            }
            .buttonStyle(TransportButtonStyle())
            .accessibilityLabel("上一首")
            .help("上一首")
            .disabled(!controller.canControl)

            Button(action: controller.togglePlayback) {
                Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color(red: 0.10, green: 0.11, blue: 0.14))
                    .frame(width: 38, height: 38)
                    .background(.white, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(controller.isPlaying ? "暂停" : "播放")
            .help(controller.isPlaying ? "暂停" : "播放")
            .disabled(!controller.canControl || controller.isStartingPlayback)
            .opacity(controller.canControl ? 1 : 0.52)

            Button(action: controller.nextTrack) {
                Image(systemName: "forward.end.fill").font(.system(size: 14))
            }
            .buttonStyle(TransportButtonStyle())
            .accessibilityLabel("下一首")
            .help("下一首")
            .disabled(!controller.canControl)
        }

    }
    private var artworkThumb: some View {
        Group {
            if let artwork = controller.currentArtwork {
                Image(nsImage: artwork).resizable().scaledToFill()
            } else if let album = controller.selectedAlbum, let artwork = controller.artwork(for: album) {
                Image(nsImage: artwork).resizable().scaledToFill()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.08))
                    Image(systemName: "music.note").font(.system(size: 17)).foregroundStyle(.white.opacity(0.5))
                }
            }
        }
        .frame(width: 42, height: 42)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(.white.opacity(0.16), lineWidth: 1))
    }

    private var playbackHint: String { "Silver 音乐播放器" }

    private func flowArrow(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 38, height: 38)
                .background(.black.opacity(0.34), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.15), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(symbol == "chevron.left" ? "上一张专辑" : "下一张专辑")
    }

    private func timeString(_ time: Double) -> String {
        let seconds = max(0, Int(time.rounded(.down)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

private struct CoverTile: View {
    let album: LibraryAlbum
    let image: NSImage?
    let size: CGFloat

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .background(.black)
                    .clipped()
            } else {
                ZStack {
                    LinearGradient(colors: [Color(red: 0.29, green: 0.42, blue: 0.50), Color(red: 0.15, green: 0.19, blue: 0.27)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note")
                        .font(.system(size: 72, weight: .ultraLight))
                        .foregroundStyle(.white.opacity(0.56))
                    VStack {
                        Spacer()
                        Text(album.artist.uppercased())
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .tracking(1.5)
                            .foregroundStyle(.white.opacity(0.65))
                            .padding(.bottom, 18)
                    }
                }
            }
            LinearGradient(colors: [.clear, .black.opacity(0.34)], startPoint: .center, endPoint: .bottom)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.2), lineWidth: 1))
        .accessibilityLabel("\(album.title) by \(album.artist)")
    }
}

private struct CoverReflectionTile: View {
    let album: LibraryAlbum
    let image: NSImage?
    let size: CGFloat
    var showsReflection = true
    var motionArtworkPageURL: URL?
    var showsMotionArtwork = false
    var isPlaying = false

    var body: some View {
        VStack(spacing: 0) {
            CoverTile(album: album, image: image, size: size)
                .overlay {
                    if showsMotionArtwork {
                        AlbumMotionArtworkView(album: album, knownPageURL: motionArtworkPageURL, isPlaying: isPlaying)
                            .id(album.id)
                            .frame(width: size, height: size)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            if showsReflection {
                Group {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: size, height: size)
                            .background(.black)
                            .clipped()
                            .scaleEffect(x: 1, y: -1)
                    } else {
                        CoverTile(album: album, image: nil, size: size)
                            .scaleEffect(x: 1, y: -1)
                    }
                }
                .frame(width: size, height: size * 0.38, alignment: .top)
                .clipped()
                .mask(LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.30), location: 0),
                        .init(color: .white.opacity(0.08), location: 0.55),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ))
            } else {
                Color.clear.frame(width: size, height: size * 0.38)
            }
        }
        .frame(width: size, height: size * 1.38, alignment: .top)
    }
}

private struct AlbumMotionArtworkView: View {
    let album: LibraryAlbum
    let knownPageURL: URL?
    let isPlaying: Bool
    @State private var resolvedPageURL: URL?

    var body: some View {
        OfficialMotionArtworkView(albumPageURL: knownPageURL ?? resolvedPageURL, isPlaying: isPlaying)
            .task(id: album.id) {
                guard knownPageURL == nil else { return }
                let url = await AlbumPageLookup.shared.pageURL(title: album.title, artist: album.artist)
                guard !Task.isCancelled else { return }
                resolvedPageURL = url
            }
    }
}

private struct AccentCapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .background(LinearGradient(colors: [Color(red: 0.98, green: 0.42, blue: 0.30), Color(red: 0.79, green: 0.24, blue: 0.35)], startPoint: .topLeading, endPoint: .bottomTrailing), in: Capsule())
            .opacity(configuration.isPressed ? 0.76 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }
}

private struct QuietCapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.white.opacity(configuration.isPressed ? 0.14 : 0.08), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.11), lineWidth: 1))
    }
}

private struct TrackRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 7).fill(.white.opacity(configuration.isPressed ? 0.12 : 0.04)))
            .contentShape(Rectangle())
    }
}

private struct SilverSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.background {
            if opaque || contrast == .increased {
                shape.fill(Color(white: 0.105))
                    .overlay(shape.strokeBorder(.white.opacity(0.55), lineWidth: 1))
            } else {
                shape.fill(.regularMaterial)
                    .overlay(shape.fill(LinearGradient(
                        colors: [.white.opacity(0.10), .black.opacity(0.15), .black.opacity(0.06)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)))
                    .overlay(shape.strokeBorder(LinearGradient(
                        colors: [.white.opacity(0.48), .white.opacity(0.09), .white.opacity(0.26)],
                        startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.9))
            }
        }
        .shadow(color: .black.opacity(0.28), radius: 16, y: 7)
    }
}

private struct TransportButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white.opacity(configuration.isPressed ? 0.55 : 0.84))
            .frame(width: 32, height: 36)
            .buttonStyle(.plain)
    }
}

private struct TrackpadSwipeMonitorView: NSViewRepresentable {
    let onSwipe: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSwipe: onSwipe)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.start()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onSwipe = onSwipe
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        var onSwipe: (Int) -> Void
        private var monitor: Any?
        private var accumulatedX: CGFloat = 0
        private var accumulatedY: CGFloat = 0
        private var didTrigger = false
        private var lastScrollTimestamp: TimeInterval = 0

        init(onSwipe: @escaping (Int) -> Void) {
            self.onSwipe = onSwipe
        }

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.handle(event)
                return event
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handle(_ event: NSEvent) {
            guard event.hasPreciseScrollingDeltas,
                  let eventWindow = event.window,
                  eventWindow == NSApp.keyWindow else { return }

            // Momentum belongs to the same gesture and must not start another transition.
            guard event.momentumPhase.isEmpty else { return }

            if event.phase.contains(.began) || event.timestamp - lastScrollTimestamp > 0.18 {
                accumulatedX = 0
                accumulatedY = 0
                didTrigger = false
            }
            lastScrollTimestamp = event.timestamp

            accumulatedX += event.scrollingDeltaX
            accumulatedY += event.scrollingDeltaY

            if !didTrigger,
               abs(accumulatedX) >= 34,
               abs(accumulatedX) > abs(accumulatedY) * 1.25 {
                didTrigger = true
                let direction = accumulatedX < 0 ? 1 : -1
                DispatchQueue.main.async { [weak self] in self?.onSwipe(direction) }
            }

            // Keep didTrigger set through the end of this gesture. A new .began
            // event (or a separate gesture after a pause) resets it above.
        }
    }
}
