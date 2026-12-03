# Releasing ANY

ANY 只面向 **macOS 27+（Apple Silicon / `arm64`）** 构建与发布，不构建 Intel (`x86_64`)、Linux 或 Windows 产物。

发布流水线由以下文件组成：

- [`scripts/release.mjs`](scripts/release.mjs)：本地和 CI 共用的完整打包脚本（构建 `Runtime`、Xcode 27 `Release` `arm64` 编译、嵌入 `ANYFanControl` 提权守护进程与 app 由内而外签名、校验 `arm64` 与 `minos >= 27`、生成样式化 DMG、挂载校验、Apple 公证与 staple、打包 ZIP、提取变更日志、生成 `SHA256SUMS.txt`）。
- [`scripts/changelog.mjs`](scripts/changelog.mjs)：从 [`CHANGELOG.md`](CHANGELOG.md) 提取对应版本的发布说明。
- [`.github/workflows/release.yml`](.github/workflows/release.yml)：推送 `v*` 标签或手动 **Run workflow** 时在 `xcode-27` (`arm64`) runner 上构建并创建 GitHub **Draft Release**。
- [`.github/workflows/package.yml`](.github/workflows/package.yml)：每次推送到 `main` 时执行无签名 CI 构建验证并上传 `ANY-macos-arm64.zip` artifact。

---

## 环境准备（一次性配置）

### 本地机器

- **macOS 27+**（Apple Silicon `arm64`）与 **Xcode 27.2+**
- **Node.js / npm**（用于打包 `Runtime/` 与运行 `scripts/release.mjs`）
- **`create-dmg`**：
  ```sh
  brew install create-dmg
  ```

如需本地进行 Developer ID 签名与公证：

1. 在本地钥匙串安装 `Developer ID Application` 证书（Team ID 需为 `Z262GH82B2`，见下方「风扇控制守护进程签名要求」）。
2. 配置 `notarytool` 钥匙串凭证：
   ```sh
   xcrun notarytool store-credentials NOTARY \
     --apple-id you@example.com \
     --team-id Z262GH82B2
   ```
3. 在仓库根目录创建 `.env`（已加入 `.gitignore`）或在命令行传入环境变量：
   ```sh
   ANY_SIGNING_IDENTITY="Developer ID Application: Your Name (Z262GH82B2)"
   ```

### GitHub Repository Secrets

与 `launcher` 仓库保持一致的密钥命名。所有密钥均为可选：如果未配置签名或公证密钥，流水线会自动降级为 ad-hoc 签名并跳过公证，仍能生成可供本地测试的 Draft Release。

| Secret | 说明 |
| --- | --- |
| `ANY_SIGNING_IDENTITY` | `Developer ID Application` 签名标识（也可使用 `APPLE_SIGNING_IDENTITY` 作为回退；与 `APPLE_CERTIFICATE` 同时配置时启用正式签名） |
| `APPLE_CERTIFICATE` | Base64 编码的 Developer ID Application `.p12` 证书（兼容 OpenSSL 3 导出的格式，CI 会自动处理 legacy PKCS#12 转换） |
| `APPLE_CERTIFICATE_PASSWORD` | `.p12` 证书导出密码 |
| `APPLE_ID` | Apple 公证账号（以下三个公证密钥需同时配置，否则跳过公证） |
| `APPLE_APP_SPECIFIC_PASSWORD` | Apple ID 的 App 专用密码 |
| `APPLE_TEAM_ID` | Apple Developer Team ID（`Z262GH82B2`） |

> **风扇控制守护进程签名要求**：[`FanControlHelper/main.swift`](FanControlHelper/main.swift) 中的 XPC 校验要求主应用由 Team `Z262GH82B2` 签名（`certificate leaf[subject.OU] = "Z262GH82B2"`）。正式发布时请使用该 Team 的 `Developer ID Application` 证书；ad-hoc 签名包仅用于本地基础验证。

---

## 发布流程

### 1. 更新版本号与变更日志

1. 修改 [`project.yml`](project.yml) 中的 `MARKETING_VERSION`（版本号唯一真源），并同步 [`ANY.xcodeproj/project.pbxproj`](ANY.xcodeproj/project.pbxproj) 中的 `MARKETING_VERSION`（或执行 `xcodegen generate`）。
   - `CFBundleVersion` 会按 `major * 1_000_000 + minor * 1_000 + patch` 自动推导单调递增构建号（例如 `0.0.1` -> `1`，`0.1.0` -> `1000`，`0.2.3` -> `2003`）。
2. 在 [`CHANGELOG.md`](CHANGELOG.md) 顶部添加 `## [<version>] - YYYY-MM-DD` 章节作为发布说明。

### 2. 触发 CI 发布（推荐）

支持两种触发方式：

- **推送版本标签**：
  ```sh
  git tag v0.0.1
  git push origin v0.0.1
  ```
  标签去掉 `v` 后必须与 `project.yml` 中的 `MARKETING_VERSION` 一致，否则会在构建前立即报错退出。
- **手动触发**：进入 GitHub **Actions → Release → Run workflow**，无需先打标签；流水线直接读取 `project.yml` 的版本号并创建 `v<version>` 的 Draft Release，在 GitHub 页面点击 **Publish release** 时自动创建对应 tag。

如果 `v<version>` 已经存在**已发布**（非草稿）的 Release，流水线会自动跳过，避免覆盖已公开的下载产物；如果仅存在草稿，则会自动覆盖更新。

### 3. 产出文件

构建完成后会在 `dist/`（及 GitHub Draft Release 附件中）生成：

- `ANY-<version>-arm64.dmg`：样式化 APFS/ULFO 安装镜像（含 `Applications` 快捷方式、已签名、开启公证时已 staple）
- `ANY-<version>-arm64.zip`：可直接解压运行的 `ANY.app` 归档（开启公证时使用已 staple 的 `ANY.app`）
- `SHA256SUMS.txt`：上述 `.dmg` 和 `.zip` 的 SHA-256 校验值

---

## 本地打包命令

```sh
# 完整正式签名 + 公证（需已配置 ANY_SIGNING_IDENTITY 与 NOTARY）
node scripts/release.mjs

# 仅本地测试（ad-hoc 签名，跳过公证）
node scripts/release.mjs --adhoc

# Developer ID 签名但跳过公证
node scripts/release.mjs --skip-notarize

# 复用已编译的 DerivedData 产物快速重打包 DMG/ZIP
node scripts/release.mjs --adhoc --skip-build

# 查看全部参数
node scripts/release.mjs --help
```
