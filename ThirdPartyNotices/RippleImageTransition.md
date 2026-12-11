# eujinco/ripple-image-transition

- 仓库：[eujinco/ripple-image-transition](https://github.com/eujinco/ripple-image-transition)
- 版本：`main`（2026-12-11 读取；commit 未记录——读取时 GitHub API 返回 403，未能确认当时 HEAD 的 commit）
- 许可证：MIT（Copyright Eujin Nam），见上游 [LICENSE](https://github.com/eujinco/ripple-image-transition/blob/main/LICENSE)
- 在 Coda 中的位置：`Sources/Coda/Features/Player/RippleCoverTransition.swift`，接入点 `Sources/Coda/Features/Player/IMusicPlayerPage.swift`（`adoptRippleArtwork`、封面过渡任务、`artworkView` 里的过渡层）

## 改编说明

原仓库是 SwiftUI + Metal 示例：点一张卡片，从点击处起水波纹并圆形揭示到下一张图。Heartbeat 最低支持 iOS 16，而原示例用的是 iOS 17 才有的 SwiftUI shader API（`ShaderLibrary`、`layerEffect`、`keyframeAnimator`），所以没有直接搬用：

- 两个 Metal 着色器（`Ripple.metal`、`TransitionReveal.metal`）的数学原样保留，合成进一个 fragment pass（揭示在新图上、水波纹在合成层上，顺序与原示例一致）；参数全部用原版默认值（水波纹时长 2.0、强度 25、密度 20、衰减 3.5、速度 1200；揭示时长 0.45、柔和 100），另保留了原示例的强度软上限（48，超了按 0.35 压缩）。
- 渲染改成 iOS 16 能用的直接 MetalKit 管线（`MTKView` + 运行时编译的 shader 源码字符串，沿用 `NowPlayingFluidBackground.swift` 的做法，不用 `.metal` 文件和 metallib）。
- 语义保留：一次过渡只取一个原点（自动切歌没有点按位置，原点取封面中心），水波纹和揭示从同一点开始；过渡没结束时新的触发不打断正在跑的过渡，最新封面记下来、等这次结束再过渡；新图只在揭示走完（0.45s）后才提交。
- 原示例自带的 sample media 不在 MIT 范围内，没有使用；过渡的两张图一律是 Heartbeat 自己的封面图。

## 许可证

MIT 代码可并入 AGPL-3.0 项目，版权与许可声明保留在 `RippleCoverTransition.swift` 文件头的注释里。
