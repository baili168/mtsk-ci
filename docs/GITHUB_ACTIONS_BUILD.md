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

## 本地完整备份（Build 29 起）

1. 打开“备份与恢复”，按需打开“包含本地 EPUB、PDF、TXT 原件”，点击“创建本地备份”。
2. 创建完成后会在列表显示日期和大小。每份 `.mtskfull` 是一个完整文件，包含书源、在线书架与阅读位置、书签、笔记和阅读设置，可选包含本地书籍原件。未在书架中的在线阅读足迹在高级备份单独导出；缓存、服务密码和语音模型不包含在内。
3. 点击“导出到文件”选择“我的 iPhone”、电脑或其他保存位置。应用内副本会保留，取消导出也不删除副本。卸载应用会删除应用内备份，重要文件请事先导出。
4. 恢复时点击“从完整备份文件恢复”，先校验外层数据和原件，再显示数量摘要；只有点击“确认恢复”才修改本机数据。已有本地书和较新的阅读进度保留，阅读设置按备份恢复。恢复不是全库替换，不会删除新增加的内容。
5. 从 Build 36 起，本机完整恢复只接受 `.mtskfull` 文件，不再提供旧文件夹快照入口。旧 JSON/.mtskbackup、本地书库 ZIP 和 WebDAV 保留在“分类备份与 WebDAV”中。

此版本停用旧的文件夹自动备份，不需要长期目录授权。iCloud 同步使用主二进制 entitlements 里的 `iCloud.com.mantou.mtsk` 容器：TrollStore 安装会保留这些 entitlements；AltStore、Sideloadly 等普通重签工具会剥离它们，App 会在设置页明确显示“当前安装方式未包含 iCloud 能力”，并继续使用本机数据与本地/WebDAV 备份。选择 iCloud Drive 导出时，后续上传由系统“文件”负责，应用不把本地保存等同于云端上传成功。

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

工作流使用临时目录测试快照读写、校验和删除，并在 iPhone 模拟器中测试书源导入弹窗。打包时会用 `Config/mtsk.trollstore.entitlements` 对主二进制做 ad-hoc 签名，并校验 `com.apple.developer.icloud-container-identifiers`、`com.apple.developer.ubiquity-container-identifiers`、`com.apple.developer.icloud-services` 和 `com.apple.developer.icloud-container-environment` 四项确实存在；缺失时构建失败而不是静默产出无 iCloud 的包。TrollStore 安装后的 iCloud 登录与真实上传仍需在真机上验证。

手动触发可选 `all`、`tests`、`unit`、`live` 或 `build`：`tests` 会运行 `mtskTests` 和全部 `mtskUITests`（包括搜索到详情到目录/阅读的跨主题闭环、发现页启动、书源导入、主题切换和备份），`unit` 只跑单元测试，`live` 为需要联网的视频源集成测试保留 opt-in 开关。模拟器测试先用 `build-for-testing` 编译一次，再用 `test-without-building` 执行，失败重试不会重新编译。测试日志和结果包在成功、失败或取消时都会尝试上传为 `source-import-diagnostics-运行编号`。
