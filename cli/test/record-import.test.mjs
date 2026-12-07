import assert from 'node:assert/strict';
import { test } from 'node:test';
import { recordImportInput, confirmImportReceipt } from '../dist/record_contracts.js';

test('record import checks all receipt indices, counts and external identities',()=>{
  const item={kind:'summary',external_id:'x',type_id:1,title:'title',period_start:'2026-01-01',period_end:'2026-01-01',content_markdown:'text'};
  const input=recordImportInput.parse({items:[item,{...item,external_id:'y'}]});
  assert.equal(recordImportInput.safeParse({items:[{...item,source_id:2}]}).success,false);
  assert.equal(recordImportInput.safeParse({items:Array(101).fill(item)}).success,false);
  const receipt={items:[
    {index:0,status:'created',kind:'summary',id:1,source_id:5,external_id:'x',source_revision:1,local_revision:1},
    {index:1,status:'failed',code:'record_conflict',http_status:409,external_id:'y'},
  ],succeeded:1,failed:1,unknown:0,not_attempted:0};
  assert.equal(confirmImportReceipt(receipt,5,input).failed,1);
  assert.throws(()=>confirmImportReceipt(receipt,6,input));
  assert.throws(()=>confirmImportReceipt({...receipt,succeeded:2},5,input));
  assert.throws(()=>confirmImportReceipt({...receipt,items:[receipt.items[0]]},5,input));
});

test('mixed action imports retain identity and do not require a fictitious local revision',()=>{
  const task={kind:'task',external_id:'t',body:{title:'task',list_id:1}};
  const habit={kind:'habit',external_id:'h',body:{name:'habit',record_type:'check',record_unit:'次',schedule_rule:{version:1}}};
  const summary={kind:'summary',external_id:'s',type_id:1,title:'s',period_start:'2026-01-01',period_end:'2026-01-01',content_markdown:'s'};
  const input=recordImportInput.parse({items:[task,habit,summary]});
  const receipt={items:[
    {index:0,status:'created',kind:'task',id:1,source_id:5,external_id:'t',source_revision:1},
    {index:1,status:'unchanged',kind:'habit',id:2,source_id:5,external_id:'h',source_revision:1},
    {index:2,status:'created',kind:'summary',id:3,source_id:5,external_id:'s',source_revision:1,local_revision:1},
  ],succeeded:3,failed:0,unknown:0,not_attempted:0};
  assert.equal(confirmImportReceipt(receipt,5,input).succeeded,3);
  assert.throws(()=>confirmImportReceipt({...receipt,items:[{...receipt.items[0],kind:'habit'},...receipt.items.slice(1)]},5,input));
  assert.throws(()=>confirmImportReceipt({...receipt,items:[...receipt.items.slice(0,2),{...receipt.items[2],local_revision:undefined}]},5,input));
  for(const body of [{...task.body,is_completed:true},{...task.body,source_id:2},{...task.body,due_time:'09:00'}])
    assert.equal(recordImportInput.safeParse({items:[{...task,body}]}).success,false);
  assert.equal(recordImportInput.safeParse({items:[{...habit,body:{...habit.body,logs:[]}}]}).success,false);
});
