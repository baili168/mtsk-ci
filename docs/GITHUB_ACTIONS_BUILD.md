# 使用 GitHub Actions 构建 IPA

仓库提供自动构建配置 [build-unsigned-ipa.yml](../.github/workflows/build-unsigned-ipa.yml)。每次推送到 `main` 后，GitHub 会使用 macOS runner 和 Xcode 26.2 构建 `mtsk-SelfSigned` scheme，自动生成并上传最低支持 iOS 16 的未签名真机 IPA。无需在 GitHub 配置 Apple ID、证书或描述文件。

## 操作步骤

1. 将项目放到自己的 GitHub 仓库，并把构建配置推送到默认分支。若使用 Fork，先在 Actions 页面启用工作流。
2. 推送到 `main` 会自动开始构建。需要重新打包时，也可打开 **Actions → Build unsigned iOS IPA → Run workflow**，选择分支后手动运行。
3. 成功后打开本次运行，在 **Artifacts** 下载 `mtsk-unsigned-ipa-运行编号`。
4. 解压下载的 Artifact ZIP，即可得到 `mtsk-unsigned.ipa`，打包任务完成。

GitHub 托管 runner 的额度和可用性取决于仓库可见性、账户方案及组织策略。构建会在每次推送到 `main` 时自动运行，同时保留手动触发入口。

## 产物与签名的区别

本流程生成的是 **未签名 IPA**，不能直接安装到普通 iPhone，也不能直接上传 TestFlight。它使用真机 iOS SDK 编译，包含主应用和 Widget 扩展。

`SelfSigned` 是项目已有的构建渠道名称，不代表 Actions 自动完成 Apple 代码签名。该配置和相关检查仍使用项目原有设置。

工程中的 Bundle ID、App Group 和 iCloud 容器属于原项目。重签名工具需要正确处理主应用与扩展的 Bundle ID、描述文件和权限；个人免费开发团队不支持全部能力。重签名后，iCloud 同步、Widget 数据共享、App Attest、内购和官方服务是否可用，取决于实际签名能力与服务配置，构建成功不代表这些功能已经可用。

若需要 TestFlight 或使用开发/Ad Hoc 描述文件安装，应另外配置自己的开发团队、Bundle ID、应用能力、签名证书及主应用/Widget 描述文件。证书与私钥应放入 GitHub Secrets，不能提交到源码仓库。

## 为什么固定 Xcode

源码使用 iOS 26 的 SwiftUI API。`if #available` 可以处理旧系统的运行时兼容，但旧 SDK 仍无法编译这些 API，因此不能直接采用默认 Xcode 16。

构建配置通过 `DEVELOPER_DIR` 显式选择 Xcode 26.2，并在日志中输出 Xcode 与 SDK 版本。若 GitHub 后续移除该版本，应按 [GitHub runner 镜像清单](https://github.com/actions/runner-images/tree/main/images/macos) 更新路径，选择兼容的新版本后重新验证。

## 构建失败时查看什么

每次运行都会尝试上传 `mtsk-build-diagnostics-运行编号`，包含环境日志、依赖解析日志、归档日志和可用的 Xcode 结果包。如果 runner 初始化或检出源码就失败，诊断文件可能尚未生成，直接查看对应步骤日志。

| 失败步骤或信息 | 优先排查 |
| --- | --- |
| Actions 无法启动、额度或付款错误 | 仓库 Actions 是否启用，账户额度和组织策略是否允许 macOS runner |
| Xcode 路径不存在 | 所选 runner 当前安装的 Xcode 版本与 `DEVELOPER_DIR` 是否一致 |
| 解析 Swift Package 失败 | 日志中的具体依赖、版本、下载 URL 和二进制校验错误；本流程按已提交的依赖锁文件解析 |
| `glassEffect` 等 API 不存在 | 环境日志是否显示 Xcode 26 及 iOS 26 SDK |
| `Signing requires a development team` / `No profiles` | 是否确实运行本配置，是否在主应用和扩展上同时关闭签名；本流程不执行需要签名的 `-exportArchive` |
| Swift 编译或链接错误 | 归档日志中第一处实际 `error:` 及其上下文；末尾 `ARCHIVE FAILED` 或退出码 65 只是结果 |
| 下载完成但手机无法安装 | IPA 是否已正确重签名，扩展是否签名，描述文件是否匹配设备及权限 |

工作流保留原始 `xcodebuild` 输出，并使用 `pipefail` 让编译失败正确传递到 Actions，避免日志管道掩盖真实退出状态。

## 验证范围

这份配置需要在 GitHub macOS runner 上完成首次实际构建，才能确认当前提交的源码和所有依赖能完整编译。Windows 环境中的配置检查不能替代 Xcode 编译，也不能验证重签名后的真机运行。
