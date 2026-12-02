#!/usr/bin/env node
import { Command, CommanderError, InvalidArgumentError } from 'commander';
import { SlowlightApi } from './api.js';

const program = new Command()
  .name('slowlight-cli')
  .description('从终端访问 Slowlight 云端数据')
  .exitOverride();

function output(data: unknown, json: boolean | undefined, text: () => string): void {
  console.log(json ? JSON.stringify(data) : text());
}

program.command('today')
  .description('查看今日、无日期及逾期未完成的任务')
  .option('--json', '输出 JSON')
  .action(async ({ json }: { json?: boolean }) => {
    const tasks = await new SlowlightApi(process.env).todayTasks();
    output(tasks, json, () => tasks.length
      ? tasks.map(task => `${task.is_completed ? '[x]' : '[ ]'} #${task.id} ${task.title}`).join('\n')
      : '暂无任务。');
  });

const inbox = program.command('inbox').description('收集箱');
inbox.command('add')
  .description('快速创建一条收集箱任务')
  .argument('<title>', '任务标题', (value: string) => {
    const title = value.trim();
    if (!title || [...title].length > 500) {
      throw new InvalidArgumentError('任务标题须为 1 至 500 个字符。');
    }
    return title;
  })
  .option('--json', '输出 JSON')
  .action(async (title: string, { json }: { json?: boolean }) => {
    const task = await new SlowlightApi(process.env).addToInbox(title);
    output(task, json, () => `已加入收集箱 #${task.id} ${task.title}`);
  });

const review = program.command('review').description('查看回顾');
review.command('today')
  .description('查看今日回顾')
  .option('--json', '输出 JSON')
  .action(async ({ json }: { json?: boolean }) => {
    const data = await new SlowlightApi(process.env).todayReview();
    output(data, json, () => {
      const { facts, patterns, questions } = data;
      return [
        `任务：新增 ${facts.task_created} 项，完成 ${facts.task_completed} 项`,
        `习惯：已打卡 ${facts.habit_checked}/${facts.habit_total} 项`,
        `专注：${facts.focus_minutes} 分钟`,
        `较昨天变化：完成任务 ${patterns.task_delta} 项，习惯打卡 ${patterns.habit_delta} 项，专注 ${patterns.focus_delta} 分钟`,
        ...(questions ?? []).map(question => `思考：${question.content}`),
      ].join('\n');
    });
  });

try {
  await program.parseAsync(process.argv);
} catch (error) {
  if (error instanceof CommanderError) {
    process.exitCode = error.exitCode;
  } else {
    console.error(error instanceof Error ? error.message : 'Slowlight 命令执行失败。');
    process.exitCode = 1;
  }
}
