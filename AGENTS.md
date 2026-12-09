# 项目约定（Antunes 二改）

本文件是本仓库的硬性约定，与 `~/.dsh/AGENTS.md` 并列生效；冲突时以本文件为准。

## 双端音质：跟随来源（2026-12-09 用户指令）

自动和官方展示官方档位；其他已登录平台展示实际使用的会员平台（尚未取流时显示可用会员平台）；自定义音源展示已启用音源声明的可选档位。播放、下载独立保存偏好，取不到所选档位只向下回退。播放胶囊与下载记录显示实际档位。

## `.cache/`：项目私有、随时可删（2026-11-22 用户指令）

所有「删掉不坏项目、也不拖慢构建」的产物**一律写项目根的 `.cache/`**，不要再丢 `/tmp`：

- `shots/`：验证截图、裁剪后的证据图、录屏；
- `scratch/`：一次性脚本（CDP 探测、正则替换草稿）、日志重定向产物；
- `package-ios-XXXXXX/`：`Scripts/package.sh ios` 的 `Payload` 暂存，脚本结束即删。

清理：`./Scripts/package.sh clean`（清空 `.cache/`、保留 `README.md`），或直接 `rm -rf .cache/*`。
**不要**把源码、`build/latest` 的交付物、以及会拖慢构建的中间物（`ios/DerivedData`、`.build`、
`android/build`、`android/.gradle`）放进 `.cache/`。

## 回归处理

用户报「又坏了 / 不对了」时，先回退到最近一次用户验收正确的状态并装机验证，
再谈原因；一次只动一个变量。已验收的参照实现见 `~/.dsh/AGENTS.md` 的回归章节。

## 发布分支：源码 + 安装包一起进同版本名分支（2026-11-23 用户指令）

「上传仓库」= 在上游仓库**新建**与该版本同名的新分支，里面同时有源码和安装包：

- 分支名 = 版本号（如 `1.7`），同时打同名 tag 指向同一提交。
- 安装包放仓库内 `dist/`，文件名带版本号：`dist/Antunes-<版本>.apk`、`dist/Antunes-<版本>.ipa`。
  本次没有安装包时忽略此项，并在提交信息里写明「无安装包」。
- `Scripts/package.sh` 打完包后会自动把 `build/latest/` 里的本版安装包同步到 `dist/`（`sync_dist`），
  但**不自动提交**；需要上传时再建分支提交。
- GitHub Release 的附件与 `dist/` 保持一致（1.7 起照此执行）。

## 同一版本重打包：构建号不变（2026-12-10 用户指令）

同一版本号重复打包，**iOS 构建号（CURRENT_PROJECT_VERSION）和 Android versionCode 一律不变**，只换包内容：

- iOS：构建号按版本锁定在 `ios/Config/BuildNumber-<MARKETING_VERSION>`（如 `BuildNumber-3.4` 内容为 `38`）。
  `Scripts/package.sh` 第一次打某版本时用 `Shared.xcconfig` 的 `CURRENT_PROJECT_VERSION` 写下这个文件，
  之后重打包只读它、并用 `CURRENT_PROJECT_VERSION=<锁定值>` 传给 xcodebuild——所以改源码后重打包仍是同一个号。
  **不要**手工改这个锁文件，也不要在重打包时顺手把 `Shared.xcconfig` 的构建号 +1。
- Android：`versionCode` 写死在 `android/app/build.gradle`，`assembleRelease` 不会自增，重打包沿用即可。
- 只有**发布新版本**时才动这两个号：先改 `MARKETING_VERSION` / `versionName`，新版本的 `BuildNumber-<新版本>` 不存在，
  此时 `Shared.xcconfig` 里的 `CURRENT_PROJECT_VERSION` 就是新版本的初始构建号（通常是上一版 +1），
  并在 `android/app/build.gradle` 同步 `versionCode +1`。
- 同一版本号的包永远只有一个构建号；如果发现同版本出现两个号，说明锁文件被删/被改，按上面规则恢复，不要用新号覆盖。
