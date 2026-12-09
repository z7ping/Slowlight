# Slowlight CLI 和 MCP

Slowlight CLI 提供完整云端 HTTP API 命令，并保留今日任务、回顾和收集箱等便捷命令。Codex 通过同一 npm 包启动本机 MCP 子进程，直接访问 Slowlight Server。需要 Node.js 22 或更新版本。集成令牌和 MCP 需要服务端已升级至支持集成授权的版本。

## 安装与升级（Windows / Linux / macOS）

Node.js 22+。npm 包正式发布后可直接安装，无需 Git、源码或 TypeScript 构建工具：

```bash
npm install -g @z7ping/slowlight-cli
slowlight-cli --version
slowlight-cli --help
npm update -g @z7ping/slowlight-cli
```

临时运行：`npx --yes @z7ping/slowlight-cli --help`。生产自动化建议固定已验证的版本（`npm install -g @z7ping/slowlight-cli@<version>`），升级后重新启动 MCP 宿主。CLI 不在启动时自行安装更新。使用 `npm view @z7ping/slowlight-cli version` 检查 Registry 实际发行状态；首次发布前上述 Registry 安装不可用。

也可下载 [CLI Package and npm Publish](https://github.com/z7ping/Slowlight/actions/workflows/cli-publish.yml) 成功运行的 `slowlight-cli-npm` artifact，解压后全局安装其中的 `.tgz`：

```powershell
npm install -g C:\path\to\z7ping-slowlight-cli-0.2.1.tgz
$cli = 'slowlight-cli'
& $cli --version
& $cli --help
```

后文 PowerShell 示例使用 `$cli = 'slowlight-cli'`；Linux/macOS 直接运行 `slowlight-cli` 并使用对应 Shell 的环境变量语法。开发者仍可在源码 `cli/` 中执行 `npm ci`、`npm test`、`npm pack`，再安装本地包。

## 完整 API 命令

新命令按资源分组，覆盖服务端 `server/cmd/main.go` 中登记的全部 HTTP 路由（含健康检查、认证、任务、清单、标签、习惯、观察、专注、休息、统计、同步、迁移和外部集成）。原有便捷命令与 MCP 不变。

```powershell
& $cli api list
& $cli api list --json
& $cli api tasks --help
& $cli api habits --help
& $cli api tasks list
& $cli api tasks get 42
& $cli api tasks get-search --query 'q=课程'
& $cli api habits get-logs 3
& $cli api analytics get-weekly-review
& $cli api tasks create --confirm --body-file task.json
& $cli api tasks update 42 --confirm --body-file task-update.json
& $cli api tasks patch-complete 42 --confirm --body-file complete.json
& $cli api tasks delete 42 --confirm
& $cli api auth post-login --confirm --body-file -
```

- `api list` 为实时随包发布的命令目录，列出方法、路径、参数和授权类型。基础 CRUD 使用 list/get/create/update/delete，其他操作带 HTTP 方法前缀；每个子命令均支持 `--help`。
- 完整 API 模式以 HTTP 协议为边界，JSON 请求体和查询字段使用当前服务端 handler 的契约，不额外假设字段、默认值或业务成功。上述文件名是示例，请按对应接口准备 JSON 对象。查询支持重复 `--query key=value` 或 `--query-file`（JSON 对象，数组对应重复键）。
- 写入、认证动作及手动 OAuth callback 需要显式 `--confirm`。`--body-file -` 或 `--query-file -` 从标准输入读取 JSON；不可同时使用两个标准输入。敏感字段（密码、refresh token、OAuth code 等）不要写入命令行或提交到仓库，优先使用标准输入。登录/签发响应可能含敏感凭据，不要公开输出。
- 公共接口无需登录。账户接口使用 CLI 登录保存的会话，也可用 `SLOWLIGHT_SESSION_TOKEN` 临时覆盖。业务路由使用显式 `SLOWLIGHT_TOKEN` 优先，否则使用账户会话；只允许服务器已有 scope 授权的接口，不扩大旧令牌权限。集成收集箱的 `api inbox create` 和 `inbox add` 共用幂等写入；重试必须沿用 `--request-id`。仅账户会话接口在配置集成令牌时不会悄悄使用本机登录，请清除 `SLOWLIGHT_TOKEN` 或显式设置账户会话。手动配置凭据时须同时设置 `SLOWLIGHT_URL`，防止将自托管令牌误发至默认服务器；专用 `tokens create/list/revoke` 仍明确使用账户会话。
- 长耗时接口可以使用 `--timeout 120`（秒，1–600，默认 8）；超时不会自动重试。
- 输出为 JSON 对象 `{status, body}`，HTTP 2xx 不等于业务全部成功；检查响应体中的状态。非 2xx 返回非零退出码及安全错误摘要，写入结果未知时先查证，不自动重试。GitHub callback 仅用于协议调试，正常登录使用 `slowlight-cli login`；手动回调只接受查询文件，并返回重定向 Location，不自动跟随。
- CLI 覆盖表示能按当前路由调用，不代表服务端尚未开放的集成操作已经启用，也不代表离线 SQLite 或 Flutter 本地功能由 CLI 接管。
- `npm test` 中的 `test/all-api.test.mjs` 检查路由与命令一一对应、授权分类和重复命令，并用本机 HTTP mock 覆盖请求方法、查询、请求体、拒绝未确认写入及结果未知。新增路由时必须同时更新 `src/routes.ts`。

### 取消任务与恢复待办

先读取任务的 `updated_at`。使用 `api tasks patch-cancellation <id> --confirm --body-file <文件>`，请求体传 `is_cancelled` 与 `expected_updated_at`。取消填 `true`，从已取消恢复待办填 `false`。已完成任务须先撤销完成。旧更新时间会返回冲突，请刷新后再决定。

使用 `api tasks list --query include_cancelled=true` 查看含已取消的任务。MCP 对应操作为 `tasks_patch_cancellation`，使用现有任务写权限。

### 取消或恢复单次习惯排期

先用 `api habits get-occurrences <习惯ID>` 读取排期和当前版本，可用 `--query date=YYYY-MM-DD` 指定日期。使用 `api habits put-occurrences <习惯ID> --confirm --body-file <文件>`，传 `date`、`occurrence_key`、`cancelled` 和 `expected_revision`。同次排期已有打卡或版本变化时，服务端拒绝覆盖。

历史飞书取消记录使用账户会话调用 `api habits post-occurrences-import <习惯ID> --confirm --body-file <文件>`。先传 `{"dry_run":true,"items":[{"date":"2026-03-04","source_id":"feishu:原记录标识"}]}` 预览，再用同一批数据切换为执行。按习惯分批，每批最多 200 条，来源标识在账号下唯一，已恢复的记录不会被重放再次取消。

## 登录 Slowlight

```powershell
slowlight-cli login
slowlight-cli status
slowlight-cli api habits list
slowlight-cli logout
```

`login` 在交互式终端提供三种方式：

- **已登录客户端授权**（`login --app`）。把终端显示的授权码粘贴到同一服务端的 Slowlight 客户端「设置 → 账号 → 授权命令行」，确认后回到终端。授权码 5 分钟内可用，CLI 只能领取一次。服务端和客户端均需支持此入口。
- **账号密码**（`login --password`）。使用已设置密码的 Slowlight 账号或邮箱。密码在终端隐藏输入。
- **GitHub 网页授权**（`login --github`）。CLI 打开浏览器并等待回执。加 `--no-browser` 只显示链接。需要服务端能够向 GitHub 换取登录凭据。

会话保存在系统凭据库中，按服务端隔离。本机 CLI 像客户端一样自动续期，`status` 可查询当前账号（支持 `--json`），`logout` 撤销该 CLI 会话的刷新凭据并删除本机记录。系统凭据库无法使用时，CLI 会报告错误。

默认连接 `http://localhost:8080`。部署实例通过 `SLOWLIGHT_URL` 指定，接受服务根地址或以 `/api` 结尾的地址。远程地址必须使用 HTTPS，本机联调可使用回环 HTTP。同时设置 `SLOWLIGHT_URL` 和 `SLOWLIGHT_SESSION_TOKEN` 可临时覆盖已保存会话。集成脚本和 MCP 可独立设置 `SLOWLIGHT_URL` 和 `SLOWLIGHT_TOKEN`。

## 签发、使用和撤销集成令牌

`tokens create` 默认签发 30 天有效的令牌，也可使用 `--expires-in 90`、`--expires-in 365` 或 `--expires-in never`（永久，直至撤销或账号失效）。自动化应为每个工具分别创建令牌、按需授权；永久令牌建议存入宿主密钥库，不写入仓库或日志。默认包含 `tasks:read` 与 `review:read`。传入 `--inbox-write` 才授予收集箱写入权限。签发结果只返回一次明文，`tokens list` 只列出名称、ID、权限和有效期等元数据。`expires_at: null` 表示永久有效；`last_used_at` 是最近记录的成功授权时间（最多每 5 分钟写入一次），不是完整审计日志。

```powershell
$integration = & $cli tokens create 'Codex 只读' --json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { throw '签发失败，请先运行 tokens list 核对。' }
$env:SLOWLIGHT_TOKEN = $integration.token
$tokenId = $integration.id
Remove-Variable integration
& $cli tokens list
Remove-Item Env:SLOWLIGHT_SESSION_TOKEN
```

`--json` 输出 JSON，默认输出适合人阅读的文本。今日任务以账号时区计算，含当日、无截止日期和逾期未完成的任务。

```powershell
& $cli today --json
& $cli review today --json
```

需要写入时重新取得管理会话，用 `tokens create 'Codex 收集箱' --inbox-write --json` 签发令牌，并用新令牌替换当前的 `SLOWLIGHT_TOKEN`。集成写入首次提交会生成请求 ID，写入成功返回任务 ID 和请求 ID。若写入结果未确认，**在 7 天内用原标题和原请求 ID 重试**。超过该时间先检查收集箱，再决定是否提交新任务。

```powershell
& $cli inbox add '整理课程素材' --json
& $cli inbox add '整理课程素材' --request-id '01234567-89ab-4cde-8123-456789abcdef' --json
```

上面的请求 ID 是占位值。实际重试时从首次回执或错误提示复制。重复使用原 ID 返回同一任务 ID，状态为 `replayed`。同 ID 改标题返回 `409`。会话凭据仍可用于原有三条 CLI 业务命令。会话写入沿用旧接口行为，结果未知时先查收集箱。

重新取得管理会话后，执行 `& $cli tokens revoke $tokenId` 撤销指定令牌。同一 MCP 子进程下次调用即返回 `401`。轮换时先创建新令牌，重启 Codex 以载入新值，再撤销旧令牌。

## MCP 业务工具与授权

MCP 工具与 CLI 共用 `src/routes.ts` 和 HTTP 客户端。当前登记 93 个工具（原有 3 个 + 90 个业务工具），覆盖任务/子任务、清单、标签/关联、习惯/打卡、专注、休息、观察/反思、回顾、统计与收集箱。其余路由（健康/版本、账号认证、令牌管理、同步/迁移、第三方集成/配置及设备事实上传）只保留账户会话 CLI；不向 MCP 暴露任意 HTTP 请求入口。

```powershell
& $cli tokens scopes
& $cli tokens create 'Codex 业务' --scope mcp:tasks:read --scope mcp:habits:read --scope mcp:habits:write --json
```

新权限为 `mcp:<资源>:read|write|delete`，按工具所需的实际权限逐项授权，共 35 种额外业务权限。旧令牌权限不变：默认仍只有今日任务/回顾读取；收集箱新增需 `--inbox-write`。升级服务端和 CLI 后重新签发并替换令牌，旧令牌不会自动获得新增权限。不要使用账号 JWT 启动 MCP。工具目录可见不等于拥有权限，服务器逐次校验账号归属、令牌、到期、撤销和 scope，未授权返回 403。

每个工具带路径参数、查询/请求体 Schema、权限与读写标记；例如 `tasks_list`、`tasks_get`、`tasks_create`、`habits_post_checkin`、`reflections_create`。新增工具的结构化输出为 `{status, body}`，每个工具有独立业务响应契约，保留额外合法字段。写入回执不符返回 `write_unconfirmed`；仅转发白名单内的业务错误信息，避免泄漏底层数据库或凭据。原有三个工具返回结构不变。写操作需要 `confirm: true` 表达明确执行意图（不是独立的人机授权证明），删除和不可逆操作应先向用户核对影响；未知结果先读回核对，不自动重试。习惯打卡必须提供稳定 `client_key`（16–64 字节，不含首尾空白），反思提交提供稳定请求标识；同一记录重试沿用原参数与标识。专注开始必须启用 `require_inactive`，变更须携带真实会话 ID/revision；任务完成必须走专用条件更新接口，普通创建和更新不得携带完成状态。上述约束同时由服务端集成授权层强制校验。观察标签删除必须核对四类关联数量并拥有受影响资源的写权限、标签关联写权限及普通标签删除权限；撤销需普通标签写权限及相同关联权限。权限不能跨模块推导；写权限不含删除权限。清单级联删除还需要任务删除权限及已核对的 expected_tasks；撤销清单删除还需要任务写权限。

完整 CLI 的集成授权业务接口支持账户会话和集成令牌，并在任务完成、打卡、专注变更入口执行同样的安全条件检查；MCP 仍使用集成令牌。覆盖门禁校验 Go 路由、CLI 目录、MCP 工具及 scope 白名单一致，另外校验 stdio 返回与后端权限隔离。此范围为云端接口，不能操作本机 SQLite、桌面窗口或 Android 本地状态。

## 在 Codex 中配置 MCP

全局安装后，Linux/macOS 可用 `slowlight-cli` 作为 MCP 命令并传入 `mcp serve`。跨平台也可使用 Node 直接启动已安装的入口：通过 `npm root -g` 获取全局模块根目录，将下面的路径替换为实际存在的 `@z7ping/slowlight-cli/dist/index.js`；Windows 可将 `command` 写为 `node.exe` 的绝对路径，避免 .cmd 启动兼容问题。集成令牌留在启动 Codex 的环境中，配置只记录环境变量名。 [Codex MCP 配置说明](https://learn.chatgpt.com/docs/extend/mcp?surface=cli)

```toml
[mcp_servers.slowlight]
command = "node"
args = ["C:/Users/YOUR_USER/AppData/Roaming/npm/node_modules/@z7ping/slowlight-cli/dist/index.js", "mcp", "serve"]
env_vars = ["SLOWLIGHT_URL", "SLOWLIGHT_TOKEN"]
```

从设置了上述环境变量的终端启动 `codex`，在交互界面用 `/mcp` 查看工具。只读授权可以先试「用 Slowlight 查一下今天的任务和回顾」。授予写权限后，可以说「把整理课程素材记入 Slowlight 收集箱，返回任务 ID 和请求 ID」。读写均可在 Flutter 客户端关闭时执行。

| 工具 | 输入 | 返回 |
| --- | --- | --- |
| `get_today_tasks` | 空对象 | 任务 ID、标题、完成状态和截止日期 |
| `get_today_review` | 空对象 | 今日事实、变化、问题 |
| `add_to_inbox` | `title`、UUID 格式的 `request_id` | 任务 ID、标题、请求 ID、`created` 或 `replayed` |

`403` 表示令牌权限不足。`401` 表示凭据已失效，检查是否撤销或到期，再更换令牌。使用结束后，从启动终端执行 `Remove-Item Env:SLOWLIGHT_TOKEN` 清除环境变量。

## 开发验证

`src/index.ts` 定义 CLI，`src/api.ts` 负责 HTTP 请求，`src/mcp.ts` 保留三个兼容工具并注册 `src/mcp_routes.ts` 的新增业务工具。用 `npm test` 验证 CLI 输出、授权凭据、写入中断和 stdio 工具协议。服务端新增表通过启动时的数据库迁移创建。

## 成果与总结接入

服务端已注册 27 条记录、配置及同步回执路由，CLI 默认提供对应命令与 8 个受控 MCP 工具。需要更新至支持这些接口的服务端版本；旧服务器不支持时不要将 404 解释为成功或空数据。

- `api list --json`列出新增命令；配置修改与普通写操作使用账户会话，记录来源接入可使用绑定来源的 `SLOWLIGHT_TOKEN`，普通读取按明确 scope。
- 账户会话可用 `tokens create <名称> --record-source <来源ID> --scope mcp:records:ingest --json` 签发来源绑定令牌。它不继承账号默认权限，不可管理任务、习惯或其他来源。初始补充另需相应授权。签发时指定真实来源 ID；不自动创建来源。不可把明文令牌输出到公开日志。
- `records import <来源ID> <文件> --confirm`（文件为 `-` 可读 stdin）读取 UTF-8 JSON 对象 `{"items":[...]}`，最多 100 项、4 MiB。成果/总结保持原 type_id 与源字段；任务/习惯采用 kind、external_id、body（正式业务字段）；更改已有内容需要 expected_source_revision。来源由命令指定，文件不得包含 source_id/user_id。逐项回执核对索引、来源、kind、外部 ID、版本及计数；部分失败/未知/未执行返回非零退出码并保留结构化回执。不自动分批或重试；大文件由调用方明确拆分。结果未知先以 `api record-sources get-records <来源ID> --query-file <文件>`（查询文件含 external_id；task/habit 还必须含 kind，并核对回执 kind/source_id/external_id/id/source_revision）核对。
- 任务/习惯混合导入要求已验收并开启服务端试点、显式 `SLOWLIGHT_TOKEN` 及对应来源的 `mcp:records:ingest` + `mcp:tasks:ingest` / `mcp:habits:ingest` 权限；不回退账户会话、不自动完成任务或生成打卡。原单项 PUT/MCP 不扩展 action 写入。
- MCP 新增 outputs_list/get、summaries_list/get、record_sources_get_records/put_records；来源写入需要 confirm:true，未知结果先核对。批量导入、普通写入、配置修改及令牌管理不暴露为 MCP 工具；类型与来源列表可单独授予读取权限。工具可见不代表有授权。
- 本地 Flutter 文件导入由 LocalRecordImportService 解析已选文件字节、准备不可变计划并显式确认后写入本机 SQLite；CLI/MCP 仍为云端客户端，不直接操作本地数据库。文件选择 UI 留待页面融合阶段。

Flutter 页面入口仍由后续 P3 接入；API/CLI/MCP 代码已注册，实际部署与运行验收由用户执行。

签发最小权限：`tokens create Agent --no-default-reads --scope tasks:read` 仅授予今日任务读取。未显式关闭默认读取的旧调用仍兼容。新版 CLI 自动生成签发请求 UUID；未知结果先 `tokens list --json` 核对 `issue_request_id`，重试必须复用 `--request-id`。同一账号同一请求最多创建一个令牌，已签发返回 409，不重新显示明文；需要新凭据时撤销已找到的令牌再创建。服务端须先升级。

### 扩展只读授权（最小权限）

新增 5 个读取接口，使用独立 scope；历史令牌不自动获得权限：`mcp:tag-impact:read`（普通标签六类删除影响）、`mcp:undo-receipts:read`（已知撤销凭据核对）、`mcp:rest-facts:read`（休息历史）、`mcp:record-config:read`（成果/总结类型与来源列表）。休息历史集成调用可省略 account_id，若提供则必须匹配；设备会话仍必须提供账号断言。普通标签完整删除撤销、设备事实上传、习惯历史迁移、成果/总结本地编辑及配置修改仍为账户会话。Agent 写入成果/总结应继续使用来源绑定能力，不绕过来源身份、版本和补充字段边界。

### 每日一知

云端内容推送：以登录会话或显式授权 `mcp:knowledge:write` 的非来源绑定令牌，执行 `slowlight-cli api daily-knowledge create --confirm --body-file knowledge.json`（具体参数见命令帮助），或使用 `POST /api/daily-knowledge`，MCP 工具为 `daily_knowledge_create`。内容身份为当前账号 + source + external_id；首次创建返回 created，完全相同重放返回 unchanged，身份相同内容不同返回 409。令牌不能读或修改收藏、已读、当日决定；个人状态接口保留登录授权。Local Data 使用独立 JSON 导入，CLI 不操作本机 SQLite。

JSON 字段：`source, external_id, publish_day (YYYY-MM-DD), title, category, summary, body (Markdown), source_url (可空), minutes (1–30)`。无内置演示内容。

**同日可写入多篇**：例如同一 `source` 下，`publish_day` 都为 `2026-12-10`，两篇分别使用 `2026-12-10:worktree`、`2026-12-10:mcp`（也可使用稳定原文 ID 或首次生成并保存的 UUID）。`external_id` 不能仅使用日期；未知结果重试必须保留原 ID 和完整内容，不自动生成新 ID。收到 `knowledge_identity_conflict`（HTTP 409）时核对来源身份；只有确认是另一篇知识才使用其独立 ID，不覆盖已有记录。

## 维护者：发行 CLI

CLI 版本独立于 Flutter 预览版本，以 `cli/package.json` 和对应 lockfile 为准。使用 `npm version <patch|minor|major> --no-git-tag-version` 在 cli 目录计算并同步版本；通过正常 PR 合并后，在 main 上运行 [CLI Package and npm Publish](https://github.com/z7ping/Slowlight/actions/workflows/cli-publish.yml)。默认 publish=false：测试、打包、Windows/Linux/macOS 干净安装及入口 smoke，不发布。显式 publish=true 才在上述门禁成功后，将同一个 tarball 发布；普通版本使用 latest，预发布版本使用 next。不要重用已发行版本，不随每次 main 提交发包。

首次发包前检查 `npm view @z7ping/slowlight-cli versions --json` 与 `npm whoami`，确认包名归属和版本未占用；若 npm 尚无此包，维护者登录 npm 后使用通过门禁的 tarball 首次 `npm publish <file.tgz> --access public --tag latest`（当前普通版本；预发布改为 next）。若失败或结果未知，先查 Registry，不重复发布。首次发布后，在 npm 包 Settings → Trusted publishing 配置 GitHub Actions：用户 z7ping，仓库 Slowlight，工作流 cli-publish.yml，环境 npm，允许 npm publish；在 GitHub Settings → Environments 配置 npm 环境仅允许 main。下一次递增版本后通过 workflow 验证 OIDC，勿添加长期 npm Token。详见 [npm Trusted publishing](https://docs.npmjs.com/trusted-publishers/)。

发布权限与 Slowlight 用户业务令牌无关。npm 上验证实际版本与 dist-tag 后，才可声明 Registry 安装已开放。单独的应用预览 Release 不会触发 CLI 发布。
