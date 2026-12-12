# komako-workshop/stringers（弧光海报引导流）

- 仓库：[komako-workshop/stringers](https://github.com/komako-workshop/stringers)，动效库 [stringers.io/motion](https://stringers.io/motion/)
- 参考实现：`living-posters-carousel.swift`（弧光海报引导流 Living Posters Carousel），2026-12-12 读取
- 许可证：MIT
- 在 Heartbeat 中的位置：`Sources/Coda/Features/Pages/SplashCoverWallView.swift`（冷启动开屏封面墙），接入点 `Sources/Coda/Features/IOSMainWindow.swift`（`splashDismissed` overlay）

## 改编说明

原版是倾斜漂移的海报墙：海报由 Metal fragment shader 逐像素程序绘制，零图片素材，带扫光、呼吸光晕和拖拽惯性。Heartbeat 的开屏墙换成真实歌曲封面（未登录用热门/推荐歌单封面，已登录用最近播放封面），所以没有搬 Metal shader，改用 SwiftUI 视图 + 现有 `ImageCache` 渲染封面；保留原版的动效参数：

- 墙倾斜 -0.165 rad（-9.45°），卡片 pitch 150pt，行间交错 57pt，相邻行反向漂移（600pt / 22s 一周期）。
- 扫光周期 5.5s（原版 `kLoop`），斜向光带扫过整墙。
- 拖拽惯性衰减 `exp(-2.6t)`，松手速度用预测落点估算（iOS 16 没有 `DragGesture.Value.velocity`）。
- 入场弹簧 response 0.8 / damping 0.85，按钮按压弹簧 response 0.22–0.3 / damping 0.45–0.7。
- 封面是方图（原版海报 138×184），行距 pitchY 由 196 收紧到 172；背景改为跟随系统深浅色（浅色白、深色黑），原版深紫底和 CTA 按钮没有使用，按钮换成霓虹呼吸黑白胶囊。

## 许可证

MIT 代码可并入 AGPL-3.0 项目，版权与许可声明保留在 `SplashCoverWallView.swift` 文件头的注释里。
