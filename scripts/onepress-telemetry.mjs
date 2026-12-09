#!/usr/bin/env node
// onepress-telemetry.mjs — onePress 本地遥测（零依赖 Node ESM 内核）
//
//   node scripts/onepress-telemetry.mjs <subcommand> [args]
//
// 子命令：
//   emit <event> [--status <s>] [--step <name>] [--change <name>] [--payload <json>]
//        [--duration-ms <n>] [--round <n>] [--token-in <text>] [--token-out <text>]
//        [--token-method heuristic_v2|harness_native] [--no-telemetry]
//   step <start|finish> <name> [--status <s>] [--change <name>]
//   report [--format md|json] [--since <date>]
//   show [--last <n>]
//   prune [--keep 12m]
//   status
//   export --format otlp-json --out <file>
//
// 默认零网络、仅本地 JSONL（~/.onepress/telemetry/YYYY-MM.jsonl）。
// 测试接缝：ONEPRESS_TELEMETRY_NOW 覆盖当前时间，ONEPRESS_SESSION_ID 透传会话标识，
// ONEPRESS_TELEMETRY_ROOT 隔离遥测与匿名状态。
// 退出码：0 成功；2 参数或子命令错误。

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const TELEMETRY_V = 1;
const LINE_LIMIT = 2048;
const MAX_BYTES = 5242880;
const DEFAULT_KEEP_MONTHS = 12;
// 可被外部输入撑大的字段：超限即丢弃，保证单行 2,048 B 是硬上限。
const SESSION_LIMIT = 128;
const STATUS_LIMIT = 40;
const STEP_LIMIT = 96;
const VERSION_LIMIT = 32;
// change 契约：^[a-z0-9][a-z0-9-]{0,95}$（kebab-case，最长 96 字符）。
const CHANGE_LIMIT = 96;
const SUBCOMMANDS = ['emit', 'step', 'report', 'show', 'prune', 'status', 'export'];
// 稳定事件目录：未知事件名必须拒绝，避免指标被脏名字污染。
const EVENT_CATALOG = [
  'install.start', 'install.finish', 'gate.finish', 'gate.result', 'evidence.finish',
  'verify.finish', 'review.round', 'churn.finish', 'tdd.finish', 'finalize.finish',
  'archive.finish', 'step.start', 'step.finish'
];
// 信封固定来源标记。
const SOURCE_JSON = ',"source":"live"';

// payload 白名单：只允许元数据类标量字段。
const PAYLOAD_KEYS = new Set(
  'gate change harness mode scope stage round passed failed skipped total ok rate'.split(' ')
);

// heuristic_v2 权重：ceil(ascii/4.0 + sym/2.2 + 1.35*non_ascii)，按 Unicode 码点分类。
const TOKEN_ASCII_DIV = 4.0;
const TOKEN_SYM_DIV = 2.2;
const TOKEN_NON_ASCII_WEIGHT = 1.35;

// 四级判定的单一常量源：真实 CI 平台变量与本地 AI 代理标识。
const CI_ENV_VARS = [
  'GITHUB_ACTIONS', 'GITLAB_CI', 'CIRCLECI', 'JENKINS_URL', 'BUILDKITE', 'TF_BUILD',
  'TEAMCITY_VERSION', 'APPVEYOR', 'TRAVIS', 'DRONE', 'BITBUCKET_BUILD_NUMBER',
  'CODEBUILD_BUILD_ID'
];
const AGENT_ENV_VARS = ['AI_AGENT', 'CLAUDECODE', 'CURSOR_AGENT', 'OPENCODE', 'TRAE_PROJECT_DIR', 'QODER_CONFIG_DIR'];

// 关闭原因字符串：供 status / 测试 / 文档共用。
const REASON_FLAG = 'flag';
const REASON_ENV = 'env';
const REASON_DNT = 'do-not-track';
const REASON_CI = 'ci';
const REASON_CONFIG = 'config';

const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(SCRIPT_DIR, '..');

function homeDir() {
  return process.env.HOME && process.env.HOME.length > 0 ? process.env.HOME : os.homedir();
}

let STORAGE_DIR = path.join(homeDir(), '.onepress');
let TELEMETRY_DIR = path.join(STORAGE_DIR, 'telemetry');
// 只读/测试场景可用 ONEPRESS_TELEMETRY_ROOT 同时隔离遥测与匿名状态。
const ROOT_OVERRIDE = process.env.ONEPRESS_TELEMETRY_ROOT || '';
if (ROOT_OVERRIDE !== '') {
  STORAGE_DIR = ROOT_OVERRIDE.endsWith('/') ? ROOT_OVERRIDE.slice(0, -1) : ROOT_OVERRIDE;
  if (STORAGE_DIR === '') STORAGE_DIR = '/';
  TELEMETRY_DIR = STORAGE_DIR;
}
const SPOOL_DIR = path.join(TELEMETRY_DIR, 'spool');

let ENVELOPE_MONTH = '';
let ENVELOPE_LINE = '';
let TELEMETRY_FLAG = 0;
let SURFACE = '';
let TOKEN_IN_JSON = 'null';
let TOKEN_OUT_JSON = 'null';
let TOKEN_METHOD_JSON = 'null';
let CURRENT_ROUND = '';
let CURRENT_CHANGE = '';
let FIT_PAYLOAD = '';
let FIT_TRUNCATED = 0;

// ---------- 输出与基础工具 ----------

function writeOut(text) {
  process.stdout.write(text);
}

function writeErr(text) {
  process.stderr.write(text);
}

function usage(sink = writeOut) {
  sink(
    'Usage:\n' +
      '  bash scripts/onepress-telemetry.sh emit <event> [--status <s>] [--step <name>]\n' +
      '       [--change <name>] [--payload <json>] [--duration-ms <n>] [--no-telemetry]\n' +
      '  bash scripts/onepress-telemetry.sh step <start|finish> <name> [--status <s>] [--change <name>]\n' +
      '  bash scripts/onepress-telemetry.sh report [--format md|json] [--since <date>]\n' +
      '  bash scripts/onepress-telemetry.sh show [--last <n>]\n' +
      '  bash scripts/onepress-telemetry.sh prune [--keep 12m]\n' +
      '  bash scripts/onepress-telemetry.sh status\n' +
      '  bash scripts/onepress-telemetry.sh export --format otlp-json --out <file>\n'
  );
  sink(`\nSubcommands: ${SUBCOMMANDS.join(' ')}\n`);
}

function byteLen(text) {
  return Buffer.byteLength(String(text), 'utf8');
}

// json_escape —— 剔除全部 C0 控制字符与 DEL，并转义反斜杠与双引号。
function jsonEscape(text) {
  const cleaned = String(text).replace(/[\x00-\x1F\x7F]/g, '');
  return cleaned.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
}

function asciiLower(text) {
  return String(text).replace(/[A-Z]/g, (c) => c.toLowerCase());
}

// env_value —— 读取环境变量并去掉 CRLF 注入的尾部 \r；未设置返回空串。
function envValue(name) {
  const raw = process.env[name];
  if (raw === undefined || raw === null) return '';
  return raw.replace(/\r/g, '').replace(/\n+$/, '');
}

function sha256Hex(text) {
  return crypto.createHash('sha256').update(text, 'utf8').digest('hex');
}

function normalizeTs(ts) {
  if (/^.{4}-.{2}-.{2}T.{2}:.{2}:.{2}[+-][0-9]{4}$/.test(ts)) {
    return `${ts.slice(0, -5)}${ts.slice(-5, -2)}:${ts.slice(-2)}`;
  }
  return ts;
}

// ts_month —— 从 ISO 时间取 YYYY-MM；无法识别时返回 null（调用方静默放弃）。
function tsMonth(ts) {
  if (/^[0-9]{4}-[0-9]{2}-[0-9]{2}T/.test(ts)) return ts.slice(0, 7);
  return null;
}

function nowTs() {
  const override = process.env.ONEPRESS_TELEMETRY_NOW || '';
  if (override !== '') return override.replace(/\n+$/, '');
  const d = new Date();
  const p2 = (n) => String(n).padStart(2, '0');
  const totalOffset = -d.getTimezoneOffset();
  const sign = totalOffset >= 0 ? '+' : '-';
  const abs = Math.abs(totalOffset);
  return (
    `${d.getFullYear()}-${p2(d.getMonth() + 1)}-${p2(d.getDate())}` +
    `T${p2(d.getHours())}:${p2(d.getMinutes())}:${p2(d.getSeconds())}` +
    `${sign}${p2(Math.floor(abs / 60))}${p2(abs % 60)}`
  );
}

function onepressVersion() {
  let version = '';
  try {
    if (fs.existsSync(path.join(ROOT, 'VERSION'))) {
      version = fs.readFileSync(path.join(ROOT, 'VERSION'), 'utf8').split('\n')[0].replace(/\r/g, '');
    }
  } catch {
    version = '';
  }
  return version || 'unknown';
}

// ---------- 匿名标识 ----------

function ensureInstallId() {
  const file = path.join(STORAGE_DIR, 'install_id');
  try {
    if (fs.statSync(file).size > 0) {
      return fs.readFileSync(file, 'utf8').replace(/[\r\n]/g, '');
    }
  } catch {
    // 文件缺失或不可读：继续尝试新建。
  }
  try {
    fs.mkdirSync(STORAGE_DIR, { recursive: true });
  } catch {
    return null;
  }
  const id = crypto.randomUUID();
  try {
    fs.writeFileSync(file, `${id}\n`);
  } catch {
    return null;
  }
  return id;
}

function ensureSalt() {
  const file = path.join(STORAGE_DIR, 'salt');
  try {
    if (fs.statSync(file).size > 0) {
      return fs.readFileSync(file, 'utf8').replace(/[\r\n]/g, '');
    }
  } catch {
    // 文件缺失或不可读：继续尝试新建。
  }
  try {
    fs.mkdirSync(STORAGE_DIR, { recursive: true });
  } catch {
    return null;
  }
  const salt = crypto.randomBytes(32).toString('hex');
  try {
    fs.writeFileSync(file, `${salt}\n`);
  } catch {
    return null;
  }
  return salt;
}

function projectId() {
  const salt = ensureSalt();
  if (!salt) return null;
  let cwd = process.cwd();
  try {
    cwd = fs.realpathSync(cwd);
  } catch {
    // 目录不可解析时退回逻辑路径。
  }
  return sha256Hex(`${salt}:${cwd}`).slice(0, 12);
}

// ---------- Token 估算 ----------

// estimate_tokens <text> —— heuristic_v2：按字节分类后加权，零外部依赖。
// ascii = [A-Za-z0-9]；sym = 其余 ASCII（含空白与符号）；non_ascii = 码点 > 127。
// 非 ASCII 码点用「非 ASCII 字节数 - UTF-8 续字节数」统计，避免按字节高估。
function estimateTokens(text) {
  const buf = Buffer.from(String(text), 'utf8');
  const total = buf.length;
  if (total === 0) return 0;
  let nonAsciiBytes = 0;
  let contBytes = 0;
  let asciiAlnum = 0;
  for (const b of buf) {
    if (b >= 0x80) nonAsciiBytes += 1;
    if (b >= 0x80 && b <= 0xbf) contBytes += 1;
    if ((b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a)) {
      asciiAlnum += 1;
    }
  }
  let nonAscii = nonAsciiBytes - contBytes;
  if (nonAscii < 0) nonAscii = 0;
  let asciiTotal = total - nonAsciiBytes;
  if (asciiTotal < 0) asciiTotal = 0;
  let sym = asciiTotal - asciiAlnum;
  if (sym < 0) sym = 0;
  const value = asciiAlnum / TOKEN_ASCII_DIV + sym / TOKEN_SYM_DIV + TOKEN_NON_ASCII_WEIGHT * nonAscii;
  const truncated = Math.trunc(value);
  return value > truncated ? truncated + 1 : truncated;
}

function resolveToken(raw, method) {
  if (!raw) return 'null';
  if (method === 'harness_native') {
    return /^[0-9]+$/.test(raw) ? raw : 'null';
  }
  return String(estimateTokens(raw));
}

// ---------- 关闭开关 ----------

// config_disabled —— 配置 telemetry.enabled=false 时返回 true。
// 只读 config.yaml 的 telemetry: 段，命中即隐私硬否决。
function configDisabled() {
  const file = path.join(STORAGE_DIR, 'config.yaml');
  let text;
  try {
    text = fs.readFileSync(file, 'utf8');
  } catch {
    return false;
  }
  let inTelemetry = false;
  for (const rawLine of text.replace(/\r/g, '').split('\n')) {
    const line = rawLine;
    if (/^telemetry:[ \t]*$/.test(line)) {
      inTelemetry = true;
      continue;
    }
    if (/^[^ \t#]/.test(line)) inTelemetry = false;
    if (inTelemetry && /^[ \t]+enabled:[ \t]*(false|0|off|no)[ \t]*(#.*)?$/.test(line)) {
      return true;
    }
  }
  return false;
}

// ci_detected —— 12 个真实 CI 平台变量任一非空即命中（裸 CI=true 不在其列）。
function ciDetected() {
  for (const name of CI_ENV_VARS) {
    if (envValue(name) !== '') return true;
  }
  return false;
}

// agent_detected —— 本地 AI 代理标识：任一非空且非关闭值即命中。
function agentDetected() {
  for (const name of AGENT_ENV_VARS) {
    const value = envValue(name);
    if (value === '') continue;
    const low = asciiLower(value);
    if (low === '0' || low === 'false' || low === 'off' || low === 'no') continue;
    return true;
  }
  return false;
}

function telemetrySurface() {
  return agentDetected() ? 'agent' : 'local';
}

// disabled_reason —— 四级判定，按优先级返回关闭来源，开启时返回空串。
// 1. 隐私硬否决：flag / ONEPRESS_TELEMETRY=0|off / DO_NOT_TRACK / config
// 2. 真实 CI 变量：仅 ONEPRESS_TELEMETRY_FORCE=1|true 可覆写
// 3. 本地代理 → surface=agent；4. 其余 → surface=local
function disabledReason() {
  if (TELEMETRY_FLAG === 1) return REASON_FLAG;
  let value = asciiLower(envValue('ONEPRESS_TELEMETRY'));
  if (value === '0' || value === 'off' || value === 'false') return REASON_ENV;
  value = asciiLower(envValue('DO_NOT_TRACK'));
  if (value === '1' || value === 'true' || value === 'yes' || value === 'on') return REASON_DNT;
  if (configDisabled()) return REASON_CONFIG;
  if (ciDetected()) {
    value = asciiLower(envValue('ONEPRESS_TELEMETRY_FORCE'));
    if (value !== '1' && value !== 'true') return REASON_CI;
  }
  return '';
}

// ---------- 分片与轮转 ----------

// shard_files —— 按时间升序列出分片（YYYY-MM.jsonl 为当月最新，YYYY-MM.NNN.jsonl 为历史封存）。
function shardFiles() {
  let names;
  try {
    names = fs.readdirSync(TELEMETRY_DIR);
  } catch {
    return [];
  }
  names = names.filter(
    (name) => /^[0-9]{4}-[0-9]{2}\.jsonl$/.test(name) || /^[0-9]{4}-[0-9]{2}\.[0-9]{3}\.jsonl$/.test(name)
  );
  names.sort();
  return names.map((name) => path.join(TELEMETRY_DIR, name));
}

// rotate_if_needed <YYYY-MM> —— 当月分片超 5 MB 时封存为下一个 NNN 序号，不动历史分片。
function rotateIfNeeded(month) {
  const base = path.join(TELEMETRY_DIR, `${month}.jsonl`);
  let size;
  try {
    size = fs.statSync(base).size;
  } catch {
    return;
  }
  if (size <= MAX_BYTES) return;
  let n = 1;
  let shard = '';
  for (;;) {
    shard = path.join(TELEMETRY_DIR, `${month}.${String(n).padStart(3, '0')}.jsonl`);
    if (!fs.existsSync(shard)) break;
    n += 1;
  }
  try {
    fs.renameSync(base, shard);
  } catch {
    // 轮转失败静默：继续向原分片追加。
  }
}

// month_index <YYYY-MM> —— 转为可比较的月份序号。
function monthIndex(month) {
  if (!/^[0-9]{4}-[0-9]{2}$/.test(month)) return null;
  const year = Number(month.slice(0, 4));
  let m = month.slice(5).replace(/^0/, '');
  if (m === '') m = '0';
  return year * 12 + Number(m) - 1;
}

// ---------- 信封 ----------

function trimPair(text) {
  return text.replace(/^[ \t\r\n]+/, '').replace(/[ \t\r\n]+$/, '');
}

function safeValue(value) {
  if (value === 'true' || value === 'false' || value === 'null') return true;
  if (/^-?[0-9]+(\.[0-9]+)?$/.test(value)) return true;
  if (!/^".*"$/.test(value)) return false;
  const inner = value.slice(1, -1);
  if (/(^|[^\\])"/.test(inner)) return false;
  if (/[\x00-\x1F\x7F]/.test(inner)) return false;
  if (/[\\/]/.test(inner)) return false;
  if (/^~/.test(inner)) return false;
  if (/^[A-Za-z]:/.test(inner)) return false;
  if (/\.\./.test(inner)) return false;
  const low = inner.toLowerCase();
  if (/^file:/.test(low)) return false;
  if (/%2f|%5c/.test(low)) return false;
  return true;
}

// filter_payload <json> —— 按白名单裁剪 payload：未知键、嵌套对象、含路径的值一律丢弃。
// 采用"先证明合法再放行"：键必须是完整带引号的标识符，值必须是数字/布尔/null 或完整字符串。
function filterPayload(input) {
  let depth = 0;
  let inString = false;
  let escaped = false;
  let pair = '';
  let out = '';

  function emitPair(rawPair) {
    const p = trimPair(rawPair);
    if (p === '' || p[0] !== '"') return;
    let key = '';
    let i = 1;
    for (; i < p.length; i += 1) {
      const c = p[i];
      if (c === '\\') return;
      if (c === '"') break;
      key += c;
      if (key.length > 32) return;
    }
    if (i >= p.length) return;
    const rest = trimPair(p.slice(i + 1));
    if (rest[0] !== ':') return;
    const value = trimPair(rest.slice(1));
    if (!PAYLOAD_KEYS.has(key)) return;
    if (value.length === 0 || value.length > 4096) return;
    if (!safeValue(value)) return;
    if (out !== '') out += ',';
    out += `"${key}":${value}`;
  }

  for (let i = 0; i < input.length; i += 1) {
    const c = input[i];
    if (c === '\n') continue;
    if (inString) {
      pair += c;
      if (escaped) escaped = false;
      else if (c === '\\') escaped = true;
      else if (c === '"') inString = false;
      continue;
    }
    if (c === '"') {
      inString = true;
      pair += c;
      continue;
    }
    if (c === '{') {
      depth += 1;
      if (depth > 1) pair += c;
      continue;
    }
    if (c === '[') {
      if (depth >= 1) pair += c;
      depth += 1;
      continue;
    }
    if (c === ']') {
      if (depth > 1) pair += c;
      depth -= 1;
      continue;
    }
    if (c === '}') {
      if (depth === 1) {
        emitPair(pair);
        pair = '';
      } else if (depth > 1) {
        pair += c;
      }
      depth -= 1;
      continue;
    }
    if (c === ',' && depth === 1) {
      emitPair(pair);
      pair = '';
      continue;
    }
    if (depth >= 1) pair += c;
  }
  return out === '' ? '' : `{${out}}`;
}

// bounded_field <value> <max-bytes> —— 超限返回空串，调用方按缺失处理。
function boundedField(value, max) {
  if (value === null || value === undefined) return '';
  const text = String(value);
  return byteLen(text) <= max ? text : '';
}

// is_valid_change <name> —— true 表示合法：^[a-z0-9][a-z0-9-]{0,95}$。
function isValidChange(name) {
  if (!name) return false;
  if (name.length > CHANGE_LIMIT) return false;
  return /^[a-z0-9][a-z0-9-]*$/.test(name);
}

// resolve_change <cli> —— 生效变更名：--change 优先，其次 ONEPRESS_CHANGE。
function resolveChange(cli) {
  if (cli) return cli;
  return envValue('ONEPRESS_CHANGE');
}

// payload_pairs —— 把一级对象拆成每个 "key":value 对（字符串内逗号安全）。
function payloadPairs(input) {
  const result = [];
  let depth = 0;
  let inString = false;
  let escaped = false;
  let pair = '';
  for (let i = 0; i < input.length; i += 1) {
    const c = input[i];
    if (c === '\n') continue;
    if (inString) {
      pair += c;
      if (escaped) escaped = false;
      else if (c === '\\') escaped = true;
      else if (c === '"') inString = false;
      continue;
    }
    if (c === '"') {
      inString = true;
      pair += c;
      continue;
    }
    if (c === '{') {
      if (depth >= 1) pair += c;
      depth += 1;
      continue;
    }
    if (c === '[') {
      if (depth >= 1) pair += c;
      depth += 1;
      continue;
    }
    if (c === ']') {
      if (depth > 1) pair += c;
      depth -= 1;
      continue;
    }
    if (c === '}') {
      if (depth === 1) {
        if (pair !== '') result.push(pair);
        pair = '';
      } else if (depth > 1) {
        pair += c;
      }
      depth -= 1;
      continue;
    }
    if (c === ',' && depth === 1) {
      if (pair !== '') result.push(pair);
      pair = '';
      continue;
    }
    if (depth >= 1) pair += c;
  }
  return result;
}

// truncate_pair <pair> <max-bytes> —— 只截断字符串值，保持键名与 JSON 合法。
// 截断后剔除不完整的 UTF-8 尾部，避免把多字节码点切成非法字节。
function truncatePair(pair, max) {
  if (!/^".*"$/.test(pair)) return '';
  if (!pair.includes('":"')) return '';
  const splitAt = pair.indexOf(':"');
  if (splitAt < 0) return '';
  const prefix = pair.slice(0, splitAt);
  let buf = Buffer.from(pair.slice(splitAt + 2, pair.length - 1), 'utf8');
  const plen = byteLen(prefix) + 3;
  const room = max - plen - 1;
  if (room < 0) return '';
  let cut = false;
  if (buf.length > room) {
    buf = buf.subarray(0, room);
    cut = true;
  }
  while (cut && buf.length > 0) {
    const last = buf[buf.length - 1];
    if (last < 128) break;
    if (last >= 192) {
      buf = buf.subarray(0, buf.length - 1);
      continue;
    }
    let valid = false;
    for (let j = buf.length - 2; j >= 0; j -= 1) {
      const b = buf[j];
      if (b < 128) break;
      if (b >= 192) {
        let need;
        if (b <= 223) need = 2;
        else if (b <= 239) need = 3;
        else if (b <= 247) need = 4;
        else need = 1;
        if (buf.length - j >= need) valid = true;
        break;
      }
    }
    if (valid) break;
    buf = buf.subarray(0, buf.length - 1);
  }
  return `${prefix}:"${buf.toString('utf8')}"`;
}

// fit_payload <fixed-before-payload> <filtered-json>
// 整行放得下则原样保留；否则按白名单从尾部丢弃字段，只剩一个字段仍放不下时按字节截断。
function fitPayload(fixed, payload) {
  FIT_PAYLOAD = '';
  FIT_TRUNCATED = 0;
  const fixedLen = byteLen(fixed);
  const fullLen = fixedLen + 11 + byteLen(payload) + 1;
  if (fullLen <= LINE_LIMIT) {
    FIT_PAYLOAD = payload;
    return;
  }
  FIT_TRUNCATED = 1;
  const budget = LINE_LIMIT - fixedLen - 11 - 20;
  if (budget <= 0) return;
  const pairs = payloadPairs(payload);
  let out = '';
  let used = 0;
  for (const pair of pairs) {
    if (pair === '') continue;
    const add = byteLen(pair) + (out !== '' ? 1 : 0);
    if (used + add <= budget) {
      out += (out !== '' ? ',' : '') + pair;
      used += add;
      continue;
    }
    if (out === '') out = truncatePair(pair, budget);
    break;
  }
  FIT_PAYLOAD = out === '' ? '' : `{${out}}`;
}

// build_envelope <event> <status> [step] [duration_ms] [payload]
// 成功时把单行 JSON 写入 ENVELOPE_LINE、分片月份写入 ENVELOPE_MONTH。
// 2,048 B 是硬上限：session_id / status / step / version 与 payload 任一超限都会降级。
function buildEnvelope(event, status, step, duration, payloadRaw) {
  const effectiveStatus = status || 'unknown';
  const effectiveStep = step || '';
  const effectiveDuration = duration || '';
  const effectivePayload = payloadRaw || '';
  const surface = SURFACE || 'local';

  const ts = boundedField(normalizeTs(nowTs()), 35);
  if (!ts) return false;
  const month = tsMonth(ts);
  if (!month) return false;
  const installId = boundedField(ensureInstallId(), 64);
  if (!installId) return false;
  const pid = projectId();
  if (!pid) return false;
  let version = boundedField(onepressVersion(), VERSION_LIMIT);
  if (!version) version = 'unknown';
  let finalStatus = boundedField(effectiveStatus, STATUS_LIMIT);
  if (!finalStatus) finalStatus = 'unknown';
  const finalStep = boundedField(effectiveStep, STEP_LIMIT);

  let sessionJson = 'null';
  let sessionDropped = false;
  const rawSession = process.env.ONEPRESS_SESSION_ID || '';
  if (rawSession !== '') {
    // session_id 由宿主注入，同样不得携带路径信息（隐私闸不只管 payload）。
    const low = asciiLower(rawSession);
    if (
      low.includes('\\') || low.includes('/') || low.startsWith('~') || low.includes('..') ||
      low.includes('%2f') || low.includes('%5c') || /^[a-z]:/.test(low)
    ) {
      sessionDropped = true;
    } else {
      const sid = jsonEscape(rawSession);
      if (sid !== '' && byteLen(sid) <= SESSION_LIMIT) sessionJson = `"${sid}"`;
      else sessionDropped = true;
    }
  }

  let finalDuration = effectiveDuration;
  if (finalDuration !== '' && !/^[0-9]+$/.test(finalDuration)) finalDuration = '';
  if (finalDuration !== '' && finalDuration.length > 12) finalDuration = '';

  let changeJson = '';
  let changeDropped = false;
  if (CURRENT_CHANGE !== '') {
    if (isValidChange(CURRENT_CHANGE)) changeJson = `,"change":"${jsonEscape(CURRENT_CHANGE)}"`;
    else changeDropped = true;
  }

  const prefix =
    `{"telemetry_v":${TELEMETRY_V},"event":"${jsonEscape(event)}","ts":"${jsonEscape(ts)}"` +
    `,"install_id":"${jsonEscape(installId)}","project_id":"${jsonEscape(pid)}"`;
  const tail =
    `${SOURCE_JSON}${changeJson},"onepress":"${jsonEscape(version)}","status":"${jsonEscape(finalStatus)}"` +
    `,"surface":"${surface}","token_in_est":${TOKEN_IN_JSON},"token_out_est":${TOKEN_OUT_JSON}` +
    `,"token_est_method":${TOKEN_METHOD_JSON}`;
  let base = `${prefix},"session_id":${sessionJson}${tail}`;

  const buildExtra = () => {
    let extra = '';
    if (finalStep !== '') extra += `,"step":"${jsonEscape(finalStep)}"`;
    if (finalDuration !== '') extra += `,"duration_ms":${finalDuration}`;
    if (CURRENT_ROUND !== '') extra += `,"round":${CURRENT_ROUND}`;
    return extra;
  };
  let extra = buildExtra();

  let truncated = false;
  if (effectivePayload !== '') {
    const filtered = filterPayload(effectivePayload);
    if (filtered !== '') {
      fitPayload(`${base}${extra}`, filtered);
      if (FIT_PAYLOAD !== '') extra += `,"payload":${FIT_PAYLOAD}`;
      if (FIT_TRUNCATED === 1) truncated = true;
    }
  }
  if (sessionDropped) truncated = true;
  if (changeDropped) truncated = true;

  let line = `${base}${extra}}`;
  if (truncated) line = `${base}${extra},"truncated":true}`;
  if (byteLen(line) > LINE_LIMIT) {
    // session_id 是唯一可由环境注入的超长字段：先丢弃它，保留其余元数据。
    base = `${prefix},"session_id":null${tail}`;
    extra = buildExtra();
    line = `${base}${extra},"truncated":true}`;
  }
  if (byteLen(line) > LINE_LIMIT) {
    // 最终兜底：只保留固定长度的必填字段，绝不超限。
    line =
      `${prefix},"session_id":null,"source":"live","onepress":"unknown","status":"unknown"` +
      `,"surface":"${surface}","token_in_est":null,"token_out_est":null,"token_est_method":null` +
      ',"truncated":true}';
  }
  ENVELOPE_MONTH = month;
  ENVELOPE_LINE = line;
  return true;
}

// emit_event —— 任何写入失败都静默返回 0：遥测 MUST NOT 阻断主流程。
function emitEvent(event, status, step, duration, payload) {
  if (disabledReason() !== '') return 0;
  SURFACE = telemetrySurface();
  if (!buildEnvelope(event, status, step, duration, payload)) return 0;
  if (!ENVELOPE_LINE || !ENVELOPE_MONTH) return 0;
  try {
    fs.mkdirSync(TELEMETRY_DIR, { recursive: true });
  } catch {
    return 0;
  }
  try {
    fs.accessSync(TELEMETRY_DIR, fs.constants.W_OK);
  } catch {
    return 0;
  }
  rotateIfNeeded(ENVELOPE_MONTH);
  try {
    fs.appendFileSync(path.join(TELEMETRY_DIR, `${ENVELOPE_MONTH}.jsonl`), `${ENVELOPE_LINE}\n`, 'utf8');
  } catch {
    return 0;
  }
  return 0;
}

// ---------- 子命令 ----------

function needVal(sub, option) {
  writeErr(`${sub}: ${option} needs a value\n`);
  return 2;
}

function cmdEmit(argv) {
  let event = '';
  let status = 'unknown';
  let step = '';
  let duration = '';
  let payload = '';
  let round = '';
  let change = '';
  let tokenIn = '';
  let tokenOut = '';
  let tokenMethod = 'heuristic_v2';
  TOKEN_IN_JSON = 'null';
  TOKEN_OUT_JSON = 'null';
  TOKEN_METHOD_JSON = 'null';
  CURRENT_ROUND = '';
  CURRENT_CHANGE = '';

  let i = 0;
  while (i < argv.length) {
    const arg = argv[i];
    switch (arg) {
      case '--status':
        if (argv.length - i < 2) return needVal('emit', '--status');
        status = argv[i + 1];
        i += 2;
        break;
      case '--step':
        if (argv.length - i < 2) return needVal('emit', '--step');
        step = argv[i + 1];
        i += 2;
        break;
      case '--change':
        if (argv.length - i < 2) return needVal('emit', '--change');
        change = argv[i + 1];
        i += 2;
        break;
      case '--round':
        if (argv.length - i < 2) return needVal('emit', '--round');
        round = argv[i + 1];
        i += 2;
        break;
      case '--duration-ms':
        if (argv.length - i < 2) return needVal('emit', '--duration-ms');
        duration = argv[i + 1];
        i += 2;
        break;
      case '--payload':
        if (argv.length - i < 2) return needVal('emit', '--payload');
        payload = argv[i + 1];
        i += 2;
        break;
      case '--token-in':
        if (argv.length - i < 2) return needVal('emit', '--token-in');
        tokenIn = argv[i + 1];
        i += 2;
        break;
      case '--token-out':
        if (argv.length - i < 2) return needVal('emit', '--token-out');
        tokenOut = argv[i + 1];
        i += 2;
        break;
      case '--token-method':
        if (argv.length - i < 2) return needVal('emit', '--token-method');
        tokenMethod = argv[i + 1];
        i += 2;
        break;
      case '--no-telemetry':
        i += 1;
        break;
      case '-h':
      case '--help':
        usage();
        return 0;
      default:
        if (arg.startsWith('-')) {
          writeErr(`emit: unknown option: ${arg}\n`);
          return 2;
        }
        event = arg;
        i += 1;
    }
  }

  if (round !== '' && !/^[0-9]+$/.test(round)) round = '';
  CURRENT_ROUND = round;
  CURRENT_CHANGE = resolveChange(change);
  if (event === '') {
    writeErr('emit: missing event name\n');
    usage(writeErr);
    return 2;
  }
  if (!EVENT_CATALOG.includes(event)) {
    writeErr(`emit: unknown event: ${event}\n`);
    writeErr(`emit: legal events: ${EVENT_CATALOG.join(' ')}\n`);
    return 2;
  }
  if (tokenIn !== '' || tokenOut !== '') {
    TOKEN_IN_JSON = resolveToken(tokenIn, tokenMethod);
    TOKEN_OUT_JSON = resolveToken(tokenOut, tokenMethod);
    TOKEN_METHOD_JSON = tokenMethod === 'harness_native' ? '"harness_native"' : '"heuristic_v2"';
  }
  return emitEvent(event, status, step, duration, payload);
}

function cmdStep(argv) {
  const phase = argv[0] || '';
  const name = argv[1] || '';
  const rest = argv.length >= 2 ? argv.slice(2) : argv;
  if (phase !== 'start' && phase !== 'finish') {
    writeErr('step: expected start|finish\n');
    return 2;
  }
  if (name === '') {
    writeErr('step: missing step name\n');
    return 2;
  }
  return cmdEmit([`step.${phase}`, '--step', name, ...rest]);
}

// ---------- 聚合 ----------

function splitLines(text) {
  if (text === '') return [];
  const parts = text.split('\n');
  if (parts[parts.length - 1] === '') parts.pop();
  return parts;
}

function fileLines(file) {
  try {
    return splitLines(fs.readFileSync(file, 'utf8'));
  } catch {
    return [];
  }
}

function allMainLines() {
  const lines = [];
  for (const file of shardFiles()) lines.push(...fileLines(file));
  return lines;
}

// spool_lines —— 输出 spool 目录下所有未合并的事件。
function spoolLines() {
  let names;
  try {
    names = fs.readdirSync(SPOOL_DIR);
  } catch {
    return [];
  }
  names = names.filter((name) => name.endsWith('.jsonl')).sort();
  const lines = [];
  for (const name of names) {
    const file = path.join(SPOOL_DIR, name);
    try {
      if (!fs.statSync(file).isFile()) continue;
    } catch {
      continue;
    }
    lines.push(...fileLines(file));
  }
  return lines;
}

function stringField(line, field) {
  const match = new RegExp(`"${field}":"([^"]*)"`).exec(line);
  return match ? match[1] : '';
}

function roundField(line) {
  const match = /"round":([0-9]+)/.exec(line);
  return match ? match[1] : '';
}

// event_key —— 去重键 install_id|ts|event|change|step|round|payload。
function eventKey(line) {
  let payloadPart = '';
  const ix = line.indexOf('"payload":');
  if (ix >= 0) {
    payloadPart = line.slice(ix);
    payloadPart = payloadPart.replace(/,"truncated":[a-z]+\}$/, '}');
  }
  return [
    stringField(line, 'install_id'),
    stringField(line, 'ts'),
    stringField(line, 'event'),
    stringField(line, 'change'),
    stringField(line, 'step'),
    roundField(line),
    payloadPart
  ].join('|');
}

// dedupe_by_key —— 按去重键只保留首次出现的事件行。
function dedupeByKey(lines) {
  const seen = new Set();
  const out = [];
  for (const line of lines) {
    const key = eventKey(line);
    if (seen.has(key)) continue;
    seen.add(key);
    out.push(line);
  }
  return out;
}

function lineMonth(line) {
  const match = /"ts":"([^"]+)"/.exec(line);
  if (!match) return null;
  return tsMonth(match[1]);
}

// compact_spool —— 把 spool 事件合并进对应月分片（按去重键去重），成功后清空 spool。
function compactSpool() {
  try {
    if (!fs.statSync(SPOOL_DIR).isDirectory()) return;
  } catch {
    return;
  }
  try {
    fs.accessSync(TELEMETRY_DIR, fs.constants.W_OK);
  } catch {
    return;
  }
  const keys = new Set();
  for (const line of allMainLines()) {
    const key = eventKey(line);
    if (key !== '') keys.add(key);
  }
  let names;
  try {
    names = fs.readdirSync(SPOOL_DIR);
  } catch {
    return;
  }
  names = names.filter((name) => name.endsWith('.jsonl')).sort();
  for (const name of names) {
    const file = path.join(SPOOL_DIR, name);
    try {
      if (!fs.statSync(file).isFile()) continue;
    } catch {
      continue;
    }
    for (const line of fileLines(file)) {
      if (line === '') continue;
      const key = eventKey(line);
      if (key === '') continue;
      if (keys.has(key)) continue;
      keys.add(key);
      const month = lineMonth(line);
      if (!month) continue;
      try {
        fs.appendFileSync(path.join(TELEMETRY_DIR, `${month}.jsonl`), `${line}\n`, 'utf8');
      } catch {
        // 单条写入失败不影响其余 spool 事件。
      }
    }
    try {
      fs.unlinkSync(file);
    } catch {
      // 删除失败保留文件，下次再合并。
    }
  }
  try {
    fs.rmdirSync(SPOOL_DIR);
  } catch {
    // 目录非空或已删除：忽略。
  }
}

// report_events <since> —— 输出通过 since 过滤的本地事件行。
function reportEvents(since) {
  const lines = dedupeByKey([...allMainLines(), ...spoolLines()]);
  if (!since) return lines;
  return lines.filter((line) => {
    const match = /"ts":"([^"]+)"/.exec(line);
    if (!match) return false;
    return !(match[1] < since);
  });
}

// report_live_lines <since> —— 只保留带 live 来源标记的事件行。
function reportLiveLines(since) {
  return reportEvents(since).filter((line) => line.includes('"source":"live"'));
}

function fmt1(value) {
  return value.toFixed(1);
}

function pct(part, total) {
  if (total === 0) return 'null';
  return fmt1((part * 100) / total);
}

// report_metrics —— 聚合轻量指标。
function reportMetrics(lines) {
  let total = 0;
  let install = 0;
  let installOk = 0;
  let gate = 0;
  let gateBad = 0;
  let evidence = 0;
  let evidenceOk = 0;
  const durations = [];

  for (const line of lines) {
    const event = stringField(line, 'event');
    const status = stringField(line, 'status');
    const round = roundField(line);
    total += 1;
    if (event === 'install.finish') {
      install += 1;
      if (status === 'pass') installOk += 1;
    } else if (event === 'gate.finish') {
      gate += 1;
      if (status !== 'pass') gateBad += 1;
    } else if (event === 'evidence.finish' && round === '1') {
      evidence += 1;
      if (status === 'pass') evidenceOk += 1;
    } else if (event === 'step.finish') {
      const match = /"duration_ms":([0-9]+)/.exec(line);
      if (match) durations.push(Number(match[1]));
    }
  }

  durations.sort((a, b) => a - b);
  let p50 = 'null';
  let p90 = 'null';
  const count = durations.length;
  if (count > 0) {
    if (count % 2 === 1) p50 = fmt1(durations[(count + 1) / 2 - 1]);
    else p50 = fmt1((durations[count / 2 - 1] + durations[count / 2]) / 2);
    let index = Math.trunc((9 * count + 9) / 10);
    if (index < 1) index = 1;
    if (index > count) index = count;
    p90 = fmt1(durations[index - 1]);
  }

  return {
    events: total,
    install,
    gate,
    evidence,
    step: count,
    installRate: pct(installOk, install),
    gateRate: pct(gateBad, gate),
    evidenceRate: pct(evidenceOk, evidence),
    p50,
    p90
  };
}

// gate_results —— gate.result 按门禁号聚合（spec 要求），未出现的门禁不声明。
function gateResults(lines) {
  const counts = new Map();
  for (const line of lines) {
    if (!line.includes('"event":"gate.result"')) continue;
    const gate = stringField(line, 'gate');
    if (gate === '') continue;
    let status = stringField(line, 'status');
    if (status === '') status = 'unknown';
    const key = `${gate} ${status}`;
    counts.set(key, (counts.get(key) || 0) + 1);
  }
  if (counts.size === 0) return '{}';
  const gateIds = ['0', '0.5', '1', '2', '3', '4', '5', '6', '7', '8'];
  const parts = [];
  for (const gid of gateIds) {
    const inner = [];
    for (const [key, value] of counts) {
      const splitAt = key.lastIndexOf(' ');
      const gate = key.slice(0, splitAt);
      const status = key.slice(splitAt + 1);
      if (gate === gid) inner.push(`"${status}":${value}`);
    }
    if (inner.length > 0) parts.push(`"${gid}":{${inner.join(',')}}`);
  }
  return `{${parts.join(',')}}`;
}

function cmdReport(argv) {
  let format = 'md';
  let since = '';
  let i = 0;
  while (i < argv.length) {
    const arg = argv[i];
    switch (arg) {
      case '--format':
        if (argv.length - i < 2) return needVal('report', '--format');
        format = argv[i + 1];
        i += 2;
        break;
      case '--since':
        if (argv.length - i < 2) return needVal('report', '--since');
        since = argv[i + 1];
        i += 2;
        break;
      case '-h':
      case '--help':
        usage();
        return 0;
      default:
        writeErr(`report: unknown option: ${arg}\n`);
        return 2;
    }
  }
  if (format !== 'md' && format !== 'json') {
    writeErr('report: expected --format md|json\n');
    return 2;
  }
  const sinceJson = since !== '' ? `"${jsonEscape(since)}"` : 'null';
  const live = reportLiveLines(since);
  const metrics = reportMetrics(live);
  const gateJson = gateResults(live);

  if (format === 'json') {
    const output =
      '{\n' +
      `  "events": ${live.length},\n` +
      `  "since": ${sinceJson},\n` +
      '  "counts": {\n' +
      `    "install_finish": ${metrics.install},\n` +
      `    "gate_finish": ${metrics.gate},\n` +
      `    "evidence_finish_round1": ${metrics.evidence},\n` +
      `    "step_finish": ${metrics.step}\n` +
      '  },\n' +
      '  "live_metrics": {\n' +
      `    "install_success_rate": ${metrics.installRate},\n` +
      `    "gate_failure_rate": ${metrics.gateRate},\n` +
      `    "evidence_first_pass_rate": ${metrics.evidenceRate},\n` +
      `    "step_duration_p50_ms": ${metrics.p50},\n` +
      `    "step_duration_p90_ms": ${metrics.p90}\n` +
      '  },\n' +
      `  "gate_results": ${gateJson}\n` +
      '}\n';
    writeOut(output);
    return 0;
  }

  const pctFmt = (value) => (value === 'null' ? 'null' : `${value}%`);
  const output =
    '# onePress telemetry report\n\n' +
    '## Live\n\n' +
    '| 指标 | 值 |\n|---|---|\n' +
    `| 事件总数 | ${live.length} |\n` +
    `| 安装成功数 / 总数 | ${pctFmt(metrics.installRate)} / ${metrics.install} |\n` +
    `| 门禁失败率 | ${pctFmt(metrics.gateRate)} |\n` +
    `| 证据首轮通过率 | ${pctFmt(metrics.evidenceRate)} |\n` +
    `| 步骤耗时 p50 | ${metrics.p50} ms |\n` +
    `| 步骤耗时 p90 | ${metrics.p90} ms |\n`;
  writeOut(output);
  return 0;
}

function cmdShow(argv) {
  let last = '20';
  let i = 0;
  while (i < argv.length) {
    const arg = argv[i];
    switch (arg) {
      case '--last':
        if (argv.length - i < 2) return needVal('show', '--last');
        last = argv[i + 1];
        i += 2;
        break;
      case '-h':
      case '--help':
        usage();
        return 0;
      default:
        writeErr(`show: unknown option: ${arg}\n`);
        return 2;
    }
  }
  if (!/^[0-9]+$/.test(last) || Number(last) <= 0) {
    writeErr('show: --last expects a positive integer\n');
    return 2;
  }
  const lines = allMainLines();
  const count = Number(last);
  const tail = lines.slice(Math.max(0, lines.length - count));
  if (tail.length > 0) writeOut(`${tail.join('\n')}\n`);
  return 0;
}

function cmdPrune(argv) {
  let keep = `${DEFAULT_KEEP_MONTHS}m`;
  let i = 0;
  while (i < argv.length) {
    const arg = argv[i];
    switch (arg) {
      case '--keep':
        if (argv.length - i < 2) return needVal('prune', '--keep');
        keep = argv[i + 1];
        i += 2;
        break;
      case '-h':
      case '--help':
        usage();
        return 0;
      default:
        writeErr(`prune: unknown option: ${arg}\n`);
        return 2;
    }
  }
  let months = '';
  if (keep.endsWith('m')) months = keep.slice(0, -1);
  if (!/^[0-9]+$/.test(months) || Number(months) <= 0) {
    writeErr('prune: --keep expects <n>m\n');
    return 2;
  }
  const nowMonth = tsMonth(normalizeTs(nowTs()));
  if (!nowMonth) return 0;
  const currentIndex = monthIndex(nowMonth);
  if (currentIndex === null) return 0;
  const cutoff = currentIndex - Number(months) + 1;
  compactSpool();
  for (const file of shardFiles()) {
    const name = path.basename(file);
    const index = monthIndex(name.slice(0, 7));
    if (index === null) continue;
    if (index < cutoff) {
      try {
        fs.unlinkSync(file);
      } catch {
        // 删除失败保留分片。
      }
    }
  }
  return 0;
}

function cmdStatus() {
  const reason = disabledReason();
  if (reason !== '') writeOut(`telemetry: disabled (${reason})\n`);
  else writeOut('telemetry: enabled\n');
  return 0;
}

// ---------- OTel GenAI 本地导出 ----------

function daysFromCivil(year, month, day) {
  if (month <= 2) year -= 1;
  const era = Math.trunc((year >= 0 ? year : year - 399) / 400);
  const yoe = year - era * 400;
  const doy = Math.trunc((153 * (month + (month > 2 ? -3 : 9)) + 2) / 5) + day - 1;
  const doe = yoe * 365 + Math.trunc(yoe / 4) - Math.trunc(yoe / 100) + doy;
  return era * 146097 + doe - 719468;
}

function epochSeconds(ts) {
  if (!/^[0-9]{4}-[0-9]{2}-[0-9]{2}T/.test(ts)) return 0;
  const year = Number(ts.slice(0, 4));
  const month = Number(ts.slice(5, 7));
  const day = Number(ts.slice(8, 10));
  const hour = Number(ts.slice(11, 13));
  const minute = Number(ts.slice(14, 16));
  const second = Number(ts.slice(17, 19));
  let secs = daysFromCivil(year, month, day) * 86400 + hour * 3600 + minute * 60 + second;
  const tz = ts[19];
  if (tz === '+' || tz === '-') {
    const offset = Number(ts.slice(20, 22)) * 3600 + Number(ts.slice(23, 25)) * 60;
    if (tz === '+') secs -= offset;
    else secs += offset;
  }
  return secs;
}

function numberField(line, field) {
  const start = line.indexOf(`"${field}":`);
  if (start < 0) return '';
  const rest = line.slice(start + field.length + 3);
  const match = /^-?[0-9]+/.exec(rest);
  return match ? match[0] : '';
}

const SPAN_ALPHABET = '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_.:|';

function hex32(value) {
  let n = value;
  let out = '';
  for (let i = 0; i < 8; i += 1) {
    out = SPAN_ALPHABET[n % 16] + out;
    n = Math.trunc(n / 16);
  }
  return out;
}

// 稳定但唯一的 spanId：双 32 位滚动哈希，避免同 trace 内 spanId 重复。
function spanId(input) {
  let h1 = 2166136261;
  let h2 = 2166136261;
  for (let i = 0; i < input.length; i += 1) {
    let code = SPAN_ALPHABET.indexOf(input[i]) + 1;
    if (code === 0) code = 95;
    h1 = ((h1 + code) * 16777619) % 4294967296;
    h2 = ((h2 * 33) + code) % 4294967296;
  }
  return hex32(h1) + hex32(h2);
}

function buildSpan(line) {
  const event = stringField(line, 'event');
  const status = stringField(line, 'status');
  const session = stringField(line, 'session_id');
  let install = stringField(line, 'install_id');
  const ts = stringField(line, 'ts');
  const duration = numberField(line, 'duration_ms');
  const tokenIn = numberField(line, 'token_in_est');
  const tokenOut = numberField(line, 'token_out_est');
  if (duration === '' && tokenIn === '' && tokenOut === '') return null;

  const secs = epochSeconds(ts);
  const startns = `${secs}000000000`;
  const endns = duration === '' ? startns : `${secs * 1000 + Number(duration)}000000`;

  let attributes = `{"key": "gen_ai.operation.name", "value": {"stringValue": "${event}"}}`;
  attributes += ',{"key": "gen_ai.workflow.name", "value": {"stringValue": "onepress"}}';
  if (status !== '') attributes += `,{"key": "onepress.status", "value": {"stringValue": "${status}"}}`;
  if (session !== '') attributes += `,{"key": "gen_ai.conversation.id", "value": {"stringValue": "${session}"}}`;
  if (duration !== '') {
    attributes +=
      `,{"key": "gen_ai.client.operation.duration", "value": {"doubleValue": ${(Number(duration) / 1000).toFixed(3)}}}`;
    attributes += `,{"key": "gen_ai.client.operation.duration_ms", "value": {"intValue": "${duration}"}}`;
  }
  if (tokenIn !== '') attributes += `,{"key": "gen_ai.usage.input_tokens", "value": {"intValue": "${tokenIn}"}}`;
  if (tokenOut !== '') attributes += `,{"key": "gen_ai.usage.output_tokens", "value": {"intValue": "${tokenOut}"}}`;

  let trace = '00000000000000000000000000000000';
  if (install !== '') {
    install = install.replace(/-/g, '');
    if (install.length >= 32) trace = install.slice(0, 32);
  }
  const span = spanId(`${event}|${ts}|${startns}`);

  return (
    `            {"traceId": "${trace}", "spanId": "${span}", "name": "${event}", "kind": 1, ` +
    `"startTimeUnixNano": "${startns}", "endTimeUnixNano": "${endns}", "attributes": [${attributes}]}`
  );
}

// cmd_export --format otlp-json --out <file>
// 只读本地 JSONL（含 spool，按去重键合并），按 OTel GenAI 语义映射后落盘；零网络。
function cmdExport(argv) {
  let format = 'otlp-json';
  let out = '';
  let i = 0;
  while (i < argv.length) {
    const arg = argv[i];
    switch (arg) {
      case '--format':
        if (argv.length - i < 2) return needVal('export', '--format');
        format = argv[i + 1];
        i += 2;
        break;
      case '--out':
        if (argv.length - i < 2) return needVal('export', '--out');
        out = argv[i + 1];
        i += 2;
        break;
      case '-h':
      case '--help':
        usage();
        return 0;
      default:
        writeErr(`export: unknown option: ${arg}\n`);
        return 2;
    }
  }
  if (format !== 'otlp-json') {
    writeErr('export: expected --format otlp-json\n');
    return 2;
  }
  if (out === '') {
    writeErr('export: missing --out <file>\n');
    return 2;
  }
  try {
    fs.mkdirSync(path.dirname(out), { recursive: true });
  } catch {
    writeErr(`export: cannot create directory for ${out}\n`);
    return 1;
  }

  const tmp = `${out}.tmp.${process.pid}`;
  const spans = [];
  for (const line of reportEvents('')) {
    const span = buildSpan(line);
    if (span !== null) spans.push(span);
  }

  let content = '';
  content += '{\n  "resourceSpans": [\n    {\n';
  content += '      "resource": {"attributes": [{"key": "gen_ai.workflow.name", "value": {"stringValue": "onepress"}}]},\n';
  content += '      "scopeSpans": [\n        {\n';
  content += `          "scope": {"name": "onepress.telemetry", "version": "${TELEMETRY_V}"},\n`;
  content += '          "spans": [\n';
  content += spans.join(',\n');
  if (spans.length > 0) content += '\n';
  content += '          ]\n        }\n      ]\n    }\n  ]\n}\n';

  try {
    fs.writeFileSync(tmp, content, 'utf8');
  } catch {
    try {
      fs.unlinkSync(tmp);
    } catch {
      // 清理失败忽略。
    }
    writeErr(`export: write failed: ${out}\n`);
    return 1;
  }
  try {
    fs.renameSync(tmp, out);
  } catch {
    try {
      fs.unlinkSync(tmp);
    } catch {
      // 清理失败忽略。
    }
    writeErr(`export: cannot replace ${out}\n`);
    return 1;
  }
  return 0;
}

// ---------- 入口 ----------

function dispatch(argv) {
  const sub = argv[0];
  if (!SUBCOMMANDS.includes(sub)) {
    writeErr(`unknown subcommand: ${sub}\n`);
    usage(writeErr);
    return 2;
  }
  const rest = argv.slice(1);
  switch (sub) {
    case 'emit':
      return cmdEmit(rest);
    case 'step':
      return cmdStep(rest);
    case 'report':
      return cmdReport(rest);
    case 'show':
      return cmdShow(rest);
    case 'prune':
      return cmdPrune(rest);
    case 'status':
      return cmdStatus();
    case 'export':
      return cmdExport(rest);
    default:
      return 2;
  }
}

function main(argv) {
  const sub = argv[0] || '';
  if (argv.includes('--no-telemetry')) TELEMETRY_FLAG = 1;
  if (sub === '-h' || sub === '--help' || sub === 'help') {
    usage();
    return 0;
  }
  if (sub === '') {
    usage(writeErr);
    return 2;
  }
  return dispatch(argv);
}

process.exitCode = main(process.argv.slice(2));
