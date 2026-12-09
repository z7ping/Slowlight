import * as z from 'zod/v4';
import { apiRoutes, recordRoutes, routeCommand, routePath, type ApiRoute } from './routes.js';

import { sourceRecordInput, sourceRecordLookup, sourceRecordReceipt, recordListQuery, recordPageReceipt, recordDetailReceipt } from './record_contracts.js';

const id = z.int().positive();
const count = z.int().nonnegative();
const text = z.string();
const nonempty = z.string().trim().min(1);
const flag = z.boolean();
const date = z.string().describe('日历日期 YYYY-MM-DD；时间戳使用 RFC3339');
const dimension = z.enum(['', 'body', 'cognition', 'output', 'relationship']);
const period = z.enum(['week', 'month', 'all']);
const jsonObject = z.record(z.string(), z.unknown());
const optional = (shape: Record<string, z.ZodType>): Record<string, z.ZodType> =>
  Object.fromEntries(Object.entries(shape).map(([key, schema]) => [key, schema.optional()]));
const partial = (shape: Record<string, z.ZodType>) => z.strictObject(optional(shape));
const taskFields = {
  title: nonempty, list_id: id, description: text, due_date: date.nullable(), due_time: text.nullable(),
  priority: text, sort_order: z.int(),
  repeat_type: text, repeat_interval: id, repeat_days: text, reminder_at: date.nullable(),
  reminder_advance_minutes: count, tag_ids: z.array(id), system_tag_id: id.nullable(), task_type: text,
  mood_before: count, mood_after: count, is_milestone: flag, related_quest_id: id.nullable(),
  obsidian_link: text, output_level: text,
};
const habitFields = {
  name: nonempty, icon: text, color: text, frequency: text,
  record_type: z.enum(['legacy', 'check', 'duration', 'count']), record_unit: text,
  record_time_label: text, schedule_rule: z.union([jsonObject, text]).describe('V3 频率规则；使用实际规则契约，不猜测起算日'),
  allow_multiple_per_day: flag, goal_period: text, goal_metric: text, goal_value: count,
  target_days: count, preferred_period: text, system_tag_id: id.nullable(), generate_task: flag,
  duration_min: count, specific_time: text, show_checkin_dialog: flag, reminder_at: z.union([jsonObject, text]),
};
const logFields = { note: text, duration_min: count, count_value: id, occurred_at: date, period: text };
const tagFields = { name: nonempty, color: text };
const systemTagFields = { name: nonempty, icon: text, color: text, dimension_key: dimension, sort_order: z.int() };
const listFields = { name: nonempty, icon: text, color: text };
const subtaskFields = { title: nonempty, is_completed: flag, sort_order: z.int() };
const revision = { session_id: id, expected_revision: count };
const undo = z.strictObject({ token: nonempty });
const bodySchemas: Record<string, z.ZodType> = {
  daily_knowledge_create: z.strictObject({source:nonempty.max(100),external_id:nonempty.max(200).describe('每篇知识独立且稳定的来源 ID，不可仅用日期；原请求重试保持不变'),publish_day:z.iso.date().describe('发布日期，同一天可推送多篇'),title:nonempty.max(200),category:nonempty.max(80),summary:nonempty.max(600),body:nonempty.max(32000),source_url:text.max(2048).optional(),minutes:z.int().min(1).max(30)}),
  record_sources_put_records: sourceRecordInput,
  lists_create: z.strictObject({ ...optional(listFields), name: nonempty, is_inbox: flag.optional() }),
  lists_update: partial(listFields),
  lists_post_undo: undo,
  tags_create: z.strictObject({ name: nonempty, color: text.optional() }),
  tags_update: partial(tagFields),
  tag_links_update: z.strictObject({ tag_ids: z.array(id).max(64).describe('替换全部标签关联；空数组清除') }),
  tasks_create: z.strictObject({ ...optional(taskFields), title: nonempty, list_id: id }),
  tasks_update: partial({ ...taskFields, expected_due_date: date }),
  tasks_patch_cancellation: z.strictObject({ is_cancelled: flag, expected_updated_at: z.iso.datetime({ offset: true }) }),
  tasks_patch_complete: z.strictObject({ is_completed: flag, expected_completed: flag, expected_completed_at: date.optional() }).describe('先读取任务当前状态，再提交目标及预期状态；完成撤销须含原完成时间'),
  tasks_post_subtasks: z.strictObject({ ...optional(subtaskFields), title: nonempty }),
  tasks_put_subtasks: partial(subtaskFields),
  sessions_post_start: z.strictObject({ session_type: z.enum(['work', 'break', 'long_break']), target_minutes: z.int().min(0).max(180).optional(), task_id: id.optional(), device: text.optional(), require_inactive: z.literal(true).default(true) }),
  sessions_post_end: z.strictObject({ ...revision, system_tag_id: id.optional(), naturally_completed: flag.optional() }),
  sessions_post_pause: z.strictObject(revision),
  sessions_post_resume: z.strictObject(revision),
  reminder_put_config: partial({
    work_minutes: id, micro_rest_seconds: id, long_rest_minutes: id, micro_rests_before_long: id,
    lock_screen_mode: text, notify_before_seconds: count, auto_loop: flag, auto_start_on_launch: flag,
    micro_rest_strict: flag, long_rest_strict: flag, allow_postpone_micro: flag, allow_postpone_long: flag,
  }),
  reminder_post_start_work: partial({ device: text }),
  habits_create: z.strictObject({ ...optional(habitFields), name: nonempty }),
  habits_update: partial(habitFields),
  habits_post_checkin: z.strictObject({ ...optional({ ...logFields, date, occurrence_key: nonempty, confirmed_off_schedule_date: date }), client_key: z.string().trim().min(16).max(64) }),
  habits_put_logs: partial(logFields),
  habits_put_occurrences: z.strictObject({ date, occurrence_key: nonempty, cancelled: flag, expected_revision: count }),
  system_tags_create: z.strictObject({ ...optional(systemTagFields), name: nonempty }),
  system_tags_update: partial(systemTagFields),
  system_tags_post_undo: undo,
  reflections_create: z.strictObject({
    content: nonempty, client_request_id: nonempty, entry_type: z.enum(['observation', 'reflection']),
    question_id: text.optional(), dimension_key: dimension.optional(), tag_ids: z.array(id).optional(),
    context: jsonObject.optional(),
  }),
  inbox_post_move: z.strictObject({ list_id: id }),
};
const restKey = z.string().regex(/^rest-[0-9a-f]{32}$/);
const restAccount = { account_id: id.optional() };
const restQuery = z.union([
  z.strictObject({ ...restAccount, client_key: restKey }),
  z.strictObject({ ...restAccount, from: z.iso.datetime({offset:true}), until: z.iso.datetime({offset:true}) }),
]);
const querySchemas: Record<string, z.ZodType> = {
  undo_receipt_list: z.strictObject({kind: z.enum(['list','system_tag','tag']), token:z.string().regex(/^[0-9a-fA-F]{32}$/)}),
  reminder_get_rest_facts: restQuery,
  record_types_list: z.strictObject({kind:z.enum(['output','summary'])}),
  outputs_list: recordListQuery, summaries_list: recordListQuery,
  record_sources_get_records: sourceRecordLookup,
  tasks_list: partial({ list_id: id, is_completed: flag, include_cancelled: flag }),
  lists_get_tasks: partial({ include_cancelled: flag }),
  tasks_get_search: z.strictObject({ q: nonempty, include_cancelled: flag.optional() }),
  lists_delete: partial({ delete_tasks: flag, undoable: flag, undo_token: nonempty, expected_tasks: count }),
  sessions_get_stats: partial({ period }),
  reminder_get_stats: partial({ period }),
  habits_list: partial({ search: text }),
  habits_get_search: z.strictObject({ search: nonempty }),
  habits_get_occurrences: partial({ date }),
  habits_get_logs: partial({ month: z.string().regex(/^\d{4}-\d{2}$/).describe('YYYY-MM') }),
  system_tags_delete: z.strictObject({ expected_tasks: count, expected_habits: count, expected_sessions: count, expected_reflections: count, undoable: flag.optional(), undo_token: nonempty.optional() }),
  review_get_today_timeline: partial({ period: text, offset: count, limit: z.int().min(1).max(40) }),
  review_get_tasks: partial({ days: id }),
  reflections_list: partial({ limit: z.int().min(1).max(100), offset: count, start_at: date, end_at: date, search: text, question_id: text, legacy_week_start: date, legacy_week_end: date, dimension_key: dimension }),
  analytics_get_output: partial({ period }),
  analytics_get_daily_trend: partial({ days: z.int().min(1).max(365) }),
};
// Response contracts preserve additional server fields while checking the
// fields needed for subsequent business actions. Go nil slices are valid null.
const listOf = (schema: z.ZodType) => z.array(schema).nullable();
const habitCancellation = z.looseObject({ date, occurrence_key: nonempty, cancelled: flag, revision: count });
const taskResult = z.looseObject({ id, title: text, is_completed: flag });
const namedResult = z.looseObject({ id, name: text });
const subtaskResult = z.looseObject({ id, task_id: id, title: text, is_completed: flag });
const habitLog = z.looseObject({ id, habit_id: id, date: text });
const reflection = z.looseObject({ id, entry_type: text, content: text, created_at: text });
const workSession = z.looseObject({ id, revision: count, session_type: text });
const reminderSession = z.looseObject({ id, started_at: text, work_ended_at: text.nullable(), rest_ended_at: text.nullable() });
const reminderConfig = z.looseObject({ work_minutes: count, micro_rest_seconds: count, long_rest_minutes: count, auto_loop: flag });
const message = z.looseObject({ message: text });
const messageUndo = z.looseObject({ message: text, undo_token: text });
const sessionStats = z.looseObject({ total_work_seconds: count, total_break_seconds: count, work_count: count, break_count: count });
const reminderStats = z.looseObject({ total_work_seconds: count, total_rest_seconds: count, session_count: count, skip_count: count });
const usage = z.looseObject({ tasks: count, habits: count, sessions: count, reflections: count });

const restFact = z.looseObject({id, account_id:id, client_key:restKey, device_id:z.string().regex(/^[0-9a-f]{64}$/), started_at:text, ended_at:text, duration_seconds:id});
const recordConfig = z.looseObject({id,name:text,revision:id,disabled_at:text.nullable()});
const responseSchemas: Record<string, z.ZodType> = {
  daily_knowledge_create: z.strictObject({id,source:nonempty,external_id:nonempty,status:z.enum(['created','unchanged'])}),
  undo_receipt_list: z.looseObject({confirmed:z.literal(true)}),
  tags_get_usage: usage.extend({outputs:count,summaries:count}),
  reminder_get_rest_facts: z.union([
    z.looseObject({version:z.literal(1),rest_fact:restFact}),
    z.looseObject({version:z.literal(1),account_id:id,from:text,until:text,complete:z.literal(true),rows:z.array(restFact)}),
  ]),
  record_types_list: listOf(recordConfig.extend({kind:z.enum(['output','summary']),icon:text,color:text,sort_order:z.int()})),
  record_sources_list: listOf(recordConfig),
  outputs_list: recordPageReceipt, summaries_list: recordPageReceipt,
  outputs_get: recordDetailReceipt, summaries_get: recordDetailReceipt,
  record_sources_get_records: sourceRecordReceipt, record_sources_put_records: sourceRecordReceipt,
  lists_list: listOf(namedResult), lists_get_stats: listOf(z.looseObject({ list_id: id, total: count, completed: count })),
  lists_get_tasks: listOf(taskResult), lists_create: namedResult, lists_update: namedResult, lists_delete: messageUndo, lists_post_undo: message,
  tags_list: listOf(namedResult), tags_get_stats: listOf(z.looseObject({ tag_id: id, task_num: count })),
  tags_get_tasks: listOf(taskResult), tags_create: namedResult, tags_update: namedResult, tags_delete: message,
  tag_links_get: z.looseObject({ tag_ids: listOf(id), tags: listOf(namedResult) }),
  tag_links_update: z.looseObject({ tag_ids: listOf(id), tags: listOf(namedResult) }),
  tasks_list: listOf(taskResult), tasks_get_search: listOf(taskResult), tasks_get: taskResult, tasks_get_completed: listOf(taskResult),
  tasks_create: taskResult, tasks_update: taskResult, tasks_delete: message, tasks_patch_cancellation: taskResult.extend({ is_cancelled: flag, updated_at: date }), tasks_patch_complete: taskResult, tasks_patch_postpone: taskResult,
  tasks_get_stats: z.looseObject({ total: count, completed: count, rate: z.number() }),
  tasks_get_subtasks: listOf(subtaskResult), tasks_get_subtasks_progress: z.looseObject({ task_id: id, total: count, completed: count }),
  tasks_post_subtasks: subtaskResult, tasks_put_subtasks: subtaskResult, tasks_patch_subtasks_toggle: subtaskResult, tasks_delete_subtasks: message,
  sessions_post_start: z.looseObject({ session: workSession }), sessions_post_end: z.looseObject({ session: workSession, completed_work_rounds: count }),
  sessions_post_pause: z.looseObject({ session: workSession }), sessions_post_resume: z.looseObject({ session: workSession }),
  sessions_get_active: z.union([z.looseObject({ active: z.literal(false), completed_work_rounds: count }), z.looseObject({ active: z.literal(true), session: workSession, completed_work_rounds: count })]),
  sessions_get_stats: sessionStats, sessions_get_today: sessionStats,
  reminder_get_config: reminderConfig, reminder_put_config: z.looseObject({ config: reminderConfig }),
  reminder_post_start_work: z.looseObject({ session: reminderSession }), reminder_post_start_rest: z.looseObject({ session: reminderSession }),
  reminder_post_end_rest: z.looseObject({ session: reminderSession }), reminder_post_skip_rest: z.looseObject({ session: reminderSession }),
  reminder_get_stats: reminderStats, reminder_get_today: reminderStats,
  habits_list: listOf(namedResult), habits_get_search: listOf(namedResult), habits_create: namedResult, habits_update: namedResult, habits_delete: message,
  habits_post_checkin: z.looseObject({ log: habitLog, streak_count: count }), habits_delete_checkin: message,
  habits_get_occurrences: z.looseObject({ slots: z.array(habitCancellation), cancellations: z.array(habitCancellation) }),
  habits_put_occurrences: habitCancellation,
  habits_get_logs: z.looseObject({ habit: namedResult, logs: listOf(habitLog) }), habits_put_logs: habitLog, habits_delete_logs: message,
  habits_get_streak: z.looseObject({ habit_id: id, streak_count: count }),
  system_tags_list: listOf(namedResult), system_tags_get_usage: z.looseObject({ counts: z.record(z.string(), usage) }),
  system_tags_create: namedResult, system_tags_update: namedResult, system_tags_delete: messageUndo, system_tags_post_undo: message,
  review_get_today_timeline: z.looseObject({ items: listOf(z.looseObject({ id: text, kind: text, title: text, occurred_at: text })), observation_count: count, has_more: flag }),
  review_get_tasks: z.looseObject({ summary: z.looseObject({ completed_count: count, created_count: count, total_days: count }), completed_tasks: listOf(z.looseObject({ id, title: text })), distribution: jsonObject }),
  reflections_list: z.looseObject({ items: listOf(reflection) }), reflections_create: reflection,
  analytics_get_output: z.looseObject({ total_count: count, milestones: count, this_week: count, this_month: count }),
  analytics_get_time_distribution: z.looseObject({ today_date: text, total_min: count, total_work_seconds: count }),
  analytics_get_weekly_review: z.looseObject({ week_start: text, week_end: text, habit_checked: count, task_completed: count, focus_minutes: count }),
  analytics_get_daily_trend: z.looseObject({ days: listOf(z.looseObject({ date: text, task_completed: count, habit_checked: count, focus_minutes: count })) }),
  analytics_get_dimension_summary: z.looseObject({ dimensions: listOf(z.looseObject({ key: dimension, name: text, value: count })) }),
  inbox_list: z.looseObject({ inbox: namedResult, tasks: listOf(taskResult) }), inbox_post_move: taskResult, inbox_get_count: z.looseObject({ count }),
};

const groups: Record<string, string> = {
  tasks: '任务与子任务', lists: '清单', tags: '标签', 'tag-links': '记录标签关联', sessions: '专注会话',
  reminder: '工作与休息提醒', habits: '习惯及打卡记录', 'system-tags': '观察标签', review: '回顾',
  reflections: '观察和反思', analytics: '统计分析', inbox: '收集箱',
};
const descriptions: Record<string, string> = {
  daily_knowledge_create: '向当前账号推送一条知识卡片，同一发布日期可推送多篇。每篇使用来源内独立稳定的 external_id（如原文 ID 或首次生成并保存的 UUID），不可仅用日期。相同身份及完整内容重放返回 unchanged；相同身份不同内容返回 409，先核对是否误用了其他篇目的 ID，不自动改 ID 或覆盖；不读取或修改用户收藏、已读与跳过。',
  undo_receipt_list: '按已知撤销凭据核对删除是否已提交；不消费凭据，不恢复记录。',
  tags_get_usage: '查询普通标签六类关联数量；不执行删除或撤销。',
  reminder_get_rest_facts: '按稳定 client_key 或最多33天的时间窗读取当前账号休息事实；不推断旧会话。',
  record_types_list: '读取成果与总结的类型及版本，不修改配置。',
  record_sources_list: '读取当前账号来源身份及状态，不返回凭据或允许写入配置。',
  outputs_list: '查询成果分页，正文需按 ID 读取；仅限明确授权。',
  summaries_list: '查询总结分页，正文需按 ID 读取；仅限明确授权。',
  outputs_get: '按成果 ID 读取完整记录及关联。',
  summaries_get: '按总结 ID 读取完整记录及关联。',
  record_sources_get_records: '按来源和稳定 external_id 核对原始记录或墓碑；不返回本地补充。',
  record_sources_put_records: '按用户明确授权向绑定来源提交一条记录；内容变更须先读取来源版本，未知结果先按 external_id 核对，不自动重试；本地补充只在首次创建时有效。',
  tasks_patch_cancellation: '取消任务或恢复待办；先读取任务更新时间。',
  tasks_patch_complete: '设置或撤销任务完成状态；先读取任务状态和完成时间，避免盲目切换。',
  tasks_patch_postpone: '将指定未完成任务按服务端规则顺延。',
  tasks_patch_subtasks_toggle: '切换指定子任务完成状态；非幂等，结果未知先读取子任务。',
  tag_links_update: '替换指定记录的全部标签关联，不是追加。',
  sessions_post_start: '开启专注或休息会话；已有活跃会话时拒绝覆盖。',
  sessions_post_end: '结束指定会话，须先读取活跃会话 ID 和 revision。',
  sessions_post_pause: '暂停指定会话，须先读取当前 revision。',
  sessions_post_resume: '恢复指定会话，须先读取当前 revision。',
  habits_put_occurrences: '按明确排期及已读取的版本取消或恢复这一次安排。',
  habits_post_checkin: '记录习惯打卡或补卡；先读取习惯规则，使用稳定 client_key，按记录类型填写时长或次数。',
  habits_delete_checkin: '撤销今日打卡；多条记录优先用 logs 的精确 ID 删除。',
  habits_delete_logs: '按习惯 ID 和日志 ID 精确撤销一条打卡。',
  lists_delete: '删除清单，可能影响关联任务；先核对影响范围，级联删除还需要 mcp:tasks:delete 和已核对的 expected_tasks；只有用户明确授权才传 delete_tasks=true。',
  lists_post_undo: '按撤销凭据恢复清单及关联任务；同时需要 mcp:tasks:write。',
  system_tags_delete: '删除非默认观察标签；必须先核对四类 usage 数量，并具有任务、习惯、专注、反思、标签关联写权限及普通标签删除权限。',
  system_tags_post_undo: '恢复观察标签及关联记录；须具备所有受影响资源写权限。',
  tasks_update: '修改任务属性；完成状态必须走 tasks_patch_complete，不能直接修改。',
  reflections_create: '保存用户明确提供的观察或反思；不得代写为用户亲历事实，client_request_id 用于安全核对。',
  reminder_put_config: '修改真实云端休息提醒配置；不等于控制本机 Flutter 窗口。',
};

export function mcpToolName(route: ApiRoute): string {
  if (route.path === '/api/tasks/today') return 'get_today_tasks';
  if (route.path === '/api/review/today') return 'get_today_review';
  if (route.path === '/api/inbox' && route.method === 'POST') return 'add_to_inbox';
  const { group, action } = routeCommand(route);
  return (group + '_' + action).replaceAll('-', '_');
}

export const mcpRoutes = apiRoutes.filter(route => route.mcpScope !== undefined && route.path !== '/api/record-sources/:id/records/import');
export const additionalMcpRoutes = mcpRoutes.filter(route => route.mcpScope?.startsWith('mcp:'));

// Batch import and all user-session mutations deliberately stay CLI-only.
export const recordMcpRoutes = recordRoutes.filter(route => route.mcpScope && !route.path.endsWith('/import'));

export function mcpRouteDefinition(route: ApiRoute) {
  const { group, action, params } = routeCommand(route);
  const name = mcpToolName(route);
  const readOnly = route.method === 'GET';
  const shape: Record<string, z.ZodType> = {};
  for (const param of params) {
    shape[param] = param === 'entity' ? z.enum(['task', 'habit', 'session', 'observation', 'reflection']) : id.describe(param + '：先查询真实记录 ID');
  }
  const body = bodySchemas[name];
  const query = querySchemas[name];
  const response = responseSchemas[name];
  if (!response) throw new Error('缺少 MCP 响应契约：' + name);
  if (body) shape.body = body;
  if (query) shape.query = ['tasks_get_search', 'habits_get_search', 'system_tags_delete', 'record_sources_get_records', 'undo_receipt_list', 'reminder_get_rest_facts', 'record_types_list'].includes(name) ? query : query.optional();
  if (!readOnly) shape.confirm = z.literal(true).describe('仅当用户明确要求本次写入；删除及不可逆操作必须先向用户确认目标和影响');
  return {
    name,
    description: (descriptions[name] ?? groups[group] + '：' + action + '。') +
      ' HTTP ' + route.method + ' ' + route.path + '；需要权限 ' + route.mcpScope + '。' +
      (readOnly ? '' : ' 写入结果未知时先查询核对，不自动重试。'),
    inputSchema: z.strictObject(shape),
    outputSchema: z.object({ status: z.int().min(200).max(299), body: response }),
    annotations: { readOnlyHint: readOnly, destructiveHint: !readOnly, idempotentHint: readOnly, openWorldHint: false },
  };
}

export function mcpRequest(route: ApiRoute, args: Record<string, unknown>): { path: string; body?: object } {
  const { params } = routeCommand(route);
  const path = routePath(route, params.map(param => String(args[param])));
  const search = new URLSearchParams();
  for (const [key, value] of Object.entries((args.query ?? {}) as Record<string, unknown>)) {
    if (value !== undefined) search.append(key, String(value));
  }
  const query = search.toString();
  return { path: path + (query ? '?' + query : ''), body: args.body as object | undefined };
}
