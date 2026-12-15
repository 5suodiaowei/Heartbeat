# bilalgursen/liquid-glass（GlassButton）

- 仓库：[bilalgursen/liquid-glass](https://github.com/bilalgursen/liquid-glass)
- 文档：https://liquidglass.onemorethink.dev/docs/button
- 许可证：MIT（Copyright (c) 2026 Bilal Abdullah Gürşen），见上游 [LICENSE](https://github.com/bilalgursen/liquid-glass/blob/main/LICENSE)
- 在 Heartbeat 中的位置：`Sources/Coda/Features/Pages/SplashCoverWallView.swift` 的 `SplashGlassButton`（开屏「音乐」按钮）；底栏透镜同源，见该文件与 `ExpandableGlassTabBar.swift` 注释。

## 改编说明

原版是 React + WebGL2：`glass-button.tsx` 本体只挂 `GlassLayer`，动效在 `glass-layer.tsx` 与 `engine.ts`。Heartbeat 是原生 SwiftUI，没有搬 WebGL 折射，改用系统 clear interactive 液态玻璃盖在封面墙上折弯身后封面，折弯强度由系统决定；动效参数照源码移植：

- 按下撑大 1.08（`PRESS_SCALE`），弹簧 ω16/ζ0.6（`SPRINGS.press`，换算 response 2π/16≈0.39）。
- 按住拖动走 `PULL`：大玻璃（长边 >72）手指探出边缘的部分经橡皮筋（resistance 0.55、上限 `min(10, 3+0.04×长边)`）拉着按钮跟随；沿拉力方向拉伸（stretch 0.5、封顶 stretchMax 0.12），横向按平方根变薄；跟随弹簧无回弹（follow 0.18+5e-4×长边）。
- 松手果冻弹回（release 0.5s、releaseBounce 0.42 → ζ0.58）并进主页，只触发一次。
- Reduce Motion 时不撑大、不拉伸，松手直接进主页。

## 许可证

MIT 代码可并入本项目，版权与许可声明保留在本文件与 `SplashCoverWallView.swift` 的注释里。
