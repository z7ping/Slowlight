# Slowlight CLI

通过终端查看 Slowlight 云端的今日任务和回顾，或把一件事记到收集箱。当前是 Cloud Data 原型，使用本地 npm 安装包及测试账号会话令牌。需要 Node.js 22 或更新版本。

## 本地打包与安装

从仓库根目录进入 `cli/`，运行 `npm ci`、`npm test` 和 `npm pack`。记下打包输出的 `.tgz` 路径，再切换到准备安装的独立空目录。先用 `npm init -y` 初始化该目录，确保 npm 在该目录安装依赖。

```powershell
npm init -y
npm install C:\path\to\z7ping-slowlight-cli-0.1.0.tgz
& .\node_modules\.bin\slowlight-cli.cmd --help
```

## 使用测试账号调用

在当前 PowerShell 会话配置测试服务器和测试账号的 Slowlight 会话令牌。CLI 接受服务器根地址或以 `/api` 结尾的地址。远程服务器使用 HTTPS，本机测试可以使用 `http://127.0.0.1:<端口>`。

已有测试令牌时，设置 `SLOWLIGHT_URL` 后，用 `$env:SLOWLIGHT_TOKEN = Read-Host -MaskInput '输入测试账号会话令牌'` 输入。需要获取令牌时，可以用下面的方式登录已启用密码登录的测试账号。示例假定服务部署在服务器根地址。

```powershell
$env:SLOWLIGHT_URL = 'https://slowlight.example.com'
$loginBody = @{
    username = Read-Host '测试账号用户名或邮箱'
    password = Read-Host -MaskInput '测试账号密码'
} | ConvertTo-Json -Compress
try {
    $login = Invoke-RestMethod "$env:SLOWLIGHT_URL/api/auth/login" `
        -Method Post -ContentType 'application/json; charset=utf-8' -Body $loginBody
    $env:SLOWLIGHT_TOKEN = $login.token
} finally {
    Remove-Variable loginBody, login -ErrorAction SilentlyContinue
}
```

安装后在同一个目录和同一个 PowerShell 会话中运行命令。用完后清除会话里的令牌。

```powershell
$cli = '.\node_modules\.bin\slowlight-cli.cmd'
& $cli today --json
& $cli inbox add '整理课程素材' --json
& $cli review today --json

Remove-Item Env:SLOWLIGHT_TOKEN
```

`today` 沿用服务端的账户时区，包含今日任务、无日期任务和逾期未完成任务。默认输出适合人阅读的文本，`--json` 输出结果 JSON。失败时会向标准错误说明原因，并返回非零退出码。收集箱写入出现「结果未确认」时，请先查看收集箱再决定是否重试。

## 源码入口

`src/index.ts` 定义命令、参数和终端输出。`src/api.ts` 负责请求 Slowlight Server。`test/cli.test.mjs` 验证命令、JSON 输出、认证失败和写入中断。`npm run build` 将 TypeScript 编译到 `dist/`，`npm pack` 会自动重新构建并包含本指南。
