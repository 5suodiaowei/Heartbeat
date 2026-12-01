// SPDX-License-Identifier: GPL-3.0-only
// Adapted from MeloX 4934cc9 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
// MeloX's version reads `AppSettings` from the environment; this one
// reads Heartbeat's `SettingsManager`. The flowing-light footer is
// reworded: Heartbeat has no beat-analysis pipeline, so the vignette
// follows the live bass level, not Onset/Beat/Downbeat triggers.

import SwiftUI

struct PlayerAppearanceSettingsView: View {
    @EnvironmentObject private var settings: SettingsManager

    var body: some View {
        Form {
            Section {
                Picker(
                    String(localized: "背景样式"),
                    selection: $settings.playerBackgroundStyle
                ) {
                    ForEach(PlayerBackgroundStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }

                valueSlider(
                    title: String(localized: "背景色彩"),
                    value: $settings.playerBackgroundSaturation,
                    range: 0.4...1.2,
                    step: 0.05,
                    valueText: percentText(settings.playerBackgroundSaturation)
                )

                if settings.playerBackgroundStyle != .blurredArtwork {
                    valueSlider(
                        title: String(localized: "动态速度"),
                        value:
                            $settings
                                .playerBackgroundMotionIntensity,
                        range: 0.4...1.4,
                        step: 0.1,
                        valueText: percentText(settings.playerBackgroundMotionIntensity)
                    )

                    if settings.playerBackgroundStyle == .flowingLight {
                        Toggle(
                            String(localized: "重拍暗角"),
                            isOn:
                                $settings
                                    .playerBackgroundBeatEffectsEnabled
                        )
                    } else {
                        Toggle(
                            String(localized: "随音乐响应"),
                            isOn:
                                $settings
                                    .playerBackgroundAudioResponseEnabled
                        )
                    }
                } else {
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
        case .appleMusicBackdrop:
            String(localized: "Apple Music 背景由公开的 SwiftUI 与 Metal API 实现；可选的音乐响应默认关闭，效果遵循“减少动态效果”和“调暗闪烁光线”设置。")
        case .flowingLight:
            String(localized: "流动光影会从封面提取颜色；100% 是增强后的流动基准。开启“重拍暗角”后会随音乐低音响应；效果遵循系统的“减少动态效果”和“调暗闪烁光线”设置。")
        case .blurredArtwork:
            String(localized: "模糊封面保留原有背景效果。背景选项会实时生效。")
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
