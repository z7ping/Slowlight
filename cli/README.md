# Slowlight CLI 和 MCP

Slowlight CLI 提供完整云端 HTTP API 命令，并保留今日任务、回顾和收集箱等便捷命令。Codex 通过同一 npm 包启动本机 MCP 子进程，直接访问 Slowlight Server。需要 Node.js 22 或更新版本。集成令牌和 MCP 需要服务端已升级至支持集成授权的版本。

## 打包和安装

在源码的 `cli/` 目录运行 `npm ci`、`npm test` 和 `npm pack`，记下生成的 `.tgz` 路径。切换到独立空目录，在其中安装。

```powershell
npm init -y
npm install C:\path\to\z7ping-slowlight-cli-0.2.0.tgz
$cli = '.\node_modules\.bin\slowlight-cli.cmd'
& $cli --version
& $cli --help
```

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
- 公共接口只需 `SLOWLIGHT_URL`，账户接口必须配置 `SLOWLIGHT_SESSION_TOKEN`。集成令牌权限没有扩大，两个兼容读接口可继续使用 `SLOWLIGHT_TOKEN`；集成收集箱写入仍使用原 `inbox add` 的幂等流程。完整模式 `api inbox create` 仅接受账户 JWT。
- 长耗时接口可以使用 `--timeout 120`（秒，1–600，默认 8）；超时不会自动重试。
- 输出为 JSON 对象 `{status, body}`，HTTP 2xx 不等于业务全部成功；检查响应体中的状态。非 2xx 返回非零退出码及安全错误摘要，写入结果未知时先查证，不自动重试。GitHub callback 仅用于协议调试，正常登录仍走下文的浏览器授权；手动回调只接受查询文件，并返回重定向 Location，不自动跟随。
- CLI 覆盖表示能按当前路由调用，不代表服务端尚未开放的集成操作已经启用，也不代表离线 SQLite 或 Flutter 本地功能由 CLI 接管。
- `npm test` 中的 `test/all-api.test.mjs` 检查路由与命令一一对应、授权分类和重复命令，并用本机 HTTP mock 覆盖请求方法、查询、请求体、拒绝未确认写入及结果未知。新增路由时必须同时更新 `src/routes.ts`。

## 获取临时管理会话

远程服务器使用 HTTPS。隔离联调可使用 `http://127.0.0.1:<端口>`。CLI 接受服务根地址或以 `/api` 结尾的地址。下面的登录示例使用服务根地址。

```powershell
$env:SLOWLIGHT_URL = 'https://slowlight.example.com'
$apiRoot = "$env:SLOWLIGHT_URL/api"
```

有当前账号的 Slowlight 会话 JWT 时，在 PowerShell 中用 `$env:SLOWLIGHT_SESSION_TOKEN = Read-Host -MaskInput '输入 Slowlight 管理会话'` 临时载入。否则选择一种登录方式。

### 密码登录

```powershell
$credentials = @{
    username = Read-Host 'Slowlight 用户名或邮箱'
    password = Read-Host -MaskInput 'Slowlight 密码'
} | ConvertTo-Json -Compress
try {
    $login = Invoke-RestMethod "$apiRoot/auth/login" -Method Post -ContentType 'application/json; charset=utf-8' -Body $credentials
    $env:SLOWLIGHT_SESSION_TOKEN = $login.token
} finally {
    Remove-Variable credentials, login -ErrorAction SilentlyContinue
}
```

### GitHub 登录

仅使用 GitHub 的账号可以通过 Slowlight 的浏览器授权流程登录。服务器须已配置 GitHub 登录和回调。脚本打开授权页，等待你在浏览器批准，再领取 Slowlight 会话。

```powershell
$challenge = Invoke-RestMethod "$apiRoot/auth/github/start" -Method Post -ContentType 'application/json' -Body '{"platform":"desktop"}'
$poll = @{
    session_id = $challenge.session_id
    poll_token = $challenge.poll_token
    mode = 'reliable'
}
$deadline = [DateTimeOffset]::UtcNow.AddSeconds($challenge.expires_in)
try {
    Start-Process $challenge.authorization_url
    do {
        Start-Sleep -Seconds 2
        $result = Invoke-RestMethod "$apiRoot/auth/github/poll" -Method Post -ContentType 'application/json' -Body ($poll | ConvertTo-Json -Compress)
    } while ($result.status -eq 'pending' -and [DateTimeOffset]::UtcNow -lt $deadline)
    if ($result.status -ne 'complete' -or !$result.token) { throw 'GitHub 授权未完成，请重新发起。' }
    $env:SLOWLIGHT_SESSION_TOKEN = $result.token
    $poll.mode = 'ack'
    Invoke-RestMethod "$apiRoot/auth/github/poll" -Method Post -ContentType 'application/json' -Body ($poll | ConvertTo-Json -Compress) | Out-Null
} finally {
    Remove-Variable challenge, poll, result, deadline -ErrorAction SilentlyContinue
}
```

## 签发、使用和撤销集成令牌

`tokens create` 签发 30 天有效的令牌，默认包含 `tasks:read` 与 `review:read`。传入 `--inbox-write` 才授予收集箱写入权限。签发结果只返回一次明文，`tokens list` 只列出名称、ID、权限和有效期等元数据。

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

MCP 工具与 CLI 共用 `src/routes.ts` 和 HTTP 客户端。当前登记 78 个工具（原有 3 个 + 75 个业务工具），覆盖任务/子任务、清单、标签/关联、习惯/打卡、专注、休息、观察/反思、回顾、统计与收集箱。其余路由（健康/版本、账号认证、令牌管理、同步/迁移、第三方集成/配置及撤销回执查询）只保留 CLI；不向 MCP 暴露任意 HTTP 请求入口。

```powershell
& $cli tokens scopes
& $cli tokens create 'Codex 业务' --scope mcp:tasks:read --scope mcp:habits:read --scope mcp:habits:write --json
```

新权限为 `mcp:<资源>:read|write|delete`，按工具所需的实际权限逐项授权，共 27 种新增权限。旧令牌权限不变：默认仍只有今日任务/回顾读取；收集箱新增需 `--inbox-write`。升级服务端和 CLI 后重新签发并替换令牌，旧令牌不会自动获得新增权限。不要使用账号 JWT 启动 MCP。工具目录可见不等于拥有权限，服务器逐次校验账号归属、令牌、到期、撤销和 scope，未授权返回 403。

每个工具带路径参数、查询/请求体 Schema、权限与读写标记；例如 `tasks_list`、`tasks_get`、`tasks_create`、`habits_post_checkin`、`reflections_create`。新增工具的结构化输出为 `{status, body}`，每个工具有独立业务响应契约，保留额外合法字段。写入回执不符返回 `write_unconfirmed`；仅转发白名单内的业务错误信息，避免泄漏底层数据库或凭据。原有三个工具返回结构不变。写操作需要 `confirm: true` 表达明确执行意图（不是独立的人机授权证明），删除和不可逆操作应先向用户核对影响；未知结果先读回核对，不自动重试。习惯打卡必须提供稳定 `client_key`（16–64 字节，不含首尾空白），反思提交提供稳定请求标识；同一记录重试沿用原参数与标识。专注开始必须启用 `require_inactive`，变更须携带真实会话 ID/revision；任务完成必须走专用条件更新接口，普通创建和更新不得携带完成状态。上述约束同时由服务端集成授权层强制校验。观察标签删除必须核对四类关联数量并拥有受影响资源的写权限、标签关联写权限及普通标签删除权限；撤销需普通标签写权限及相同关联权限。权限不能跨模块推导；写权限不含删除权限。清单级联删除还需要任务删除权限及已核对的 expected_tasks；撤销清单删除还需要任务写权限。

完整 CLI 仍使用账户会话调用新增业务接口，并在任务完成、打卡、专注变更入口执行同样的安全条件检查；MCP 使用集成令牌。覆盖门禁校验 Go 路由、CLI 目录、MCP 工具及 scope 白名单一致，另外校验 stdio 返回与后端权限隔离。此范围为云端接口，不能操作本机 SQLite、桌面窗口或 Android 本地状态。

## 在 Codex 中配置 MCP

把下面的路径替换为独立安装目录下实际存在的 `dist/index.js`。Windows 可将 `command` 写为 `node.exe` 的绝对路径。集成令牌留在启动 Codex 的环境中，配置只记录环境变量名。 [Codex MCP 配置说明](https://learn.chatgpt.com/docs/extend/mcp?surface=cli)

```toml
[mcp_servers.slowlight]
command = "node"
args = ["C:/tools/slowlight/node_modules/@z7ping/slowlight-cli/dist/index.js", "mcp", "serve"]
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
