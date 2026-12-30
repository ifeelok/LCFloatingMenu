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
- 支持 **双指双击 / 右侧滑入 / 右缘长按 / 三指轻点 / 组合**，再次执行相同手势即反向切换。**组合 = 全部方式同时可用**（双指双击 + 右侧滑入 + 右缘长按 + 三指轻点），分段选择里排在最后。组合模式下三指和弦由独立状态机追踪，与双击机互不干扰。
- **右缘单指长按 0.8 秒**：与其它方式相同的呼出/隐藏通道，也是分段选择中的一项（含在组合内）。它不依赖多点触控投递——LC 主界面由 SwiftUI 承载时，第二根手指的 touch 常被滚动/拖拽机制吃掉，双指手势可能收不到；单指长按始终可靠。长按通道只作用于屏幕右缘 32pt 带内，不会截获插件自身 overlay 窗口里的长按。
- **显/隐切换均有触觉反馈**：微珠显示和隐藏时各给一次冲击反馈，力度由微珠设置中的「触觉反馈力度」滑杆统一控制（关 = 无反馈）。
- **隐藏与呼出不再对称**：隐藏仍受全部守卫约束（避免在半挂载状态下误隐藏）；**呼出方向无条件落地**——overlay 窗口若已被拆掉会先重建，设置页开着、系统菜单模式中等情况都不再阻止微珠回来，日志里以 `show rebuilt-ok` / `pending:menu-off` 标注。唯一仍然全局生效的开关是「手势呼出/隐藏」本身。
- 兼容规避：右滑起点落在微珠上视为正常拖动展开抽屉；不拦截长按，因此微珠长按进设置、宿主「数据管理」长按、无前台任务双指长按 1.2 秒恢复入口都不受影响。长按通道只作用于屏幕右缘 32pt 带内，且不会截获插件自身 overlay 窗口里的长按。
- **LiveProcess 客体（iOS 26+ 的全部客体）**：iOS 26 起没有 JIT，LC 只能用内置扩展 `LiveProcess.appex` 运行客体，**这是系统版本决定的，设置里没有开关**（本仓库 `8db9124` 首次引入该扩展）。屏幕上那颗珠由**宿主进程**绘制，因此插件不在客体进程里再挂一颗自己的珠。
- **客体手势 → 宿主切珠（单一真相源）**：客体进程里的插件只负责**识别手势**，识别成功后向共享配置写一个一次性 nonce（`LCFMBeadToggleNonce`）并发 Darwin 通知 `com.kdt.livecontainer.fmbead.toggle`；**宿主**收到后翻转它自己的 `orbHidden` 并落地。客体**不再保存自己的显隐状态**——两份“是否隐藏”必然打架（在主界面隐藏后进入 App，客体用自己过期的值一恢复，珠子就自己冒回来了）。
  - nonce 只会被应用一次；宿主回到前台时补查一次（挂起期间发出的 Darwin 通知不会补投，否则会静默吞掉用户手势）。
  - **震动只在宿主真正翻转成功时发出**，所以“震了”从此等价于“切了”。
  - 日志：客体 `visibility-gesture guest-toggle-request nonce=xxxxxxxx via:X`；宿主 `guest-toggle-apply now=hidden|shown nonce=xxxxxxxx from=notify|foreground|startup win=<窗口类名>`。
  - 状态写在共享配置：`LCNativeBeadHiddenV1`（bool）+ `LCNativeBeadHiddenBundle`（作用域到具体客体），并用 Darwin 通知唤醒宿主立即重算。
  - **作用域是必须的**：隐藏状态只在「该客体正在前台」时生效，回到 LC 主界面自动恢复原有规则，不会把主界面的多任务行为一起改掉。
  - **显式选择优先**：在该客体范围内，用户的开关同时决定「隐藏」和「显示」两个方向；否则宿主的全屏微珠规则会让两者都判定为「抑制」，珠就再也唤不醒。
  - 设置页「显示与隐藏」分区有同名开关 **客体中隐藏 LC 微珠**，作为手势失效时的兜底出口。
  - 日志：客体侧 `visibility-gesture native-hide host-request bundle=… via:X`（只是请求，不代表已生效）；宿主侧 `native-bead-sync hide|show surface=found|none menu=fm|lc guest=…`（**这才是真实结果**）。

**设置页**
- 「显示与隐藏」分区提供 **隐藏微珠**、**启动时隐藏**、**手势呼出/隐藏** 三个开关与手势方式分段选择（顺序：双指双击 / 右侧滑入 / 右缘长按 / 三指 / 组合，组合在最后）。

## 安装

1. 从 [Releases](https://github.com/ifeelok/LCFloatingMenu/releases) 下载 `LCFloatingMenu.dylib`，或取 [Actions](https://github.com/ifeelok/LCFloatingMenu/actions) 最新一次成功运行的 artifact（含 `SHA256SUMS.txt`）。
2. 导入 LiveContainer 的全局 `Tweaks`，执行 **Sign All Tweaks**，覆盖原版 `LCFloatingMenu.dylib`。
   - 较新的 LiveContainer 从 `<Tweaks 根目录>/global/` 读取全局 tweak（App Group 共享根与宿主私有根都适用）。把 dylib 放进 `global/` 子目录，客体 App 与宿主才会都加载到。
3. 客体 App 内由全局注入生效；若要在 **LC 主界面**也生效，需在 LiveContainer 开发者模式（设置里连点版本号 5 次）开启 **Load Tweaks to LiveContainer Itself**。
4. 配置沿用 `Documents/LCOrbit/config.json`，旧配置自动兼容。

## 使用

- 导入后微珠默认可见；点开后长按微珠可进入设置页。
- **隐藏**：设置页「隐藏微珠」开关，或执行当前手势方式（默认双指双击 / 右侧滑入）。
- **呼出**：执行同一手势即可，无需进设置。双指手势失灵时用**屏幕右缘单指长按 0.8 秒**（默认组合模式下可用；它不依赖多点触控，最可靠）。
- **保底恢复**（不依赖手势）：设置页开关、长按「数据管理」、无前台任务时双指长按 1.2 秒；或直接编辑 `Documents/LCOrbit/config.json`。

### 配置键

| 键 | 默认 | 说明 |
| --- | --- | --- |
| `LCFloatingMenu.orbHidden` | `false` | 当前是否隐藏微珠。**会跨启动保留** |
| `LCFloatingMenu.startHidden` | `false` | 启动时隐藏：开启后每次进入 LC 都从隐藏开始（本次会话内仍可恢复） |
| `LCFloatingMenu.gestureVisibilityEnabled` | `true` | 是否允许手势切换显隐 |
| `LCFloatingMenu.triggerMode` | UI 序号 | 0 双指双击 / 1 右侧滑入 / 2 右缘长按 / 3 三指 / 4 组合（分段显示顺序） |
| `LCGuestFloatingSwitcherTriggerV2` | `2` | 手势引擎实际读取的模式：0 双指双击 / 1 右侧滑入 / 2 组合（全部方式）/ 4 三指 / 5 右缘长按 |
| `LCNativeBeadHiddenV1` | `false` | 共享配置。LiveProcess 客体里请求隐藏 **LC 自己那颗珠**（宿主应用） |
| `LCNativeBeadHiddenBundle` | 无 | 上一条的作用域客体 bundle id；缺失或不同则不生效 |
| `LCFMBeadToggleNonce` | 无 | 共享配置。客体内的手势 → 宿主的**一次切换请求**（不是状态） |
| `LCFMBeadToggleApplied` | 无 | 上一条已应用到哪个 nonce。**必须与请求同样持久**，否则每次启动都会重放上次请求、把「隐藏」抹成「显示」 |

### 显隐为什么曾经记不住

三处都会把 `orbHidden` 写回 `false`，任一存在就等于「隐藏永不持久」：

1. 挂载时的所谓「一次性迁移」块。它用 `BoolPref` 读自己的守卫，而快照里刚写的值读不到 → 反复触发。
2. 关闭「启动时隐藏」时连带 `SetPref(@"orbHidden", …)`，把手动隐藏一起抹掉。
3. 切换请求的 nonce 存在 App Group（**跨进程持久**），而「已应用」只记在进程内静态变量里。LC 重启后旧 nonce 又被当成新请求应用一次；此刻珠子尚未绘制，`toggleOrbHidden` 走「显示」分支并写入 `orbHidden=false`。

对应地：nonce 的「已应用」标记现在与请求同处持久域；「启动时隐藏」改为每次启动**向隐藏方向**播种一次；迁移块与反向写入删除。`scripts/verify_visibility.py` 逐条守住这四点。


### 排查

日志是**纯文本、逐行追加**，位于 App Group 共享目录（见下）。不再使用 JSON：旧实现每次写都要全量重序列化，且文件一旦超过上限，读取端直接判定无效并**从空数组重建**，等于静默丢掉全部历史，「记录比实际少」就是这么来的。

行格式（字段定宽、可直接 grep）：

```
2026-12-29 17:12:40.928 +0800  INFO  pid=18734 ctx=lc-host  diag-burst  B1 #1 fingers=2 ms=1042 maxX=371 win=UIWindow hit=UIView/mt1 hook=on via=app
2026-12-29 17:12:41.033 +0800  WARN  pid=18734 ctx=lc-host  diag-install  attempt=2 skipped=no-foreground-scene
```

- 时间是**本地时刻并带显式时区偏移**（`+0800`），不再有裸 `Z` 造成的“凌晨 4 点”误读
- 级别按事件名自动判定：`error/failed` → `ERROR`，`skip/reject/abort/blocked/cooldown/dedup/cap-reached/miss` → `WARN`，其余 `INFO`
- 每行末尾是该事件的 `key=value` 载荷，字典与数组会展开成一行
- 位置：App Group 的 `<AppGroup>/LiveContainer/logs/`。**唯一写入位置**，因为 LiveProcess 客体是独立沙盒、写不进插件自己的容器；导出会同时读取旧的容器路径，历史不丢
- **不轮转**：**每次打开 LC（宿主进程启动）就把日志清空从头记录**，文件第一行是 `# LCOrbit log - new host session, previous content cleared at startup`。LiveProcess 客体进程**绝不截断**，否则进 App 会把同一段会话抹掉
- 因此一次导出 = 本次 LC 会话的完整记录，不需要再去拼 `.1`
- 唯一的兜底：单个会话写超过 4MB 时，先写一行 `log-ceiling` 说明情况，然后停止追加（避免长期不关 LC 时无限增长）；除此之外只有设置页「清空」会删除

诊断汇聚器记录显隐链路的**每一个分支**，每条带 `通道字母+序号`，各通道封顶 80 条且超限时明确写 `cap-reached-after-80`。日常只保留有信息量的行：单指轻点、长按识别 arm、`miss-band`、`too-short`、抽屉类触觉审计**均已删除**（一次真实会话从 368 行降到 187 行）（“上限造成的静默”和“真的没发生”必须能区分）。

| 通道 | 事件 | 内容 |
| --- | --- | --- |
| `K` | `diag-attach` | 每个窗口是否挂钩、层级、挂了哪些识别器，以及跳过原因 |
| `B` | `diag-burst` | 每次触摸爆发：指数、持续毫秒、最大 x、事件数、落在哪个窗口、是否取消 |
| `H` | `diag-hold` | 右缘长按两条通道：`arm` / `fire=gr\|passive` / `abort=moved\|too-short\|cancelled\|plugin-window\|miss-band` |
| `S` | `diag-swipe` | 右滑两条通道：`arm` / `fire` / `abort=timeout\|direction` / `deduped` |
| `T` | `diag-tap` | 双指双击状态机：`tap1` / `fire` / `abort=moved\|extra-finger\|lift-gap\|drift` |
| `3` | `diag-three` | 三指轻点：`fire` / `abort` |
| `R` | `diag-landing` | 仅在「状态与画面矛盾」时记录（该显示却没有珠子 / 越界 / 被别的窗口盖住 / 该隐藏却还在） |
| `I` | `diag-install` | **每一次**挂载尝试与守卫结果（不再“每个原因只记一次”） |
| `C` | `diag-config` | 启动配置快照与该进程真实日志路径 |
| `Z` | `diag-summary` | 10/30/60/120/240/480 秒汇总，一次复现覆盖整段会话 |

`diag-summary` 里最关键的四个字段来自 swizzle **最外层**的无条件计数（在任何过滤之前）：`appEv` 本进程 `sendEvent:` 调用总数、`touchEv` 其中触摸事件数、`peak` 单事件见过的最大触点数、`winEv` UIWindow 层触摸事件数。若你做了 20 次手势而 `touchEv` 几乎不涨，说明事件属于另一个进程；若 `touchEv` 大涨而 `peak=1`，说明第二指被 UIKit 丢弃。

另有：`process-loaded`（构造函数写出，含 `pid`、`live=`、日志绝对路径）、`dylib-loaded`（含 `build=` 构建标识）、`visibility-gesture`（`hide`/`show` + `rebuilt-ok`/`rebuilt-failed`/`pending:menu-off` + `via:` + `scenes=`）、`native-bead-sync`（宿主侧 `hide|show surface=found|none menu=fm|lc guest=… from=notify|subview`）。

判读顺序建议：先看 `diag-burst` 有没有爆发（没有＝触摸没到插件）；再看 `diag-hold`/`diag-swipe`/`diag-tap` 的 `abort=` 是什么原因；有 `fire` 但无画面变化看 `diag-landing` 的 `orb=`/`inBounds`/`covers`；`diag-install` 说明为什么没挂上珠子；`native-bead-sync` 说明 LC 那颗珠是否真的被找到。

## 构建

需要 macOS + Xcode（含 iPhoneOS SDK）：

```bash
bash scripts/build.sh
# 产物：dist/LCFloatingMenu.dylib、dist/SHA256SUMS.txt
```

脚本串起静态回归检查（`scripts/verify_visibility.py`）、clang 编译、ad-hoc 签名、Mach-O 校验（`scripts/verify_macho.py`）与 SHA256 生成。产物为 thin arm64、iOS 16.0+、`MH_DYLIB`、`@rpath/LCFloatingMenu.dylib`，仅依赖 Apple 系统框架。

**CI**：`.github/workflows/build.yml` 在 `macos-latest` 上，**仅手动触发**（`workflow_dispatch`，可选填 `publish_tag` 顺带发布 Release），上传 dylib 与校验和为 artifact（保留 30 天）。GitHub 托管的 macOS 机时对本账号几乎分配不到，push / tag 自动触发只会排队到超时、在运行列表里留下形似构建失败的 `cancelled` 记录。

### 检查更新

更新来源固定为本仓库，且只在宿主（LC 主界面）执行：

- 列表：`https://api.github.com/repos/ifeelok/LCFloatingMenu/releases/latest`
- 安装包只接受 `https://github.com/ifeelok/LCFloatingMenu/releases/download/<tag>/LCFloatingMenu.dylib`，下载后经 SHA-256 校验、替换、重新签名，失败则回滚
- 仓库地址集中在 `LCOrbit/Core/LCOrbitGitHub.h` 的 `LCOrbitReleaseRepo`，检查、下载白名单、校验三处都由它拼出，不会再各指一处
- **本仓库是 public，所以 Token 只是可选优化**：Keychain 里存着一个不可用的 Token（未授权该组织、或 fine-grained Token 关掉了公开仓库读取）会让 GitHub 对**匿名也能成功**的请求回 403。现在带 Token 的 401/403 会**自动去掉凭据重试一次**，「GitHub 拒绝访问」不再因此卡死
- 反过来，若 403 其实是**额度**（无 Token 时按出口 IP 计 60 次/小时，共享网络很容易撞满），匿名重试无意义，因此直接报「额度已用尽 + 约 N 分钟后恢复 + 填 Token 可提高额度」。日志行 `update-check fail http=403 err=0 token=1 quota=0` 可区分两者

### 更新会写到哪

下载**不落临时文件**：字节在内存里累积（上限 32MB）→ 校验是 arm64 Mach-O dylib 且 `LC_ID_DYLIB == @rpath/LCFloatingMenu.dylib` → 比对 release 的 SHA-256 → 复制旧文件为 `.<uuid>.rollback` → 写 `.<uuid>.tmp` 后 `rename()` 原子替换 → 调 LC 原生 ZSign 签名并复核；任一步失败即回滚，回滚也失败则保留 `.rollback` 并把路径显示给你。全程只在宿主（LC 主界面）执行，只碰 LC 私有容器。

替换目标统一由 `+[LCOrbitPluginUpdater pluginDestinationPath]` 决定，**优先实际加载的那份**（`loadedPluginPath` 由 `dladdr` 取自身镜像地址，不靠猜）：

| 容器内布局 | 结果 |
| --- | --- |
| 只有 `Documents/Tweaks/global/…dylib` | 更新它（当前 LC 的唯一加载位置） |
| 只有 `Documents/Tweaks/…dylib` | 更新它（旧布局兜底） |
| 两处都有 | 更新 `global/` 那份，并提示另一份建议删除，否则版本长期分叉 |
| 都没有／目标是目录 | 拒绝安装并报出查找过的两个路径，不新建文件 |

此前这里写死为 `Documents/Tweaks/LCFloatingMenu.dylib`。LC 自 `cba0c3a` 起只扫 `<Tweaks 根>/global/`（`LCBootstrap.m:431` 与 `TweakLoader.m:94`），于是应用内更新必然失败：要么报「未找到微珠」（真实文件在 `global/` 里），要么「更新成功」而改的是根本不会被加载的那份。`host-ready` 日志行现在带 `loaded=` / `update-target=` / `duplicates=`，一眼能看出这次会改哪个文件。

Release 正文**必须**带这两行，否则客户端判定「发布信息不完整」而拒绝更新（`scripts/release_meta.sh` 生成，CI 的发布步骤会自动追加）：

```
FM_VERSION=1.2.2
FM_COMMIT=<构建所用的 40 位 commit>
```

`FM_MENU_VERSION`（`LCFloatingMenu.m`）与要发布的 tag 需同步递增；两者不一致时，用户会收到指向自身版本的更新提示。


## 许可

- 本仓库主体（含 `LCOrbit/Core` 与 `LCFloatingMenu.m`）沿用上游 **AGPL-3.0**，见 `LICENSE-AGPL-3.0.txt`。
- `LCFloatingMenu/FMVisibilityGesture.m` 沿用 **MIT**，见 `LICENSE-MIT-LCQuickSwitcher.txt`。
- 对外分发编译产物时，需按 AGPL-3.0 提供对应源码。
