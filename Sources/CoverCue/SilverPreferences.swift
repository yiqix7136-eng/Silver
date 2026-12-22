import AppKit
import SwiftUI

@MainActor
final class SilverPreferences: ObservableObject {
    static let shared = SilverPreferences()

    @Published var progressOnHover: Bool {
        didSet { UserDefaults.standard.set(progressOnHover, forKey: "SilverProgressOnHover") }
    }
    @Published var controlsAutoHideEnabled: Bool {
        didSet { UserDefaults.standard.set(controlsAutoHideEnabled, forKey: "SilverControlsAutoHideEnabled") }
    }
    @Published var controlsFadeSeconds: Double {
        didSet { UserDefaults.standard.set(controlsFadeSeconds, forKey: "SilverControlsFadeSeconds") }
    }
    @Published var touchBarCoverIdleSeconds: Double {
        didSet { UserDefaults.standard.set(touchBarCoverIdleSeconds, forKey: "SilverTouchBarCoverIdleSeconds") }
    }
    @Published var wallAutoScrollEnabled: Bool {
        didSet { UserDefaults.standard.set(wallAutoScrollEnabled, forKey: "SilverWallAutoScrollEnabled") }
    }
    @Published var wallScrollSpeed: Double {
        didSet { UserDefaults.standard.set(wallScrollSpeed, forKey: "SilverWallScrollSpeed") }
    }
    @Published var quickSkip: Bool {
        didSet { UserDefaults.standard.set(quickSkip, forKey: "SilverQuickSkip") }
    }
    @Published var prefersSystemMusic: Bool {
        didSet { UserDefaults.standard.set(prefersSystemMusic, forKey: "SilverPrefersSystemMusic") }
    }

    private init() {
        let defaults = UserDefaults.standard
        progressOnHover = defaults.object(forKey: "SilverProgressOnHover") as? Bool ?? true
        controlsAutoHideEnabled = defaults.object(forKey: "SilverControlsAutoHideEnabled") == nil
            ? true : defaults.bool(forKey: "SilverControlsAutoHideEnabled")
        controlsFadeSeconds = defaults.object(forKey: "SilverControlsFadeSeconds") == nil
            ? 2.4 : min(15, max(1, defaults.double(forKey: "SilverControlsFadeSeconds")))
        touchBarCoverIdleSeconds = defaults.object(forKey: "SilverTouchBarCoverIdleSeconds") == nil
            ? 30 : min(180, max(5, defaults.double(forKey: "SilverTouchBarCoverIdleSeconds")))
        wallAutoScrollEnabled = defaults.object(forKey: "SilverWallAutoScrollEnabled") == nil
            ? true : defaults.bool(forKey: "SilverWallAutoScrollEnabled")
        wallScrollSpeed = defaults.object(forKey: "SilverWallScrollSpeed") == nil
            ? 12 : min(40, max(4, defaults.double(forKey: "SilverWallScrollSpeed")))
        quickSkip = defaults.object(forKey: "SilverQuickSkip") as? Bool ?? true
        prefersSystemMusic = defaults.bool(forKey: "SilverPrefersSystemMusic")
    }
}

struct SilverSettingsView: View {
    @ObservedObject var controller: MusicController
    @ObservedObject private var preferences = SilverPreferences.shared

    var body: some View {
        Form {
            Toggle("只显示有封面的专辑", isOn: Binding(
                get: { controller.onlyWithCovers }, set: { controller.setOnlyWithCovers($0) }))
            Text(controller.checkingCovers ? "正在检查封面…" :
                "显示 \(controller.albums.count) 张专辑 · \(controller.totalTrackCount) 首歌曲")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("已隐藏的无法播放歌曲") {
                Text("\(controller.hiddenTrackCount) 首").monospacedDigit()
                Button("全部恢复") { controller.restoreHiddenTracks() }
                    .disabled(controller.hiddenTrackCount == 0)
            }
            Toggle("快速跳过内置播放器和本地都无法播放的歌曲", isOn: $preferences.quickSkip)
                .disabled(preferences.prefersSystemMusic)
            Toggle("优先用系统“音乐”播放", isOn: $preferences.prefersSystemMusic)
            Toggle("仅在鼠标悬停于底部播放栏时显示进度条", isOn: $preferences.progressOnHover)
            Toggle("不操作时隐藏顶部切换与底部播放条", isOn: $preferences.controlsAutoHideEnabled)
            LabeledContent("隐藏等待时间") {
                Slider(value: $preferences.controlsFadeSeconds, in: 1...15, step: 0.5)
                    .frame(width: 230)
                Text(preferences.controlsFadeSeconds.formatted(.number.precision(.fractionLength(1))) + " 秒")
                    .monospacedDigit()
                    .frame(width: 55, alignment: .trailing)
            }
            .disabled(!preferences.controlsAutoHideEnabled)
            Toggle("封面墙自动滚动", isOn: $preferences.wallAutoScrollEnabled)
            LabeledContent("封面墙滚动速度") {
                Slider(value: $preferences.wallScrollSpeed, in: 4...40, step: 2)
                    .frame(width: 230)
                Text("\(Int(preferences.wallScrollSpeed)) 点/秒")
                    .monospacedDigit()
                    .frame(width: 70, alignment: .trailing)
            }
            .disabled(!preferences.wallAutoScrollEnabled)
            LabeledContent("触控栏封面闲置关闭") {
                Slider(value: $preferences.touchBarCoverIdleSeconds, in: 5...180, step: 5)
                    .frame(width: 230)
                Text("\(Int(preferences.touchBarCoverIdleSeconds)) 秒")
                    .monospacedDigit()
                    .frame(width: 55, alignment: .trailing)
            }
            Text("触控栏封面到时直接关闭；点击、滚动或按键操作窗口时重新显示。窗口最小化时显示可读取的本地歌词，否则显示歌曲名和艺人。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Silver \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: 500, height: 540)
    }
}
