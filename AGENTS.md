# AI 开发协作说明

本文件是 Slowlight 公开仓库中的 Agent 开发协作规则。

- 默认使用中文沟通；代码、协议名、库名和字段名保留原文。
- 先理解现有代码、测试、配置、公开文档和生成工件，再判断问题是局部 / 页面 / 流程级，采用解决根因所需的**最小充分范围**修改；不得机械把页面级问题压成单点补丁。
- 不凭历史记忆编造业务规则、外部依赖、运行环境或已完成能力。
- 涉及分支、HEAD、PR、CI、Release 等易变事实时，必须实时核验。
- 内部工作状态、私人知识库和本机环境信息不得作为公开仓库事实源。

## 研发与产品知识入口

- 通用研发方法复用 agent-swe-skills 的 execute-project-task，按任务风险裁剪。
- 涉及产品决策、内部设计、跨模块约束或续作且有访问权限时，从 product-internal/products.yaml 定位 slowlight/，读取其 AGENTS.md、agent-swe/knowledge/00_知识索引.md 及相关有效知识；续作读取唯一 agent-swe/work-state.yaml。UI 任务按内部 DESIGN.md 定位主原型与专题。无法访问时明确未核实范围，不将当前代码冒充批准设计。
- 本仓库 ROADMAP.md 为公开产品方向唯一权威。工作项及合并状态实时查 GitHub/Git，内部状态只作续作定位。
- 合并前核对最新目标分支及相关功能，保持既有修复。仅剩用户验收且获明确授权的开发项可关闭；已知缺陷、数据安全风险和发布安全门禁不因关闭或合并消失。

## 精确工程事实

同一精确工程事实只保留一个主要权威来源：

- HTTP 路由/Method：`server/cmd/main.go`；
- Go Model：`server/internal/model/`；
- SQLite Schema：`client/lib/db/local_db.dart`；
- 客户端版本和 Flutter 依赖：`client/pubspec.yaml`；
- Go 依赖：`server/go.mod`；
- 服务端环境变量：代码中的实际 `os.Getenv(...)`；
- 自动生成工程事实：`docs/_generated/`；
- 产品公开方向：`ROADMAP.md`。

修改上述事实后按需运行：

```bash
python scripts/docs/generate.py
python scripts/docs/check.py
```

Python 用于文档生成与 CI 检查，不是普通本地提交的强制依赖。

## Backend Guidelines

- 服务端入口：`server/cmd/main.go`。
- 领域模型：`server/internal/model/`。
- HTTP Handler：`server/internal/handler/`。
- 外部集成：`server/internal/integration/`。
- CalDAV：`server/internal/caldav/`。
- 数据库初始化：`server/internal/config/database.go`。
- 当前 Handler 直接使用 GORM；无关任务不要为了形式擅自引入新分层。
- 修改 API 时同时检查客户端调用兼容性。
- 修改 Task / Habit / Session 时检查统一 `behavior_events` 写入行为。
- 同步相关修改重点检查本地/服务端 ID 映射、`sync_queue`、删除、重试、冲突策略和多设备边界。

常用验证：

```bash
cd server
go test ./...
go build -o slowlight ./cmd
```

## Flutter Client Guidelines

- 入口：`client/lib/main.dart`。
- 页面：`client/lib/screens/`。
- 通用组件：`client/lib/widgets/`、`client/lib/ui/widgets/`。
- 服务：`client/lib/services/`。
- 客户端模型：`client/lib/models/`。
- Repository：`client/lib/repositories/`。
- 本地数据库：`client/lib/db/local_db.dart`。

UI 规则：

- **UI 前置施工预检**：使用共享 `ui-design` Skill，首次修改任何正式 UI 前选择内部 DESIGN.md 登记的页面范式、核对权威原型与复用入口、生成临时 JSON 契约；本地 checkout 运行 `python scripts/design/check.py --preflight <contract.json>`，无本地 checkout 且通过 GitHub 连接器直接施工时执行共享 `preflight_github.js` 的远程预检及写前 ref/scope 复查。缺资料、引用过期、检查失败或设计未确认不得写入 UI；范围变化重新核对。局部修复只填必要范围，契约保存在临时位置（不提交私有内容），不新增平行规范。详见本仓 DESIGN.md。
- 涉及 UI 时先读根目录 `DESIGN.md`；有内部设计库时再读 `product-internal/slowlight/DESIGN.md` 并定位本次页面对应专题。`DESIGN.md` 是显式读取入口，不假定由 Codex 自动载入。
- 用户可见变更收口前运行 `python scripts/design/check.py`（复用现有 Fx/Token/几何契约）；无关后端或纯文案改动不机械运行 UI 测试。契约通过与整页视觉/设备验收必须分开记录。
- 修改已机器化的 UI 设计值时，先核对权威条款并记录旧值和新值。改公共组件或 Token 时，沿调用链确认受影响的业务入口，从实际入口验证最终渲染与交互，并在验收模板记录通过条件、证据和待验项。Android 底部 Sheet 数值试点见 `DESIGN.md`。

- 页面优先使用 `client/lib/ui/fx.dart` 暴露的 Fx 组件；Screen / Feature Widget 不应绕过已有 Fx 视觉能力直接建立另一套 Material / shadcn_ui 实现。
- `shadcn_ui` 是主要视觉底座；Fx 负责统一接口、状态、响应式与必要的平台适配，不因迁移重新设计既有高保真。
- Fx 内部优先使用 shadcn_ui；Material 视觉控件仅允许作为有明确能力原因的平台适配例外，并保持 Slowlight 已确认视觉。
- spacing、radius、font size 优先使用统一 Theme / Design Token，避免硬编码颜色和一次性 magic number。
- 应用壳层断点使用 600 / 1024；组件内部根据真实可用宽度决定折叠，不自行扩散私有全局断点。
- 页面几何遵守权威 UI/UX §5.5：同一轴向原则上只允许一个主要 `maxWidth`；不要在外层限宽后再对正文/卡片无依据二次限宽。页面稳定几何优先使用已有语义 Token/Feature 常量。
- 标题遵守 §8.3.1：同一级导航只允许一个主要“当前页面标题所有者”。桌面常驻 Sidebar/Tab 已明确当前分类时，正文不再重复同级标题/说明/分隔线；移动端无常驻导航时由二级页头承担。
- Windows 留白遵守 §8.3.2：普通区块间距优先 12–16px，页面级分组一般不超过 24px；禁止重复 Header、Divider、嵌套 Padding 叠出无意义大空白。
- 用户状态文案遵守 §10.2：`0/无记录`、`未知`、`未配置`、`未绑定`、`上次数据`、`待同步`、`部分成功`、`结果未确认`不得互相冒充。
- 第三方品牌遵守 §11.2：功能图标与品牌资产分开；第三方包成员必须核对当前版本真实导出 API，品牌标记不得冒充绑定/连接状态。
- 同时支持亮色 / 暗色主题。
- Android 主要可点击热区以 44px 为最低基线；Windows 保持高密度可见尺寸，不能为了移动端触控目标把桌面控件和布局整体撑大。
- 不在生产代码保留临时 `debugPrint`。
- 不重新设计已经确定的 Slowlight Logo。页面设计范围统一按下方“整页设计优先级”和权威 UI/UX 规范判断，不再保留单独的高保真绝对限制。

### 整页设计优先级

用户可见问题先判断根因层级：

- **局部问题**：Token、单一文案、一个按钮状态、明确实现漂移等，按最小充分范围修复。
- **页面级问题**：用户明确说「重新设计」「一步到位」「很丑」「体现不了水准」「从新用户视角全面检查」，或问题涉及信息架构、视觉层级、密度/留白、多个相邻区块、跨页动线时，默认按**整页或完整流程**设计。
- 页面级设计施工前一次性确定：用户目标、首屏理解、信息架构、视觉构图、主次/危险操作、加载/空/错误/部分成功/未知结果、接口事实、Windows/Android 差异、长文本/大字号/窄屏/亮暗主题。
- 施工后重新从整页视角复查，不得只检查“用户刚点名的问题是否改掉”。目标是减少用户继续逐项发现基础 UI/UX 缺陷。
- “复用 Fx / Token”“不建立第二套设计系统”“保持已确认产品方向”仍然有效，但**这些是边界，不是拒绝整页设计的理由**。整页重做应优先重组现有能力，不默认新造组件或改变已确认产品方向。

### 用户可见变更交付门禁

任何新增或修改用户可见功能（含按钮、设置、弹层、反馈、布局微调），先查 **现有代码与真实调用路径**，再核对内部权威高保真和 `product-internal/slowlight/agent-swe/knowledge/04_系统设计/UIUX设计规范.md` 的 §5.5、§8.3、§10、§11、§13、§15，不得只按当前截图或个人直觉补样式。

- **开发前**：写明入口/信息层级、主次/危险操作、成功去向和返回/取消；同时检查页面几何、标题所有权、密度/留白和状态语言。按业务判断 Loading、Empty、Error、离线、权限、重试、回滚、重复点击、异步过期是否适用。纯静态修改不机械造全部状态，但要检查长文字、窄屏和大字号是否破版。
- **施工时**：复用已有 Fx/Token/Feature 和正式服务/数据状态；UI 复用不等于交互已经设计。不能将失败渲染为空数据、请求中冒充成功、保存失败显示生效；不做伪状态按钮和失效重试。保持 Windows 高密度与 Android 44px 触控策略的差别。
- **PR / Issue 收口**：写清设计依据、问题层级与最小充分修改范围、交互状态与恢复、Windows/Android 目标范围、实际测试/视觉证据和未验证风险。适用的关键状态缺失不得标记“功能完整交付”；可按用户授权仅做代码阶段合并，但必须如实留下实机体验待验。**PR 发起后按项目约定自行合并，不以远端 CI 作为等待门槛。合并前必须先做快速自检：对本次改动涉及的 Token、枚举、构造参数、导入、方法签名、测试依赖和新增标识符逐项核对仓库真实定义；第三方包成员必须按项目当前声明/锁定版本的实际导出 API 或源码核对，不能用“概念上有这个图标/能力”代替成员存在性验证；并检查改动文件的语法结构与引用链。** CI 作为事后兜底；若后续发现失败，继续自行修复。不得把用户本地编译当作第一道校验。
- **边界**：已确认产品方向和明确决策在未被重新打开时继续生效，但不限制被用户当前明确否定的页面质量。用户未重开设计时不擅自改方向；用户明确要求重设计或权威资料冲突时，先在 `product-internal` 更新完整页面方案，再实施。公开仓库不复制第二份高保真。

验证：

```bash
cd client
flutter test
flutter build web
```

页面级 UI 改动按 §15 的证据矩阵检查 Windows 1280×720/800（必要时 1184px）、100%/125% DPI、Hover/Focus、亮暗主题，以及 Android 360dp、130%+ 字体、滚动/键盘/返回；涉及数据状态时至少覆盖正常/空/加载/错误，写入类再覆盖部分成功/未确认/待同步。CI 绿不等于视觉验收完成。

## 服务端日志硬性门禁

- 统一复用 `server/internal/diagnostics`；关键失败使用 ErrorAttrs，稳定 error.code、白名单 error.message、原因链、request_id/run_id、操作阶段及实际 outcome。禁止原始 err.Error()、SQL 参数、外部响应正文和凭据进入日志。
- 外部调用保留安全 HTTP/供应商错误码、耗时和可用关联 ID；分页记录数量与完成状态；后台任务必须记录实际失败、部分完成或未确认，禁止无声吞错。
- 涉及日志改动至少执行 `go test ./internal/diagnostics` 及受影响包测试；脱敏、未知错误、异常分支、关联 ID 均需验证。静态门禁不是运行时覆盖证明。

## 安全与数据完整性

修改或审查代码时优先关注：

- 用户数据完整性与 Local / Cloud 同步；
- 冲突处理、ID 映射、离线队列、tombstone；
- 日期、时区、重复任务；
- 提醒、通知、CalDAV、飞书与 Webhook；
- BehaviorEvent 是否遗漏或错误回滚；
- API 与客户端兼容性；
- 敏感信息不得进入源码、日志、Issue、PR 或构建产物。

安全规则见 [`SECURITY.md`](SECURITY.md)，贡献规则见 [`CONTRIBUTING.md`](CONTRIBUTING.md)。

## 完成前

至少运行与改动直接相关的测试/构建。修改生成工程事实相关代码时，再运行：

```bash
python scripts/docs/check.py
```

结束时明确说明修改内容、验证结果和仍未验证的风险项。不得把“代码存在”描述成“真实环境已经验证通过”。
