# HAL — macOS 简体中文输入法 · 端到端计划

> **本文档是本仓库的唯一事实源（single source of truth）。**
> 所有 agent 开工前必须通读本文档。代码与本文档冲突时，以本文档为准；
> 要偏离任何已固定的决策（D1–D33），必须**先修改本文档**（写明理由），再改代码。

---

## 0. 给 agent 的工作规则

1. **一次只做一个 milestone。** 当前应做的 milestone 见 §9 进度表。上一个 milestone 的验收标准未全部通过前，不得进入下一个。
2. **不做计划外的功能。** 发现"好像应该顺手做"的东西，写进 §8 Backlog，不要实现。
3. **验收标准里标注「人工」的项由用户执行。** agent 完成开发后，给出一份逐条的人工验证 checklist，等用户确认后才算 milestone 完成。
4. milestone 完成后：在 §9 进度表打勾并写日期，更新 CLAUDE.md 的"当前状态"一行。
5. **代码洁癖是硬约束**，见 §7 代码质量守则。

---

## 1. 产品定义

**HAL 是给用户本人日常使用的 macOS 简体中文拼音输入法**，基于 InputMethodKit + librime，
长期目标是在候选排序层接入本地 AI（Mac Studio 上的模型做上下文感知 rerank）。

### 1.1 功能范围（v1 = M0–M6 的全部）

- 全拼简体中文输入，词库与智能组句由 librime + 雾凇拼音（rime-ice）提供
- marked text 组字、自绘横排候选窗、数字选词、空格上屏首选、翻页
- Caps Lock 切中英文，中文标点，自动学习用户词频（librime 自带）
- 通过脚本本地安装，作为日常主力输入法使用

### 1.2 明确不做（Non-goals）

双拼、五笔、繁体、手写、语音、竖排候选、皮肤系统、云同步、多用户、
iOS/Windows/Linux、App Store 上架、公开分发、安装器、自动更新、
遥测/统计上报、设置项国际化。用户即开发者本人，一切"产品化包装"从简。
**这些条目未经修改本文档不得出现在代码中。**

### 1.3 运行环境

- macOS 26+（用户当前机器），Apple Silicon。不做向下兼容。
- Xcode 26+，Swift 6 语言模式。

---

## 2. 架构总览

三层结构，两个进程外协作者。核心原则：**InputMethodKit 和 librime 都被封在各自的
adapter 里，互相不知道对方存在，中间只流动一种数据结构 `EngineState`。**

```text
macOS Text Input System
        │ NSEvent
        ▼
┌─ IMK Adapter ────────────────────────────────┐
│  IMKServer                                   │
│  InputController : IMKInputController        │   只翻译：事件进、渲染指令出
│    handle / activate / deactivate / menu     │   不含任何输入法业务逻辑
└──────┬───────────────────────────────────────┘
       │ KeyEvent（内部类型）
       ▼
┌─ Core（纯 Swift，可单测，不 import IMK/librime）┐
│  InputSession    会话状态机：组字/选词/翻页/加删词 │
│  KeyEventMapper  NSEvent → KeyEvent → X11 keysym│
│  EngineState     唯一状态结构（见 §2.1）         │
│  CandidatePipeline  删词 → 加词 → 重复的字         │
└──────┬───────────────────────────────────────┘
       │ InputEngine protocol
       ▼
┌─ Engine Adapter ─────────────────────────────┐
│  RimeRuntime   全局一次：setup/deploy/finalize │
│  RimeEngine    全进程一个 rime session（D32）  │
└──────┬───────────────────────────────────────┘
       │ C API
       ▼
   librime（预编译 dylib）＋ 雾凇拼音 schema

渲染侧：EngineState ─→ marked text（经 client）
                    └→ CandidatePanel（自绘 NSPanel）

未来（M9）：CandidatePipeline ── async ──> 进程外 AI reranker（本机/Mac Studio）
```

### 2.1 EngineState —— 全系统最重要的数据结构

每次按键处理完，`InputSession` 向上返回且**只**返回它。前端对 librime 一无所知，只会渲染它。

```swift
struct EngineState: Equatable {
    struct Page: Equatable { var index: Int; var hasPrev: Bool; var hasNext: Bool }

    var composition: Composition?   // 组字串 + 光标位；nil = 未在组字
    var candidates: [Candidate]     // 当前页候选
    var highlightedIndex: Int       // 页内下标
    var page: Page                  // 具名结构而非元组，否则 Equatable 无法自动合成
    var commitText: String?         // 非 nil 则本次需上屏
    var removal: CandidateRemoval?  // 刚被 ⌘⇧⌫ 删掉的那一格，只给动画用
}
```

引擎往上交的是更小的 `EngineUpdate`（组字串、候选对应的原始编码、librime 自己的高亮、上屏文本），
候选列表由 `InputSession` 按需分批去取：页面、高亮、加词和删词都归 HAL（D32）。

数据流永远单向：`key → InputSession → InputEngine → EngineUpdate → InputSession → EngineState → render`。
禁止任何组件绕过 EngineState 直接互相通信。

---

## 3. 固定设计决策（D1–D33）

每条 = 决策 + 一句理由。修改任何一条须先改本文档。

| # | 决策 | 理由 |
|---|------|------|
| D1 | 纯 Swift，**全程单线程跑在主线程**；热路径无 async。isolation 标注只加在必须的地方：`Panel/` 因为 AppKit/SwiftUI 强制 `@MainActor`，`Core/` 与 `Engine/` 不标（由 IMK 主线程契约保证），`RimeRuntime` 的两个静态量标 `nonisolated(unsafe)` 并注明理由 | IMK 回调在主线程，librime 单次调用 <1ms，单线程消灭整类并发 bug。2026-08-24 实测：Swift 6 下 `IMKInputController` 的 override **无法**加 isolation（子类方法不能比 ObjC 父类更严），`@preconcurrency import` 也只是把问题挪走——override 里连调用自身的隔离方法都会报 sending self。故保留「单线程」这条不变量，放弃用 `@MainActor` 表达它 |
| D2 | **零第三方 Swift 依赖**（librime 除外） | 依赖是最大的复杂度来源；本项目所需 AppKit/IMK/SwiftUI 全部自带 |
| D3 | 项目文件用 **XcodeGen**（`project.yml` 入库，`.xcodeproj` 生成物不入库） | agent 改 project.yml 可靠，改 pbxproj 极易出错 |
| D4 | librime 用 **官方 GitHub Releases 预编译 macOS universal 包**，不从源码 build；版本锁定并记入 `Rime/VERSIONS.md`，现在是 1.19.0 | 省掉整条 C++ 构建链；Squirrel 同样做法。2026-12-23 从 1.17.0 升上来：修好了 D29 的崩溃；同一份用户数据下每键 p95 从 3.4 ms 降到 1.3 ms，教词、忘词、重新部署、数字与标点的结果全部一致。代价：1.18.0 起 librime 会忽略约 92,100 次上屏没用过的学习词（`de21e7d`，没有开关；按用户的用量约两个月）。升级当天约三成学过的词因此不再参与排序，词典里有的词选一次就回来。让 HAL 每月用 librime 自己的备份与合并接口给旧词续期，在副本上试过，能保住原来的顺序；用户看过之后决定不做，直接升级 |
| D5 | schema 用 **雾凇拼音 rime-ice** 快照入库（同记 VERSIONS.md），随 app 打进 `Resources/RimeData` | 简体拼音最佳开源方案；快照入库保证可复现 |
| D6 | Rime 用户目录 = `~/Library/Application Support/HAL/Rime`，**不共用** `~/Library/Rime` | 避免与用户可能安装的 Squirrel 互相污染 |
| D7 | 首次启动同步部署（`start_maintenance` + `join_maintenance_thread`），部署期间菜单栏显示状态 | 个人工具，首启等几秒可接受，换来最简单的状态模型。运行中的重新部署见 D33 |
| D8 | 候选 UI 自绘：non-activating `NSPanel` + `NSHostingView`(SwiftUI)；**不用 IMKCandidates**；定位用 client 的 `attributes(forCharacterIndex:)` firstRect。每键的顺序固定为 **librime → marked text → 交还按键 → 问 caret → 候选窗**：后两步排到 `handle` 返回之后的下一轮 run loop（仍在主线程，连续按键合并成一次），拼音不等候选窗排版。候选可以用鼠标点选；librime 给的 comment（`uU` 部首查字的读音、错音提示）以次要文字跟在候选后面 | IMKCandidates 有定位 bug 且不可定制；SwiftUI 面板代码量最小，若实测有性能问题再降级为 CoreText 自绘（须先改本条）。2026-12-23 实测（M4 Pro，-O，不开窗口）：librime 每键中位数 0.4 ms、最坏 13 ms；SwiftUI 布局中位数 2.4 ms、最坏 12 ms，首次弹出 57 ms（启动时预热掉）——不需要降级。同日发现旧顺序是先问 caret、再排候选窗、最后才 setMarkedText，而宿主 App 要等 `handle` 返回才重绘，拼音白等一次布局和一次跨进程调用 |
| D9 | 按键翻译：NSEvent → 内部 `KeyEvent` → X11 keysym + modifier mask（librime 的表示）；映射表覆盖 §M4 列出的键，加上组字内编辑用的 Tab / ⇧Tab、⌥← / ⌥→（按音节移动光标）、⌥⌫（删一个音节）、Home / End、向前删除、小键盘 Enter。**组字期间键盘归 HAL**：除 ⌘ 组合键（D10）和 F 键外，librime 不认的键由 HAL 吞下，不漏给宿主 App；唯一例外是没有候选可选时（数字后面悬着的 `,`、邮箱地址），导航键先把已显示的文字上屏，再照常交给宿主。**离开时不丢字**：切走焦点、`commitComposition`、⇧Caps 时，正在组的内容按 Return 的规则原样上屏，不再丢弃。**带 ⌃ 的组合键一律不进 librime**：空闲时直接归宿主 App | librime 的 C API 收 X11 keysym；只映射需要的键，表保持小。2026-12-23 彻查：组字时按 Tab、Home、小键盘 Enter、⌃A 会漏给宿主 App（聊天框里小键盘 Enter 等于把半截拼音发出去）；空闲时 ⌃` 会被 librime 吃掉并弹出「方案选单」（VS Code 切终端正是这个键），⌃⇧3 / ⌃⇧4 会悄悄切换中英标点和简繁。音节级光标移动是 rime-ice 自带的绑定，只差 HAL 把键送过去。IMK 的 `commitComposition` 约定就是「现在把它提交掉」，丢弃等于吃掉用户打过的字，Squirrel 也是上屏原文 |
| D10 | **Command 组合键一律返回 false 交还宿主 App**，例外只有组字时的三个：⌘⇧⌫ 删词、⌘⇧↩ 加词（把高亮候选提到首位，或接进正在拼的词，见 D25）、⌘Z 撤销这次组字里刚做的这两样（没有可撤销的就照旧放行）。按住不放只算一次。空闲时三个都归宿主 | ⌘C/⌘V/⌘Z 被吞是输入法最恶劣的 bug 类别。例外只在有 marked text 时生效，那时宿主 App 本就不该对这串未上屏的拼音动作；2026-11-23 加入 ⌘⇧⌫：Shift+⌫ 太容易误按（见 D29），用户指定了这个键。2026-12-23 用户要求全面优化加词 / 删词：加词当时只能离开正在打的字、去控制中心手填编码；删错则要去控制中心翻列表，恢复还要重启输入法。⌘⇧↩ 与 ⌘⇧⌫ 成对，⌘Z 管两者的反悔。系统的按键连发要挡掉：按住 ⌘⇧⌫ 会一路删下去，按住 ⌘⇧↩ 会一路把后面的字接进词里。有的 App 会先把带 ⌘ 的键当快捷键吃掉（D11），所以 ⌘⇧↩ 和 ⌘Z 要在 Chrome、VS Code 里试过才算数（M13 验收） |
| D11 | 中英切换**在 HAL 内部完成**：Caps Lock 经 `hidutil` 重映射为 **F18**（映射表归 HAL_input 独占写入，见 D30），以普通 keyDown 抵达 IMK controller，controller 翻转 HAL 自己的模式；英文模式下按键根本不进 librime，字符由宿主 App 自己插入。切换模式本身**不切换系统输入源**，因此不需要 event tap、不需要「输入监控」「辅助功能」权限、不合成任何事件。模式是输入法级的一个开关，不是每个 client 各一份；librime 的 `ascii_mode` 不使用。唯一的系统选源行为是恢复：HAL 已是当前源、随后被系统踢回**兜底布局**时，监听 TIS 通知并用 `TISSelectInputSource` 尝试拉回。兜底布局 = HAL 为当前源期间 `TISCopyCurrentASCIICapableKeyboardLayoutInputSource()` 的答案（最近用过的 ASCII 键盘布局，如 British、ABC、U.S.），每次 HAL 成为当前源时记下；只有兜底布局被视为临时，切到任何其他源都视为用户主动选择、解除 sticky；调用有突发预算和冷却，拒绝 HAL 的 client 不得造成无限抢占循环；secure event input 开着（焦点在密码框）时不抢，等它结束再拉回；HAL 成为当前源后 1 秒内又被踢回（且不在 secure input 中）视为焦点 client 拒绝 HAL，不在原地重抢，等焦点移到另一个 client 再试；熔断冷却 30 秒后同样在下一次焦点移动时重试。焦点移动 = 前台 App 切换，或 IMK 在另一个 client 里激活 HAL（控制中心这类菜单栏弹窗拿走键盘焦点却不成为前台 App，只能这样认出；系统停在兜底布局时 IMK 仍会在新聚焦的 client 里短暂激活 HAL）。TIS 通知不保证送达，所以恢复轮询的每一拍、以及 HAL 自认不是当前源却收到按键时，都重读一次当前源，变了就走通知同一条路。**「要留在 HAL」跨重启保留**：兜底布局记在 `UserDefaults`，用户主动切走时清掉；进程启动和解锁时各按当前输入源重新判断一次，停在兜底布局就拉回。锁屏期间的输入源变化一律不算数，启动时屏幕已经锁着也一样。按住 Caps 产生的重复按键忽略，按一次只切一次 | 走系统输入源那条路的致命伤是**客户端交接窗口**：2026-08-24 实测，按下到 IMK 交接完成 VS Code 与 Ghostty 中位数均 415 ms，p90 1.9 s，最长 2.6 s；这段窗口里敲的键全部落进正在离开的输入源（日志里能看到用户按下 Caps 后 183 ms 起的 c/a/p/s 四个键仍进 HAL）。其中我们自己只占 1 ms，其余全在 WindowServer 把输入上下文从一个源交给另一个源的过程里，HAL 只是被通知方，压不下去。`TISSelectInputSource` 于同日在修正后的单一 input source 形状下复测，仍然返回 0 却到不了 focused client，故不用于实时中英切换；但 2026-08-25 解锁恢复已实测有效，低频自动恢复值得 best-effort 尝试。内部切换仍在同一毫秒生效；恢复不保证绕过 client 自己的输入源缓存。2026-09-29 Passwords App 密码框：系统 115 ms 内把 HAL 踢回 British 4 次，HAL 抢回 3 次后熔断，离开密码框后停在 British 只能 ⌃Space——密码框期间系统强制 ASCII 键盘、HAL 也收不到按键，抢只会把预算烧在注定被推翻的选择上。同日兜底改为问系统：HAL 已按 D16 / D20 以 DMG 对外分发，写死 `com.apple.keylayout.British` 时，兜底是 ABC / U.S. 的机器每次被踢都走「用户主动选择」分支、sticky 当场解除，连解锁恢复都不触发。HIToolbox 头文件写明输入法之下 TSM 用的就是最近用过的 ASCII 键盘布局（本机与 `AppleCurrentKeyboardLayoutInputSourceID` 一致，均为 British），系统踢 HAL 落到的也是它。只能在 HAL 为当前源时读：一旦选中任何 ASCII 布局，它就成了最近用过的那个，事后读永远等于新源，分不出兜底与主动。不用非 Layout 版本 `TISCopyCurrentASCIICapableKeyboardInputSource()`：HAL 声明了 Latn，本身 ASCII-capable，它会答 HAL；也不用「已启用列表里最后一个 ASCII 布局」：列表顺序不是 TSM 的选择依据。2026-10-25 控制中心：点开菜单栏控制中心，弹窗拿走键盘焦点、secure input 打开，系统把 HAL 踢回 British；secure input 一结束 sticky 就在仍开着的弹窗里连抢 3 次，每次约 20 ms 被推翻，0.26 s 打满熔断。此后输入源停在 British 不再变化，sticky 再无触发点，Caps Lock（F18）在 British 下无人接收，HAL 看上去就是死了，直到手动选回。被拒绝的选择在同一 client 里重试只会烧预算，换了 client 才有新机会；熔断冷却后若不重新武装，就等于永久放弃。2026-10-30 试过一版不占 Caps 的键位（⌥Space 切中英、⇧⌥Space 切 EN/EN+、⌃Tab 开 AI Editing），当天用户就要回 Caps，整版撤回。留下两条结论：⌃Tab 在 Claude 桌面版里一个 keyDown 都到不了 HAL（App 先当快捷键吃掉，浏览器、终端、VS Code 同理），⌥Tab 照常到达——带 ⌘ 或 ⌃ 的组合键不能做 HAL 的常驻快捷键，只带 ⌥ 的可以（组字时的三个 ⌘ 键是单独的例外，D10）；Caps 不 remap 也能接 ⌥Caps（`IOHIDSetModifierLockState` 本机实测无需权限，可把锁定翻回去），代价是大写灯闪一下、且要关系统的 Caps 防误触延迟（`CapsLockDelayOverride`）才不丢快速轻按。2026-11-12 系统在 secure input 结束后自己选回了 HAL，TIS 通知却没有送达，菜单栏停在错的状态，所以改为每一拍都重读（§6.2）。2026-12-23 彻查：HAL 在兜底布局上被重启（更新、被系统拉起）时，旧代码把兜底布局当成用户的选择，再也不回来；密码框开着时锁屏再解锁也一样，因为锁屏自己的布局变化被当成了用户主动切走。F18 和普通键一样会自动重复，按住半秒，模式来回翻十几次 |
| D12 | 中文标点、全半角、模糊音等输入行为**全部由 schema/yaml patch 配置**，v1 不做设置 GUI；配置方式写进 README | 用户即开发者；GUI 设置是伪需求，等日用中确证高频再加（M6 重新评估） |
| D13 | 错误哲学：**输入法进程永不 crash**。librime session 失效 → 重建 session + 清空组字；DEBUG 下 assert，RELEASE 下恢复。**同一时刻只有一个 HAL_input**：启动先拿 `HAL_input.lock` 的记录锁，被占着就请占用者退出（SIGTERM，5 s 不退才 SIGKILL），新的赢。SIGTERM 走正常退出：存用户词典、交还按键映射、清空锁文件；librime 启动之后，任何退出都要先 `RimeRuntime.stop()`，不能直接 `exit`；启动时锁文件里还有内容，说明上一次没有干净退出，记一条日志 | 输入法崩溃 = 用户打不了字，比任何错误状态都糟。librime 的用户词典只能由一个进程打开：2026-08-30 两个 HAL 同时在跑，后来的把词典当成损坏去「修复」，先前那个之后学到的词全丢了。macOS 把非正常退出都算作输入法崩溃，累计 11 次就禁用它，所以让位和被更新也必须是干净退出。librime 1.19.0 起，没 finalize 就退出必定段错误：它先卸载插件，再释放还用着插件的 session（2026-12-23 实测，1.17.0 不会） |
| D14 | 日志：`os_log`，subsystem `com.hal.inputmethod`，category 分 `imk` / `engine` / `panel` / `input-source`；无文件日志，看日志用 `scripts/log.sh`。**不记按键字符、候选和上屏文字**；DEBUG 构建才记每次按键的键码 | 系统原生，不造第二份日志事实源（控制中心的 Logs 页早已移除，2026-12-23 补记）。2026-12-23 彻查发现 Release 构建一直把每个按键的字符以 public 字段写进系统日志，已去掉 |
| D15 | Bundle ID = `com.hal.inputmethod.HAL`（必须含 "inputmethod"，TIS 识别输入法的约定）；`InputMethodServerControllerClass` 须写**模块限定名** `HAL.InputController`；`InputMethodConnectionName` 必须写成 **`<bundle id>_Connection`**（即 `com.hal.inputmethod.HAL_Connection`）；用 `LSUIElement=1` 而非 `LSBackgroundOnly`；HAL 是单一 input method，不声明 `ComponentInputModeDict`；顶层声明 `TISIntendedLanguage=zh-Hans` 和 character repertoire = `Hans`，但不声明 `TICapsLockLanguageSwitchCapable`（D11）；显示名来自 `Sources/App/Resources/*.lproj/InfoPlist.strings` 里以 input source ID 为 key 的条目 | 连接名不匹配时 IMKServer 注册的 mach service 名与 Info.plist 声明的对不上，输入法能注册却没有 client 连得上。`Hans` 是 ISO 15924 script code，原先的 `zHans` 无效。子 mode 虽能 enabled，却会留下 `TISTypeKeyboardInputMethodModeEnabled`、`selectable=false` 的父源，而 macOS 输入菜单和历史记录实际选择的正是父源，导致非 Terminal App 无法切回。系统 Caps opt-in 会与 HAL 自己的跨 App 监听器竞态，因此明确省略。LSBackgroundOnly 会禁止 M4 候选 UI；缺 InfoPlist.strings 时列表显示裸 ID |
| D16 | 签名有两条路径。日常开发是本地 ad-hoc 签名（`HAL_CODESIGN_IDENTITY` 可换）、不 notarize，安装 = `scripts/rebuild-dev.sh`：先注销除已装版本以外的所有登记（查一次 Launch Services 要两三秒；Xcode 会登记它构建的每一份，菜单栏的 Open HAL 因此打开过一个月前的 Debug 版），新 bundle 放在已装版本旁边验签，再改名换上，**换好之后**才让旧进程退出，最后注册、拉起、确认新进程在跑。中间没有 HAL 可用的空档 0.4 s。暂存的那份用点号开头的隐藏名字，否则 Launch Services 会把它登记下来，改名后留下一条死记录。`CFBundleVersion` = 提交数。**对外分发另走一条**（D20）：`scripts/release.sh` 产出 arm64-only、Developer ID 签名、hardened runtime、已 notarize 并 staple 的 DMG；装机端既不是 pkg 也不再是脚本，DMG 里的 `HAL.app` 自带安装器（D20） | 单机自用要最短路径，给别人用则必须过 Gatekeeper。两条路径分开，才不会让每次开发构建都去等 Apple 的公证队列；`--timestamp=none` 与 ad-hoc 都是 notarize 的硬阻断，只能在分发那条路上换掉。先换再停：任何一个输入框都可能在安装途中把 HAL 拉起来，那时不能拉起旧的那份。build 号用提交数：同一个 0.1.5 的不同构建原先号码全一样，安装器分不出新旧 |
| D17 | 测试策略见 §6：Core 层纯单测；RimeEngine 真 librime 集成测试；IMK 层不自动化，用人工测试矩阵 | 跨 App 的 IMK 行为无法可靠自动化，不假装能 |
| D18 | 上下文获取（为 M9 备）：HAL 只保留**本会话最近上屏文本的滚动缓冲**（内存中，上限 200 字符，deactivate 即清）作为 AI 上下文；不读取客户端屏幕内容；数据永不离开用户自己的机器 | 隐私红线 + 很多 client 根本不提供周边文本，降级路径必须是常态路径 |
| D19 | AI（M9）：**只 rerank、不生成**；进程外服务（unix socket/localhost TCP + JSON）；**永不阻塞首帧**——Rime 候选立即渲染，AI 结果到达后 patch 面板；任何失败/超时 = 静默用 Rime 原序；默认关闭 | AI 永远不能让输入法变卡或变错 |
| D20 | 许可与分发：**不复制 Squirrel 代码**，只参考其行为。2026-08-27 起 HAL 开始对外分发，形式固定为单个 `HAL-<version>-arm64.dmg`：**只做 Apple Silicon**，由 `scripts/release.sh` 一条命令产出，装机全在用户自己的 home 下、不要管理员密码。2026-08-27（0.1.2）起 **DMG 里只有一个 `HAL.app`**：已 notarize 并 staple 的 `HAL_input.app` 压成 `HAL_input.zip` 放进 `HAL.app/Contents/Resources`，安装 / 更新 / 修复三种情形全部由 app 内的 `HALInstaller` 判定并执行（比对 `HAL.app` 与 `HAL_input.app` 的版本号决定显示哪一种；两个 bundle 都解包验签之后才动已装的，换好再停旧进程，同 D16；卸载先把 HAL 移出输入源列表，再停进程、删 bundle、交还按键映射），`Install.command` / `Uninstall.command` / 中文《使用说明》一并删除。librime (BSD-3) 与 rime-ice (GPL-3) 都以固定版本快照随二进制发出，GPL 的源码提供义务落在收件人身上：**每个拿到二进制的人都必须能拿到对应源码**（本仓库已含两者完整快照与 `Rime/VERSIONS.md`）。仓库公开时自动满足，这也是默认选择；一旦转回私有，就必须把每个收件人加成协作者或另行给源码，否则不能再发二进制。HAL 自身代码是 **MIT**（2026-08-27 选定，用户要的就是「随便给人用」），与 rime-ice 的 GPL-3 不冲突：HAL 不派生自 rime-ice，librime 读任何 schema，词库只是运行期数据，属于 GPL-3 §5 的 mere aggregation | 保持代码血统干净。分发一旦发生，GPL 的源码提供义务就必须有一个明确的履行方式，公开仓库是最省事的那个。只发 arm64 是因为 librime 快照虽是 universal，但 M 系列之外没有测试机——发一个从未跑过的 x86_64 slice 不如不发；分发构建因此把嵌入的 dylib 一并 `lipo -thin arm64`，脚本会逐个文件校验，混进 universal slice 直接构建失败。0.1.1 发出去当天就把装机端从 shell 脚本换成 app 内安装器：`Install.command` 无论怎么签名都要用户「右键 → 打开」才能绕过 Gatekeeper，是整个上手流程里唯一需要写说明书的一步，而已 notarize 的 `HAL.app` 双击即开；输入法做成 app 内的 payload 之后，首装、升级、修复复用同一条代码路径，也不必再为「装过了但坏了」单发一个脚本 |
| D21 | **候选窗外观（配色方案）可由用户选**；2026-08-26 起，Fuzzy Pinyin 作为控制中心独立页面，是一个**通用模糊音规则编辑器**：每条规则按用户方向存储为「输入 `input` → 匹配音节 `match`」（如 `din → ding`，输 din 出 定/顶/丁），持久化于 Settings.json，**改了就生效**：控制中心存盘后发 distributed notification，HAL_input 写 `rime_ice.custom.yaml` 的标记块并原地重新部署（D33），没有 Apply 按钮、不重启任何进程；写入层负责反转成 rime 的 `derive/^match$/input/`，`match` 含正则元字符时原样透传（韵尾规则如 `ang$`）。`din → ding` 只是预置的种子规则，旧 `fuzzyDinToDing` 设置自动迁移。其余一切（标点/全半角等输入行为）仍按 D12 不做 GUI——D12 管的是输入行为，这条单独画候选窗外观与该编辑器的边界。用户面对的是完整的 `~/Applications/HAL.app` 控制中心（Home / Words / Fuzzy pinyin / EN+ / AI editing / Appearance / Keys / About，标准 `.application`，非 `LSUIElement`），不是一个叫 HAL Settings 的临时面板；2026-08-27 起 target / product / 安装文件三者全程同名：输入法是 `HAL_input` → `HAL_input.app` → `~/Library/Input Methods/HAL_input.app`，控制中心是 `HAL` → `HAL.app` → `~/Applications/HAL.app`，安装时不再改名；bundle ID 不变，仍是 `com.hal.inputmethod.HAL` 与 `com.hal.inputmethod.HALSettings`。两个进程不用 XPC、不用 App Group，就靠 `~/Library/Application Support/HAL/Settings.json` 一个小文件——HAL 在每次 `CandidatePanel.show()` 时读一次，控制中心选中即写，不需要重启 HAL、不需要两边握手。**控制中心的画面规则（2026-12-23）**：保留深色画布、随配色联动的强调色、侧边栏与内容各一块玻璃板；玻璃板里不再套卡片，内容是压在发丝线上的行；标签用句首大写的普通文字，不用全大写小标题、胶囊、超过 semibold 的字重；说明文字只留具体状态。**当前选中的东西一律长成高亮候选的样子**（强调色圆角矩形，字色随之变）：侧边栏当前页、各种选项、鼠标下的词；其余都是普通文字和发丝线。强调色上的字按底色亮度取黑或白，候选窗、菜单栏、控制中心同一条规则 | 2026-08-25 用户明确要求先做成完整 HAL app，并用网球作为统一 logo；后台输入法与控制中心仍必须进程隔离，避免开关 GUI 影响输入。早先内部保持不同 product name，是因为 Xcode 同一 build products 目录不能同时产出两个 `HAL.app`。2026-08-26 输入法构建产物改名 `HAL_input.app`（用户要求消除两个 entity 共用 `HAL.app` 的套娃混乱）之后，这条约束自动消失：产物已是 `HAL_input.app` 与 `HAL.app`，本就不撞名，`HAL Settings` 与安装时改名成了纯历史遗留。2026-08-27 用户要求全程同名，遂改。代价是 Swift module 名跟随 PRODUCT_NAME 变成 `HAL_input`，Info.plist 的 `InputMethodServerControllerClass` 必须同步写 `HAL_input.InputController`——半吊子改名（只改 PRODUCT_NAME 不改这里）会让 IMK 静默创建不出 controller，输入法从输入源列表消失，2026-08-27 已实际踩中一次。不用 App Group 是因为 D16 的本地 ad-hoc 签名无法配置 provisioning，一个文件足够；日志走系统 store，不需要进程通信。2026-08-26 用户先要求把高频 `din → ding` 做成开关，同日再要求推广为 universal custom rule（避免 Swift 里硬编码单条规则），save/restart 收成右上角单按钮。2026-12-23 去掉这个按钮：杀掉再拉起输入法会打断正在用它的每个 App，还可能被系统踢回兜底布局；实测原地重新部署只要 0.14–0.18 s。画面规则来自用户 2026-12-09 对所有界面定的设计准则，取代 2026-08-26 的「毛玻璃卡片」版式。字色原先固定用白，压在 Forest 这类浅色上看不清 |
| D22 | 英文有两个 profile：`EN` 是现有的完全直通；`EN+` 是保守的聊天/写作辅助。Caps Lock 仍只负责中文 ↔ 当前英文 profile，Shift+Caps Lock（即带 Shift 的 F18）切 `EN` / `EN+`。profile 属于当前 IMK controller，默认 `EN`；状态栏显示 `中` / `EN` / `EN+`。EN+ **不用 marked text**，只观察宿主即将接收的 ASCII 单词按键，以当前 client 的 caret range 校验连续性；用 macOS 原生 `NSSpellChecker` 取最多 3 个离线补全并在 caret 旁横排显示，候选可见时 Shift+Tab 循环高亮，Tab 接受高亮候选，点一下接受那一个，Esc 关闭；所有方向键（含 Shift 选区）、普通数字、Option/Control/Command 组合键仍交还宿主。接受时必须复验 caret 无移动且无选区，用完整候选替换 HAL 观察到的 prefix 范围，不再以无指定范围的后缀插入提交；range 不可用时放行 Tab。补全延迟由 `HAL → EN+` 配置，范围 0–300 ms、默认 75 ms，是 D12 的一个明确例外。HAL 不读取输入框周边文本，也不猜输入框是聊天还是代码 | 英文补全是可选辅助，不应把今天稳定的英文直通变成另一套 composition；显式 profile 比按 App/网页做脆弱的语义猜测可靠。IMK 能提供当前 client 与 caret 几何/范围，足够把状态和面板约束在当前输入位置，但不保证知道该输入框的业务含义。系统词典实测 `hel→hello`、`tha→that's`、`bec→because` 排序优于无频率主权重的 melt_eng 原始表；多个候选减少系统首选不合意时的死路。2026-09-30 用户报告 Outlook 中 Tab 补全产生多余空格、左右键无法导航邮件草稿：英文方向键必须归宿主，用 Shift+Tab 选候选；完整词的显式范围替换避免把后缀当独立文本插入，具体 Outlook 行为仍待装机人工验证；延迟是高频手感，用户实测 200 ms 偏慢，因此值得成为第二个 GUI 输入行为例外。系统服务失败时空候选就是完整降级路径 |
| D23 | ASCII 直通短语：中文模式下输入 `e.g.`、`i.e.`、`etc.` 这类含标点 ASCII 片段不必切英文——HAL 为每个短语生成「每个打字中间态都全匹配」的 recognizer 正则（如 `^e(\.)?(g(\.)?)?$`）写入 `rime_ice.custom.yaml` 标记块的 `recognizer/patterns/hal_ascii_pass`；`.` 等标点因此不再触发中文标点上屏，composition 原样保持，空格/回车按 librime 默认上屏原文。短语列表存 Settings.json，在 Fuzzy Pinyin 页编辑，与模糊音规则一样改了就生效（D33）。约束：短语以字母开头、可打印 ASCII、无空白、不含 `/`。纯 yaml 实现，IM 代码零改动 | 2026-08-26 用户提出输 e.g. 变「饿。给。」不可接受。备选的 Core 层按键拦截需要自绘 composition 状态机加按键回放，复杂且有边界情况；recognizer 方案已在真实 librime 上验证：中间态全匹配即可让标点留在 composition、空格直接上屏原文，且不影响正常拼音候选（e 仍有 饿/呃）。与 D12/D21 一脉相承：输入行为走 yaml patch，GUI 只管理短语列表 |
| D24 | Caps / Shift+Caps 切换后在当前 caret 附近显示一次短暂的切换动画。输入层只发布 `中文 / EN / EN+` 语义；独立的 non-activating panel 只负责跨 App 定位、生命周期和降级；全部具体画面、动画时序、画布尺寸与锚点偏移集中在单个 `SwitchAnimationEffect.swift` 实验皮肤中。首版暂用「网球发球 + Aurora 光轨」，但**网球视觉语言未定稿**，不得写进 `InputController`、panel 基础设施或 Core；无有效 caret 坐标时静默跳过，菜单栏仍是永久兜底；Reduce Motion 下只做短促淡入淡出。模式标签从第一帧就在；连着切换时不重播入场，只换标签；**接着打字时立即淡出**，位置让给候选窗 | 2026-08-27 用户要求先做一个炫酷版本试玩，同时明确未来换设计时不应牵连输入逻辑。把语义触发、窗口机制和可替换皮肤切成三层，才能让这次实验保持便宜且可撤销 |
| D25 | **加词**：一条 = 编码 → 词，存在 `~/Library/Application Support/HAL/AddedWords.json`（新的在前）。输入的编码（或选走前半句之后剩下的那段编码）与规则完全匹配时（忽略分隔符与大小写），该编码的所有词按新旧顺序排到候选最前；librime 列得出的就用它自己的候选，列不出的由 HAL 插一条**字面候选**，选中即上屏原文。**新词同时教给 librime**：停手时在备用 session 里用这个编码把词逐段拼一遍（每步选能接上剩余部分的最长候选），librime 从此学会它，进长句、简拼和模糊音，读音由它自己定；教会的记 `taught: true`，教不会（英文词、编码不是读音）或本来就列得出的记 `false`，不再重试。教会的词久不用也会被 librime 忽略（D4），那时长句里不再优先，编码完全匹配时仍排第一。撤掉一条 `taught` 的词时让 librime 一并忘掉，等于没加过。入口两个：组字时 ⌘⇧↩；控制中心 Words 页（先填词，编码按读音自动填好可改）。**⌘⇧↩ 作用在高亮候选上**：它用完全部编码，就提到首位；只用掉一段，就先收下这一段、接着选下一段，用完编码的那一下把拼成的整个词加给这些编码，候选窗回到整段编码、新词排第一，不上屏。前面用空格或数字一个个选出来的单字也算这个词的一部分；选出来的词组不算，它后面的 ⌘⇧↩ 只管剩下那段编码。⌘Z 一步步按原样退回去。**找字**：刚选的那一段后面又是同样的编码时，选过的那个排第一（`zhizhi` 选了 芷，第二个 `zhi` 首选就是 芷；一个字母的简拼不算）；`` ` `` 加偏旁的拼音只留下带这个偏旁的字（rime-ice 自带，`` zhi`c `` 里 芷 在第 4 个），这时 HAL 不往候选里加东西，⌘⇧↩ / ⌘⇧⌫ 的编码只算反引号前面的部分。此外 librime 自带「逐字选一次就学会」。仍然不直接写 librime 用户词典、不碰 custom_phrase | 2026-08-28 用户加了 `schematics → schematics` 却无效：rime-ice 英文词库里只有 `schematic`，librime 永远产不出这个候选——用户要的是「我说了算」，不是「librime 恰好给了才算」。2026-12-23 彻查：用户实际在拿这张表加生词，但字面候选绕过 librime，它从没学到，长句里永远打不出来。实测让 librime 自己拼一遍之后「这个剧风太宽 → 这个锯缝太宽」，一次 1–4 ms，别的 session 立刻就认；按模糊音打出的编码，学成的也是规范读音。规则从 Settings.json 搬进单独的文件，是因为 ⌘⇧↩ 让输入法也要写它，与 RemovedWords.json 同一套双写约定（写前重读）；AddedWords.json 不存在时从旧 Settings.json 的 `weightedCandidates` 搬一次，用户的词不能丢。2026-12-23 用户要打一个词库里没有的叠字词，没有顺手的办法加：⌘⇧↩ 无从下手；那个字排在整段编码的第 42 个、单个音节的第 27 个，一共要翻 10 页、按 16 个键；选好前一个再按 ⌘⇧↩，加进去的是那个单字，以后这个音节每次都先出它。现在只找一次：用偏旁找，加好并上屏一共 11 个键，只打不加 8 个键，librime 照样学会。偏旁筛字实测 20 个字里 18 个打出偏旁拼音的头一个字母就进前 6 个；词库里一直有，但 HAL 哪里都没提过，所以写进控制中心的按键表 |
| D26 | 切换动画有两套皮肤，用户可选：默认是**盖章**——caret 旁放大呈现一枚居中的 artwork，右上角挂 `中` / `EN` / `EN+` 小徽章；选 `Tennis` 则播放**原来的网球发球动画**（原封不动保留）。盖章的默认 artwork 是随 app 分发的 **Miku SVG**（`Resources/Brand/logo.svg`，与 HAL 的标志是同一个文件），**用户可以换成自己的图**——`NSImage` 读得动的都收（SVG / PNG / PDF / JPEG / HEIC），SVG 走系统 `_NSSVGImageRep`，零第三方依赖。一张图三个模式通用，模式只由右上角徽章区分。控制中心把选中的图缩成最长边 256 px 的 PNG，**存一份**进 `~/Library/Application Support/HAL/Artwork/`，依次命名 `custom1` / `custom2` …，**导入的图都留着**，只有用户点 Remove 才删，Settings.json 只存一个 `switchAnimation`：`miku` / `serve` / `file:<名字>`；原图大于 64 MB 或解不出在 GUI 当场拒绝，运行期读不到就静默回落。GUI 在 Appearance 页的 Switch animation 一节：自播的真皮肤预览（轮播 中 / EN / EN+，点一下重播）+ Miku / Tennis / 已导入的每张图各一格（名字就是 Custom N）+ 一个 `+`，全部单选，没有开关、没有模式选择器；拖文件进这一节即新增一张。D24 的三层分层不变：语义触发在 InputController、窗口机制在 `SwitchAnimationPanel`、两套皮肤各占一个文件（`SwitchAnimationEffect.swift` 盖章 / `SwitchAnimationServeEffect.swift` 发球），`SwitchAnimationScene.swift` 只做二选一与画布/锚点转发。动图（GIF / APNG）不做 | 2026-08-28 用户要更多可定制项，第一项就是切换特效贴自己的 artwork。发球轨迹是为「网球」这一个具体形象编排的，换成一只猫沿抛物线飞出去只是滑稽，所以自定义 artwork 走中性的盖章入场；但发球本身用户仍然喜欢，于是原样保留成三选一里的一个 tile（用户明确要求跟 artwork 用同一个选框，而不是单开一个开关），而不是删掉——两套皮肤各自一个文件，谁也不牵连谁。SVG 用 NSImage 原生解已在本机验证（`public.svg-image` 在 `NSImage.imageTypes` 里，rep 是 `_NSSVGImageRep`），不必为一个装饰功能引入第三方渲染器（硬规则 4）。复制进 App Support 而不是记住原路径：原图常躺在 Downloads 里被删被移，输入法进程也不该去碰用户的任意目录。2026-12-23 改成导入时缩小：盖章只画 58 pt，原图照抄等于让输入法常驻一张几 MB 的照片；缩过之后原来 4 MB 的上限只会挡住普通照片 |
| D27 | 选中文字后按 Option+Caps 打开选区旁的 non-activating AI Editing 面板；单次最多 1500 UTF-16 code units，`1` = Proofread、`2` = Rephrase、Return 应用，这三个也都能点；Esc 关闭，**其他按键关闭面板并照常交给宿主**，点面板以外的地方也关闭。模型的文字边写边显示，写完标出改动（新词垫强调色，旧词划掉；改动比留下的多就只显示新文本）。打开时快照 client、range 与原文（去掉两头空白：三击选段会带上换行），替换前逐项复验，任何一项变化都拒绝；选区里有混合格式时只替换变了的那几处，加粗和链接留着；结果会删掉图片时拒绝。失败的原因写在面板里。不经过剪贴板、不读取选择范围外的文本；面板始终不激活、不抢宿主焦点 | 模型调用需要秒级等待，期间用户可能切 App、换文档或改选择。提交前复验是防止旧结果覆盖新文本的安全边界；non-activating panel 则保持输入法交互不打断正在编辑的 App。2026-12-23 彻查推翻了原先的「keyboard-only」：用户刚用鼠标选完字，面板却点不动；整段写完才一次显示，等的时候看不到进度；整段替换会抹掉选区里的加粗和链接 |
| D28 | AI Editing 有两个 provider：默认的 Apple Intelligence 与用户自管的 OpenAI-compatible Chat Completions endpoint；HAL 不下载、启动或管理第三方模型，也不发送 model name。provider、endpoint、timeout 与用户自己的 Rephrase prompt 存在共享 `Settings.json`，下一次请求即时生效。**两个 provider 收到的请求完全一样**（`Core/AIEditPrompt.swift`）：system prompt + 语言约束 + 两个示例 + 选中的文字；Evals 打分用的就是这一份，由 CoreTests 守着两边一致。Rephrase 的 system prompt 在 `HAL → AI editing` 可改可恢复，**改过才存**，没改的随版本更新；自定义之后它就是全部约束，不再附语言约束和示例（用户可能就是要翻译）。Proofread prompt 固定为保守纠错契约，不暴露编辑。endpoint 写到主机和端口就够，其余补全；页面上的 Test 真跑一次，报用时或错误。timeout 指**多久没有新输出**，不是总时长。每次请求只读取一次整份 AI Editing 设置，保证 provider 与 prompt 属于同一个设置快照 | Rephrase 的目标风格是主观偏好，应由用户掌握；Proofread 的名字、数字、格式与语气保护属于正确性边界，不应被一个设置页意外削弱。HAL 抽象的是协议而不是模型部署位置，同一份 prompt 必须跨 provider 一致。2026-12-23 彻查：旧版把整份默认 prompt 抄进 Settings.json，打开过这一页的人从此收不到更好的默认值，所以改存「有没有改过」；旧字段 `rephrasePrompt` 不再读取，改过的要重写一次。总时长超时会掐断还在写的长回复 |
| D29 | 删除列表：用户不想看到的词存在 `~/Library/Application Support/HAL/RemovedWords.json`（`RemovedWords`，文件不存在时取内置默认表）。组字时 ⌘⇧⌫ 把高亮候选加进列表，`RemovedWordsProcessor` 从此在整个候选列表里跳过它、后面的词补上来（全部候选都被删时原样显示）；这次组字结束时再让 librime 忘掉学习记录，所以组字期间 ⌘Z 能原样撤销。删的时候候选窗播放退场动画：被删的词划线变红、上浮淡出，后面的候选向左滑入补位，窗口尺寸直接取删后的页面。`RimeSpellerPatch` 把整张列表写成 `translator/dictionary_exclude`，停手几秒后原地重新部署（D33），组句也不再用，单字也一样。高亮的是用户加的词（D25）时，⌘⇧⌫ 撤掉那条加词；撤完它仍排在原处（librime 自己也把它放在那里）才同时进删除列表，所以一次按键总能看见效果。反过来把删过的词加回来会让它离开删除列表。组字时 ⌘⇧⌫ 一律由 HAL 吞下，不漏给宿主 App。组字时 Shift+⌫ 就是普通 ⌫（librime 不认 Shift+BackSpace，放过去会让宿主 App 改 marked text）；空闲时 Shift+⌫ 照旧交给 librime，它把紧随上屏的退格当作撤销那次学习。控制中心 Words 页按删除时间倒序列出全部词，点一下即恢复，不重启。该文件与 AddedWords.json 是 Settings.json 单写者规则之外的双写者：两边写前都重读文件。内置默认表是用户逐条过目定的：维护者手钉整数权重（99999 / 88888 / 66666 / 9999）里压过普通词的二次元、游戏、饭圈梗、品牌与名人词，外加海狗；**MOBA 常用语保留**（补刀、大招、出装、打团、回蓝、影魔、圆盾、背刺、暴击、国服）；修正语料毛病的钉子（不了 > 不料、女儿 > 女二）不动 | 2026-10-23 用户报告 `haigou` 首选海狗、二次元词霸占排序：base 里 117 个词手钉 99999、5863 个钉 9999，1714 个编码因此首选是钉子词（正太 99999 > 正态 1180，结界 88888 > 结节 24070，原神 99999 > 元神 33955）。用户看完名单要求整批删掉、只留 MOBA 常用语。「覆盖词典放在 import_tables 前面」不可行：librime 编译词典时只对单字去重。构建时改写词典文件试过又撤掉：Xcode 只在可执行文件变化时重签，脚本改过的资源会让签名失效，且改动 GPL 文件要带修改声明；`dictionary_exclude` 是 librime 1.14 起的运行期黑名单，查词与组句都生效，没有这些问题。2026-10-25 用户对 `wsmw` 的首选无双铭文按 Shift+⌫ 无效：它只在 tencent 词库里，忘掉学习记录后仍是唯一完整匹配的四字词，再被误上屏一次又学回来——所以 Shift+⌫ 必须连词库词一起删，即时隐藏靠 HAL 自己过滤，因为 `dictionary_exclude` 要重新部署才生效，而输入法不在打字途中部署。输入法不能写 Settings.json，删除列表因此单独成文件。2026-10-30 输入法第一次崩在 `dictionary_exclude` 上（15:42，经 librime-lua filter 拉候选触发），当时用户选择保留它、等上游修好再按 D4 升级，不停用、不自编。2026-11-03 又崩一次：用户删过 `L`，中文模式下 Shift+`LED` 时 librime 段错误（`DistinctTranslation::Next` 空指针）。rime-ice 的 A–Z 各自是该编码唯一的词条，`gei`/`nin`/`me` 等音节也只有一个字；`dictionary_exclude` 把最短编码那组滤空后，librime 1.17.0 的 `ScriptTranslation::PrepareCandidate` 跳过空组却不更新「已耗尽」标志，返回空候选（#1149 是同类崩溃，#1152 只修了空组在中间的情况；这一种 2026-11-04 由 #1263 修好，1.18.0 起的正式版都带着）。升级之前单字只在显示层隐藏、不进 `dictionary_exclude`；2026-12-23 换成 1.19.0（D4）后去掉了这个例外：排除 `给`、`您`、`能` 后输入 `gei`、`nin`、`neng`，1.17.0 必崩，1.19.0 能翻到底。`RimeEngineTests.testRemovedSingleLettersKeepLibrimeAlive` 守这条。2026-11-20 用户打 `tongyi` 出不来统一：统一和余额都在删除列表里，是 Shift 还没松就按退格误删的；2026-11-23 又发现 le、liao 打不出「了」：`了`、`勒` 是 le 的前两个候选，被连按两下 Shift+⌫ 删掉，删得无声无息。删词键因此改成 ⌘⇧⌫（用户指定，见 D10 的例外），并加删除动画，误删当场就看得见。2026-12-23 实测确认：`dictionary_exclude` 对没学过的词在组句里也生效（排除「上海」后「我们明天去上海」变「我们明天去伤害」），对用户词典里的词不生效，所以忘掉学习记录和它缺一不可；同日把「下次部署」从「下次重启进程」（一次能跑 16 天）改成停手几秒后 |
| D30 | **HAL_input 是系统按键映射（`hidutil` 的 `UserKeyMapping`）唯一的写入方**。整张表 = Caps Lock → F18（D11，固定）+ 用户在控制中心 **Keys** 页选中的顶排键 → 各自的普通 F 键（如 Dictation 键 → F5）。表由 `Core/KeyMapping.swift` 纯函数算出；`App/KeyMappingWriter.swift` 启动时整表写入、退出时清空；控制中心存盘后发 distributed notification `com.hal.inputmethod.settingsChanged`（D33），HAL_input 发现 `functionKeys` 变了就重写（按 F 键时 HAL 收不到任何按键，不能等下一次读 Settings.json）。顶排键的系统 usage 取自 Apple 键盘的 `FnFunctionUsageMap`；开启的键按不按 fn 都发普通 F 键，F 键绑定什么仍在 System Settings 里设。默认一个都不开，装上 HAL 不改键盘。不做任意键 → 任意键的通用重映射 | `UserKeyMapping` 是全局单张表，`hidutil property --set` 整表替换：2026-12-06 用户为截图把 Dictation 键映射成 F5，HAL 一重启就被只有 Caps 的表冲掉，退出时清空更会连别人的映射一起抹掉。两个写入方各做读-改-写必有竞态，只能有一个主人；映射放进看得见的页面，日后不会忘了它从哪来 |
| D31 | **菜单栏与外设电量**。**下拉**是 HAL 自绘的 non-activating 面板（`ModeStatusPanel`），不是 `NSMenu`：点状态项（按下即开）挂在它正下方；像菜单一样关闭：再点一次状态项、点别处（全局鼠标监听，不需要权限）、按任意键（只有 Esc 被它吃掉）、切 App 或切 Space。三块，中间只用细线分隔、不加组标题：① 当前模式，`中` / `EN` / `EN+` 三格，当前格用配色方案的强调色点亮，**只显示不切换**，切换仍只靠 Caps（D11）；HAL 不是当前输入源时整块换成一行状态加 `⌃ Space` 键帽；secure event input 把 HAL 挡在外面期间，这一行改为 `Secure input` 加占用它的 App 的图标与名字、不出键帽，因为那时 `⌃ Space` 选不回来，状态项的图标位也换成那个 App 的图标。② 每台配对的 Logitech 设备一行：类型图标（取自 0x41 通知 flags 低 4 位：键盘 / 鼠标，其余用通用无线图标）、代号、电量条、百分比；一台都没有时整块不出现；充电中的显示闪电，报得出电量才带数字；睡着或断开的变暗。③ `Open HAL`。配色跟随用户选的候选窗方案（D21），模式与电量在打开期间实时更新。任何一台没在充电且 ≤15% 时，状态项右上角出一个红点。**电量**由常驻的输入法进程读（`PeripheralBatteryMonitor` + `Core/HIDPP.swift`）：`IOHIDManager` 在主 run loop 上（D1）非独占打开 VID `0x046D` 且带 HID++ long collection（usage page `0xFF00` / usage `0x0002`）的接收器，**只发读请求**：寄存器 `0x02` 让接收器重报每个配对设备的连接状态，`0xB5` 读设备代号（失败退回 feature `0x0005` 全名），按 `0x1004` → `0x1000` → `0x1001` 找电池 feature 并读取。之后靠设备主动上报的电池事件、重新连上的连接通知、每 30 分钟一次的重报和每次打开下拉时的重报刷新；读不到（设备休眠，3 s 超时）就保留上一次的数，直到接收器拔掉。**不写接收器的通知开关（寄存器 `0x00`）**：其中的 software-present 位会改变键盘按键行为，G HUB / Solaar 也要用它。只报电压的设备（`0x1001`，如 G915 TKL）按 Solaar `estimate_battery_level_percentage` 的实测电压点线性插值：用的是测量数据，不是代码（D20）；充电会抬高电压，那时换算出来是错的，所以不显示数字。请求走同步的 `IOHIDDeviceSetReport`，放在每个接收器自己的队列上（一次约 2 ms，不占主线程，D1 的唯一例外）。HID++ 编号只用 0xA–0xF：LinearMouse 用 8，回包人人都收得到。控制中心不显示电量：它是另一个进程，为一行数字建 IPC 不值得 | 2026-10-30 用户要求：HAL 本来常驻、握有菜单栏，又和输入设备有关，不装 G HUB 也该看得到键盘鼠标电量；下拉要自己做、不用 macOS 菜单，让它和候选窗、控制中心是同一套视觉。面板不抢焦点的理由同候选窗：它一旦成为 key，用户正在打字的 App 就失去焦点，IMK 还会在 HAL 自己的窗口里激活 HAL（D11 记录过的焦点移动）；所以它没有键盘操作，按键说明在控制中心 Home。同日用户实测再点图标是先关后开：图标上的点击既进了全局鼠标监听、又触发图标的 action，所以监听里按图标所在位置排除这次点击，开关只归 action 管。同日实测两个 Lightspeed 接收器（`0xC547` 配 G915 TKL、`0xC53F` 配 G305）：G305 走 `0x1000` 直接报 90%，G915 TKL 只有 `0x1001`，报 4058 mV；键盘休眠时 0.5 s 内不回 ping、3 s 内会回，所以请求超时取 3 s。2026-11-12 用户要求显示 secure input 的占用者：Chrome 的密码框开了 secure input，切到别的 App 后仍占着两分多钟，这期间系统不让任何输入法工作，HAL 看起来像崩溃了。占用者 PID 读 IORegistry 根节点 `IOConsoleUsers` 里本用户会话的 `kCGSSessionSecureInputPID`（没有公开 API；同日 `ioreg` 实测事发时有值），在 sticky 等待 secure input 的 0.25 s 轮询里刷新（D11）。2026-12-23 在两个接收器上实测：异步的 `IOHIDDeviceSetReportWithCallback` 用过一次之后，这个进程就再也收不到接收器的任何回报，所以改用同步写 |
| D32 | **候选列表归 HAL**：`InputSession` 从 librime 按批取候选，经 `CandidatePipeline`（删词 → 加词 → 重复的字）排好后自己分页、自己管高亮；左右键在整个列表里移动，跨页自然翻页，上下键 / PageUp / PageDown / `-` / `=` 翻页。每页几个只读 Settings.json，改了下一键就生效。HAL 移动高亮时同步给 librime，标点、`[` `]` 以词定字、空格这些「对当前候选动作」的键就总落在用户看到的那一个上。补丁把 librime 的 `menu/page_size` 固定为 1、`menu/alternative_select_keys` 错开一位，它从此不会自己按数字选词：数字和 `-` `=` 先送进去，编码变长说明是输入的一部分（`R12`、`v1`、`cC1+2`），没变才由 HAL 选词 / 翻页。**全进程一个 librime session、一个 `InputSession`**：同一时刻只有一个 client 在组字，切走即上屏（D9） | 旧做法只在 librime 的当前页上打补丁（M8、D29），2026-12-23 彻查列出的后果：删过的词让页面变短；加的词在第 2 页时第 1 页会多插一条重复的；重排过的页高亮到头就停、没重排的会翻页；加的词显示在首位，但接着打逗号上屏的是 librime 自己的首选。一次取 100 个候选只要 0.35 ms，没有理由让两份「当前页」并存。原来每个 IMK controller 各持一个 session，实测每个约 0.3 MB、新建加第一个词 3 ms，进程一跑半个月、每个输入框都算一个 |
| D33 | **运行中重新部署**：librime 补丁（模糊音、ASCII 短语、`dictionary_exclude`）内容变了，就在没有组字、且停手一段时间后原地重建：`cleanup_all_sessions` → `start_maintenance` → `join_maintenance_thread`，再建回备用 session 并预热。同一个时机把词表与 librime 对齐：教新词、忘掉撤掉的词（D25）。触发：进程启动、控制中心存盘后的 distributed notification `com.hal.inputmethod.settingsChanged`（按键映射 D30 也听这一条）、⌘⇧⌫ / ⌘⇧↩ 之后。补丁内容没变就不写文件、不部署；写入后保证 mtime 至少比上次大一整秒 | 2026-12-23 实测 0.14–0.18 s（含重建 prism），期间主线程阻塞，所以只在停手时做；先销毁 session 是必须的，否则活着的 session 会让 librime 继续用缓存里的旧配置。librime 按整秒比较文件时间，同一秒内改两次会漏掉后一次 |

---

## 4. 仓库结构

结构即架构。**新增文件若不属于下列目录职责，先改本节。**

```text
HAL/
├── PLAN.md / CLAUDE.md / RELEASE.md # 计划 / agent 入口 / 发布步骤（AGENTS.md 是 CLAUDE.md 的符号链接）
├── README.md                # 人类入口：安装 / 卸载 / 配置方式
├── LICENSE                  # MIT，只覆盖 HAL 自身代码（D20）
├── project.yml              # XcodeGen 定义（.xcodeproj 不入库）
│
├── Resources/Brand/logo.svg # HAL 的标志，也是盖章动画的默认 artwork（D26）
│
├── Sources/
│   ├── App/                 # 输入法进程的外壳：启动、输入源、系统按键映射、运行中重新部署
│   │   ├── main.swift               # IMKServer 启动；`--register` / `--disable` / `--quit` 给安装和卸载用
│   │   ├── AppDelegate.swift        # 各常驻部件的启停
│   │   ├── Instance.swift           # 同一时刻只有一个 HAL_input（D13）
│   │   ├── ActiveInputSource.swift  # 输入源观察 + 有预算的兜底布局 → HAL 恢复（D11）
│   │   ├── EngineRefresh.swift      # 什么时候可以原地重新部署 / 教词（D33）
│   │   └── KeyMappingWriter.swift   # 系统按键映射的唯一写入方（D30）
│   ├── IMK/                         # 仅此目录 import InputMethodKit
│   │   ├── InputController.swift    # 一个输入框一个：按键进、画面出
│   │   └── AIEditClient.swift       # AI Editing 读选区、写回结果（D27）
│   ├── Core/                        # 纯 Swift，禁止 import IMK/librime
│   │   ├── KeyEvent.swift / KeyEventMapper.swift # NSEvent → X11 keysym（D9、D10）
│   │   ├── InputEngine.swift        # protocol + EngineUpdate
│   │   ├── InputSession.swift       # 组字状态机：翻页、高亮、选词、加词、删词、撤销（D32）
│   │   ├── CandidatePipeline.swift  # CandidateProcessor protocol + 删词、加词、重复的字三步
│   │   ├── EngineState.swift        # 交给渲染的一页
│   │   ├── EnglishCompletionSession.swift # EN+（D22）
│   │   ├── SharedFile.swift         # 两个进程共用的 JSON 文件（没改就只花一次 stat）+ 改动通知
│   │   ├── UserSettings.swift       # Settings.json
│   │   ├── AddedWords.swift / RemovedWords.swift # 加词、删词两张表（D25、D29）
│   │   ├── RimeSpellerPatch.swift   # rime_ice.custom.yaml 里 HAL 那一段（D21、D23、D29）
│   │   ├── KeyMapping.swift         # 系统按键映射表的纯计算（D30）
│   │   ├── StickyRecovery.swift     # 兜底恢复的预算与冷却（D11）
│   │   ├── HIDPP.swift              # Logitech HID++ 编解码（D31）
│   │   ├── AIEditSettings.swift / AIEditPrompt.swift # provider 设置、发给模型的整份文字（D28）
│   │   └── SwitchAnimationArtwork.swift / BrandMark.swift / CandidateColorScheme.swift
│   ├── Engine/                      # 仅此目录 import librime C API
│   │   ├── RimeRuntime.swift        # 进程级：setup / 部署 / 原地重建 / 教词
│   │   ├── RimeEngine.swift         # 一个 session，实现 InputEngine
│   │   └── RimeBridge/              # module map + C 头
│   ├── Panel/                       # 全部浮层：候选窗、切换动画、AI Editing、菜单栏；FloatingPanel 是共同的窗口
│   ├── AIEdit/                      # AI Editing 的流程、两个 provider、选区快照、改动对比（D27、D28）
│   ├── Peripheral/                  # Logitech 电量，只读（D31）；仅此目录 import IOKit.hid，只进输入法 target
│   └── SettingsApp/                 # HAL.app：控制中心、安装器
│       ├── Controls.swift           # 各页共用的行、按钮、输入框（D21）
│       ├── WordLists.swift / ColorSchemes.swift # Words 页、配色的数据与撤销
│       └── TabViews/                # 一页一个文件
│
├── Rime/                            # VERSIONS.md、预编译 librime、rime-ice 快照
├── Tests/                           # CoreTests、EngineTests（真 librime）、SettingsAppTests
└── scripts/
    ├── rebuild-dev.sh     # 日常：构建 → ad-hoc 签名 → 装进 ~ → 重启进程（D16）
    ├── release.sh         # 分发：arm64 → Developer ID → notarize → dist/*.dmg（D20）
    ├── HAL_input.entitlements # 只给分发构建用：librime 靠 dlopen 加载插件，关掉 library validation
    ├── dist/              # DMG 素材
    ├── log.sh / uninstall.sh
    └── eval-*.sh / record-source.* / generate-app-icon.swift
```

---

## 5. Milestones

每个 milestone：目标 / 范围 / 验收标准 / 明确不做。验收全过才能进下一个。

### M0 — 骨架与工具链：系统认识 HAL

- **范围**：git init；project.yml + app target + Info.plist（D15 全部键：
  `InputMethodConnectionName`、`InputMethodServerControllerClass`、`TISInputSourceID`、
  `TISIntendedLanguage=zh-Hans`、`LSUIElement`、`InputMethodConnectionName=com.hal.inputmethod.HAL_Connection`）；
  `Resources/*.lproj/InfoPlist.strings`（输入法显示名）与占位菜单图标（模板黑点，M6 再打磨）；
  IMKServer 启动；
  InputController 空实现（只 os_log 每个事件）；scripts 三件套；.gitignore。
- **验收**：
  1. `scripts/rebuild-dev.sh` 一条命令完成构建安装（人工）
  2. 系统设置 → 键盘 → 输入法列表中可添加 "HAL"（人工；`rebuild-dev.sh` 会调 `HAL --register` 完成 TIS 注册，正常无需注销重登）
  3. 切换到 HAL 后，在 TextEdit 敲键，`scripts/log.sh` 能看到事件日志（人工）
- **不做**：任何文字处理。

### M1 — 事件打通：按键 → 上屏

- **范围**：InputController 实现 `recognizedEvents`（keyDown | flagsChanged）与
  `handle(_:client:)`；字母键 commit 对应大写字母（证明双向通路）；其余键返回 false。
- **验收**：TextEdit 中敲 `a` 出 `A`；⌘C/⌘V/方向键完全正常（人工）。
- **不做**：KeyEventMapper（此时还不需要）。

### M2 — librime 接入：nihao → 你好

- **范围**：下载并锁定 librime 预编译包与 rime-ice 快照（写 VERSIONS.md）；
  RimeBridge module map；RimeRuntime（setup/首启部署 per D7/finalize，
  含 rime 内存所有权规则：所有 `RIME_STRUCT` 取出必须配对 free）；
  RimeEngine 实现 InputEngine（create_session / process_key / 读 context+commit → EngineState）；
  EngineTests：进程内敲 `nihao`，断言候选含"你好"。
- **验收**：
  1. `xcodebuild test` 通过 EngineTests（自动）
  2. app 内敲 `nihao` + 空格，"你好"直接上屏——允许无组字 UI（人工）
- **不做**：marked text、候选窗。

### M3 — Composition：真正的输入法手感

- **范围**：InputSession 状态机（组字中/空闲）；EngineState → `setMarkedText` 渲染；
  Esc 清组字、Backspace 回删、Return 上屏原始拼音；
  `deactivateServer` / `commitComposition` 时清理组字（Squirrel 血泪教训：
  否则切 App 会留下孤儿 marked text）。
- **验收**（全人工）：
  1. 敲 `nihao` 显示带下划线的组字串，空格后变"你好"
  2. Esc 清空；Backspace 逐字回删；Return 上屏 `nihao` 原文
  3. 组字中途 ⌘Tab 切走再切回，无残留 marked text（M13 起已打的字母原样上屏，D9）
- **不做**：候选窗（组字串先裸奔）。

### M4 — 候选窗与完整按键

- **范围**：CandidatePanel + CandidateView（横排、数字标签、高亮）；
  定位于组字串下方（firstRect），屏幕边缘翻转；
  KeyEventMapper 定稿，覆盖键集：`a–z 0–9 空格 Return Esc Backspace , . ; ' - =
  方向键 PageUp/Down`（修饰键本身不映射，见 D11 修订）；
  数字选词、空格上屏首选、`-`/`=` 或上下方向键或 PageUp/Down 翻页、左右方向键移动候选高亮；
  D10（⌘ 放行，例外逐个列出）落成映射表中的显式规则。
  **方向键语义 2026-08-25 于 M5 修妖阶段定稿**：候选窗是横排的（CandidateView 一行铺开），
  所以左右键移动本页内的候选高亮（librime Selector 对 Up/Down keysym 的默认行为，
  KeyEventMapper 把物理左右键发送为 Up/Down keysym）；上下键翻页，同 PageUp/Down、`-`/`=`。
  中途试过左右键=组字内移动光标、试过左右键=翻页，都不对，靠 `scripts/log.sh` 抓 keyDown
  日志才定位到——过程见 git log。
- **验收**（全人工）：
  1. 敲 `nihao` 弹出候选窗，`2` 选第二候选
  2. 长句（如 `zhongwenshurufa`）可翻页，高亮/页码正确
  3. 候选窗跟随光标位置，屏幕底部不越界
  4. ⌘ 组合键零干扰
- **不做**：鼠标选词（Backlog）。

### M5 — 日用主力：中英文、标点、妖怪森林

- **范围**：Caps Lock 切中英（D11）；中文标点（schema 提供，验证通路）；
  中英状态显示在输入法菜单；README 写完（安装/卸载/yaml patch 配置方式）；
  **菜单栏状态项**（本属 M6，2026-08-24 提前做：用户关掉了系统输入菜单的托盘图标，
  HAL 没有任何模式指示就无法日用；实现为 `NSStatusItem` + `NSHostingView`，
  点击等同按一次 Caps；**2026-08-25 改为点击弹下拉菜单**——一行禁用态的模式指示
  （中英文状态+提示用 Caps 切换，HAL 不是当前输入源时改提示 ⌃Space），
  一行 `Open HAL…` 打开用户可见的 `HAL.app`（D21）；点击直接切模式的行为就此移除（2026-10-30 下拉改为自绘面板，见 D31），
  切换仍旧只能靠 Caps Lock，和菜单是两件事）；
  **CandidateView 视觉重做**（本属 M6，2026-08-25 提前做：用户主动要求，
  现有候选框太 vanilla；做重度炫酷方向——渐变/毛玻璃叠加、选中项弹簧动画、
  候选出现/翻页动效；固定一套写死的配色，当时不做可配置主题系统）；
  **候选窗配色可选**（D21，2026-08-25：用户要求能自己挑配色，推翻了上一条的"不做可配置"；
  新增用户可见的 `HAL.app` 控制中心（内部 target 仍是 `HALSettings`），通过 `~/Library/Application Support/HAL/Settings.json`
  和 HAL 同步选中的配色方案）；
  **输入源自动恢复 + 日志入口**（2026-08-25：用户要求 HAL 被系统踢回 British 时自动拉回；
  `ActiveInputSource` 做有预算的 best-effort 恢复，HAL 控制中心直接读取 unified log，
  便于确认是恢复成功、client 拒绝还是进入冷却）；
  **控制中心视觉重做**（2026-08-26：用户要求把 `HAL.app` 打磨漂亮，四选项问询后定稿
  玻璃拟态方向——深色画布 + 随 D21 配色联动的漂浮光斑背景 + 毛玻璃浮动面板；
  强调色实时跟随候选窗配色（换 Ember 整个 app 变暖），界面文案保持英文，动效拉满
  （光斑流动/网球 logo 呼吸辉光/切页位移淡入/hover 浮起/预设切换重播候选弹入），
  全部常驻动画由 `accessibilityReduceMotion` 兜底；窗口改 `hiddenTitleBar` 无标题栏；
  页面结构 Home / Appearance / English / Logs 不变，不新增任何设置项）；
  然后进入**修妖阶段**：按 §6.2 测试矩阵逐 App 日用排错。
- **验收**：
  1. Caps Lock 双向切中英，英文模式下所有键直通宿主 App（人工）
  2. 中文模式下 `,` 出 `，`（人工）
  3. §6.2 矩阵中每个 App 通过全部 5 项检查（人工，逐项记录在矩阵表中）
  4. **用户以 HAL 为主力输入法连用 5 天，未被迫切回系统输入法**（人工，最终验收）
  5. 候选框新视觉用户确认满意（人工）
  6. 打开 `HAL.app`，切换配色方案，候选窗下次弹出即用新配色，不需要重启 HAL（人工）
  7. HAL 被系统切到 British 时自动拉回；拒绝 HAL 的 App 不会引发无限切换，恢复过程可在
     `scripts/log.sh` 里查看（人工）
- **不做**：任何新功能（视觉重做、候选窗配色可选、输入源恢复诊断除外，见上）。此 milestone 只修 bug。

### M6 — 收尾与再评估

- **范围**：菜单栏图标打磨（名字取自 *Infinite Jest* 的 Hal Incandenza
  M5 已提前做出可用版本，见下方 M5 范围）；通用 speller 规则编辑器纳入控制中心
  （Fuzzy Pinyin 页，`din → ding` 为种子规则，改了就生效，D21）；
  重新评估 D12**输入行为部分**（标点/全半角/其他模糊音等）：只把日用中**确证高频调整**的项做成 GUI
  （很可能一个都没有；候选窗外观已在 M5 由 D21 处理，不在这次重新评估范围内）；
  清理 M5 期间累积的临时代码。
- **验收**：用户签字认可"v1 完成"（人工）。

### M7 — EN+：不打扰的英文补全

- **排期说明**：2026-08-25 用户明确选择先做英文补全、再做手动加权；因此 M5 的跨 App/5 天
  人工观察继续进行，M6 的图标与清扫稍后补，当前开发工作直接进入这个用户可见的纵向切片。
- **范围**：落成 D22 的 `EN` / `EN+` profile；Core 层实现按 client 持有的英文单词缓冲和
  caret 连续性校验；原生词典显示最多 3 个候选，Shift+Tab 循环高亮、Tab 按显式范围替换完整词；补全延迟在
  HAL app 中可调；复用现有候选 panel，但英文视图不使用数字选词、不进入 composition、
  不读取宿主文本。此次由真实英文用例先定稿候选来源与
  展示边界，不提前造空的 CandidatePipeline。
- **验收**：
  1. `xcodebuild test` 通过，CoreTests 覆盖缓冲、光标跳变、退格、大小写、完整词替换范围及方向键放行（自动）
  2. `EN` 在 VS Code / Terminal 行为与 M6 完全一致，Tab 永不被 HAL 吞（人工）
  3. `EN+` 输入 `hel` 后显示最多 3 个候选，Shift+Tab 可选、Tab 后宿主得到高亮词且无额外空格，无 marked text；所有方向键仍导航宿主草稿（人工，含 Outlook）
  4. Shift+Caps 在 EN / EN+ 间切换，菜单栏状态无歧义；切输入框不串 prefix（人工）
  5. HAL app 调整 0–300 ms 延迟后，下一次候选使用新值，不需重启 HAL（人工）
- **控制中心补充（2026-08-26）**：Home 在 TIS 报告 HAL 未启用时显示「Enable HAL」引导卡——
  三步指引 + 按钮 deep-link 到 System Settings 的 Keyboard 输入源面板；订阅
  enabled-input-sources 通知，用户添加后卡片自动消失。macOS 无第三方替用户启用输入源的
  API，勾选必须人工完成，这张卡是控制中心能做的全部铺路。
- **切页布局修复（2026-08-26）**：各页内容 ideal size 不同导致切页时窗口被 SwiftUI 重排、
  左侧菜单栏抖动；根视图固定 ideal size，右侧 pane 贪婪填充，切页只动页面本身。
- **不做**：句子级补全、模型、自动判断聊天/代码输入框、按 App/网页自动切 profile。

### M8 — 用户显式加权 + CandidatePipeline

- **范围**：以“当前编码 → 用户指定候选”的本地权重表作为第一个真实 `CandidateProcessor`，
  再定稿 `CandidateProcessor` / `CandidatePipeline`；中文和 EN+ 走同一排序入口，即时生效，
  提供撤销/清除，不触碰 librime 用户词典与部署流程。
- **2026-12-23 起被 M13 取代**：页面与高亮见 D32，规则的存放与教词见 D25，页名改为 Words；以下是当时的定稿。
- **交互与持久化（2026-08-26 定稿）**：v1 仅 HAL app「Weights」页编辑（编码 → 词，行编辑、
  保存即生效——IM 每次按键处理时读 Settings.json，无需重启/部署）；输入时热键固定候选写进
  Backlog。持久化仍是 Settings.json 单文件（D21）。boost 语义（2026-08-28 按 D25 扩写）：
  编码完全匹配（忽略分隔符与大小写）后，目标候选在当前页就移到首位显示；**当前页没有、且这是第一页时，
  由 HAL 自己插一条字面候选到首位**（librime 产不出的词也能上屏，见 D25），第 2 页及以后不动作。
  重排期间高亮归 HAL：左右键在显示序内移动、两端停住；space 上屏高亮项，数字键按显示序取，
  落在 librime 候选上就经 display→engine 索引翻译改调 `select_candidate_on_current_page`，
  落在字面候选上就 `clear_composition` 后直接上屏文本——两条路都保证提交与显示一致；翻页后重算。
- **同批（D23）**：ASCII 直通短语（e.g. / i.e. / etc.），见 D23。
- **验收**：
  1. `xcodebuild test` 通过：CoreTests 覆盖 boost 重排、选择键索引翻译、无匹配 no-op；
     EngineTests 覆盖 `select_candidate` 真提交与 e.g. 直通端到端（自动）
  2. GUI 加 `cizu → 词组` 后，下一次输入 cizu 词组在首位且 space 上屏「词组」，不重启 HAL（人工）
  2b. GUI 加 `schematics → schematics`（librime 产不出的词）后，输入 schematics 它在首位，
     space 上屏原文，左右键能移到后面的中文候选并正确上屏（人工）
  3. 无权重时行为与 M5 完全一致；删除规则后立即恢复原序（人工）

### M10 — 可定制的切换动画 artwork

> 排在 M9 之前做：M9 依赖尚未选型的本地模型，这条只依赖已有的 panel 与控制中心。

- **范围**：D26。新增盖章皮肤（居中 artwork + 右上角 `中`/`EN`/`EN+` 徽章）作为默认，
  默认 artwork 是随 app 分发的 Miku SVG，原发球皮肤保留成 tile 三选一里的一个；`Core/SwitchAnimationArtwork.swift` 负责导入（校验 → 复制进
  `~/Library/Application Support/HAL/Artwork/` → 只把文件名写进 Settings.json）、
  加载与缓存；Appearance 页新增一张卡：实时预览 + 拖放 / 选择文件 + 恢复默认；
  控制中心与输入法共用 `SwitchAnimationEffect.swift`，预览就是真皮肤。
- **不做**：动图（GIF/APNG）、三个模式各配一张、artwork 尺寸与时长可调、内置 artwork 库。
- **验收**：
  1. `xcodebuild test` 通过：CoreTests 覆盖导入（复制、替换旧图、拒绝超大/不可解文件、
     删除后回落）与设置项编解码（自动）
  2. 默认状态下 Caps / Shift+Caps 切换看到 Miku 盖章 + 右上角 中 / EN / EN+；选 Tennis
     后是原来那套发球动画，一模一样（人工）
  3. 在 Appearance 里贴一张 SVG，切换立刻用上，不重启输入法；把文件从 Artwork 目录删掉后
     自动回落网球，输入法不崩（人工）
  4. Reduce Motion 下只淡入淡出（人工）

### M9 — AI Reranker

- **范围**：进程外 reranker 服务（协议：JSON，请求 `{context, pinyin, candidates[]}`，
  响应 `{order[]}`）；HAL 侧 `AIRerankerProcessor`（超时/失败静默降级，D19）；
  菜单栏开关，默认关；模型与服务实现细节**开工时另立子计划**（追加到本文档）。
- **验收**：开工时定义。核心指标：开启 AI 后按键到首帧渲染延迟无可感知变化。

### M11 — 选中文字 AI Editing

- **范围**：D27 / D28。Option+Caps 唤起 Proofread / Rephrase；Apple Intelligence 与用户自管
  OpenAI-compatible endpoint 共用交互；AI Editing 页配置 provider、endpoint、timeout，并允许
  用户编辑 Rephrase 的完整 prompt 或恢复默认值。2026-12-23 随 M13 重做了面板与请求内容，以 D27 / D28 为准。
- **验收**：
  1. `xcodebuild test` 通过；CoreTests 覆盖默认 prompt 与自定义 prompt 持久化（自动）
  2. 修改 Rephrase prompt 后，下一次 Apple / endpoint 请求使用新文本；Reset 恢复默认值（人工）
  3. 模型运行中改变选择、文档或 App 时绝不覆盖新文本（人工）

### M12 — Keys：HAL 接管系统按键映射

- **范围**：D30。`CapsLockKey` 改为 `KeyMappingWriter`，整表写入；Settings.json 新增 `functionKeys`；
  控制中心 Keys 页画出 Apple 顶排 12 键，点一下在系统功能 ↔ 普通 F 键之间切换，即时生效；
  Caps Lock → 中 / EN 一并列出（只读）。
- **验收**：
  1. `xcodebuild test` 通过；CoreTests 覆盖映射表计算与 `functionKeys` 持久化（自动）
  2. Keys 页打开 F5 后，不按 fn 直接按 F5 触发 System Settings 里绑定的截图；关掉后 F5 回到 Dictation（人工）
  3. 逐个打开 F1–F12，确认每个键都发普通 F 键；改不动的键从页面移除并记入本节（人工）
  4. `scripts/rebuild-dev.sh` 重启 HAL 后，F5 与 Caps 两条映射都还在（人工）

### M13 — 彻查与全面优化

- **由来**：2026-12-23 用户要求从头到脚彻查一遍，全面优化 UI/UX、加词 / 删词、打字体验和性能。
  全部源码读过一遍，librime 的行为逐项实测，决策改动落在 D7–D11、D13、D14、D16、D20–D31，新增 D32、D33。
- **范围**：
  1. **打字**：候选列表归 HAL（D32）；组字内编辑键、空闲时不再抢宿主的 ⌃ 组合键、离开时不丢字（D9）；
     数字后面的 `,` `:` 接着打中文时上屏全角（`3，我们`），`.` 保持半角（`1.首先`）；按住 Caps 不再来回翻模式。
  2. **加词 / 删词**：⌘⇧↩ 提到首位，没有的词用它一段段拼出来（D25）；⌘⇧⌫ 删、⌘Z 反悔；新词教给 librime；两张表都在控制中心 Words 页，能搜、能改、点一下恢复。
  3. **候选窗**：鼠标点选、点箭头翻页，显示 librime 的注音 comment。
  4. **性能**：拼音不等候选窗（D8）；启动时预热词典与候选窗；运行中重新部署代替重启（D33）。
  5. **控制中心**：按 D21 的画面规则重排全部页面，去掉所有 Apply & Restart。
  6. **隐私**：Release 构建的日志不再写按键内容。
  7. **其余**：AI Editing（D27、D28）、切换动画（D24、D26）、菜单栏与电量（D31）、被踢回后的恢复（D11）、
     单实例与干净退出（D13）、安装与卸载的先后（D16、D20）。
- **实测**（M4 Pro，-O，同一份用户数据，不开窗口）：

  | | 之前 | 之后 |
  |---|---|---|
  | 启动后第一个键 | 12 ms | 0.5 ms |
  | 候选窗第一次弹出 | 57 ms | 2–7 ms |
  | 每个键（librime + Core）中位数 / p95 | 0.43 / 3.4 ms | 0.43 / 3.5 ms |
  | 按键到候选窗画好 中位数 / p95 / 最坏 | 没量过 | 3.8 / 9.8 / 17.6 ms |
  | 改模糊音、恢复删掉的词 | 重启输入法 | 0.14–0.18 s，不重启 |

- **不做**：emoji 位置（用户决定）、长句 grammar 模型（要下载，用户决定）、AI rerank（M9）、把 librime 移出进程（§8）。
- **验收**：
  1. `xcodebuild test` 通过：CoreTests 覆盖列表分页 / 高亮 / 加词 / 删词 / 撤销 / 悬着的标点 / 键位映射；
     EngineTests 用真 librime 覆盖数字路由、标点落在显示的首选上、教词进长句、忘词、运行中重新部署
     （自动，2026-12-23 在 librime 1.19.0 上通过：CoreTests 206、EngineTests 32、SettingsAppTests 10）
  2. 控制中心每页离屏渲染成图核对，不开窗口（自动，2026-12-23 通过）
  3. 用 ⌘⇧↩ 加一个词库里没有的词，停手几秒，再把它放进一句话里打，首选直接带着它（人工）
  4. 组字时 ⌘⇧↩ / ⌘⇧⌫ / ⌘Z 各一次，候选窗当场变化；控制中心 Words 页同步出现。再打一个词库里没有的叠字词，在那个字上按两次 ⌘⇧↩，它排到第一。Chrome 和 VS Code 里也各试一次（D10）（人工）
  5. VS Code 里 ⌃` 能开关终端（人工）
  6. 组字中切到别的 App 再回来，打过的字母还在、没有残留下划线（人工）
  7. 控制中心改模糊音、每页候选数后不重启，下一次输入就生效（人工）
  8. 浅色方案（如 Forest）下，候选窗、菜单栏、控制中心里强调色上的字都看得清（人工）
  9. AI Editing：⌥Caps 后点 Proofread，文字边写边出、改动标出来、点 ⏎ 替换，原有的加粗和链接还在（人工）
  10. 在密码框里锁屏再解锁，点回普通输入框后 HAL 自己回来（人工）
  11. 控制中心的 Uninstall HAL：HAL 从输入源列表消失、键盘映射清空（人工，会中断打字，挑空闲时做；装回来要再跑 `rebuild-dev.sh` 或打开 DMG，并在系统设置里重新添加 HAL）。
      安装那一半已用控制中心自己的安装器从一份副本真跑过，11.5 s（自动，2026-12-23 通过）
  12. 连用一天，未被迫切回系统输入法（人工）
  13. M14 的第 2–4 条，在插着接收器的那台 Mac 上做（人工）

### M14 — Logitech 外设电量

- **排期说明**：2026-10-30 用户在 M7 打磨期间明确要求立刻做，作为独立小切片插入，不影响 M7 的范围。
  编号排在最后，是因为它在旧稿里也叫 M12，和 Keys 撞号。M13 重写过读电量的代码。
- **范围**：D31 的电量部分。输入法进程发现 Logitech 接收器、读配对设备代号与电量并跟随电池事件刷新；
  菜单栏下拉每个设备一行，低电量时状态项右上角红点。
- **验收**：
  1. `xcodebuild test` 通过；CoreTests 覆盖报文拼装、回复/错误匹配、连接通知、三种电池 feature
     解码与电压插值（自动，2026-12-23 通过）
  2. 碰一下键盘和鼠标，菜单栏下拉里出现 `G915 TKL` 与 `G305` 两行，电量合理；睡着后变暗但不消失（人工）
  3. 插上充电线后数秒内该行出现闪电；拔掉接收器该行消失、插回后重新出现（人工）
  4. 装好后打字、Caps 切换、G915 的媒体键与 G 键行为不变（人工）
- **不做**：蓝牙直连设备（§8）、控制中心显示、非 Logitech 设备、写任何接收器或设备设置。

---

## 6. 测试策略

### 6.1 自动化

- **CoreTests**：KeyEventMapper 映射表逐键断言；InputSession 状态机转移
  （组字→commit→空闲、Esc、切会话清理）。纯 Swift，无 mock 框架（D2）。
- **EngineTests**：链接真 librime，temp 用户目录部署 rime-ice，断言
  `nihao→你好`、候选与选词、教词与忘词、运行中重新部署、session 重建恢复。首次部署慢（秒级）可接受。
- IMK 层**不自动化**（D17）。

### 6.2 人工测试矩阵（M5 验收表）

每格 5 项检查：① 组字显示 ② 上屏 ③ 候选窗定位 ④ ⌘ 快捷键 ⑤ 切走切回无残留。

| App | ① | ② | ③ | ④ | ⑤ |
|---|---|---|---|---|---|
| TextEdit / Notes（原生基线） | | | | | |
| Safari（web 输入框） | | | | | |
| Chrome（历史光标谎报惯犯） | | | | | |
| VS Code（Electron） | | | | | |
| Terminal / iTerm | | | | | |
| Slack 或 Discord（Electron 二号） | | | | | |
| 微信（如日用） | | | | | |
| Spotlight（特殊输入场景） | | | | | |

| WhatsApp（Catalyst / 沙盒） | | | | | |

已知例外（不算 bug）：

- 密码框（secure input）输入法收不到事件，属系统行为。
- **每次重装 HAL，沙盒 App 需重启该 App 才会重新认它**，否则它一被激活就把输入源换成拉丁输入源，
  且菜单里选不中 HAL。系统在踢掉 HAL 的那几毫秒内不向 HAL 询问任何事（`setValue`/`valueForTag`
  计数为 0），所以这与 HAL 的声明无关，是系统给沙盒 client 缓存的注册状态失效。
  rime/squirrel#591 记录了同样的现象（微信、QQ、备忘录、邮件、日历、Safari 中招，
  Finder、VS Code、Chrome、Typora 不受影响），Rime 作者给的办法是删除输入法再添加，
  Squirrel README 给的是注销重登；实测**重启那个 App 就够了**。2026-08-24 于 WhatsApp 确认。
- **旧版 HAL 残留的 `Input Mode` 条目会把 HAL 踢回默认源**：2026-08-25 排查「一段时间不用/锁屏
  后被踢回 British」时发现，`~/Library/Preferences/com.apple.inputsources.plist` 的
  `AppleEnabledThirdPartyInputSources` 里除了正确的 `Keyboard Input Method` 条目，还留着一条
  D15 定稿前（有子 mode 时代）的 `Input Mode = com.hal.inputmethod.HAL` 幽灵条目——TIS 枚举里它
  已不存在，但持久化列表里还在，系统重算输入源时照着它重新启用会失败、落回默认源。
  已手动删掉该幽灵条目（只剩 `Keyboard Input Method` 一条），`--register` 不再复现。
  注意：HAL 是否启用要看 `com.apple.inputsources.plist` 的 `AppleEnabledThirdPartyInputSources`，
  不是 `com.apple.HIToolbox.plist` 的 `AppleEnabledInputSources`（后者只装 Apple 自带源）。
  为兜底，菜单栏项新增「HAL 非当前输入源」态：读 `TISCopyCurrentKeyboardInputSource` +
  订阅 `kTISNotifySelectedKeyboardInputSourceChanged`。2026-08-25 又扩展为 sticky HAL：HAL 已是当前源、
  随后掉到 British 时自动尝试拉回；5 秒最多调用 3 次，仍失败就冷却 30 秒并保持暗色提示 ⌃Space，
  避免沙盒 client 拒绝 HAL 时形成无限抢占循环。恢复记录在 `input-source` unified log 中。
  2026-09-29 补：密码框会打开 secure event input 并让系统强制 ASCII 键盘，sticky 在这期间抢回
  必被推翻，Passwords App 里一次聚焦就把熔断打满、之后再无触发点。现在 `IsSecureEventInputEnabled()`
  为真时恢复只等待（每 0.25 s 查一次、不耗预算），secure input 一结束立即拉回 HAL。
  同日再补：兜底不再写死 British，改为 HAL 为当前源时向 TIS 问到的最近用过的 ASCII 键盘布局（D11），
  ABC / U.S. 等布局的机器同样有 sticky 与解锁恢复；日志里 `sticky recovery queued` 带 `fallback=<ID>`。
  2026-10-25 补：控制中心弹窗里 sticky 3 次选择全被立即推翻，熔断后再无触发点，只能手动选回（D11）。
  预算、冷却和「被弹回」判定移到 Core 的 `StickyRecovery`（CoreTests 覆盖）：选中后 1 秒内被踢回
  就记下拒绝的 client、停手，等前台 App 切换或 HAL 被另一个 client 激活再试；熔断冷却后同样等下一次
  焦点移动。日志：`sticky recovery waiting for focus to move rejectedBy=<client>`、
  `sticky recovery resuming: focus moved via=<app-activated|client-activated>`。
  2026-11-12 补：等待 secure input 期间菜单栏显示占用它的 App（D31）；日志
  `sticky recovery waiting for secure input to end` 带 `holder=<名字>(<PID>)`。
  同日再补：secure input 结束后系统自己把 HAL 选了回来，TIS 通知却没有送达。轮询看到当前源已不是
  兜底布局就静默收工，菜单栏停在「非当前输入源 ⌃Space」，而 HAL 实际已是当前源、仍在处理按键
  （日志里此后 272 次 keyDown）。现在轮询的每一拍、以及自认不是当前源却收到按键时，都重读当前源，
  变了就走通知同一条路（D11）；日志 `input source changed with no TIS notification so far
  selected=<ID> via=<poll|key>`。
  同日三补：Chrome 157.0.8103.51 的密码框聚焦后切到别的 App，Chrome 在后台仍占着 secure input
  （11:51、12:45、13:36 三次，`kCGSSessionSecureInputPID` 都是 Chrome 主进程；三次都在 Chrome 回到
  前台时放手）。占用期间 macOS 在所有 App 里都不让第三方输入法工作：IMK 在新聚焦的 client 里激活 HAL
  后 4–5 ms 内就停用，12:45:19 那两次发生在 HAL 还没收到切到兜底布局的通知之前，所以选源也救不回来。
  没有 API 能替别的进程释放 secure input；vChewing 同样只能找出非前台占用者后提醒用户或结束它。
  裁决：HAL 只显示占用者并等它放手，不替用户切焦点、不结束别的进程。
- **锁屏必被踢回 British，解锁不会自己切回来——已修**：2026-08-25 用户确认可 100% 复现。锁屏密码框
  是 loginwindow 的独立安全会话，第三方输入法在那一层根本不可用，系统必须落到内建源才能输入密码，
  这部分是正常代价改不了；但解锁后系统不会自动还原成锁屏前的源，这部分是能补的。一开始以为不行——
  D11 测过 `TISSelectInputSource` 对**正在输入**的 client 走不通（返回 0 但到不了 focused client），
  但那测的是「用它做 Caps Lock 实时切换」这个高频场景；解锁瞬间用户还没开始打字，**同一个 API 这里
  实测有效**。`ActiveInputSource` 现在订阅 `com.apple.screenIsLocked`/`screenIsUnlocked`
  这两个 distributed notification，锁屏前记一下 HAL 是不是当前源，解锁后只在原本就是 HAL 时进入
  同一条有预算的恢复路径（用户主动切走的不碰）。2026-08-25 用户实测锁屏→解锁，日志里
  `TISSelectInputSource status=0` 之后立刻 `HAL is now active`，不用再按 ⌃Space。
  2026-12-23 补：密码框开着（secure input）时锁屏的那次，和 HAL 在兜底布局上被重启的那次，原先都不会回来，已修（D11）。

---

## 7. 代码质量守则

1. **YAGNI 是铁律。** 全仓库只允许两个 protocol 抽象：`InputEngine`、`CandidateProcessor`。
   第二个实现出现之前，不许为任何东西新建 protocol。
2. **体量预算**：v1（M0–M6）全部 Swift 代码期望 ≤ 3000 行。逼近预算说明在造不需要的东西。
3. import 边界即架构边界：`Core/` 不 import IMK/librime；违反视为架构 bug。
4. 无 feature flag、无预留配置项、无"以后可能用"的参数。行为配置走 schema（D12）。
5. 注释只写代码表达不了的约束（如 rime 内存所有权、IMK 回调时序），不写叙事注释。
6. 调试辅助一律 `#if DEBUG`。
7. 每个 milestone 结束做一次清扫：删掉该 milestone 产生的脚手架代码。

---

## 8. Backlog / 延后决策（不许提前实现）

- 双拼、其他模糊音开关暴露
- emoji 候选的位置（2026-12-23）：rime-ice 把 emoji 插在对应词的紧后面，30 个常用词里 23 个的前六格有 emoji、
  占掉 180 格中的 32 格。可以挪到整页之后或关掉，等用户决定
- 长句 grammar 模型（2026-12-23）：随 librime 打包的 octagram 插件没有 `.gram` 文件，等于没开；要用得下载模型，等用户决定
- 设置 GUI 覆盖输入行为（标点/全半角/模糊音等）：候选窗外观已做（D21，M5），
  这条剩下的部分仍是 M6 再评估、默认不做
- AI 模型选型、Mac Studio 部署方式、rerank 提示词设计（M9 子计划）
- 用户词库备份脚本
- **安全启动**（2026-12-23）：5 分钟内连着两次没有干净退出（`HAL_input.lock` 里有记录，D13），下一次就只带最小的补丁启动、不教词，
  免得一条坏规则或一个坏词让输入法反复崩溃直到被 macOS 禁用
- **随包带预编译的 librime 表**（2026-12-23）：全新安装的首次启动从 7 s 降到 0.14 s，代价是装好后多 72 MB、DMG 多 31 MB
- **F 键映射对所有键盘生效**（2026-12-23）：D30 按 usage 映射，不分键盘。开了 F10–F12 之后，外接键盘上发同样 usage 的
  音量滚轮（G915 TKL）可能也变成 F 键，要拿实物试；要分键盘就得按设备写映射
- **Sticky HAL 用户开关**（2026-08-25 提出）：当前行为固定为 HAL 一旦处于当前源，随后被系统切到
  兜底布局（D11）就自动尝试拉回。以后可在 HAL app 给用户选择是否启用；开关语义必须明确——启用时
  兜底布局只被视为系统临时兜底，用户若要长期停在兜底布局必须先关闭 sticky。此次只记录，不提前实现。
- **librime 移出输入法进程**（2026-11-03 提出，设计问题）：librime 在主线程段错误就带走整个输入法
  （D29 那次断了 73 秒，launchd 才拉起），硬规则 5 在进程内守不住。方向是把 librime 放进 XPC
  helper，崩了只丢一次组字；与 D1（引擎层跑在 IMK 主线程）、D4（官方预编译 librime）冲突，要做先改 §3。
- **英文自动纠错（B 方案）：单独评估，风险等级不同。** 改写已上屏的文本要 
  `insertText(_:replacementRange:)`，而 Electron / Catalyst 类客户端对任意 replacementRange
  支持很差；要做得稳就得让英文模式变成组字模式，等于放弃 A 的全部好处。不与 A 捆绑。
- **蓝牙直连 Logitech 设备的电量**（2026-10-30 提出）：G915 TKL 也配过蓝牙，直连时 HID++ 走蓝牙的
  vendor collection、设备号 `0xFF`，不经接收器。D31 只做接收器，因为当时没有直连的设备可以实测。

## 9. 进度表

状态：☑ 已验收 ｜ ◑ 代码完成待人工验收 ｜ ☐ 未开始

| Milestone | 状态 | 完成日期 |
|---|---|---|
| M0 骨架与工具链 | ☑ | 2026-08-24 |
| M1 事件打通 | ☑ | 2026-08-24 |
| M2 librime 接入 | ☑ | 2026-08-24 |
| M3 Composition | ☑ | 2026-08-24 |
| M4 候选窗 | ☑ | 2026-08-24 |
| M5 日用主力 | ☑ | 2026-08-30 |
| M6 收尾 | ☐ | |
| M7 EN+ 英文补全 | ◑ 多候选与延迟设置打磨中 | |
| M8 用户加权 + Pipeline | ◑ 代码完成，已并入 M13 | |
| M10 自定义切换动画 artwork | ◑ 代码完成，待人工验收 | |
| M9 AI Reranker | ☐ | |
| M11 选中文字 AI Editing | ◑ 代码完成，待人工验收 | |
| M12 Keys：系统按键映射 | ◑ 代码完成，待人工验收 | |
| M13 彻查与全面优化 | ◑ 代码完成，两台 Mac 都已装机（2026-12-23，0.1.5 build 35，librime 1.19.0），待人工验收 | |
| M14 Logitech 外设电量 | ◑ 代码完成（2026-10-30，M13 重写过），待人工验收 | |

---

## 附：参考资料（只参考行为，不复制代码，见 D20）

- Apple InputMethodKit 文档（IMKServer / IMKInputController 生命周期）
- rime/librime `rime_api.h`（C API、RimeTraits、session/context/commit/option）
- rime/squirrel（IMK 集成先例：keysym 映射、deactivate 清理、面板定位）
- iDvel/rime-ice（雾凇拼音 schema）
