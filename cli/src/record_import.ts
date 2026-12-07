import { openSync, readSync, closeSync } from 'node:fs';
import { TextDecoder } from 'node:util';
import type { Command } from 'commander';
import { cliApi } from './cli_session.js';
import { recordImportInput, confirmImportReceipt } from './record_contracts.js';

const maxBytes = 4 * 1024 * 1024;
export function readRecordImport(file:string) {
  const fd=file==='-'?0:openSync(file,'r');
  try{
    const bytes=Buffer.alloc(maxBytes+1);
    let n=0;
    while(n<bytes.length){
      const got=readSync(fd,bytes,n,bytes.length-n,null);
      if(!got)break;
      n+=got;
    }
    if(n>maxBytes)throw new Error('导入文件不得超过 4 MiB。');
    return recordImportInput.parse(JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes.subarray(0,n))));
  }finally{if(fd!==0)closeSync(fd);}
}

export function registerRecordImportCommand(program:Command):void{
  const records=program.command('records').description('成果、总结、任务与习惯来源导入');
  records.command('import')
    .description('导入最多 100 条记录；不自动重试；返回逐项回执')
    .argument('<source-id>','绑定来源 ID')
    .argument('<file>','JSON 文件；- 表示标准输入')
    .option('--confirm','确认向指定来源写入')
    .option('--timeout <seconds>','超时秒数（1–600）','120')
    .action(async(rawId:string,file:string,options:{confirm?:boolean;timeout:string})=>{
      if(!options.confirm)throw new Error('须先核对来源、文件及外部身份，并明确 --confirm。');
      const sourceId=Number(rawId),seconds=Number(options.timeout);
      if(!/^[1-9][0-9]*$/.test(rawId)||!Number.isSafeInteger(sourceId))throw new Error('无效来源 ID。');
      if(!Number.isInteger(seconds)||seconds<1||seconds>600)throw new Error('无效超时设置。');
      let input:ReturnType<typeof readRecordImport>;
      try{input=readRecordImport(file);}catch{throw new Error('文件或导入契约无效：须为 UTF-8 JSON、1–100 项，最多 4 MiB。');}
      if(Buffer.byteLength(JSON.stringify(input))>maxBytes)throw new Error('序列化请求超过 4 MiB。');
      const action=input.items.some(item=>item.kind==='task'||item.kind==='habit');
      if(action&&!process.env.SLOWLIGHT_TOKEN?.trim().startsWith('sl_int_'))
        throw new Error('任务/习惯导入必须显式配置绑定来源的 SLOWLIGHT_TOKEN，不回退到账户会话。');
      const client=await cliApi(process.env);
      if(action&&!client.usesIntegrationToken)throw new Error('任务/习惯导入需要来源集成令牌。');
      const response=await client.callRoute('POST','/api/record-sources/'+sourceId+'/records/import',input,false,seconds*1000);
      let result:ReturnType<typeof confirmImportReceipt>;
      try{result=confirmImportReceipt(response.body,sourceId,input);}
      catch{throw new Error('导入回执未确认；先逐项按来源与外部 ID 核对，不要盲目重试。');}
      console.log(JSON.stringify(result));
      if(result.failed||result.unknown||result.not_attempted)process.exitCode=1;
    });
}
