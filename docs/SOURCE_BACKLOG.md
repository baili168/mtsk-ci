# 红笺书源功能待办

Build 39 优先处理回归问题。以下建议暂缓，不绑定版本或交付日期。

- 订阅备份和恢复。保留名称、地址、开关、成员绑定及换源关联。兼容旧备份，含私人地址时明确告知。
- 更新历史、单源回退与本地修改保护。保留本机进度、分组和关联，支持更新前查看差异。
- GitHub 仓库和多文件订阅。按目录选择、增量检查，提示新增、重命名和删除，避免自动移除已安装源。
- 可选自动检查、提醒和更新策略。支持仅 Wi-Fi，失败后延迟重试，区分需登录、网络故障和规则失效。
- 手机书源编辑器。支持新建、复制、编辑、校验和调试后确认保存。
- 局域网 Web。前台配对，电脑管理订阅、粘贴链接、上传、编辑和调试书源。写入单独确认，保留手机端凭据隔离。
- Web 书架、文字阅读和进度同步，后续评估视频续播及断线冲突处理。

## XBS 视频 iframe / player 页二次解析（Build 40 候选）

需求文档：[handoff-xbs-webview-media-resolver.md](../../docs/handoff-xbs-webview-media-resolver.md)（工作区根目录 docs）。

- 外层播放页用现有 `webView` 执行，返回的如果不是 `.m3u8` / `.mpd` / `.mp4` 等媒体地址，且书源声明了 `mediaResolver`（或较小的 `webViewFollow`），则在**同一 Cookie 分区**再加载该玩家页一次。
- 玩家页执行 `webViewJs` 和/或 `sourceRegex` 嗅探取最终媒体地址，交回 `ResolveVideoStreamUseCase`。
- **只允许一层 follow**，超时/空结果/非媒体结果给明确错误；未声明该字段的书源行为完全不变；不接外部解析服务，不绕登录、付费、DRM、验证码。
- 落点：`XBSRequest.webViewOptions()` 解析新字段，`XBSActionPipeline` 的 WebView 分支触发一次 follow，`XBSKernelService.chapterContent` 视频分支确认最终地址，`ResolveVideoStreamUseCase` 做兜底校验不静默播放 HTML。
- 验收：外层 iframe → player 页 `<video src=...m3u8>` 的离线 fixture 必须通过；直接 m3u8 源（555影视、威视TV、哈密瓜、独播库、韩小圈）不触发 follow。黑猫动漫 WAF 若仍 403 记 `blocked`，不得宣称通过。

状态：已登记，未在 Build 39 实现。Build 39 是回归稳定版本；该功能需要真机 WKWebView 验收，放到下一版本单独验证。
