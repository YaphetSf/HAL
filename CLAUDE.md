# HAL — macOS 简体中文输入法（InputMethodKit + librime + 未来本地 AI rerank）

**开工前必读 `PLAN.md`，它是本仓库唯一事实源。** 本文件只是入口。

## 当前状态

- 当前 milestone：**M13（彻查与全面优化）**，代码完成并装机，待用户人工验收。各 milestone 状态见 PLAN.md §9，决策见 §3。
- 每完成一个 milestone：更新 PLAN.md §9 进度表 + 本节第一行。

## 硬规则（详情见 PLAN.md）

1. 一次只做一个 milestone，验收标准（含用户人工验证）全过才进下一个。
2. 不做计划外功能；想法写进 PLAN.md §8 Backlog。
3. 偏离任何固定决策（PLAN.md §3）必须先改 PLAN.md 并写明理由。
4. 零第三方 Swift 依赖；`Sources/Core/` 禁止 import InputMethodKit 或 librime。
5. 输入法进程永不 crash；⌘ 组合键永远放行给宿主 App，例外只有组字时的 ⌘⇧⌫ 删词、⌘⇧↩ 加词、⌘Z 反悔（D10）。
6. 控制中心切页动画用上下方向，不用左右。
7. 只有 PLAN.md、RELEASE.md 和本文件用中文；README 用英文且保持简短；代码、注释、脚本输出、日志一律英文。
8. 仓库是公开的：文档、测试、提交信息里不写用户自己的词、机器名、公司信息和身边的人，举例用中性词。

## 开发流程（每次改动必做）

- 新增文件后先跑 `xcodegen generate`（project.yml 入库，.xcodeproj 不入库），确保新文件进 target。
- 改完跑 `scripts/rebuild-dev.sh`：构建 + ad-hoc 签名 + 换上 `~/Library/Input Methods/HAL_input.app`
  和 `~/Applications/HAL.app` + 重启进程。这是日常开发路径（D16），不是 `release.sh`。
- 这台机器是用户的日用环境，每次安装都会打断打字：攒够一个完整假设再装一次，装完让验证跑完再决定回滚。
- `rebuild-dev.sh` 装的是它所在的树：app 建的 worktree 从 `main` 分出，常常落后于日用的 release 分支，在里面跑会悄悄把日用版装回旧代码。
- 逻辑改动装好后让用户实际打字确认。
- 自动化验证：`xcodebuild test -scheme HAL`（CoreTests + EngineTests + SettingsAppTests）。

## 常用命令

```bash
scripts/rebuild-dev.sh     # 构建 + 签名 + 安装输入法与控制中心 + 重启进程
scripts/log.sh             # 实时查看 HAL 日志（os_log subsystem: com.hal.inputmethod）
scripts/uninstall.sh
xcodebuild test -scheme HAL
```

## 对外分发

DMG 打包、签名身份、notarize 和 GitHub Release 的步骤见 `RELEASE.md`。
