// SPDX-License-Identifier: GPL-3.0-only
// Adapted from Upstream 4934cc9 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
// The upstream version reads `AppSettings` from the environment; this one
// reads Heartbeat's `SettingsManager`. The flowing-light style is Coda's
// fluid background, which follows the music's onsets.

import SwiftUI

struct PlayerAppearanceSettingsView: View {
    @EnvironmentObject private var settings: SettingsManager

    var body: some View {
        Form {
            Section {
                Picker(
                    String(localized: "播放器样式"),
                    selection: $settings.playerStyle
                ) {
                    ForEach(PlayerStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .onChange(of: settings.playerStyle) { _ in ButtonHaptics.tap() }
            } header: {
                Text("样式", comment: "Player appearance style section")
            } footer: {
                Text("年代穿越是黑胶、磁带、CD、iPod 随年份拨盘变形的播放页，竖屏生效。")
            }

            Section {
                Picker(
                    String(localized: "背景样式"),
                    selection: $settings.playerBackgroundStyle
                ) {
                    ForEach(PlayerBackgroundStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .onChange(of: settings.playerBackgroundStyle) { _ in ButtonHaptics.tap() }

                valueSlider(
                    title: String(localized: "背景色彩"),
                    value: settings.playerBackgroundStyle == .blurredArtwork
                        ? $settings.playerBackgroundSaturation
                        : $settings.flowingLightSaturation,
                    range: 0...2.0,
                    step: 0.05,
                    valueText: percentText(settings.playerBackgroundStyle == .blurredArtwork
                        ? settings.playerBackgroundSaturation
                        : settings.flowingLightSaturation)
                )

                if settings.playerBackgroundStyle == .blurredArtwork {
                    valueSlider(
                        title: String(localized: "背景模糊"),
                        value: $settings.playerBackgroundBlur,
                        range: 0...140,
                        step: 5,
                        valueText: "\(Int(settings.playerBackgroundBlur))"
                    )
                }

                Toggle(
                    String(localized: "暂停时缩小封面"),
                    isOn: $settings.shrinksPausedArtwork
                )
                .onChange(of: settings.shrinksPausedArtwork) { _ in ButtonHaptics.tap() }

                Picker(
                    String(localized: "封面过渡样式"),
                    selection: $settings.coverTransitionStyle
                ) {
                    ForEach(CoverTransitionStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .onChange(of: settings.coverTransitionStyle) { _ in ButtonHaptics.tap() }

                if settings.coverTransitionStyle == .ripple2 {
                    valueSlider(
                        title: String(localized: "水波纹强度"),
                        value: $settings.ripple2Strength,
                        range: 0...60,
                        step: 1,
                        valueText: "\(Int(settings.ripple2Strength))"
                    )
                    valueSlider(
                        title: String(localized: "水波纹密度"),
                        value: $settings.ripple2Density,
                        range: 5...40,
                        step: 1,
                        valueText: "\(Int(settings.ripple2Density))"
                    )
                    valueSlider(
                        title: String(localized: "水波纹时长"),
                        value: $settings.ripple2Duration,
                        range: 0.5...4.0,
                        step: 0.1,
                        valueText: String(format: "%.1f秒", settings.ripple2Duration)
                    )
                    valueSlider(
                        title: String(localized: "水波纹柔和度"),
                        value: $settings.ripple2Softness,
                        range: 0...200,
                        step: 5,
                        valueText: "\(Int(settings.ripple2Softness))"
                    )
                }
            } header: {
                Text("背景与封面", comment: "Player appearance background section")
            } footer: {
                Text(backgroundFooter)
            }

            Section {
                Picker(
                    String(localized: "屏幕常亮"),
                    selection: $settings.playerScreenAwakeMode
                ) {
                    ForEach(PlayerScreenAwakeMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .onChange(of: settings.playerScreenAwakeMode) { _ in ButtonHaptics.tap() }
            } header: {
                Text("屏幕", comment: "Player appearance screen section")
            } footer: {
                Text("决定竖屏播放器何时阻止自动锁屏；横屏天际歌词使用独立设置。")
            }
        }
        .navigationTitle(String(localized: "播放器界面"))
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
    }

    private var backgroundFooter: String {
        switch settings.playerBackgroundStyle {
        case .flowingLight:
            String(localized: "流动光影是封面驱动的流体背景，随音乐节拍起伏；色彩滑杆实时生效。效果遵循系统的“减少动态效果”设置。")
        case .blurredArtwork:
            String(localized: "Apple Music 保留原有背景效果。背景选项会实时生效。")
        }
    }

    private func percentText(_ value: Double) -> String {
        String(format: "%.0f%%", value * 100)
    }

    private func valueSlider(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        valueText: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(title, value: valueText)
            Slider(value: value, in: range, step: step)
                .accessibilityLabel(title)
                .accessibilityValue(valueText)
        }
    }
}
