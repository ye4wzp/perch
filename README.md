<p align="center"><img src="Resources/AppIcon.png" width="128" alt="Perch icon"></p>
<h1 align="center">Perch</h1>
<p align="center">轻量原生 macOS 菜单栏工具：图标收纳 + 聚合面板 + 系统功耗/SMC 监控 + 防休眠控制。</p>
<p align="center">A lightweight native Swift macOS menu bar manager with rule-based pinning, popover bar, SMC/power telemetry, and sleep control (~0.011% idle CPU).</p>
<p align="center">
  <a href="https://github.com/ye4wzp/perch/actions/workflows/build.yml"><img src="https://github.com/ye4wzp/perch/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <a href="https://github.com/ye4wzp/perch/releases/latest"><img src="https://img.shields.io/github/v/release/ye4wzp/perch?style=flat-square" alt="Release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-111827?style=flat-square" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-Native-F05138?style=flat-square" alt="Swift">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-64748B?style=flat-square" alt="MIT License"></a>
</p>
<p align="center"><img src="docs/media/hero-cover.png" width="860" alt="Perch — macOS Menu Bar"></p>

## 它能做什么

Perch 走 Developer ID / 本地直分发路线（非 App Store 沙盒），纯原生 Swift + SwiftUI + AppKit 打造，把三类高频菜单栏需求合一，**空闲态 90 秒仅消耗 ~0.01 秒 CPU（≈0.011%）**：

### 1. 菜单栏图标收纳与规则引擎
- **两级隐藏区**：点击图标折叠/展开隐藏区，`⌥ + 点击` 展开「始终隐藏」区；也可按住 `⌘` 自由拖动图标。
- **常驻名单是规则而非快照**：启动时与检测到新图标时自动归位，彻底解决「App 没有 `autosaveName`、每次重启图标就掉回隐藏区」的痛点。
- **独立聚合浮动面板（PerchBar）**：开启后点击 Perch 不再撑开菜单栏，而在下方弹出浮动条显示隐藏图标截图，支持左键与右键 / `⌃ + 点击` 转发，连小红点角标都完整保留。
- **按显示器配置自动切换 Profile**：按各屏幕显示器 UUID 自动保存并切换常驻名单（插拔外接屏延迟 2 秒平滑切换，新配置继承不清空），多显示器图标自动按屏过滤。
- **贴心防误触**：指针停留在菜单栏、聚合面板或设置窗口打开时不会自动收起；首次启动不折叠，避免图标突然全部消失。

### 2. 原生系统功耗与硬件监控仪表盘
- **8 个独立可选状态栏模块**：功率（整机负载 / 电池端口 / 电源输入）、CPU、SMC 温度、风扇转速、内存 & Swap、GPU、网络、磁盘——全部可自由开关，且默认自动落在常驻区右侧，不会被收纳遮挡。
- **点击展开实时仪表盘**：支持功率 / CPU / 温度 / GPU / 内存实时折线图、电池健康度与循环次数、耗电 Top 进程排行、以及当前阻止系统休眠的进程断言列表。

### 3. 原生防休眠与合盖控制
- **保持亮屏（Keep Display Awake）**：基于原生 `IOPMAssertion`，无需 `sudo`；支持 30 分钟 / 1 小时 / 2 小时 / 一直保持，并带**低电量自动释放保护**。
- **合盖不休眠（Lid-Closed No Sleep）**：通过 `pmset -a disablesleep 1/0` 配合系统原生 Touch ID / 密码授权实现真合盖运行，退出应用时可选自动恢复系统默认休眠策略。

## 构建与运行

需要 macOS 14+ 与 Xcode / Swift 6 工具链：

```sh
./Scripts/bundle.sh      # → build/Perch.app（自动构建 universal 并用钥匙串证书签名）
open build/Perch.app
```

> 也可以直接从 [Releases](https://github.com/ye4wzp/perch/releases/latest) 下载预构建应用包（未公证的 ad-hoc 签名首次打开需在“系统设置 → 隐私与安全性”放行）。

### 权限说明

| 权限 | 用途 | 缺失后果 |
|---|---|---|
| 辅助功能 | 投递合成事件移动图标 | 无法移动图标或启用常驻归位 |
| 屏幕录制 | 读取 `kCGWindowName` 与聚合面板截图 | 同 App 多个状态项（如控制中心的电池/Wi-Fi/时钟）无法区分，聚合面板无法截图 |

- 基础的隐藏/显示折叠、系统监控仪表盘与防休眠**不需要上述权限**。
- 两者齐备才启用常驻名单。**名单在屏幕录制授予前不会初始化**——避免用 App 级粗身份建表，等标题可读时全部失配。

### 调试与诊断命令

```sh
Perch --dump-items                     # 列出所有状态栏图标：windowID / 归属 / title / 坐标 / 权限
Perch --move 电池 right HItem          # 把电池移到分隔符右边（设为常驻）
Perch --move SItem left 电池           # 把 Perch 自己的图标移到电池左边
Perch --capture-test /tmp/strip.png    # 捕获全部图标（含屏幕外隐藏项）并拼成校验长图
Perch --probe-sensors                  # 一次性探测本机电池功率 / CPU / SMC 温度 / 风扇 / GPU / 内存 / Top 进程
```

名称匹配窗口 `title`（`HItem` / `SItem` / `WiFi`）或 App 名（`电池` / `微信`）。移动结果由 AppKit 写回各自的 `Preferred Position`，重启后保持。

查看运行期日志（移动失败、`enforce` 中止、Profile 切换、权限判定）：

```sh
log stream --predicate 'subsystem == "dev.local.perch"'            # 实时流
log show --last 1d --predicate 'subsystem == "dev.local.perch"'    # 回溯
```

## 底层实现机制

### 1. 零权限折叠原理

菜单栏状态项从右向左排布，`preferredPosition` 越大越靠左：

```
[ 始终隐藏项 ] AH · [ 隐藏项 ] H · [ 常驻项 ] S
   position 2          position 1        position 0
```

把分隔符 `NSStatusItem.length` 设为 `10_000`，其左侧所有图标会被**物理挤出屏幕左边缘**——无需任何系统权限。展开态分隔符必须设 `image = nil` 且 `cell.isEnabled = false`，否则会露出 10000pt 宽的高亮按钮。

分隔符有三种形态（`ControlItem.Presentation`）：`expanded`（10000pt 挤压）、`marker`（正常宽度显示箭头）、`discreet`（1pt 存在但不可见）。关闭「显示分隔符图标」用的是 `discreet` 而非移除状态项——移除会把底层窗口一起销毁，导致分区判定、常驻规则与聚合面板失去坐标锚点。

**折叠前必须确认自身图标在分隔符右侧**（`canCollapse`）：若顺序颠倒，10000pt 会把切换按钮自己也推出屏幕导致失联，因此顺序不对时宁可拒绝折叠。

### 2. 枚举与事件接力移动

- **枚举（`CGSPrivate.swift`）**：在 macOS 26 Tahoe 上，公开的 `CGWindowListCopyWindowInfo` 会把所有状态项报告为属于 Control Center（FB18327911），拿不到真实 owner PID；因此走私有 `CGSGetProcessMenuBarWindowList` + 批量 `CGWindowListCreateDescriptionFromArray`（过滤 `kCGWindowLayer == kCGStatusWindowLevel` 与外接屏断开残留的空 title 窗口，并按显示器边界做多屏过滤）。
- **合成拖拽移动（`MenuBarItemMover`）**：合成 `⌘ + 左键拖拽`，落点靠事件字段 `windowID`（`0x33`）、`mouseEventWindowUnderMousePointer`、`eventTargetUnixProcessID` 路由，无需移动真实鼠标指针；通过**事件接力（`relay`）**投递（目标进程 tap → session tap → `postToPid`），确保不被 WindowServer 忽略，失败时必补发原位抬起防止卡死。

### 3. 聚合面板截图与点击转发

- **屏幕外截图（`ScreenCapture`）**：`ScreenCaptureKit` 无法捕获屏幕外窗口，因此通过间接协议调用 `CGWindowListCreateImageFromArray` 捕获隐藏图标（完整保留角标），并按菜单栏厚度居中裁切统一排版。
- **点击转发（`MenuBarController.activate`）**：支持左键与右键 / `⌃ + 点击`。点击时临时将图标归位到分隔符右侧 → 触发点击 → 监测菜单窗口关闭后再移回隐藏区，期间屏蔽 `enforce()` 防止规则引擎抢移。

> 已知边界：若目标 App 使用 `NSPopover` 而非 `NSMenu`，菜单层级检测可能无法感知其关闭时机而提前移回。

### 4. 极低开销（~0.011% 空闲 CPU）的三要素

1. **批量枚举**：`CGWindowListCreateDescriptionFromArray` 单次批量描述全部窗口，避免逐窗口 IPC 往返。
2. **进程级缓存屏幕录制权限检测**：授权在重启前不生效，按生命周期缓存避免重复查询。
3. **廉价变更门控**：轮询仅先用 `CGSGetProcessMenuBarWindowList` 比对窗口 ID 集合，变化时才构造 `MenuBarItem`；既省 CPU，又避免稳态触碰窗口标题读取（不反复点亮系统屏幕录制指示灯）。

## 签名与 TCC 权限（开发必读）

ad-hoc 签名每次重编译都会变化，**会导致 macOS TCC 静默作废已授予的辅助功能 / 屏幕录制权限**（系统设置里的开关看似仍开着，实际已失配）。

`Scripts/bundle.sh` 会自动选取钥匙串里第一张可用的代码签名证书（如 Apple Development），签出的 Designated Requirement 不含 `cdhash`，重建后权限自动保留；无证书时回退到 ad-hoc 并给出提示。也可通过 `PERCH_SIGN_IDENTITY` 环境变量指定证书。

若遇到权限失配，执行以下命令清理旧 TCC 记录后重新授权即可：

```sh
tccutil reset Accessibility dev.local.perch
tccutil reset ScreenCapture dev.local.perch
```

## License

[MIT](LICENSE) © 2026 ye4wzp
