# Perch

macOS 菜单栏图标管理工具。Developer ID 直分发路线（非 App Store），因此可以使用私有 CGS API 与
CGEvent 合成，功能不受沙盒限制。

## 构建运行

```sh
./Scripts/bundle.sh      # → build/Perch.app（universal，用钥匙串中的证书签名）
open build/Perch.app
```

改名：`Package.swift`、`Resources/Info.plist`、`Scripts/bundle.sh` 三处的 `Perch` 字符串。

## 当前状态（Phase 1／2／2.5／3／5 已完成）

- 点击图标折叠/展开隐藏区，⌥ + 点击展开「始终隐藏」区
- 右键 / ⌃ + 点击 → **设置…**：勾选常驻图标、自动重新隐藏、分隔符显隐、开机启动
- **常驻名单是规则而不是快照**：启动时和检测到新图标时自动归位，
  修复「App 没有 autosaveName、每次重启图标都掉回隐藏区」
- 指针停留在菜单栏、或设置窗口开着时不会自动收起
- 首次启动不折叠，避免用户图标集体消失

也可以按住 ⌘ 拖动图标手动调整。

### 权限

| 权限 | 用途 | 缺失后果 |
|---|---|---|
| 辅助功能 | 投递合成事件 | 完全无法移动图标 |
| 屏幕录制 | 读 `kCGWindowName` | 同一 App 的多个图标塌缩成一个身份（控制中心的电池/Wi-Fi/时钟分不开） |

两者齐备才启用常驻名单。**名单在屏幕录制授予前不会初始化**——否则会用 App 级别的粗身份
建表，等 title 可读时全部失配，把用户刚设好的常驻图标又推回隐藏区。

基础的隐藏/显示不需要任何权限。

### 调试命令

```sh
Perch --dump-items                  # 列出所有图标：windowID / 归属 / title / 坐标 / 权限
Perch --move 电池 right HItem        # 把电池移到分隔符右边（＝设为常驻）
Perch --move SItem left 电池         # 把 Perch 自己的图标移到电池左边
```

名称匹配窗口 title（`HItem`/`SItem`/`WiFi`）或 App 名（`电池`/`微信`）。移动结果由 AppKit
写回各自的 `Preferred Position`，重启后保持。

运行期日志（移动失败、enforce 中止、Profile 切换、权限判定）：

```sh
log stream --predicate 'subsystem == "dev.local.perch"'            # 实时
log show --last 1d --predicate 'subsystem == "dev.local.perch"'    # 回溯（本机 log show 有时查不到 Default 级别，实时流可靠）
```

## 机制

菜单栏状态项从右向左排布，`preferredPosition` 越大越靠左：

```
[ 始终隐藏项 ] AH · [ 隐藏项 ] H · [ 常驻项 ] S
   position 2          position 1        position 0
```

把某个分隔符的 `NSStatusItem.length` 设成 `10_000`，它左边的所有图标会被**物理挤出屏幕左边缘**——
这就是全部的隐藏原理，不需要任何系统权限。展开状态下分隔符必须
`image = nil` 且 `cell.isEnabled = false`，否则会露出一个 10000pt 宽的高亮按钮。

分隔符有三种形态（`ControlItem.Presentation`）：`expanded`（10000pt 挤压）、
`marker`（正常宽度显示箭头）、`discreet`（1pt，存在但不可见）。
**关闭「显示分隔符图标」用的是 `discreet` 而不是移除状态项**——移除会把窗口一起带走，
而分区判定、常驻规则、聚合面板全都依赖那个窗口的 frame，一移除就集体失效。

位置持久化走 AppKit 自己的 `autosaveName`，落在用户默认域的
`NSStatusItem Preferred Position <autosaveName>` 键上。移除状态项时 AppKit 会清掉该键，
所以 `setPresent`（仅用于停用「始终隐藏」区）做了缓存回写。

**折叠前必须确认自身图标在分隔符右侧**（`canCollapse`）。顺序反了再折叠，
10000pt 会把切换图标自己也推出屏幕，而展开态的分隔符不可点击，位置又持久化——
重启依然失联，只能删 defaults 恢复。所以顺序不对时宁可不折叠。

## 路线图

### Phase 2 — 枚举与移动（已完成，需辅助功能权限）

**枚举**（`CGSPrivate.swift`）：`CGSGetProcessMenuBarWindowList` 取全部图标窗口 ID，
再用**一次** `CGWindowListCreateDescriptionFromArray` 批量取归属/标题/坐标。
必须按 `kCGWindowLayer == kCGStatusWindowLevel` 过滤，
否则菜单栏本体（Window Server 的 Menubar 窗口，低一层）会混进来。
需要最新坐标的场合（移动后确认）才单独调 `CGSGetScreenRectForWindow`。

**空 title 的窗口要丢弃**：外接显示器断开后，AppKit 为第二条菜单栏建的状态项窗口会残留——
同进程、同层级、`kCGWindowName` 为空串、不在屏幕上，截图是透明的。不过滑掉的话它们会
出现在设置列表和聚合面板里，而且电池的残留窗口恰好贴在分隔符右侧，每次 `enforce()` 都会
先去拖它、失败、中止。无屏幕录制权限时 title 是 nil 而非空串，两者不冲突。

**分区**（`MenuBarItem.partition`）：按 frame 与分隔符 frame 的 minX/maxX 比较。展开的分隔符
minX 是很大的负数，被挤出去的图标在更左边，所以折叠/展开两种状态用同一套判定。

**移动**（`MenuBarItemMover`）：合成 ⌘ + 左键拖拽。三个要点：

1. 鼠标按下事件的坐标用屏幕外的 `(20000, 20000)`——真正决定路由的是事件的
   `windowID`（CGEventField `0x33`）、`mouseEventWindowUnderMousePointer` 和
   `eventTargetUnixProcessID` 字段，所以指针不必移到图标上
2. 抬起事件的 windowID 要填**目标邻居**的，落点 x 取邻居的 minX 或 maxX
3. **事件不能直接 `post(tap: .cgSessionEventTap)`，会被窗口服务器忽略**。必须走接力
   （`relay`）：先投一个 null 事件给目标进程 → 进程上的 tap 收到后把真事件投给 session tap
   → session tap 上的 tap 收到后再 `postToPid` 投回进程。只有走完这一圈的事件才会生效

按下之后要轮询 `CGSGetScreenRectForWindow` 确认 frame 真的变了；没变说明被拒绝，
此时必须补发一个落在原位的抬起事件，否则图标会卡在拖拽状态。

⚠️ macOS 26 Tahoe：公开的 `CGWindowListCopyWindowInfo` 会把所有状态项报告为属于 Control Center
（FB18327911，至今未修），拿不到真实 owner PID。枚举必须走私有 CGS API。

⚠️ 多显示器下当前会把所有屏幕的图标混在一起，需要按 `CGDisplayBounds` 过滤。

### Phase 2.5 — 常驻名单（已完成）

名单存 `Settings.pinned`（`Set<String>`，身份为 `bundleID:title`）。`MenuBarController.enforce()`
每次只算出**一个**错位图标并移动，移完重新枚举——因为一次移动会让周围所有图标的 frame 失效，
提前规划出的批量方案会立刻过期。

首次启用时不清空用户菜单栏，而是把当前可见的图标收编为初始名单
（`adoptArrangementIfNeeded`）。变化靠 5 秒轮询发现：状态项出现的时间远晚于 App 启动，
监听 `NSWorkspace` 的启动通知会漏。

轮询比对的是**窗口 ID 集合而非身份集合**：App 重启后身份不变、窗口换新，
而「重启后图标掉回隐藏区」正是本功能要修的主要场景，按身份门控会把它整个漏掉。

### Phase 3 — 聚合展示（已完成）

设置里打开「展开时用独立面板显示隐藏图标」后，点击 Perch 图标不再撑开菜单栏，
而是在菜单栏下方弹出一条浮动面板，里面是隐藏图标的**截图**。

**截图**（`ScreenCapture`）：**不能用 ScreenCaptureKit——它无法捕获屏幕外的窗口**，
而隐藏图标恰恰全在屏幕外。只能用已废弃的 `CGWindowListCreateImageFromArray`，
通过一个私有协议间接调用来规避弃用警告（`WindowListImage`）。实测 19/19 全部捕获成功，
连角标都完整。各窗口内边距差异很大（74/58/50/34/26 px），需按菜单栏厚度居中裁切后再排版。

**点击转发**（`MenuBarController.activate`）：直接给屏幕外的图标发点击事件没用——
菜单会开在屏幕外。正确做法是**临时归位**：先把图标移到分隔符右边，点击，
轮询 `kCGWindowLayer >= kCGPopUpMenuWindowLevel` 等菜单关闭，再移回原位。
临时归位期间必须屏蔽 `enforce()`，否则会被规则引擎抢着移回隐藏区。

⚠️ 若 App 用的是 NSPopover 而非 NSMenu，当前的菜单层级检测判不出来，会提前移回。

### Phase 5 — 布局 Profile（已完成）

每套显示器配置各存一份常驻名单（`Profile.swift`），插拔显示器时自动切换。
key 由各屏幕的显示器 UUID（`CGDisplayCreateUUIDFromDisplayID`）排序拼成。早先用
`localizedName@WxH`，结果同一块内建屏每换一次缩放就多一套 Profile，插拔瞬间名字还可能为空；
启动时会把旧 key 里与当前配置同名的那套迁移到 UUID key，其余删除。

`Settings.pinned` 改为代理到当前 Profile，因此 `enforce()` / `adoptArrangementIfNeeded()` /
勾选逻辑全部无需改动。

两个关键处理：

- **新配置继承而非清空**：新建 Profile 的 `pinned` 为 nil，交给既有的收编逻辑接手当前排布，
  否则第一次接显示器会把菜单栏扫空。
- **延迟 2 秒再切**：`didChangeScreenParametersNotification` 在插拔时连发多次，
  且菜单栏仍在重排，立即收编会把**运动中的中间态**记成规则。

### Phase 4 — 产品化（未做）

- Sparkle 自动更新
- 授权：Ed25519 离线签名许可证，公钥硬编码，机器码绑定（不做纯本地日期锚点——删 plist 即可重置）
- 差异化候选（Ice 至今未实现）：图标分组、条件触发显示（按 Wi-Fi / 时间段切换 Profile）

## 开销

空闲态 **90 秒消耗 0.01 秒 CPU（≈0.011%）**。达到这个数需要三件事，缺一件就会退化到 ~4%：

1. **批量枚举**：`CGWindowListCreateDescriptionFromArray` 一次描述所有窗口。
   逐个查询是每窗口一次窗口服务器往返，19 个图标 × 每轮扫描 × 多处调用 ≈ 每秒 20+ 次往返。
2. **缓存屏幕录制检测**：该检测本身要查窗口服务器，而且授权在重启前不生效，
   所以按进程生命周期缓存才是正确语义。
3. **廉价变更门控**：轮询先用 `CGSGetProcessMenuBarWindowList` 比对窗口 ID 集合，
   变了才构造 `MenuBarItem`。**读 title 属于屏幕捕捉行为，会点亮系统的录制指示灯**，
   门控之后稳态完全不碰捕捉 API。

真正的截图只在聚合面板打开的那一瞬发生。

## 签名与权限（开发时必读）

ad-hoc 签名每次构建都会变，**TCC 会作废之前授予的辅助功能 / 屏幕录制权限**——
系统设置里的勾看着还在，实际已经失配。

`bundle.sh` 会自动选取钥匙串里第一张可用的代码签名证书（如 Apple Development），
用它签出的指定要求形如：

```
identifier "dev.local.perch" and anchor apple generic and certificate leaf[subject.CN] = "..."
```

**不含 cdhash**，所以重建后权限依然有效。没有证书时回退 ad-hoc 并给出提示。
用 `PERCH_SIGN_IDENTITY` 环境变量可指定其他身份。

若权限已经失配，`tccutil reset Accessibility dev.local.perch`
（及 `ScreenCapture`）清掉旧记录后重新授权。
