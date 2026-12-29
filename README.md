# LCFloatingMenu · 隐藏与手势增强版

[![Build LCFloatingMenu.dylib](https://github.com/ifeelok/LCFloatingMenu/actions/workflows/build.yml/badge.svg)](https://github.com/ifeelok/LCFloatingMenu/actions/workflows/build.yml)

在原版 **LCFloatingMenu** 的多任务管理之上，补上「可隐藏」与「手势呼出 / 隐藏」能力：默认展示微珠，随时可以隐藏，用同一手势再次呼出；隐藏时不抢触摸、不遮挡画面、不干扰客体 App 与宿主手势。

本仓库只做这两点增强，**原版的多任务引擎、抽屉、任务切换器、自适应布局、自动画中画等全部保留原样**。

## 上游项目

| 上游仓库 | 取自哪里 / 用途 | 许可 |
| --- | --- | --- |
| [dompling/LC-SS-widget-export](https://github.com/dompling/LC-SS-widget-export)（`lcss-original` 分支，1.0.49） | `LCFloatingMenu/LCFloatingMenu.m`、`LCOrbit/Core/`、`LCOrbit/SDK/` —— 菜单本体与 LCOrbit 多任务引擎 | AGPL-3.0 |
| [123huaiyy/LCQuickSwitcher](https://github.com/123huaiyy/LCQuickSwitcher) | `LCFloatingMenu/FMVisibilityGesture.m` —— 已验证的被动多点触控手势引擎，以「仅手势模式」编入，不创建它的悬浮球与面板 | MIT |

运行环境为 [LiveContainer](https://github.com/LiveContainer/LiveContainer)（含 LiveProcess 扩展）。感谢以上原作者的实现。

## 新增能力

**隐藏逻辑**
- 默认展示微珠，安装即可见；隐藏是主动选项，不会一装上就找不到入口。
- 新增 `orbHidden`、`startHidden`、`gestureVisibilityEnabled`、`triggerMode` 偏好；统一显隐判定 `FMFloatingMenuVisible()` 接入 `draw` / 设置页 / 刷新与配置变化。
- 隐藏时只移除微珠与抽屉，overlay 的 pass-through 窗口保持挂载，手势接收不中断。
- 显隐切换由实际微珠视图驱动，显式幂等落地，绕过抽屉变形 / 拖动等进行态守卫；从旧版升级有一次 `visibilityDefaultsV2` 迁移清理遗留隐藏状态。

**呼出 / 隐藏手势**
- 复用 LCQuickSwitcher 真机验证过的手势引擎：`UIApplication` / `UIWindow` 的 `sendEvent:` 被动观察、强制 `UIView.multipleTouchEnabled`、被动手势识别器，**不消耗、不延迟、不修改任何客体触摸**。
- 支持 **双指双击 / 右侧滑入 / 组合（默认，前两者都可用） / 三指轻点**，再次执行相同手势即反向切换。
- **右缘单指长按 0.8 秒**：始终可用的独立通道，不受手势方式选择影响。LC 主界面由 SwiftUI 承载时，第二根手指的 touch 常被滚动/拖拽机制吃掉，双指手势可能收不到；单指长按不依赖多点触控投递，因此仍可靠生效。
- **隐藏与呼出不再对称**：隐藏仍受全部守卫约束（避免在半挂载状态下误隐藏）；**呼出方向无条件落地**——overlay 窗口若已被拆掉会先重建，设置页开着、系统菜单模式中等情况都不再阻止微珠回来，日志里以 `show rebuilt-ok` / `pending:menu-off` 标注。唯一仍然全局生效的开关是「手势呼出/隐藏」本身。
- 兼容规避：右滑起点落在微珠上视为正常拖动展开抽屉；不拦截长按，因此微珠长按进设置、宿主「数据管理」长按、无前台任务双指长按 1.2 秒恢复入口都不受影响。长按通道只作用于屏幕右缘 32pt 带内，且不会截获插件自身 overlay 窗口里的长按。

**设置页**
- 「显示与隐藏」分区提供 **隐藏微珠**、**启动时隐藏**、**手势呼出/隐藏** 三个开关与手势方式分段选择。

## 安装

1. 从 [Releases](https://github.com/ifeelok/LCFloatingMenu/releases) 下载 `LCFloatingMenu.dylib`，或取 [Actions](https://github.com/ifeelok/LCFloatingMenu/actions) 最新一次成功运行的 artifact（含 `SHA256SUMS.txt`）。
2. 导入 LiveContainer 的全局 `Tweaks`，执行 **Sign All Tweaks**，覆盖原版 `LCFloatingMenu.dylib`。
   - 较新的 LiveContainer 从 `<Tweaks 根目录>/global/` 读取全局 tweak（App Group 共享根与宿主私有根都适用）。把 dylib 放进 `global/` 子目录，客体 App 与宿主才会都加载到。
3. 客体 App 内由全局注入生效；若要在 **LC 主界面**也生效，需在 LiveContainer 开发者模式（设置里连点版本号 5 次）开启 **Load Tweaks to LiveContainer Itself**。
4. 配置沿用 `Documents/LCOrbit/config.json`，旧配置自动兼容。

## 使用

- 导入后微珠默认可见；点开后长按微珠可进入设置页。
- **隐藏**：设置页「隐藏微珠」开关，或执行当前手势方式（默认双指双击 / 右侧滑入）。
- **呼出**：执行同一手势即可，无需进设置。双指手势失灵时用**屏幕右缘单指长按 0.8 秒**（始终可用）。
- **保底恢复**（不依赖手势）：设置页开关、长按「数据管理」、无前台任务时双指长按 1.2 秒；或直接编辑 `Documents/LCOrbit/config.json`。

### 配置键

| 键 | 默认 | 说明 |
| --- | --- | --- |
| `LCFloatingMenu.orbHidden` | `false` | 当前是否隐藏微珠 |
| `LCFloatingMenu.startHidden` | `false` | 启动时隐藏 |
| `LCFloatingMenu.gestureVisibilityEnabled` | `true` | 是否允许手势切换显隐 |
| `LCFloatingMenu.triggerMode` | `2` | 0 双指双击 / 1 右侧滑入 / 2 组合 / 3 三指 |
| `LCGuestFloatingSwitcherTriggerV2` | `2` | 手势引擎实际读取的模式，设置页切换时同步写入 |

### 排查

`LCOrbitLog` 的 `visibility-gesture` 事件会记录 `hide`、`show`（可能带 `rebuilt-ok` / `rebuilt-failed` / `pending:menu-off` / `over-settings` 后缀），或 `skip:disabled`、`skip:no-window`、`skip:settings`、`skip:menu-off` 等隐藏方向的跳过原因；`visibility-trigger` 记录手势模式切换。
启动后约 3.5 秒会写一条 `gesture-diag`：`mode=手势方式 hooked=已挂钩窗口数 maxTouch=见过的最大同指数 via=最后触发来源 trig=触发次数 windows=各窗口类名:hooked/ignored/raw`。
判读方式：`maxTouch=1` 说明第二根手指从未送达（多点投递被上层吃掉，改用右缘长按）；`windows` 里主界面窗口是 `raw`/`ignored` 说明该窗口未被挂钩；有 `show` 事件但界面无变化才是视图落地问题。

## 构建

需要 macOS + Xcode（含 iPhoneOS SDK）：

```bash
bash scripts/build.sh
# 产物：dist/LCFloatingMenu.dylib、dist/SHA256SUMS.txt
```

脚本串起静态回归检查（`scripts/verify_visibility.py`）、clang 编译、ad-hoc 签名、Mach-O 校验（`scripts/verify_macho.py`）与 SHA256 生成。产物为 thin arm64、iOS 16.0+、`MH_DYLIB`、`@rpath/LCFloatingMenu.dylib`，仅依赖 Apple 系统框架。

**CI**：`.github/workflows/build.yml` 在 `macos-latest` 上，由 push / PR / `v*` tag / 手动触发自动编译，上传 dylib 与校验和为 artifact（保留 30 天）；推送 `v*` tag 会自动创建 Release 并附上产物。

## 许可

- 本仓库主体（含 `LCOrbit/Core` 与 `LCFloatingMenu.m`）沿用上游 **AGPL-3.0**，见 `LICENSE-AGPL-3.0.txt`。
- `LCFloatingMenu/FMVisibilityGesture.m` 沿用 **MIT**，见 `LICENSE-MIT-LCQuickSwitcher.txt`。
- 对外分发编译产物时，需按 AGPL-3.0 提供对应源码。
