# 上号器 2.0 (iOS)

基于 macOS 版 `v2.0.1` 功能复刻的 **iOS 原生版**（SwiftUI + `WKWebsiteDataStore(forIdentifier:)`），与 macOS 版使用同一套 WebKit 多账号隔离引擎与 Cookie/设备 ID 保护策略。

> [!NOTE]
> 所有账号数据、Cookie、`localStorage`（含 `hatch:debug:device-id`）均仅保存在应用私有目录（Application Support / 隔离 `WKWebsiteDataStore`），不上传至任何第三方服务器。

## 核心特性

- **原生多账号隔离（iOS 17+ `WKWebsiteDataStore(forIdentifier:)`）**
  - 每个账号基于邮箱 SHA-256 映射为稳定 `UUID`，拥有独立的持久化 Cookie 存储与 `WebStorage`，支持多账号并行保活、秒切无刷新。
- **隔离弹窗（`createWebViewWith`）**
  - 在 `muse.ai` 内打开 Meta 账户等新窗口时，弹出共享同一 `WKWebViewConfiguration` 与 `dataStore` 的「隔离弹窗」（保留 `window.opener`），支持前进/后退、实时地址栏、复制链接与刷新。
- **`muse.ai` 专属 `localStorage` 持久化**
  - 通过 `.atDocumentStart` 的 `WKUserScript` 仅在 `muse.ai` 域名恢复并保存 `localStorage.json`，防止 `accountscenter.meta.com` 等其他域名覆盖 `hatch:debug:device-id`。
- **「清空重登」保留设备 ID**
  - 清理 Cookie 与缓存（排除 `WKWebsiteDataTypeLocalStorage`），重建 `runtime_cookies` 并保留 `hatch:debug:device-id` 与设备凭证 Cookie（`datr`、`hatch_native_auth_device`、`__Host-hatch_one_tap`、`ig_did`）。
- **额度查询（纯 `URLSession`）**
  - 调用 Muse Next.js Server Action，仅发送 `muse.ai` 域名 Cookie，支持 HTTP 409 自动发现 Action ID 与批量并发查询。
- **完整账号管理**
  - 支持从「文件」导入 `.txt` / `.json` 与粘贴导入（支持 UTF-8 BOM、Cookie JSON 数组及 `邮箱----链接` / `邮箱----密码----client_id----refresh_token` 格式）
  - 支持导出 Cookie 文件、搜索、修改备注名、上下移排序、空白隔离页与运行日志查看
- **跨端差异说明**
  - iOS 端不包含桌面版 Mac 的 `ego lite` 浏览器本地 Cookie 一键同步能力。

## 环境与构建

- **最低系统**：iOS 17.0（iPhone / iPad 通用）
- **开发工具**：Xcode 15+ / Swift 5

### 本地打开与安装真机

1. 用 Xcode 打开 `MuseSwitcher.xcodeproj`
2. 在 **Signing & Capabilities** 选择你的 Apple ID / Team（免费个人账号即可侧载到自己 iPhone）
3. 连接 iPhone 后直接 Run，或在模拟器中测试

### GitHub Actions 自动构建

推送到 `main` 分支后，`.github/workflows/build-ios.yml` 会在 `macos-latest` 上编译并打包未签名 IPA（`muse-switcher-ios-v2.0.1-unsigned.ipa`），上传为 Workflow Artifact（`muse-switcher-ios-ipa`），可供 AltStore / Sideloadly / 巨魔等工具重签安装。

## 相关仓库

- macOS 版：https://github.com/ioszhe/muse-switcher-mac
- Windows 版：https://github.com/ioszhe/muse-switcher-win
- Android 版：https://github.com/ioszhe/muse-switcher-android
