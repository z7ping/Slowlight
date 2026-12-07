import * as z from 'zod/v4';

const id = z.int().positive();
const rev = z.int().nonnegative();
const text = z.string();
const day = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const exactKey = z.string().min(1).refine(
  s => Buffer.byteLength(s) <= 200 && !s.includes('\0') &&
    s === s.replace(/^[\u0009-\u000d\u0020\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]+|[\u0009-\u000d\u0020\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]+$/g, ''),
  '外部 ID 必须稳定、无首尾空白且不超过 200 字节',
);
const shared = {
  external_id: exactKey, type_id: id, title: text.min(1),
  expected_source_revision: rev.optional(), source_url: text.optional(),
  local_note: text.optional(), tag_ids: z.array(id).max(64).optional(),
  initial_links: z.array(z.strictObject({kind: z.enum(['task','habit','session']), id})).max(64).optional(),
};
export const sourceRecordInput = z.discriminatedUnion('kind', [
  z.strictObject({...shared, kind: z.literal('output'), occurred_date: day,
    occurred_at: z.iso.datetime({offset:true}).nullable().optional(), description:text.optional()}),
  z.strictObject({...shared, kind: z.literal('summary'), period_start:day, period_end:day,
    content_markdown:text.min(1)}),
]);
export const sourceRecordLookup = z.strictObject({external_id:exactKey});
export const recordListQuery = z.strictObject({
  start:day.optional(), end:day.optional(), q:text.optional(),
  type_id:id.optional(), source_id:id.optional(), tag_id:id.optional(),
  before_id:id.optional(), limit:z.int().min(1).max(100).optional(),
});
export const sourceRecordReceipt = z.object({
  status:z.enum(['created','updated','unchanged','found','deleted']),
  kind:z.enum(['output','summary']), id, source_id:id, external_id:exactKey,
  source_revision:id, local_revision:id, deleted:z.boolean(), updated_at:text,
  type_id:id.optional(), title:text.optional(), source_url:text.optional(),
  occurred_date:day.optional(), occurred_at:text.nullable().optional(),
  description:text.optional(), period_start:day.optional(), period_end:day.optional(),
  content_markdown:text.optional(),
}).refine(v => v.deleted ? v.status === 'deleted' : v.status !== 'deleted' && v.type_id !== undefined && v.title !== undefined);
const item = z.object({id,type_id:id,source_id:id.nullable(),title:text,local_revision:id,source_revision:rev,
  created_at:text,updated_at:text,tag_ids:z.array(id),occurred_date:day.optional(),
  occurred_at:text.optional(),period_start:day.optional(),period_end:day.optional(),recorded_at:text.optional()});
export const recordPageReceipt = z.object({items:z.array(item),next_before_id:id.nullable(),total:rev});
export const recordDetailReceipt = z.looseObject({
  id, kind:z.enum(['output','summary']),type_id:id,title:text,source_id:id.nullable(),
  external_id:text.nullable(),source_revision:rev,local_revision:id,deleted_at:text.nullable(),
  local_note:text,tag_ids:z.array(id),
  links:z.array(z.object({kind:z.enum(['task','habit','session']),id,available:z.boolean()})),
});
const actionShared = {external_id:exactKey, expected_source_revision:rev.optional()};
const clock = text.regex(/^([01][0-9]|2[0-3]):[0-5][0-9]$/);
const taskBody = z.strictObject({
  title:text.min(1), list_id:id, description:text.optional(), due_date:day.optional(),
  due_time:clock.optional(), priority:z.enum(['none','low','medium','high']).optional(),
}).refine(v=>v.due_time===undefined||v.due_date!==undefined);
const habitBody = z.strictObject({
  name:text.min(1), record_type:z.enum(['check','duration','count']), record_unit:text.min(1),
  schedule_rule:z.record(z.string(),z.unknown()), duration_min:z.int().min(0).max(1440).optional(),
  specific_time:clock.optional(), allow_multiple_per_day:z.boolean().optional(),
  goal_period:text.optional(), goal_metric:text.optional(), goal_value:rev.optional(),
});
export const actionImportInput = z.discriminatedUnion('kind',[
  z.strictObject({...actionShared,kind:z.literal('task'),body:taskBody}),
  z.strictObject({...actionShared,kind:z.literal('habit'),body:habitBody}),
]);
// Keep the existing single-write/MCP schemas limited to output and summary.
export const recordImportInput = z.strictObject({items:z.array(z.union([sourceRecordInput,actionImportInput])).min(1).max(100)});
const batchItem = z.object({
  index:rev,status:z.enum(['created','updated','unchanged','failed','unknown','not_attempted']),
  id:id.optional(),source_id:id.optional(),external_id:exactKey.optional(),
  kind:z.enum(['output','summary','task','habit']).optional(),
  source_revision:id.optional(),local_revision:id.optional(),
  code:text.optional(),http_status:z.int().min(400).max(599).optional(),
});
export const recordImportReceipt = z.object({
  items:z.array(batchItem), succeeded:rev,failed:rev,unknown:rev,not_attempted:rev,
});

export function confirmImportReceipt(body:unknown, sourceId:number, input:z.infer<typeof recordImportInput>) {
  const result=recordImportReceipt.parse(body);
  const counts={succeeded:0,failed:0,unknown:0,not_attempted:0};
  if(result.items.length!==input.items.length)throw new Error('批量回执缺项');
  for(const [i,item] of result.items.entries()){
    if(item.index!==i)throw new Error('批量回执索引不匹配');
    switch(item.status){
      case 'created':case 'updated':case 'unchanged':
        if(item.source_id!==sourceId || item.external_id!==input.items[i].external_id || item.kind!==input.items[i].kind ||
           item.id===undefined||item.source_revision===undefined||
           ((item.kind==='output'||item.kind==='summary')&&item.local_revision===undefined))
          throw new Error('批量回执身份不匹配');
        counts.succeeded++;break;
      case 'failed':case 'unknown':
        if(!item.code||item.http_status===undefined)throw new Error('批量回执缺少错误状态');
        if(item.external_id!==undefined&&item.external_id!==input.items[i].external_id)throw new Error('批量回执身份不匹配');
        counts[item.status]++;break;
      case 'not_attempted':counts.not_attempted++;break;
    }
  }
  for(const k of Object.keys(counts) as (keyof typeof counts)[]){
    if(counts[k]!==result[k])throw new Error('批量回执计数不一致');
  }
  return result;
}
