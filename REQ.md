# aui — 需求规格说明书 (REQ.md)

> **所属项目**：[agent-rt](https://github.com/agent-rt) / [aglet.dev](https://aglet.dev) — 专为 AI Agent 打造的极简 Unix 哲学小工具集
>
> **工具名称**：`aui`（Agent UI，也读作 Acceptance UI，即“UI 验收”）。命令名固定为 `aui`；npm 与 crates.io 上的 `aui` 均已被占用，发布时另取包名（如 `@aglet/aui`）
>
> **文档版本**：v0.3.0（各版改动见第 8 节）
>
> **目标形态**：单文件、零运行时依赖的 Rust 命令行程序（含轻量内置 Web 控制端；暴露标准双通道协议供原生 GPU 控制端接入）。macOS 上另附一个签名固定的 `aui.app`，承载常驻进程与系统授权
>
> **支持平台**：Phase 1 依次支持 macOS（`aarch64`）桌面窗口、iOS 模拟器、Android 模拟器；Phase 2 增加原生控制端与 Android 真机虚拟屏；Phase 3 扩展至 Windows 与 Linux 桌面窗口
>
> **标记约定**：【提议】表示数值或命名尚未拍板，可直接改；【待验证 Vn】表示结论来自公开资料、未在真机上确认，由第 6 节的实测 Vn 决定

## 1. 项目背景与定位

当 AI Coding Agent 参与客户端（macOS / Windows / Linux 桌面应用、iOS / Android App）开发与联调时，面临五大核心痛点：

1. **人类接管验收（HITL）缺乏闭环**：遇到验证码、OAuth 登录、动效与排版验收时，Agent 无法优雅地将控制权交给人类，也无法用一条命令拿回“通过 / 不通过 + 意见”并无缝续跑。
2. **工具割裂与状态冲突**：移动端、桌面端各用一套自动化工具，人类验收又另开一套 VNC/RDP 整机远程桌面；人与 Agent 抢鼠标、抢焦点，且人类无法看到 Agent 眼中的控件识别状态，难以精准纠偏。
3. **控件树臃肿撑爆上下文**：原生 `uiautomator dump`（Android XML）或系统无障碍树（macOS AX / Windows UIA）动辄 30–150 KB，充斥着无意义的布局容器和冗余坐标，单次读取即可消耗数万 Token。
4. **碎片化交互往返耗时**：Agent 每执行一次点击或输入后，往往需要重新拉取全量界面树确认状态，导致 Tool Call 轮次过多、延迟居高不下。
5. **整机远程桌面体验差且不安全**：开发验收通常只需看某一个模拟器或应用窗口；整机 VNC/RDP 暴露全部桌面隐私、带宽占用大，且 Web 浏览器会劫持 `Cmd+W` / `Ctrl+W` 等高频开发快捷键。

**`aui` 的定位**：

作为 `ard`（读）、`aed`（改）、`ash`（本机跑）、`arc`（远程跑）之后的第五个核心工具，`aui` 是一款**以人机接管与验收为核心的统一界面操控工具**：Agent 用它看界面、做操作；需要人判断时，用一条命令把同一个窗口交给人，再用一条命令拿回结构化的验收结论。

控件树压缩、快照引用、骨架下钻、接管锁，都各有公开工具做到，`aui` 不以其中任何单项作为卖点。`aui` 要占住的位置是**把操控、接管锁与 Pass / Reject 放进同一个会话**：2026-12 调研的十余个同类工具里，没有找到一个这样做的。功能取舍发生冲突时，优先保证验收闭环完整。

**不做什么**：
* 不是通用 UI 自动化测试框架（如 Appium / Playwright），不提供录制回放或复杂测试报告。
* 不是整机远程桌面（VNC / RDP），只抓取并投屏绑定的单个应用窗口或模拟器。
* 不内置网络穿透或公网中继：远程访问走 SSH 隧道（`ssh -L`）；`arc forward` 支持远端 Mac 后可直接替换（见第 4 节）。

## 2. 核心设计原则（不可妥协的边界）

1. **统一目标抽象与严格作用域（Unified Target & Window Scoping）**
   * 无论是 macOS / Windows / Linux 桌面应用窗口，还是 iOS 模拟器、Android 模拟器/真机，在 `aui` 中均抽象为统一的 `Target`。
   * 绝不抓取整个桌面树；所有观察与操作必须绑定到明确的目标（自动将归属于该应用的 Modal 弹窗、右键菜单、文件选择框纳入作用域）。
2. **默认无打扰，做不到就明说（Non-Intrusive by Default, Honest about Limits）**
   * 默认只走系统无障碍 API（如 `AXPress` / `UIA InvokePattern`），**不抢占窗口焦点、不移动宿主机鼠标、不污染系统剪贴板**。
   * 无打扰并非对所有动作都成立。每个动作归入明确的档位（见 3.3 节）；默认档做不到的动作**在触碰应用之前就拒绝**，绝不悄悄改用会抢焦点的方式。
   * `--headed`（物理事件注入）只能由调用者显式传入，不作为 Agent 的自动恢复手段。
3. **极简 Token 预算与快照绑定引用（Bounded Outline & Snapshot-Bound Refs）**
   * 默认输出压缩后的纯文本控件大纲（通常 300–1,200 字符），严禁将原始像素坐标塞进默认文本；超大规模界面支持“先骨架、后下钻”。压缩可以折叠，但**绝不静默丢弃可操作控件**。
   * 所有短编号 `e1`、`e2`… 绑定到快照版本且**只增不复用**；引用失效时**直接报错并提示刷新，绝不按旧坐标盲点，也绝不误中恰好同号的新控件**。
4. **人机协同状态机（Unified HITL State Machine）**
   * Agent 的 CLI 操作与人类经由 `aui` 的接管共享同一个状态机与互斥锁；锁带有效期，人掉线不会把 Agent 永久锁死。
   * 人类的验收结论（Pass / Reject + 意见 + 点选的 `eN`）作为结构化结果返回给 Agent，且可续等、可重读，Agent 断线重来不丢结论。
5. **如实上报效果（Verified Effects）**
   * “接口返回成功”不等于“界面真的变了”。写操作后读回核对；无法证明生效时如实标为 `unverified`，由 Agent 先看再决定，防止重复提交。
6. **双通道协议：Web 兜底，原生 GPU 主力（Dual-Channel Protocol）**
   * 远端 `aui` 暴露统一的**媒体通道（纯画面流）+ 控制通道（信令、输入、`eN` 叠层元数据）**。
   * 二进制内置极简 Web 控制页实现零配置开箱即用；同时原生控制端（macOS / iOS / Android，Phase 2 起）可直接消费同一协议，实现 GPU 零拷贝硬解与完整快捷键/剪贴板直通。
7. **控制端默认不可信（Authenticated Control Plane）**
   * 能看画面、能注入输入的服务等同于一把钥匙。只监听本机不等于安全，所有连接一律鉴权，本机连接不设例外（见第 4 节）。
8. **与 `aglet` 家族语义对齐（Unified Agent Ergonomics）**
   * 延续统一的 `--json` 外层结构、退出码约定（`75` 等待/接管中、`124` 超时、`125` 工具自身错误，新增 `10` 验收未通过【提议】）与 `SKILL.md` 帮助体系。

## 3. 功能需求

### 3.1 目标发现与绑定

#### `aui targets`
* 列出当前宿主机上所有可用的界面目标（正在运行的桌面应用窗口、在线的 iOS/Android 模拟器、Android 真机），输出紧凑列表：
```text
[mac:win-4821]          active   MyDesktopApp "Settings" (1280x800)
[ios:iPhone-17-Pro]     booted   com.example.app (402x874)
[android:emulator-5554] online   com.example.app (1080x2400)
```

#### `aui use <TARGET_ID | --app NAME>`
* 将当前会话锁定到指定目标（会话隔离规则同 `ash`，支持 `AUI_SESSION` / `ASH_SESSION`）。
* 宿主机仅存在 1 个已启动模拟器且未指定目标时可自动选中；**桌面窗口绝不自动选中**。存在多个目标且未 `use` 或未传 `-t <TARGET>` 时，以 `125` 退出并列出可用目标，绝不猜测；`--app NAME` 匹配到多个窗口时同样处理。

#### `aui status`
* 显示当前绑定的目标、控制权状态（`agent` / `human_takeover` / `handoff_waiting`）、在线观看端数量、流媒体服务地址（不含令牌）、未决的 handoff，以及**针对当前目标应用**的权限与画面状态：
```text
target:   [mac:win-4821] MyDesktopApp "Settings" (1280x800 @2x)
control:  handoff_waiting (viewers: 1)
access:   view ok | click ok | headed denied: needs full authorization
capture:  live
ui:       http://127.0.0.1:7788
handoff:  h7k2 pending (3m)
```
* `capture` 在窗口最小化、位于其他桌面空间或屏幕锁定时，显示 `paused` 及原因，不拿旧画面冒充实时画面。

### 3.2 界面观察与控件树压缩

#### `aui view [--skeleton] [--root <eN>] [--all] [--content-boundaries] [--max-chars N]`
* 读取目标的完整无障碍树（含 WebView 与浮层弹窗），经四步流水线压缩后输出，并生成新的快照 ID 与 `eN` 缓存：
  1. **可见性与遮挡裁剪**：丢弃不可见、零尺寸、视口外及被全屏弹窗遮挡的底层节点。（仅指应用内部的遮挡；窗口被其他应用挡住不影响读取。）
  2. **结构折叠**：拍平无交互、无文本的单子节点包装链。
  3. **语义提升**：将可点击容器内部的静态图标与文字直接提升为该按钮的标签。
  4. **快照绑定引用（Snapshot-Bound Refs）**：为可交互/可滚动节点分配 `e1`、`e2`…，并绑定到本次快照版本（如 `snap=s4a2`，支持 `e4` 或显式 `s4a2:e4`）。
* **编号规则**：
  * 同一目标上，一个编号只代表一个控件。跨快照能确认是同一控件的沿用原编号，新控件一律取新编号，已消失的编号不再分配。
  * 裸 `eN` 只对**本会话 Agent 最近一次拿到的快照**有效；控制页为刷新叠层而产生的快照不影响它。
  * 常驻进程重启后，旧快照与旧编号全部失效。
* **骨架与下钻（针对 Electron / IDE / 复杂表单）**：
  * `--skeleton`：仅返回前 3 层结构骨架，在被折叠的容器节点上标注子节点数（如 `e6 [list] (48 children)`），供 Agent 快速定位区域。
  * `--root <eN>`：仅展开指定容器的子树，精准下钻，避免全屏大纲撑爆预算。
  * `--all`：跳过裁剪与折叠，输出全部节点；`--all --json` 的输出同时作为压缩比的对照基准。
* **内容边界护栏（防 Prompt Injection）**：
  * `--content-boundaries`（可通过环境变量 `AUI_CONTENT_BOUNDARIES=on` 默认开启）：用明确的边界标记包裹来自应用界面内部的不可信文本（如聊天内容、WebView 网页文本），将其与 `aui` 自身的结构化元数据隔离。
* **密码框**：永不输出内容，只标明是否已填（`filled` / `empty`）。
* **输出格式**：
```text
[mac:win-4821] snap=s4a2 MyDesktopApp "Sign In" (1280x800)
Toolbar:
  e1 [btn] "Back"
  [txt] "Login"
Content (scrollable: down):
  e2 [input] placeholder="Email" val="test@example.com"
  e3 [input,pwd] placeholder="Password" empty
  e4 [btn] "Sign In"
```
* 默认 `--max-chars 4000`。超长列表自动折叠中间项并提示 `[aui: 42 more items, use 'aui scroll e8 down' or 'aui view --root e8']`。凡是因预算省略了可操作控件，必须注明省略数量与下钻方法。

#### `aui screen <PATH> [--som] [--max-width N]`
* 视觉兜底（用于 Canvas、游戏、排版错位检查）：导出降采样压缩图（默认 JPEG/WebP，`--max-width 720`，体积 50–100 KB）。
* `--som`（Set-of-Mark，Phase 1b 起）：在截图上绘制与当前快照一一对应的 `e1`、`e2` 编号框，供多模态 Agent 看图后继续用 `eN` 操作。

### 3.3 低 Token 交互原语

所有写操作默认执行 **Action + Settle（等待界面静止 300ms，上限 3s）+ 增量 Diff**，直接返回界面变化摘要；若整页跳转（变化率 > 60%），自动输出新一页的压缩大纲：
```text
[aui] click e4: delivered (dispatch 62ms, settle 410ms) snap=s4a3
- e4 [btn] "Sign In"
+ e17 [txt] "Signing in..."
```

| 命令 | 首发阶段 | 说明 |
| :--- | :--- | :--- |
| `aui click <SELECTOR>` / `aui tap <SELECTOR>` | 1a（`--long` 1b） | 点击/轻触元素（别名互通），支持 `--double`、`--right`、`--long`、`--headed` |
| `aui click-xy <X> <Y> --headed` | 1a | 兜底坐标点击，使用归一化坐标 `0.0~1.0`（自动屏蔽 Retina/HiDPI 缩放差异） |
| `aui type <SELECTOR> <TEXT> [--clear] [--headed]` | 1a | 输入文本（原生支持 Unicode / 中文），写入后读回核对 |
| `aui hotkey <COMBO> --headed` | 1a | 桌面/系统快捷键，如 `Cmd+S`、`Ctrl+Shift+P` |
| `aui key <back\|home\|enter\|esc\|tab> [--headed]` | 1a | 系统导航与功能键；桌面端需 `--headed`，`back` / `home` 仅用于移动端 |
| `aui scroll [SELECTOR] <up\|down\|left\|right> [--headed]` | 1a | 滚动指定容器或整个视口 |
| `aui drag <eA> <eB> [--headed]` | 1b | 拖拽元素（桌面端分栏、列表排序等） |
| `aui app <install\|launch\|stop\|clear>` | 1b | 统一封装 `simctl`、`adb` 与桌面应用启停 |
| `aui do '<ACTIONS>'` | 1b | 单轮批处理，如 `aui do 'type e2 "lin@ex.com"; tap e4'`，遇错即停并返回现场 |

#### 动作档位（macOS 桌面）

| 档位 | 机制 | 对用户的影响 | 状态 |
| :--- | :--- | :--- | :--- |
| **`ax`（默认）** | 公开的无障碍 API | 不抢焦点、不动鼠标、不碰剪贴板 | 1a 实现 |
| **`bg`** | 私有后台事件通道（SkyLight） | 多数情况不抢焦点，但依赖私有接口，系统升级可能失效 | 1a 不做；V5 有结论后再决定是否加入 |
| **`headed`** | `CGEvent` 物理事件 | 目标窗口被带到前面，占用鼠标键盘 | 1a 实现，需显式 `--headed` |

| 动作 | 1a 所用档位 | 说明 |
| :--- | :--- | :--- |
| 单击 `click` | `ax` | 后台点击在 AppKit、SwiftUI、Electron 上均有公开测试通过 |
| `type` | `ax` | 直接写入控件的值。Electron 与富文本框可能原样回显却没有真正更新【待验证 V3】，必须读回核对 |
| `scroll` | `ax` | 有公开测试显示 Electron 后台滚动不可用；`ax` 做不到时拒绝，可加 `--headed` |
| `click --double` | `headed` | 无障碍 API 没有双击；AppKit 上的后台双击未获证实 |
| `click --right`、弹出菜单、菜单栏 | `headed` | 在后台应用里打开原生菜单，会把它的窗口带到用户窗口前面，调用方无法阻止。能直接设值的下拉框改用 `type` 设值，不打开菜单 |
| `hotkey`、`key` | `headed` | `cua` 的说明指出，后台键盘事件到不了应用的菜单，`Cmd+S` 一类快捷键因此无效 |
| `drag`、`click-xy` | `headed` | 坐标类操作没有对应的无障碍动作 |

* 移动端目标的输入只进模拟器，不影响宿主机，因此上表不适用，移动端命令无需 `--headed`。
* **分层选择器（`<SELECTOR>`）**：优先使用短引用 `eN`（或 `snap:eN`），也支持按稳定控件 ID（`#login_btn`）或文本标签（`--label "Sign In"`）定位；匹配到多个时报错并列出，不猜第一个。
* **严格拒绝过期引用**：执行前核对控件身份（所属进程、角色、标签、层级位置）。若 `eN` 不在有效快照内，或底层节点已消失/身份不符，直接以 `1` 退出并提示重新执行 `aui view`，绝不退回旧坐标盲点。
* **档位不足时**：目标动作在 `ax` 档做不到（菜单、自绘 Canvas 按钮等）且未传 `--headed` 时，不触碰应用，直接以 `1` 退出，`disposition` 为 `"needs_headed"`。是否改用 `--headed` 由用户或上层策略决定。
* **等待预期结果（`--expect <SELECTOR>`）**：所有写操作可附带。界面静止不代表业务完成（如网络请求期间画面不动），传入后改为等待指定控件出现，受 `--timeout` 约束。未出现时以 `1` 退出，`disposition` 为 `"check_effect"`。
* **延迟指标分开统计**：“命令送达”与“等待界面稳定”是两个指标，输出中分别给出（`dispatch_ms`、`settle_ms`）。目标值【提议】：命令送达 p95 `< 100ms`，热快照 p95 `< 150ms`；稳定等待由界面决定，只记录不设目标。
* **控制权冲突处理**：若当前处于 `human_takeover` 或 `handoff_waiting`，Agent 的写操作默认等待（受 `--timeout` 约束，默认 `90s`【提议】）；超时或传入 `--no-wait` 时以 `75` 退出，并在输出中注明当前状态。`view`、`screen`、`status` 等只读命令不受锁影响。

### 3.4 人类接管与验收（HITL）

#### 状态机

| 当前状态 | 事件 | 下一状态 |
| :--- | :--- | :--- |
| `agent` | Agent 执行 `aui handoff` | `handoff_waiting` |
| `human_takeover` | Agent 执行 `aui handoff` | 仍为 `human_takeover`，交还后进入 `handoff_waiting` |
| `agent` / `handoff_waiting` | 人类点 **Take Over** | `human_takeover`（记住来时的状态） |
| `human_takeover` | 人类点 **Release**，或接管锁到期 | 回到来时的状态 |
| `handoff_waiting` / 有未决请求的 `human_takeover` | 人类点 **Pass** / **Reject** | `agent`（同时释放接管锁） |
| `handoff_waiting` | Agent 取消，或请求过期 | `agent` |

#### `aui ui [--listen 127.0.0.1:0] [--open]`
* 为当前目标启动单窗口画面流与控制服务，输出控制页地址（含一次性令牌，见第 4 节）；`--open` 直接在本机浏览器打开。
* 远程场景：在远端 Mac 用固定端口启动，本机建立隧道后打开同一地址：
```sh
# 远端 Mac
aui ui --listen 127.0.0.1:7788
# 本机
ssh -L 7788:127.0.0.1:7788 my-mac
```

#### `aui handoff <MESSAGE> [--expires 24h] [--open]`
* Agent 主动发起人类接管/验收请求，将状态机切换为 `handoff_waiting`，**立即返回请求 ID 与控制页地址**，不阻塞（已有控制服务则沿用，否则自动启动）：
```sh
aui handoff "深色模式与登录表单校验已改完，请验收排版与动效" --open
```
```text
[aui] handoff h7k2: waiting for human (expires in 24h)
open: http://127.0.0.1:7788/#t=...
next: aui handoff wait h7k2 --timeout 90s
```
* 同一目标同时只允许一个未决请求；重复发起时以 `1` 退出并返回已有 ID。
* 有效期 `--expires` 默认 `24h`【提议】，过期自动释放控制权；人类接管期间不计过期。请求与结论落盘保存；存在未决请求时常驻进程不因闲置退出。

#### `aui handoff wait <ID> [--timeout 90s]`
* 等待验收结论，可反复调用。默认只等 `90s`【提议】：Claude Code 的命令默认 2 分钟超时、上限 10 分钟，Codex 单次等待更短，长时间阻塞会被宿主工具打断。
* 结论在保留期内（`7 天`【提议】）可重复读取，Agent 断线或重启后凭 ID 仍能拿到。

| 结果 | 退出码 | `--json` 中的 `ok` 与 `data.verdict` |
| :--- | :--- | :--- |
| 人类点 Pass | `0` | `true`，`passed` |
| 人类点 Reject | `10`【提议】 | `true`，`rejected`（命令本身成功，进入修复循环） |
| 尚无结论 | `75` | `false`，`error.disposition` 为 `wait_human` |
| 请求已过期或被取消 | `1` | `false`，`error.disposition` 为 `handoff_closed` |

* **返回内容**：结论、人类意见、点选的元素，以及**提交结论那一刻的压缩大纲**；若读取时界面又有变化，注明 `stale`，Agent 需先 `aui view`：
```text
[aui] handoff h7k2: REJECTED (42s)
comment: "提交按钮在窄屏下被遮挡了一半"
pinned:  e12 [btn] "Submit"
current view: snap=s4b0
  ...
```

#### `aui handoff status [ID]` / `aui handoff cancel <ID>`
* `status` 立即返回请求状态，不等待，退出码与 `wait` 一致；省略 ID 时列出当前目标的全部请求，以 `0` 退出。
* `cancel` 由 Agent 主动撤回请求并收回控制权；人类正在接管时不可撤回，以 `75` 退出。

#### 人类端体验（Web 端与原生端一致）
* 顶部工具栏高亮显示 Agent 的验收说明，提供 **Pass**、**Reject** 按钮与文字意见输入框。
* 接管后人类可直接操控画面（鼠标、键盘、快捷键、剪贴板粘贴），并可一键开关 **`eN` 控件框叠层**。浏览器会截走的组合键（如 `Cmd+W`、`Cmd+Q`）在 Web 端做成按钮。
* 验收提意见时，人类可在画面上直接点选某个有问题的控件框，将其 `eN` 编号与标签自动附带进反馈。

#### 主动接管（Take Over）与旁观模式
* **旁观模式（默认）**：连接控制端后画面只读，人类可实时观察 Agent 操作，不干扰其执行。
* **主动接管**：人类点击 **Take Over**（或点击画面解锁），状态机切为 `human_takeover` 并锁住 Agent 写操作；人类点 **Release** 后交还。接管有两种操作方式，由人选择：
  * **在控制页操作（远程）**：输入经控制通道注入目标窗口。macOS 上这属于 `headed` 档，会把目标窗口带到前面并占用那台 Mac 的鼠标键盘。
  * **在真窗口操作（人就在这台 Mac 前）**：`aui` 只把目标窗口带到前面并持锁，人直接用自己的鼠标键盘操作，控制页不转发输入，只用来写意见和点 Pass / Reject。否则注入的事件会与人自己的鼠标、浏览器窗口互相抢占。
* **接管生效时机**：先等进行中的写操作走到安全边界（上限 `2s`【提议】）再生效；到时仍未结束则中止，该操作以 `1` 退出，`disposition` 为 `"check_effect"`、`delivery` 为 `"unverified"`。逐字输入被打断时的表现【待验证 V4】。
* **锁的有效期**：控制端每 `5s` 续约，掉线后锁保留 `30s`【提议】，到期自动释放并记录原因。
* **续跑前强制刷新**：无论以何种方式交还，Agent 之前拿到的引用全部失效，必须先执行 `aui view`（或使用 handoff 结论附带的大纲）。等锁期间排队的写操作，用 `eN` 定位的在交还后以 `"refresh_view"` 拒绝，用 `#id` / `--label` 定位的重新查找后执行。
* **锁的边界**：互斥锁只约束经由 `aui` 的操作。旁观状态下，坐在那台 Mac 前的人直接动鼠标，`aui` 拦不住；靠执行前的控件身份核对避免误点。

### 3.5 退出码与 JSON 输出

* **退出码**：
  * `0`：操作已发出，或 `handoff` 验收通过（Pass）。已发出但界面无可见变化时仍为 `0`，同时标明 `unverified`。
  * `1`：操作未完成：元素未找到、快照过期、当前档位做不到、`--expect` 未出现、handoff 已关闭等。
  * `10`【提议】：`handoff` 验收未通过（Reject），仅用于此。
  * `75`：正在等人：处于 `human_takeover` / `handoff_waiting`，或 `handoff wait` 尚无结论。
  * `124`：命令硬超时（执行本身超时，`disposition` 为 `"check_effect"`；因等人而超时用 `75`）。
  * `125`：`aui` 自身出错（参数错误、未指定目标、目标离线、权限不足如未授予 macOS 辅助功能/录屏权限等）。
* **JSON 输出**：`--json` 严格遵循 `aglet` 统一外层结构 `{ schema, ok, command, data, truncated, next, error }`。
* **送达与重试（`delivery` / `retry`）**：每个写操作都给出这两个字段（成功时在 `data`，失败时在 `error`），防止 Agent 对“提交”类操作盲目重试：

| `delivery` | 含义 | `retry` |
| :--- | :--- | :--- |
| `not_delivered` | 确定没有触达应用 | `safe` |
| `unverified` | 已发出或可能已发出，无法证明是否生效 | `unsafe`，先 `aui view` 再决定 |
| `delivered` | 已读回核对，确认生效 | `unsafe`，重复执行会再做一次 |

* **确定性恢复建议（`error.disposition`）**：当 `ok: false` 时，`error` 对象额外包含 `disposition` 字段，指导 Agent 按结构化状态恢复，而不是猜测报错文本：
  * `"refresh_view"`：快照已过期或元素消失，应重新执行 `aui view`。
  * `"check_effect"`：操作可能已生效，先查看界面，不要直接重试。
  * `"needs_headed"`：默认档做不到。**不得自动加 `--headed` 重试**，须由用户或上层策略明确允许。
  * `"wait_human"`：人类正在接管或尚未给出结论，应等待或提示用户。
  * `"handoff_closed"`：验收请求已过期或取消，如仍需验收应重新发起。
  * `"grant_permission"`：缺少系统授权，`error` 中写明缺哪一项、针对哪个应用、去哪里开。
  * `"fatal"`：目标离线或参数错误，需人工介入。

### 3.6 macOS 权限与授权

macOS 27.3 改变了设备控制的授权方式：拆成“System & App Protection Override”与“Accessibility”两项，引导用户只授权指定的应用，并可设为每次询问；此前已授予的权限保持有效。`aui` 按此设计，并兼容旧版的全局授权。

* **授权主体**：无障碍、事件注入与录屏权限全部授予 `aui.app`，不授予终端、Shell 或 Agent 宿主。命令行程序只与常驻进程通信，自身不需要权限。`aui.app` 不启用 App Sandbox。
* **固定签名**：`aui.app` 使用固定的 Developer ID 签名并公证（需要 Apple 开发者账号），Bundle ID 与安装路径保持不变。临时签名的程序每次更新都会丢失授权。
* **两级授权**【待验证 V2】：

| 级别 | 用户授权 | 预期可用 |
| :--- | :--- | :--- |
| **基础** | 只授权目标应用 + 录屏 | `view`、`screen`、旁观、`ax` 档的 `click` / `type` / `scroll`、在真窗口操作的接管 |
| **完整** | 授权控制所有应用 + 录屏 | 以上全部，加 `--headed` 与远程接管的输入注入 |

* **按能力逐项探测，不看总开关**：有开发者报告，只授权单个应用时 `AXIsProcessTrusted()` 仍返回真；另有报告称缺少授权时 `CGEventPost` 会被系统静默丢弃而不报错。因此要针对目标应用检查授权、单独检查事件注入权限，并以读回结果为准；`aui status` 按目标应用报告。
* **多进程应用**：Electron 或内嵌 WebView 的应用，其辅助进程可能需要单独授权【待验证 V2】，缺失时须明确指出是哪一个。
* **SSH 场景**：经 SSH 执行的 `aui` 连接图形登录会话中已运行的 `aui.app`。能否从 SSH 直接拉起，以及锁屏时的行为【待验证 V2】。

### 3.7 帮助信息

与 `ard`、`aed`、`ash`、`arc` 保持一致：`aui --help`、`aui skills`、`aui skills <COMMAND>` 输出符合 Agent Skills 规范的英文 `SKILL.md`，选项列表由 `clap` 自动生成。`SKILL.md` 必须写明：`needs_headed` 不得自行升级、`retry: unsafe` 不得直接重试、`handoff wait` 返回 `75` 时应继续等待。

## 4. 远程控制与媒体协议设计

`aui` 对外暴露极简的**双通道协议**，内置 Web 控制页与原生控制端共享同一套协议。Phase 1 用同一端口上的两条 WebSocket，画面积压不会拖慢输入与信令；Phase 2 可选 TCP/QUIC 双流：

| 通道 | 载体与编码 | 传输内容 |
| :--- | :--- | :--- |
| **媒体通道** | Phase 1：JPEG/WebP（画面有变化才发，上限 15fps）<br>Phase 2：低延迟 Annex-B H.264 / HEVC（开启 `RealTime`，禁用 B 帧重排 `AllowFrameReordering = false`） | 纯净的单窗口/模拟器画面，**绝不将 `eN` 框烧录进视频帧** |
| **控制通道** | JSON / MessagePack 双向帧 | 1. 归一化输入事件（`0.0~1.0` 坐标、滚轮、原始键码、剪贴板文本）<br>2. `eN` 控件框叠层元数据（增量推送，由客户端本地叠加绘制）<br>3. 状态机信令（`observe` / `takeover` / `renew` / `release` / `handoff_req` / `handoff_reply`） |

* **只留最新一帧**：客户端确认后才发下一帧，中间帧直接丢弃，弱网下不积压延迟。静止画面不产生新帧，服务端缓存最后一帧，供后连接的客户端立即显示。
* **叠层对齐**：每帧附带窗口尺寸、缩放倍率、子窗口位置与布局版本号，叠层元数据带同一版本号；两者不一致时先隐藏编号框，绝不错位显示。

### 鉴权与来源校验（Phase 1a 必做）

* **一次性令牌**：控制页地址以 `#t=<TOKEN>` 携带令牌（位于 `#` 之后，不进入请求与服务器日志）。页面用它换取会话凭据后立即从地址栏清除；会话凭据在服务运行期间有效，同一浏览器刷新或重开页面无需再取。令牌用过即失效；未使用时，`aui ui` 给出的 `10 分钟`【提议】后失效，`aui handoff` 给出的与该请求同时到期。重新执行 `aui ui` 可再取一个。
* **Host 校验**：主机名必须是 `127.0.0.1`、`localhost` 或 `[::1]`，否则拒绝（防 DNS 重绑定）。不比对端口，以兼容 SSH 隧道两端端口不同的情况。
* **Origin 校验**：浏览器连接的 `Origin` 必须与 `Host` 完全同源（含端口），同机其他端口的网页一律拒绝。没有 `Origin` 的原生客户端同样必须出示凭据。
* **不设例外**：以上规则对来自本机的连接同样生效。控制页的连接地址不从网址参数读取。
* **监听范围**：Phase 1 只允许监听回环地址，传入其他地址以 `125` 退出。局域网直连须先有 TLS，留到 Phase 2。
* **已知边界**：令牌防的是其他网页与其他用户，防不住以同一用户身份运行的 Agent 自己打开控制页点 Pass。`SKILL.md` 明确禁止；结论中记录提交来源（客户端类型、时间）供追查。

### 远程访问与 `arc` 的关系

* 公开版 `arc` 的被控端目前只有 Windows，Mac 只能作控制端。因此连接远端 Mac **先用 `ssh -L`**；`arc` 支持 Mac 被控端后，`arc forward` 作为等价替代，`aui` 协议无需改动。
* `arc` 已能在 Windows 上列出控件、点击和输入，与 `aui` 的 Windows 驱动重叠。提议的分工【提议】：Windows 上的操控复用 `arc`，`aui` 只补单窗口画面与验收闭环。Phase 3 开工前定。

### 原生控制端 GPU 零拷贝链路（Phase 2 起，推荐主力）
* **macOS / iOS 原生端**：媒体通道收到的 H.264 帧直接喂给 `AVSampleBufferDisplayLayer`（底层自动走 `VideoToolbox` 硬解 + `IOSurface` 显存直出），上层用 SwiftUI / CALayer 叠加 `eN` 框与验收栏，完整保留 `Cmd+W`、`Cmd+Tab` 等快捷键与系统剪贴板。
* **Android 原生端**：媒体帧直接送入 `MediaCodec` 硬解输出至 `SurfaceView`，上层叠加 Compose 交互与 `eN` 叠层。
* **内置 Web 控制页（零配置兜底，Phase 1 唯一控制端）**：嵌在 `aui` 单二进制内（`< 100 KB`）。Phase 1 用普通图片元素显示 JPEG/WebP；Phase 2 改用 WebCodecs 解码 H.264，它只在 HTTPS 或 `localhost` 下可用，且丢帧后要等下一个关键帧。

## 5. 技术架构与平台驱动分层

采用 **Rust 统一内核 + 薄平台驱动（Driver Trait） + 每目标轻量常驻进程** 架构（借鉴 `sim-use`，平摊无障碍 API 与抓屏初始化开销；延迟目标见 3.3 节，闲置自动退出）。macOS 上各目标的常驻进程都从同一个 `aui.app` 启动，共用一份系统授权：

```text
aui/
├── Cargo.toml
├── macos/
│   └── aui.app         # 签名固定的宿主包（Info.plist、图标、签名与公证脚本）
└── src/
    ├── main.rs         # clap CLI 入口
    ├── daemon.rs       # 每目标轻量后台进程（维护树缓存、互斥锁与流媒体）
    ├── state.rs        # HITL 状态机（Agent / TakeOver / Handoff）、锁续约与会话隔离
    ├── handoff.rs      # 验收请求与结论的落盘、续等、过期
    ├── tree.rs         # 统一控件树 IR、4步压缩引擎、骨架/下钻、Diff 与快照 Ref 缓存
    ├── effect.rs       # 送达判定、读回核对、Settle 与 --expect
    ├── proto.rs        # 媒体通道 + 控制通道协议编解码
    ├── server.rs       # WebSocket 服务与内置静态 Web 控制页
    ├── auth.rs         # 一次性令牌、会话凭据、Origin / Host 校验
    ├── driver/
    │   ├── mod.rs      # Driver Trait (list, capabilities, dump_tree, action, capture_frame)
    │   ├── macos.rs    # Phase 1a: AXUIElement + CGEvent + ScreenCaptureKit
    │   ├── ios.rs      # Phase 1b: 模拟器服务（控件树、触控、画面）
    │   ├── android.rs  # Phase 1c: adb + 设备端常驻代理；Phase 2: 虚拟屏(Virtual Display)
    │   ├── windows.rs  # Phase 3: 复用 arc 或 UIA + SendInput + WGC（见第 4 节）
    │   └── linux.rs    # Phase 3: AT-SPI2 + X11/uinput + PipeWire
    ├── permission.rs   # 按目标应用探测授权（macOS）
    └── skills.rs       # SKILL.md 帮助生成
```

`capabilities` 返回该目标上每个动作可用的档位，供 `aui status` 与 3.3 节的“事先拒绝”使用。

### 各平台驱动选型

| 目标类型 | 控件树采集 | 输入注入 | 单窗口画面采集 |
| :--- | :--- | :--- | :--- |
| **macOS 桌面窗口**（1a） | `AXUIElement`；Electron 应用需先写入 `AXManualAccessibility` 才暴露完整控件树 | 默认 `ax` 档（`AXPress` / 设值）；`--headed` 走 `CGEvent` | `ScreenCaptureKit`（被遮挡仍可抓取；最小化时暂停）；弹窗方案见下 |
| **iOS 模拟器**（1b） | 直接取自模拟器服务（`idb`、`sim-use` 的做法），不读 Simulator / Device Hub 窗口【待验证 V6】；Xcode 27 的 `mcpbridge` 作读取备用 | 模拟器服务的触控与键盘通道，写后核对界面 | 模拟器服务的画面，`simctl io` 作备用 |
| **Android 模拟器**（1c）<br>**Android 真机**（Phase 2） | 设备端常驻代理（推送 dex，不装 APK），不以 `uiautomator dump` 起步 | 代理调用无障碍“设置文本”（支持中文）；触控走代理或 `adb input` | Phase 1c: `adb` 截帧<br>Phase 2: 轻量 `scrcpy-server` 风格 H.264 流 + **Hidden Virtual Display**（Android 10+，真机后台静默运行，不抢主屏） |
| **Windows 桌面**（Phase 3） | 复用 `arc` 或 `UI Automation (UIA)` | 默认 `InvokePattern`（无打扰）；`--headed` 走 `SendInput` | `Windows.Graphics.Capture` (WGC) |
| **Linux 桌面**（Phase 3） | `AT-SPI2` (D-Bus) | 默认 `AT-SPI`（无打扰）；`--headed` 走 `XTest` / `uinput` | `PipeWire` / `XShm` |

### macOS 弹窗与子窗口的画面方案【待验证 V1】

sheet、popover、右键菜单、文件选择框在系统里往往是独立窗口，单窗口捕获能否拍到没有定论。按下列顺序实测，取第一个合格的：

1. **单流包含子窗口**：`ScreenCaptureKit` 的 `includeChildWindows`（macOS 14.2+）。有开发者报告开启后拿不到正确尺寸的全分辨率画面。
2. **逐窗口捕获后合成**：主窗口与各子窗口各开一路，由 `aui` 按窗口位置拼成一帧。
3. **兜底：切换显示**：不合成，控制页出现子窗口标签，自动切到最上层的那个。

控件树侧同样要覆盖子窗口：有公开测试显示 SwiftUI 的 popover 不出现在目标应用的控件枚举里，V1 一并确认。最低系统版本暂定 macOS 14.2【提议】，若最终不用方案 1 可以放宽。

## 6. 里程碑规划 (Roadmap)

平台顺序为 **macOS 桌面 → iOS 模拟器 → Android 模拟器 → Windows / Linux**：
* **macOS 桌面先行**：最先要用的平台。它的未知最多（弹窗、授权、无打扰范围），因此写驱动前先过 Phase 0 的实测关口。
* **iOS 第二**：同在一台 Mac 上，复用 `aui.app` 与全部上层；弹窗就在同一块屏幕里，没有抢焦点与多窗口的问题。
* **Android 第三**：要另写设备端代理，投入最大；且 Google 官方的 Android CLI 已覆盖一部分 Agent 操控。

### Phase 0 — 实测关口（写驱动之前）

用小程序逐项验证，结果写回本文档。**V1–V3 完成之前不开始写 1a 的 macOS 驱动**；压缩引擎、状态机、鉴权与控制页不依赖它们，可以并行。

| 编号 | 测什么 | 决定什么 | 何时必须完成 |
| :--- | :--- | :--- | :--- |
| **V1 弹窗画面** | 逐一打开 sheet、popover、右键菜单、文件选择框：`includeChildWindows` 开与关各拍不拍得到、画面尺寸变不变、控件树里有没有；Retina 2x 下框与画面是否对齐；最小化、其他桌面空间、被遮挡时的表现 | 第 5 节三个画面方案选哪个；最低系统版本 | 1a 驱动前 |
| **V2 27.3 授权** | 在干净的 27.3 上，分别只授权目标应用（每次询问 / 始终允许）与完整授权，测 `view`、点击、设值、滚动、`CGEvent` 键鼠、截图各能不能用；命令行程序与 `.app` 有无差别；更新版本后授权是否保留；Electron 辅助进程是否需单独授权；从 SSH 启动与锁屏时的表现 | 3.6 节的两级授权是否成立；远程接管是否必须完整授权；安装引导怎么写 | 1a 驱动前 |
| **V3 目标应用写入** | 选定要验收的真实应用，外加 AppKit、SwiftUI、Electron（React 表单、富文本框）各一个：后台点击与设值后，界面**和应用内数据**有没有真的更新；中文是否正常；`AXManualAccessibility` 能否打开 Electron 控件树 | `ax` 档对哪些界面可用；哪些控件必须标为需 `--headed` | 1a 驱动前 |
| **V4 接管打断** | Agent 正在 `type` 时点 Take Over，会不会只输入一半 | 安全边界与 `2s` 上限是否合适 | 1a 发布前 |
| **V5 私有后台事件** | SkyLight 通道在 27.3 上是否仍有效，能否补上后台滚动与拖拽 | 要不要增加 `bg` 档 | 不阻塞 1a |
| **V6 模拟器通道** | Xcode 27 上模拟器服务能否稳定读树、触控、输入中文；在 Device Hub 里操作过之后，外部输入是否会“返回成功却无效” | iOS 驱动直接自写还是复用现有实现（如 `mobile-agent`，Rust、MIT） | 1b 驱动前 |
| **V7 Android 采集** | 带持续动画的界面上，设备端代理、`uiautomator dump`、Android CLI 各要多久；原生、Compose、WebView 输入框的中文输入 | 代理方案是否值得自写 | 1c 驱动前 |

若 V1 的方案 1、2 都不合格，1a 用方案 3 发布，不推迟。若 V3 显示目标应用的主要界面在 `ax` 档不可用，先回到本文档重定“默认无打扰”的承诺，再继续。

### Phase 1a — macOS 桌面 + 完整验收闭环 (v0.1.0)
* [ ] 完成 V1–V4，把结论写回本文档。
* [ ] 实现统一控件树 IR、4 步压缩引擎、`--skeleton` / `--root` 下钻、快照绑定且不复用的 Ref、Action + Settle + Diff 与 `--expect`。
* [ ] 实现 macOS 桌面窗口驱动（`ax` 档 + `--headed`）与 `aui.app` 固定签名、按应用授权探测。
* [ ] 实现 `aui targets / use / status / view / screen / click / click-xy / type / key / hotkey / scroll`。
* [ ] 实现 HITL 状态机、`aui ui`、`aui handoff`（含 `wait` / `status` / `cancel`）、接管锁续约与结论落盘。
* [ ] 实现带鉴权的内置 Web 控制页（JPEG/WebP 画面 + `eN` 叠层 + Take Over + Pass / Reject）。
* [ ] 实现 `--json` 外层结构（含 `disposition`、`delivery`、`retry`）、`--content-boundaries` 与 `aui --help` / `aui skills`。

### Phase 1b — iOS 模拟器 (v0.2.0)
* [ ] 完成 V6，实现 iOS 模拟器驱动（直连模拟器服务），复用 1a 的全部上层。
* [ ] 补齐 `aui app`、`aui do`、`aui drag`、`click --long` 与 `aui screen --som`（macOS 与 iOS 同时提供）。

### Phase 1c — Android 模拟器 (v0.3.0)
* [ ] 完成 V7，实现设备端常驻代理与 Android 模拟器驱动，复用 1a / 1b 的全部上层。

### Phase 2 — GPU 硬编码、原生控制端与 Android 虚拟屏 (v0.4.0)
* [ ] 媒体通道升级为低延迟 H.264 硬编码（macOS `VideoToolbox`）。
* [ ] 提供 macOS / iOS 轻量原生控制端（`AVSampleBufferDisplayLayer` 零拷贝硬解 + 完整快捷键/剪贴板透传）；Android 原生端随后。
* [ ] 打通“本地原生端一键接管远端模拟器/桌面窗口”的完整链路（`ssh -L`，`arc` 支持 Mac 被控端后加入 `arc forward`）；局域网直连配套 TLS。
* [ ] Android 驱动支持真机与 **Hidden Virtual Display**（真机后台静默运行与独立推流，不干扰主屏）。已知限制：输入法默认出现在主屏；没有应用运行时不产生画面。

### Phase 3 — 跨桌面平台扩展 (v0.5.0)
* [ ] 定下 Windows 上 `arc` 与 `aui` 的分工，据此实现 Windows 支持（复用 `arc`，或 `UIA` + `WGC` + Media Foundation 硬编）。
* [ ] 实现 Linux 桌面驱动（`AT-SPI2` + `PipeWire`/`X11`）。

## 7. 验收标准 (Acceptance Criteria)

### 7.1 Phase 1a（macOS 桌面 + 验收闭环）

1. **实测关口**：V1–V4 均有书面结论，相关章节的【待验证】标记已替换为结论。
2. **压缩比与下钻**：对包含 300+ 原始节点、可操作控件不超过 50 个的界面执行 `aui view`，输出字符数 `< 2,000`，且相对同一界面 `aui view --all --json` 的压缩比 `> 15x`；**不静默丢弃任何可操作控件**，有省略必注明数量与下钻方法。`--skeleton` 正确折叠深层子树并标明子节点数，`--root <eN>` 精准展开目标子树。
3. **默认无打扰执行**：在 AppKit、SwiftUI、Electron 应用各一个上，对处于后台的非聚焦窗口执行 `aui click e4` 与 `aui type e2 "中文"`，操作生效且不改变前台应用、不移动鼠标光标、不改动剪贴板。V3 判定不可用的组合不计入，但必须落入第 4 条。
4. **做不到就事先拒绝**：未传 `--headed` 时执行 `aui click e4 --right`，以 `1` 退出，`disposition` 为 `"needs_headed"`、`delivery` 为 `"not_delivered"`、`retry` 为 `"safe"`，且窗口前后顺序不变。
5. **过期引用拦截**：界面跳转后，使用旧快照的 `e4` 执行 `aui click`，必须以 `1` 退出且绝不触发坐标点击，`error.disposition` 为 `"refresh_view"`；新界面上的控件不得复用 `e4` 这个编号。
6. **如实上报效果**：对一个会回显写入值但不更新数据的测试控件执行 `aui type`，或对点击后无反应的按钮执行 `aui click`，结果不得标为 `delivered`；“提交”后超时的场景返回 `retry: "unsafe"`。
7. **内容边界护栏**：开启 `--content-boundaries` 时，应用内的文本内容被严格包裹在边界标记内，与 `aui` 元数据清晰隔离；密码框内容在任何输出中都不出现。
8. **控制权互斥**：在控制端点击 Take Over 后，Agent 并发发起 `aui click e1`，必须被互斥锁拦截（等待或返回 `75`），绝不发生抢鼠标或误点。人选择“在真窗口操作”时，控制页不注入任何输入事件。
9. **锁自动释放**：接管中直接关闭浏览器，锁在 `30s` 保留期后释放并回到来时的状态，`aui status` 显示释放原因；Agent 用旧引用续跑被拒绝。
10. **Handoff 可续等**：`aui handoff "请验收"` 在 `1s` 内返回 ID；`aui handoff wait` 多次以 `75` 返回后，人类再提交结论，下一次 `wait` 正确拿到；期间重启 Agent 与常驻进程，结论不丢，重复读取结果一致。
11. **Reject 闭环**：人类在控制端操作界面、点选 `e5` 并填写意见点击 Reject；`aui handoff wait` 以退出码 `10` 返回，`ok` 为 `true`，输出包含人类意见、`e5` 引用以及人类操作后的压缩大纲。Pass 返回 `0`。
12. **控制服务鉴权**：无令牌、令牌已用过、`Host` 为外部域名、来自同机其他端口网页的连接全部被拒；`--listen 0.0.0.0:7788` 以 `125` 退出。
13. **远程单窗口隔离**：通过 `ssh -L` 连接远端 Mac 上的 `aui ui`（含两端端口不同的情况），本机控制端仅显示绑定的目标应用窗口（即使该窗口在远端处于后台被遮挡），且开启 `eN` 叠层后编号框与画面元素偏差不超过 `2pt`【提议】（含 Retina 2x 缩放）。
14. **弹窗可见可操作**：sheet、popover、右键菜单、文件选择框打开时，人类能在控制端看到并操作，编号框不错位；窗口最小化时控制端显示暂停原因。
15. **授权状态如实**：在 macOS 27.3 上只授权一个应用时，`aui status` 对已授权与未授权的应用给出不同且正确的结果；缺授权的操作以 `125` 退出并给出 `"grant_permission"`；`aui.app` 更新版本后授权仍有效。
16. **延迟**：命令送达 p95 `< 100ms`、热快照 p95 `< 150ms`【提议】，稳定等待单独列出；测试机型与被测界面随结果一并记录。

### 7.2 Phase 1b / 1c

17. **iOS 模拟器（1b）**：不打开 Simulator 或 Device Hub 窗口即可完成 `view`、`click`、`type`（含中文）、`scroll` 与完整验收闭环；外部输入被模拟器忽略时返回 `unverified`，不误报成功。
18. **Android 模拟器（1c）**：在带持续动画的界面上，热快照不因等待界面空闲而阻塞；中文输入在原生、Compose、WebView 三种输入框中均正确；验收闭环与 1a 行为一致。

## 8. 改动记录

### 8.1 v0.2.0（相对 v0.1.0）

吸收 `agent-desktop`、`agent-browser`、`sim-use` 与 `Mika` 的实战设计：

| 改动 | 借鉴来源与原因 |
| :--- | :--- |
| 默认无打扰执行（无障碍 API 优先），物理输入需显式 `--headed` | `agent-desktop`：避免 Agent 在后台跑 UI 测试时抢占宿主机焦点与鼠标 |
| `aui view` 新增 `--skeleton` 与 `--root <eN>` 下钻 | `agent-desktop`：应对 Electron / IDE 等超大控件树，比硬截断更省 Token |
| `eN` 绑定快照版本，过期拒绝盲点；JSON 新增 `error.disposition` | `agent-desktop`：防止界面刷新后误点，让 Agent 按确定性字段自动恢复 |
| 新增 `--content-boundaries` 内容边界护栏 | `agent-browser`：隔离应用内不可信文本，降低间接 Prompt Injection 风险 |
| 支持分层选择器（`eN` / `#id` / `--label`） | `sim-use`：兼顾极简短引用与稳定控件定位 |
| Phase 2 Android 驱动规划 Hidden Virtual Display | `Mika`：支持 Android 真机后台静默跑任务与独立干净推流，不抢主屏 |

### 8.2 v0.3.0（相对 v0.2.0）

首发平台定为 macOS 桌面，重心移到人机接管与验收。依据是 2026-12-26 的[需求调研](https://claude.ai/artifact/FdMDhqsLa4Y9qJPF2XHATD)与改稿时补查的 macOS 27.3 授权资料；**全部来自公开资料，未经真机验证**。

| 改动 | 来源与原因 |
| :--- | :--- |
| 定位改为以接管与验收为核心，痛点重排；`aui` 增加“UI 验收”读法 | 调研：单项能力各有公开工具做到，未找到把操控、接管锁与 Pass / Reject 合在一个会话的 |
| Phase 1 拆为 1a（macOS + 完整闭环）、1b（iOS）、1c（Android）；新增 Phase 0 实测关口与 V1–V7 | 原 Phase 1 同时做三个驱动，任一卡住都会拖住全部；macOS 未知最多，先测再写 |
| 动作分 `ax` / `bg` / `headed` 三档并逐个标明；菜单、快捷键、双击、拖拽在桌面端须 `--headed` | [`cua` 的测试](https://github.com/trycua/cua/blob/main/libs/cua-driver/docs/action-support.md)与[说明](https://github.com/trycua/cua/blob/main/libs/cua-driver/rust/Skills/cua-driver/MACOS.md)：后台开菜单会带起窗口，后台按键到不了菜单 |
| `retry_headed` 改为 `needs_headed`，禁止自动升级 | [`agent-desktop`](https://agent-browser.dev/desktop/errors-and-recovery)：遇到策略拒绝时不得自行切换模式 |
| 新增 3.6 节：按应用授权、两级授权、固定签名的 `aui.app` | [macOS 27.3 发行说明](https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes)；[开发者实测](https://developer.apple.com/forums/thread/863041)显示系统的信任检查在单应用授权下会误报 |
| 弹窗画面改为三个候选方案，由 V1 决定；叠层按布局版本对齐 | `includeChildWindows` 有[尺寸异常的报告](https://developer.apple.com/forums/thread/765360)，官方未说明单窗口捕获下的行为 |
| 控制服务必须鉴权：一次性令牌、Host 与 Origin 校验、仅监听回环 | 网页可跨站连接本机 WebSocket，Vite、OpenClaw 都因此出过漏洞 |
| `aui handoff` 改为立即返回 ID，新增 `wait` / `status` / `cancel`；结论落盘可重读 | 原 10 分钟阻塞正好撞上 [Claude Code 的命令上限](https://code.claude.com/docs/en/tools-reference) |
| 接管锁带续约与有效期；接管等写操作到安全边界；交还后强制刷新 | `agent-device`：人掉线不能把 Agent 永久锁死 |
| 接管区分“在控制页操作”与“在真窗口操作” | 改稿时补充：macOS 先行后，人常与目标窗口在同一台 Mac 上，注入输入会与人抢鼠标 |
| Reject 使用独立退出码 `10`，且 `ok: true` | 原 `1` 与“元素未找到”混用，Agent 分不清验收未通过和命令失败 |
| 新增 `delivery` / `retry`、`check_effect` 与写后读回 | `agent-desktop`：防止“提交”超时后重复提交 |
| 延迟拆成送达与稳定两个指标；新增 `--expect` | 原“`view -> click` < 300ms”与“静止等待 300ms”自相矛盾；网络请求期间界面也会静止 |
| `eN` 只增不复用；裸 `eN` 只认 Agent 最近的快照 | 旧编号可能恰好对上新控件；控制页刷新叠层不应让 Agent 的引用失效 |
| 压缩比写明对照基准与适用范围，要求不静默丢弃可操作控件 | 2,000 字符约能放 60 个控件，控件更多时只能折叠 |
| 远端 Mac 改用 `ssh -L`；写明与 `arc` 在 Windows 上的重叠 | [公开版 `arc`](https://github.com/agent-rt/arc#readme) 的被控端只有 Windows |
| iOS 改为直连模拟器服务；Android 改为设备端代理起步 | Xcode 27 不再附带 Simulator.app，有报告称 Device Hub 读不到控件；`uiautomator` 默认要等界面空闲 |
| Windows / Linux 统一为 Phase 3 | 原文开头写 Phase 2、路线图写 Phase 3，前后矛盾 |

**有待拍板的提议值**（正文中标有【提议】，改动不影响整体设计）：

| 项目 | 提议 |
| :--- | :--- |
| Reject 退出码 | `10`；家族其他工具的退出码未能核对，如有冲突需更换 |
| 等待时长 | 写操作等锁与 `handoff wait` 默认 `90s`；handoff 有效期 `24h`；结论保留 `7 天` |
| 接管锁 | 安全边界上限 `2s`；每 `5s` 续约；掉线保留 `30s` |
| 令牌 | `aui ui` 的令牌未使用 `10 分钟` 失效；`aui handoff` 的与请求同时到期 |
| 延迟与对齐 | 送达 p95 `100ms`；热快照 p95 `150ms`；叠层偏差 `2pt` |
| 系统与版本 | 最低 macOS 14.2；1a / 1b / 1c 对应 v0.1.0 / v0.2.0 / v0.3.0，Phase 2 / 3 顺延为 v0.4.0 / v0.5.0 |
| Windows 分工 | 操控复用 `arc`，`aui` 补画面与验收 |

**相对 v0.2.0 收紧或推迟的内容**：局域网直连推迟到 Phase 2（须先有 TLS）；`aui drag`、`aui do`、`aui app`、`--som` 推迟到 1b；`hotkey` 与 `key` 仍留在 1a，因为远程接管本来就要实现键鼠注入；iOS 与 Android 模拟器不再与 macOS 同期交付。
