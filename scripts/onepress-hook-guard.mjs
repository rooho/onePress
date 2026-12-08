#!/usr/bin/env node
// onePress 四载体统一硬护栏（Cursor / Trae / Qoder / OpenCode）。
// 零依赖，Node >= 22.12。命中五条硬红线时以退出码 2 阻断；放行退出 0。
import { readFileSync, readdirSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

/** 四载体 Hook 配置文件与必需键（相对仓库根）。 */
export const CARRIER_HOOK_CONFIGS = [
  {
    name: 'cursor',
    file: '.cursor/hooks.json',
    json: true,
    keys: [
      ['hooks', 'beforeShellExecution'],
      ['hooks', 'beforeMCPExecution'],
      ['hooks', 'afterFileEdit'],
      ['hooks', 'stop'],
    ],
  },
  {
    name: 'trae',
    file: '.trae/hooks.json',
    json: true,
    keys: [['hooks', 'PreToolUse'], ['hooks', 'PostToolUse'], ['hooks', 'Stop']],
  },
  {
    name: 'qoder',
    file: '.qoder/settings.json',
    json: true,
    keys: [['hooks', 'PreToolUse'], ['hooks', 'PostToolUse'], ['hooks', 'Stop']],
  },
  {
    name: 'opencode',
    file: '.opencode/plugin/onepress-guard.ts',
    json: false,
    needles: ['onepress-hook-guard.mjs', 'tool.execute.before', 'tool.execute.after', 'session.idle'],
  },
];

const TEST_INVOKE = /\b(?:onepress-otest(?:\.mjs)?|playwright\s+test)\b/i;
const PRODUCTION_HINT =
  /(?:^|\s)(?:--env[= ]production|--target[= ]production|--environment[= ]production|OTEST_ENV=production|NODE_ENV=production)(?:\s|$)/i;
const READONLY_FLAG = /(?:^|\s)--readonly(?:\s|=|$)/i;
const BASE_URL = /(?:--base-url[= ]|OTEST_BASE_URL=)["']?(https?:\/\/[^\s"']+)/i;
const LOCAL_HOST = /^(?:localhost|127(?:\.\d{1,3}){3}|\[::1\]|0\.0\.0\.0)$/i;

const DEVTOOLS_MCP = /\bchrome-devtools-mcp(?:@([^\s"']+))?/i;
const PLAYWRIGHT_MCP = /(?:@playwright\/mcp|playwright-mcp)\b/i;
const DEVTOOLS_FLAGS = [
  ['--isolated', /(?:^|\s)--isolated(?:\s|=|$)/],
  ['--slim', /(?:^|\s)--slim(?:\s|=|$)/],
  ['--javascriptEvaluation false', /--javascriptEvaluation(?:=|\s+)false\b/],
  ['--no-usage-statistics', /--no-usage-statistics\b/],
  ['--no-performance-crux', /--no-performance-crux\b/],
];

const GIT_STAGE = /\bgit\s+(?:add|commit|update-index|stash\s+push)\b/i;
const AUTH_PATH = /(?:^|[\s"'=:])\.auth(?:[/\s"']|$)|otest-runs[/\\]\.auth/i;
const MERGE_MAIN =
  /\bgh\s+pr\s+merge\b|\bgit\s+push\b[^\n]*\b(?:origin\s+)?(?:main|master)\b|\bgit\s+merge\b[^\n]*--into\s+(?:main|master)\b|\bgit\s+checkout\s+(?:main|master)\s*&&\s*git\s+merge\b/i;

function flagValue(argv, name) {
  const index = argv.indexOf(name);
  return index >= 0 ? argv[index + 1] : undefined;
}

function isLocalUrl(url) {
  try {
    return LOCAL_HOST.test(new URL(url).hostname);
  } catch {
    return false;
  }
}

function versionAtLeast(version, floor) {
  const parse = value => String(value).split('-')[0].split('.').map(part => Number.parseInt(part, 10));
  const left = parse(version);
  const right = parse(floor);
  if (left.some(Number.isNaN) || right.some(Number.isNaN)) return false;
  for (let i = 0; i < Math.max(left.length, right.length); i += 1) {
    const a = left[i] ?? 0;
    const b = right[i] ?? 0;
    if (a !== b) return a > b;
  }
  return false;
}

function hasFlag(command, pattern) {
  return pattern.test(command);
}

function activeChangesPresent(root) {
  try {
    return readdirSync(join(root, 'openspec', 'changes'), { withFileTypes: true }).some(
      entry => entry.isDirectory() && entry.name !== 'archive' && !entry.name.startsWith('.'),
    );
  } catch {
    return false;
  }
}

function productionRun(command) {
  if (!TEST_INVOKE.test(command) || READONLY_FLAG.test(command)) return null;
  const url = command.match(BASE_URL)?.[1];
  const remoteUrl = url && !isLocalUrl(url);
  if (!PRODUCTION_HINT.test(command) && !remoteUrl) return null;
  const target = url || 'production';
  return `production test run without --readonly: ${target}`;
}

function unsafeMcp(command, tool) {
  const devtools = command.match(DEVTOOLS_MCP);
  if (devtools) {
    const version = devtools[1];
    if (!version || !versionAtLeast(version, '1.14.2')) {
      return `chrome-devtools-mcp version ${version || '(unpinned)'} is not security-fixed (> 1.14.1)`;
    }
    const missing = DEVTOOLS_FLAGS.filter(([, pattern]) => !hasFlag(command, pattern)).map(([name]) => name);
    if (missing.length) return `chrome-devtools-mcp missing hardened flags: ${missing.join(', ')}`;
    return null;
  }
  if (PLAYWRIGHT_MCP.test(command) && !hasFlag(command, /(?:^|\s)--isolated(?:\s|=|$)/)) {
    return 'playwright MCP started without --isolated';
  }
  if (/^mcp__chrome-devtools/i.test(tool) || /^mcp__.*devtools/i.test(tool)) {
    return 'chrome-devtools MCP tool call cannot be verified as hardened';
  }
  return null;
}

function stagedCredentials(command) {
  if (!GIT_STAGE.test(command) || !AUTH_PATH.test(command)) return null;
  return 'credential directory .onepress/otest-runs/.auth/ must not be staged';
}

function weakenedTests(command, patch, env) {
  if (env.ONEPRESS_APPROVED_ASSERTION_WEAKENING === '1') return null;
  if (/\btest\.(?:skip|fixme)\s*\(/.test(command) || /^\+.*\btest\.(?:skip|fixme)\s*\(/m.test(patch)) {
    return 'test.skip/test.fixme added without an approval marker';
  }
  const removed = (patch.match(/^-.*\bexpect\s*\(/gm) || []).length;
  const added = (patch.match(/^\+.*\bexpect\s*\(/gm) || []).length;
  if (removed > added) return `expect() assertions decreased (${removed} removed > ${added} added)`;
  return null;
}

function unarchivedMerge(command, env, root) {
  if (env.ONEPRESS_ARCHIVE_VERIFIED === '1') return null;
  if (!MERGE_MAIN.test(command)) return null;
  if (!activeChangesPresent(root)) return null;
  return 'mainline merge with unarchived active changes and no verify marker';
}

/** 规则表驱动：新增红线只需追加一行。 */
export const RULES = [
  { id: 'R1-readonly', match: ({ command }) => productionRun(command) },
  { id: 'R2-unsafe-mcp', match: ({ command, tool }) => unsafeMcp(command, tool) },
  { id: 'R3-credentials', match: ({ command }) => stagedCredentials(command) },
  { id: 'R4-assertions', match: ({ command, patch, env }) => weakenedTests(command, patch, env) },
  { id: 'R5-unarchived-merge', match: ({ command, env, root }) => unarchivedMerge(command, env, root) },
];

/** 把 Cursor/Trae/Qoder/OpenCode 的事件统一成同一上下文。 */
export function normalizeEvent(raw = {}) {
  const input = raw.tool_input || raw.args || raw.input || {};
  return {
    tool: String(raw.tool_name || raw.tool || raw.name || ''),
    command: String(input.command || raw.command || raw.shell_command || ''),
    patch: String(input.patch || input.diff || raw.patch || ''),
    env: process.env,
    stopHookActive: raw.stop_hook_active === true,
  };
}

export function evaluate(event, options = {}) {
  const context = {
    tool: event.tool || '',
    command: event.command || '',
    patch: event.patch || '',
    env: event.env || process.env,
    root: options.root || process.cwd(),
  };
  for (const rule of RULES) {
    const reason = rule.match(context);
    if (reason) return { block: true, rule: rule.id, reason };
  }
  return { block: false };
}

export function checkCarrierConfigs(root) {
  const errors = [];
  for (const carrier of CARRIER_HOOK_CONFIGS) {
    const path = join(root, carrier.file);
    let text;
    try {
      text = readFileSync(path, 'utf8');
    } catch {
      errors.push(`${carrier.file}: missing`);
      continue;
    }
    if (!text.includes('onepress-hook-guard.mjs')) errors.push(`${carrier.file}: does not invoke onepress-hook-guard.mjs`);
    if (carrier.json) {
      let data;
      try {
        data = JSON.parse(text);
      } catch {
        errors.push(`${carrier.file}: invalid JSON`);
        continue;
      }
      for (const pathKeys of carrier.keys) {
        let cursor = data;
        for (const key of pathKeys) cursor = cursor && typeof cursor === 'object' ? cursor[key] : undefined;
        if (cursor === undefined) errors.push(`${carrier.file}: missing ${pathKeys.join('.')}`);
      }
    }
    for (const needle of carrier.needles || []) {
      if (!text.includes(needle)) errors.push(`${carrier.file}: missing ${needle}`);
    }
  }
  return { ok: errors.length === 0, errors };
}

function main(argv) {
  const root = resolve(flagValue(argv, '--root') || process.cwd());

  if (argv.includes('--self-check')) {
    const result = checkCarrierConfigs(root);
    if (!result.ok) {
      for (const error of result.errors) console.error(error);
      process.exit(1);
    }
    console.log('hook-guard: four carrier configs OK');
    process.exit(0);
  }

  let raw;
  if (argv.includes('--command')) {
    raw = {
      tool_name: flagValue(argv, '--tool') || 'Bash',
      tool_input: { command: flagValue(argv, '--command') || '', patch: flagValue(argv, '--patch') || '' },
    };
  } else if (argv.includes('--event')) {
    raw = JSON.parse(flagValue(argv, '--event') || '{}');
  } else {
    const input = readFileSync(0, 'utf8').trim();
    raw = input ? JSON.parse(input) : {};
  }

  const event = normalizeEvent(raw);
  if (event.stopHookActive) process.exit(0);
  const verdict = evaluate(event, { root });
  if (verdict.block) {
    console.error(`[onepress-hook-guard] ${verdict.rule}: ${verdict.reason}`);
    process.exit(2);
  }
  process.exit(0);
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  main(process.argv.slice(2));
}
