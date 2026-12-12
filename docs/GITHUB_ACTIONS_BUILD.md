# 使用 GitHub Actions 构建 IPA

仓库提供自动构建配置 [build-unsigned-ipa.yml](../.github/workflows/build-unsigned-ipa.yml)。每次推送到 `main` 后，GitHub 会使用 macOS runner 和 Xcode 26.2 构建 `mtsk-SelfSigned` scheme，自动生成并上传最低支持 iOS 16 的未签名真机 IPA。无需在 GitHub 配置 Apple ID、证书或描述文件。

## 操作步骤

1. 将项目放到自己的 GitHub 仓库，并把构建配置推送到默认分支。若使用 Fork，先在 Actions 页面启用工作流。
2. 推送到 `main` 会自动开始构建。需要重新打包时，也可打开 **Actions → Build unsigned iOS IPA → Run workflow**，选择分支后手动运行。
3. 成功后打开本次运行，在 **Artifacts** 下载 `mtsk-unsigned-ipa-运行编号`。
4. 解压下载的 Artifact ZIP，即可得到 `mtsk-unsigned.ipa`，打包任务完成。

GitHub 托管 runner 的额度和可用性取决于仓库可见性、账户方案及组织策略。构建会在每次推送到 `main` 时自动运行，同时保留手动触发入口。

## 自用通用包

同一个未签名 IPA 可交给 TrollStore、SideStore、AltStore 或 Sideloadly 处理。只有主应用，减少重签名所需的 App ID。安装仍取决于设备、系统版本和安装工具支持。切换安装方式或签名身份前请先导出备份，避免应用数据无法迁移。

自用版保留默认图标和静态背景，省去额外图标、背景视频、桌面小组件、听书实时活动、CarPlay 和商店入口。全新安装不添加示例书或样例书源。原来导入的内容会保留，可自行管理。

从 Build 28 开始，工程不再链接 Sherpa-ONNX 和 ONNX Runtime。朗读可使用 iOS 系统语音或在线语音服务。旧的离线模型配置和文件会保留，选中旧模型的用户默认回退到系统语音。

批量导入时每行填写一个网址。下载、解析和勾选预览阶段均可取消，未确认的书源不会写入。点“导入选中”后请等待写入完成。

## 通过“文件”使用 iCloud Drive

1. 在“云备份”中点“选择备份文件夹”，在系统“文件”面板中选择 iCloud Drive 下的私有目录，或选择本机文件夹。
2. 按需打开“包含本地 EPUB、PDF、TXT 原件”，点“立即备份”。每份快照为一个 `.mtskicloud` 目录，请完整保留其中的所有文件。写入文件夹后，云端上传进度可在“文件”里查看。
3. 恢复时在另一设备选择相同的父目录，刷新后点“恢复此备份”。若文件尚未下载，请先在“文件”中下载完整目录。此方式按快照合并，不提供 CloudKit 实时同步。
4. 可启用定期备份。实际后台执行时间由 iOS 决定，进入前台时也会检查。重新安装、重签名或文件夹权限变化后，可能需要重新选择目录。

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
| 下载完成但手机无法安装 | 确认已解开外层 ZIP，检查安装工具、系统版本和签名状态 |

工作流保留原始 `xcodebuild` 输出，并使用 `pipefail` 让编译失败正确传递到 Actions，避免日志管道掩盖真实退出状态。

## 验证范围

工作流使用临时目录测试快照读写、校验和删除，并在 iPhone 模拟器中测试书源导入弹窗。打包时检查 ARM64 架构、最低系统版本、未签名状态和已排除的资源。文件夹授权、第三方安装工具兼容性及 iCloud Drive 上传仍需在真机上验证。
