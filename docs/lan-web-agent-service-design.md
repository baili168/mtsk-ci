# 红笺局域网 Agent 服务设计

目标：红笺内嵌一个局域网 HTTP/MCP 服务，让未来的 Agent（本机或局域网内）能像人一样完成书架、书源、订阅、阅读、备份等操作，并为之后真正的 Web 管理界面复用同一套 API。

## 1. 总体架构

```
Agent / 浏览器
   │  HTTP + JSON / MCP(JSON-RPC)
   ▼
AgentGateway（App 内，actor）
   ├─ Auth（配对 token、scope、审计）
   ├─ ToolRegistry（能力注册表，HTTP 与 MCP 共用）
   ├─ JobCenter（长任务、进度、取消、幂等）
   └─ EventHub（SSE / WebSocket）
        │  调用现有 UseCase，绝不绕过仓储
        ▼
SourceLibrary / Bookshelf / Reader / Backup UseCases
        ▼
SQLite（单写者）+ 文件沙盒
```

- 传输层只做协议转换，所有业务走现有 UseCase；不复制业务逻辑。
- ToolRegistry 是唯一能力清单：每个工具声明 name、输入/输出 JSON Schema、scope、是否幂等、是否长任务、是否需要二次确认。HTTP 路由和 MCP `tools/list` 从同一注册表生成，避免两套 API 漂移。

## 2. 进程与发现

- App 启动后由用户手动开启「局域网服务」，仅前台/前台后台短暂保活期间监听；退到后台按 iOS 规则挂起并在事件流里告知断开。
- `NWListener`（Network.framework）绑定 `0.0.0.0:0`，系统分配端口；Bonjour 广播 `_redjian._tcp`，TXT 记录：`id`、`name`、`version`、`api=1`、`pair=required`。
- 同时监听 `127.0.0.1`，方便 Mac 上的 Agent 直接访问，不经过局域网。
- 页面入口展示：地址、二维码（含一次性配对码）、已配对设备列表与撤销。

## 3. 认证与安全

- 首次配对：`POST /v1/pair`，body `{code, clientName}`；6 位一次性配对码 5 分钟有效，成功后发 `token`（随机 32 字节，仅存哈希）与 `scopes`。
- 所有请求 `Authorization: Bearer <token>`；scope 分为 `read`、`write`、`admin`、`backup`。
- 写操作默认拒绝跨站：校验 `Origin` 仅允许 `null`/本机；不启用 CORS 通配。
- 破坏性工具（删除书籍/书架、删除订阅、恢复备份、覆盖书源）要求两段式：先 `POST .../preview` 拿 `confirmToken`（60 秒），再带 token 提交；MCP 同样走这两步。
- 敏感字段（Cookie、密码、登录 token、完整书源 raw JSON 中的密钥）永不返回；列表默认脱敏，详情需 `admin` scope 且记录审计。
- 审计日志：时间、token 名、工具、参数摘要（脱敏）、结果、耗时；本地可查、可清空。
- 限流：每 token 60 req/min，长任务队列并发上限 2；超限 429 + `Retry-After`。

## 4. Agent 友好的 API 约定

- `GET /v1/manifest`：app 版本、api 版本、工具清单（OpenAPI 3.1 与 MCP schema）、能力开关、当前库统计。
- `GET /v1/health`：只读探活，无需配对（返回 `pairRequired`）。
- 资源风格 REST + 统一信封：
  `{ "ok": true, "data": ..., "meta": {cursor, total} }`；错误 `{ok:false,error:{code,message,hint,details}}`，`code` 稳定可编程（如 `source_not_found`、`preview_stale`、`confirm_required`）。
- 长任务：`POST` 返回 `202 {jobId}`；`GET /v1/jobs/{id}` 返回状态/进度/结果；`POST /v1/jobs/{id}/cancel`；事件流 `GET /v1/events`（SSE）与 `WS /v1/ws` 推送 `job.progress`、`library.changed`、`import.preview`。
- 幂等：写请求支持 `Idempotency-Key`，重放返回同一结果；资源更新用 `ETag`/`If-Match`，冲突返回 409 `stale_snapshot`。
- 分页：`?cursor=&limit=`；排序 `?sort=updatedAt:desc`。
- 所有工具支持 `?dryRun=true` 或 `dryRun:true` 返回将要发生的变化（导入/更新/删除影响面）。

## 5. 工具/端点清单（按阶段）

### P0 基础（只读）
- `GET /v1/books`、`GET /v1/books/{id}`（含进度、分组、来源）
- `GET /v1/shelves`、`GET /v1/shelves/{id}/books`
- `GET /v1/sources`、`GET /v1/sources/{alias}`（脱敏）
- `GET /v1/subscriptions`、`GET /v1/subscriptions/{id}`（成员、地址、状态）
- `GET /v1/stats`

### P1 书源与订阅（写）
- `POST /v1/sources/import/preview`（multipart：JSON/XBS/JS；返回逐项格式、重名、更新身份、启用状态）
- `POST /v1/sources/import/commit`（带 previewId + 选择项）
- `POST /v1/sources/{alias}/enable|disable|delete`（delete 两段式）
- `POST /v1/subscriptions`（新增地址）、`POST /v1/subscriptions/{id}/check`（job）、`POST /v1/subscriptions/{id}/update`（job，两段式）
- `POST /v1/subscriptions/{id}/rebind`（原地址→新地址，先 preview 匹配结果）
- `GET /v1/subscriptions/{id}/history`、`POST /v1/subscriptions/{id}/rollback`（Build 40 能力）

### P2 阅读与备份
- `GET /v1/books/{id}/chapters`、`GET /v1/books/{id}/chapters/{index}`（正文，必要时触发加载 job）
- `PUT /v1/books/{id}/progress`、`GET/POST /v1/books/{id}/bookmarks|notes`
- `POST /v1/search`（关键词+源范围，job）、`GET /v1/discover/{alias}`
- `POST /v1/local-books`（multipart 上传 TXT/EPUB）
- `GET /v1/backups`、`POST /v1/backups`（生成完整备份并下载）、`POST /v1/backups/restore/preview`、`POST /v1/backups/restore/commit`

### P3 Web 界面
- 同一 API 提供静态 SPA（可选打包进 App 资源或由 Mac 侧托管），前端只调用 `/v1/*`。
- 管理页：书架、书源、订阅、任务队列、审计、配对设备。

## 6. MCP 兼容层

- `POST /mcp` 实现 JSON-RPC 2.0：`initialize`、`tools/list`、`tools/call`、`notifications/*`。
- 工具命名 `redjian.<domain>.<action>`，如 `redjian.sources.importPreview`、`redjian.subscriptions.check`。
- 每个工具输出结构化 JSON（schema 与 REST data 相同），错误映射 MCP `isError` + 稳定 code。
- Agent 配置只需 URL + token：`{"mcpServers":{"redjian":{"url":"http://192.168.x.x:PORT/mcp","headers":{"Authorization":"Bearer ..."}}}}`。
- 同一 token 也可走 REST，便于脚本和调试。

## 7. 可靠性与数据一致性

- 所有写操作经现有仓储的单写者队列；网关不直接写 SQLite。
- 导入/更新类操作沿用「预览快照 + commitToken」的既有防护：预览后资源变更返回 `preview_stale`，要求重新预览，不静默重试。
- JobCenter 持久化任务元数据（类型、状态、进度、结果摘要），App 重启后可查询历史；运行中的任务标记 `interrupted`，不自动重放。
- 连接断开不取消任务（除显式 cancel）；事件流重连用 `Last-Event-ID` 补发。

## 8. iOS 限制与运行策略

- 服务只在 App 活跃时可用；提供「保持屏幕常亮」开关方便长时间 Agent 会话。
- 后台被挂起时：HTTP 连接关闭，事件流发送 `service.suspending`；任务在下次前台启动时恢复查询。
- 局域网地址变化（Wi-Fi 切换）由 Bonjour 重新广播；二维码始终显示当前地址。

## 9. 实施顺序

1. **P0**：Gateway 骨架、配对/鉴权、manifest、只读 books/sources/subscriptions + 审计。
2. **P1**：导入预览/提交、订阅检查/更新/改绑 job、MCP 层（tools/list+call）。
3. **P2**：阅读正文与进度、书签笔记、搜索发现、本地上传、备份下载/恢复。
4. **P3**：Web SPA、任务与审计界面。

每阶段交付契约测试：OpenAPI golden、MCP schema 校验、鉴权/限流/二次确认安全用例、断线重连与 idempotency 重放。

## 10. 明确不做

- 不暴露公网、不做端口映射、不云中转。
- 不返回明文 Cookie/密码/密钥。
- 不允许 Agent 绕过预览直接批量覆盖书源；不提供无限后台常驻。
- 不在本期实现 Web 阅读器，只预留 API。
