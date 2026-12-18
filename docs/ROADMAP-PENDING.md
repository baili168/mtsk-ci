# 红笺待实现清单（Build 40 起）

## 一、格式与执行架构（保留全部能力）

| 格式 \ 内容 | 小说 | 漫画 | 听书音频 | 视频 |
|---|---|---|---|---|
| XBS 原生动作 | 保留 | 保留 | 保留 | 保留 |
| JSON / Legado 规则 | 保留 | 保留 | 保留 | 保留 |
| 单文件 JS | 保留 | 保留 | 保留 | 保留 |

目标形态：**一个执行核心 + 多种规则方言适配器**。核心统一负责请求、WebView、缓存、编码、重试、正文清洗；方言只做「规则 → 中间表示」。

- 方言适配器接口 `RuleDialect`：NativeXBS / Legado / JavaScript 现有三种。
- 未来可扩展 Lua、Python，但 **Python 不嵌入 App**：Python 脚本运行在电脑侧 Agent，经局域网 Web REST/MCP 调用红笺能力（导入预览、检查、更新、阅读验证）。
- 不为每个站点写代码；站点差异只存在于书源规则。

## 二、同步

- iCloud 同步：现有 `CloudKitReadingSyncEngine`、`CloudSyncRecordMapper`、`CloudSyncMergePolicy`、`ICloudBackupStore/Controller/Scheduler` 代码仍在，需恢复入口并修复可用性检测。
- 身份：照抄 Plus 的机制——Plus 的 bundle `com.appbox.StandarReader0` 与原版不同、可共存，且无描述文件；TrollStore 不校验 bundle 与 entitlements 一致性，iCloud 只看二进制里的 team + 容器。因此默认巨魔包保留 `com.baili.yy`，在 entitlements 写入 mtsk 的 `iCloud.com.mantou.mtsk` 与 mtsk team/application-identifier，与官方 mtsk 共存。
- 变体：普通重签会剥离 entitlements → iCloud 不可用并提示；商店/TestFlight 构建使用匹配的正式签名。
- 约束：无 iCloud 能力时回退本地/WebDAV/LAN，不伪报成功；构建后校验四项 entitlement。
- 回退后端：本地文件夹、WebDAV、局域网配对同步。
- 冲突策略：记录级 `updatedAt` 最后写入优先；书源/订阅按内容哈希与绑定版本，冲突保留本地并提示。

## 三、Build 40 范围

1. XBS 视频 iframe/player 一层 follow（已完成代码，待编译与真机验证）。
2. 订阅独立备份与恢复（进行中）。
3. 更新历史与单源回滚（进行中）。
4. iCloud 同步入口恢复与可用性修复（进行中）。
5. 大清理：RSS、黑洞/夜阑残留、调试器、四步回放、TXT 清单导出、隐藏调试入口。
6. 上游修复批：长按选字开关、启动自动续读、搜索过滤同步、同章多书签、TXT/EPUB 书签。
7. 阅读体验批：全局昼夜、单书配置、正文加载中换源、目录右滑、自定义选字工具栏、配置导入导出、在线/本地工具栏统一。

## 四、后续版本

- 局域网 Web / MCP Agent 服务：见 `docs/lan-web-agent-service-design.md`，按 P0→P3 推进；本期不写实现。
- 阅读统计/足迹重构、排版编辑器、四向手势等：按体验批后续排期。

## 五、明确删除、不再讨论

- RSS 体系：整体删除，不做、不保留入口。
- 手机书源编辑器：整体删除；写源与验证全部走 Agent + 局域网服务。
- 书源四步回放、书源调试器：整体删除。
