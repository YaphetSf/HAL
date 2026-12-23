# 发布打包（对外分发 DMG）

D16 有两条签名路径，别混：**日常开发** `scripts/rebuild-dev.sh`（ad-hoc 签名、不 notarize、
换上 `~/Library/Input Methods/HAL_input.app` + `~/Applications/HAL.app`，再重启进程）；
**对外分发** `scripts/release.sh`（Developer ID + hardened runtime + notarize + staple，
产出 `dist/HAL-<version>-arm64.dmg`）。

## 前置条件

- `xcodegen` 在 PATH 上。
- 钥匙串里有 **Developer ID Application** 证书，脚本自己找；有好几张时用 `HAL_CODESIGN_IDENTITY` 指定。
- notarytool keychain profile：默认 `notary`，在 `~/.keys/signing.keychain-db` 里，脚本自己解锁。
  换别的用 `HAL_NOTARY_PROFILE=<name>` 和 `HAL_NOTARY_KEYCHAIN=<path>` 覆盖。
- 必须在有 Finder 的登录会话里跑：DMG 的图标摆位靠 AppleScript 驱动 Finder，纯 SSH / 无 GUI 会挂。

## 步骤

```bash
# 1. 改版本号（唯一事实源，脚本从这里 awk 出 VERSION）
#    project.yml → MARKETING_VERSION

# 2. 打包（三次 notarize 往返，几分钟）
scripts/release.sh
# → dist/HAL-<version>-arm64.dmg

# 3. 发 GitHub Release（gh 的 token 失效时，用 keychain 里的 git credential）
export GH_TOKEN="$(printf 'protocol=https\nhost=github.com\n\n' | git credential fill | sed -n 's/^password=//p')"
gh release create "v<version>" "dist/HAL-<version>-arm64.dmg" -R YaphetSf/HAL --title "HAL <version>" --notes "..."
```

只验 DMG 布局、不想等 Apple 队列时：`HAL_SKIP_NOTARIZE=1 scripts/release.sh`
→ ad-hoc 签名的 `dist/HAL-<version>-arm64-preview.dmg`，**不能对外发**。

## 脚本内部做了什么（改脚本前先看懂）

1. `xcodebuild` Release，`ARCHS=arm64`，产出 `HAL_input.app` + `HAL.app`。
2. 把所有 universal Mach-O `lipo -thin arm64`（librime 快照是 universal），
   之后逐个文件复查，混进任何非 arm64 slice 直接构建失败（D20：只发 Apple Silicon）。
3. 签 rime 插件 dylib → librime → `HAL_input.app`（带 `scripts/HAL_input.entitlements`，
   关掉 library validation，librime 靠 dlopen 加载插件）。
4. **notarize #1**：`HAL_input.app`，staple。
5. 把 stapled 的 `HAL_input.app` 压成 `HAL.app/Contents/Resources/HAL_input.zip`，再签 `HAL.app`。
   DMG 里只有 `HAL.app`，输入法作为 payload 藏在里面，安装/更新/修复由 app 内的
   `HALInstaller` 负责，不再有 `Install.command`。
6. **notarize #2**：`HAL.app`，staple。
7. 渲染 DMG 背景（`scripts/dist/render-background.swift` 把 SVG 画成 PNG），
   AppleScript 摆图标位置，UDZO 压缩。
8. **notarize #3**：DMG 本身，staple + `stapler validate` + `spctl` 复验。

## 坑

- `--timestamp=none` 和 ad-hoc 签名都是 notarize 的硬阻断，只能出现在开发那条路径上。
- `dist/` 在 .gitignore 里，产物不入库，只走 GitHub Release。
- 脚本退出时会把仓库内残留的 bundle 从 LaunchServices 注销（`unregister_repo_copies`），
  否则 `~/Applications/HAL.app` 之外的副本会抢注册。
