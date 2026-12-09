#!/usr/bin/env node
// onepress-otest.mjs — 零第三方运行时依赖的 Otest 确定性内核。
import { parseArgs } from 'node:util';
import { mkdir, readFile, writeFile, copyFile, access, rename, rm, readdir, stat } from 'node:fs/promises';
import { existsSync, lstatSync, realpathSync } from 'node:fs';
import { createHash, randomBytes } from 'node:crypto';
import { dirname, join, resolve, relative, isAbsolute } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { spawn, spawnSync } from 'node:child_process';
import { inflateRawSync } from 'node:zlib';

const HERE = dirname(fileURLToPath(import.meta.url));
const PACK = resolve(HERE, '..');
const TEMPLATES = join(PACK, 'otest/templates');
const COMMANDS = new Set(['init', 'run', 'triage', 'defect']);
const RUN_ID = /^run-[A-Za-z0-9-]+$/;

const CONFIG_SCHEMA = {
  $schema: 'string', schemaVersion: 'string', target: { baseUrlEnv: 'string', environment: 'string', origin: 'string', authStatePath: 'string', authInclude: { indexedDB: 'boolean', opfs: 'boolean' } },
  readonlyGuard: { enabled: 'boolean', blockServiceWorkers: 'boolean', allowedMethods: 'array', allowPostPaths: 'array', graphql: { endpoints: 'array', allowQueryOperations: 'boolean', blockMutations: 'boolean', blockSubscriptions: 'boolean', persistedQueryReadAllowlist: 'array' }, trpc: { endpoints: 'array', blockPostMutations: 'boolean', readOnlyProcedures: 'array' } },
  execution: { retries: 'number', retryStrategy: 'string', trace: 'string', agentReporter: 'string', fullReporters: 'array', a11y: { enabled: 'boolean', standard: 'string', colorSchemes: 'array', failOnImpact: 'array' } },
  quarantine: { registryPath: 'string', slidingWindowRuns: 'number', flakeRateThreshold: 'number', slaDays: 'number' },
  lanes: { lane2MaxCliSteps: 'number', lane3RequireExplicitFlag: 'boolean', devtoolsMcpEnabled: 'boolean', devtoolsMcpVersion: 'string', playwrightMcpVersion: 'string', devtoolsMcpFlags: 'array', playwrightMcpFlags: 'array', allowedUrlPatterns: 'array', maxRounds: 'number', webmcpExperimentalProbe: 'boolean' },
  defectBridge: { mode: 'string', minSeverity: 'string', dedupLedgerPath: 'string', forbidAssertionWeakening: 'boolean' }
};

export class OtestError extends Error {
  constructor(message, exitCode = 2) { super(message); this.exitCode = exitCode; }
}

async function exists(path) { try { await access(path); return true; } catch { return false; } }

export function assertNode22(nodeVersion = process.versions.node) {
  const [major, minor] = nodeVersion.split('.').map(Number);
  const tooOld = !Number.isFinite(major) || major < 22 || (major === 22 && (!Number.isFinite(minor) || minor < 12));
  if (tooOld) throw new OtestError(`Node >= 22.12.0 is required (got ${nodeVersion})`);
}

export function parseCli(argv) {
  if (argv[0] === '--help' || argv[0] === '-h') return { command: 'help', values: {} };
  const command = argv[0];
  if (!COMMANDS.has(command)) throw new OtestError(`unknown command: ${command ?? ''}`);
  const schemas = {
    init: { force: { type: 'boolean' }, json: { type: 'boolean' } },
    run: { url: { type: 'string' }, env: { type: 'string' }, change: { type: 'string' }, config: { type: 'string' }, lane: { type: 'string' }, json: { type: 'boolean' } },
    triage: { run: { type: 'string' }, escalate: { type: 'string' }, json: { type: 'boolean' } },
    defect: { 'from-run': { type: 'string' }, 'dry-run': { type: 'boolean' }, json: { type: 'boolean' } }
  };
  let parsed;
  try { parsed = parseArgs({ args: argv.slice(1), options: schemas[command], allowPositionals: false, strict: true }); }
  catch (error) { throw new OtestError(error.message.replace(/^Unknown option/i, 'unknown option')); }
  if (command === 'run' && parsed.values.env && !['staging', 'prod'].includes(parsed.values.env)) throw new OtestError('invalid --env');
  if (command === 'run' && parsed.values.lane && parsed.values.lane !== '1') throw new OtestError('run supports --lane 1 only; use triage for lane 2/3');
  if (command === 'triage' && parsed.values.escalate && !['pw-mcp', 'devtools-mcp'].includes(parsed.values.escalate)) throw new OtestError('invalid --escalate');
  return { command, values: parsed.values };
}

export function exitCodeFor(verdict) { return { PASS: 0, FAIL: 1, DEGRADED: 2 }[verdict] ?? 2; }

// Playwright 1.65：终端默认只输出失败与重试恢复摘要；全量 CTRF / SARIF 必须并行保留。
export const AGENT_REPORTER = 'failures';
export const FULL_REPORTERS = ['ctrf', 'sarif-2.1.0'];
export const EXCLUSIVE_LOCK = '-exclusive-';
export const CDP_PROBE_TIMEOUT_MS = 5000;
export const DEVTOOLS_MCP_REQUIRED_FLAGS = ['--isolated', '--slim', '--javascriptEvaluation', 'false', '--no-usage-statistics', '--no-performance-crux'];
export const DEVTOOLS_MCP_MIN_SAFE_VERSION = '1.14.1';

export function resolveReporterPlan(config = {}) {
  const execution = config.execution || {};
  const agent = execution.agentReporter || AGENT_REPORTER;
  if (agent !== AGENT_REPORTER) throw new OtestError(`execution.agentReporter must be ${AGENT_REPORTER}`);
  const full = execution.fullReporters || FULL_REPORTERS;
  if (!Array.isArray(full)) throw new OtestError('execution.fullReporters must be array');
  for (const required of FULL_REPORTERS) if (!full.includes(required)) throw new OtestError(`execution.fullReporters must retain ${required}`);
  return { agent, full: [...full] };
}

// 内置独占锁：仅当没有任何其他测试运行时执行，用于重置全局设置 / 重启测试服务。
export function exclusiveTestDetails() { return { lock: EXCLUSIVE_LOCK }; }

// 同时驱动媒体查询、.dark class 与 data-theme，并返回可计算样式签名，用于证明主题真实切换。
export async function applyColorScheme(page, scheme) {
  if (!['light', 'dark'].includes(scheme)) throw new OtestError('invalid color scheme');
  await page.emulateMedia({ colorScheme: scheme });
  return page.evaluate((target) => {
    const root = document.documentElement;
    if (!document.getElementById('__otest-theme-freeze')) {
      const freeze = document.createElement('style');
      freeze.id = '__otest-theme-freeze';
      freeze.textContent = '*{transition:none!important;animation:none!important}';
      document.head.appendChild(freeze);
    }
    root.classList.toggle('dark', target === 'dark');
    root.dataset.theme = target;
    root.style.colorScheme = target;
    const rootStyle = getComputedStyle(root);
    const bodyStyle = document.body ? getComputedStyle(document.body) : null;
    return [
      rootStyle.getPropertyValue('--background').trim(),
      rootStyle.getPropertyValue('--foreground').trim(),
      bodyStyle ? bodyStyle.backgroundColor : '',
      bodyStyle ? bodyStyle.color : ''
    ].join('|');
  }, scheme);
}

export function buildPlaywrightArgs({ root, config, isolated = [] }) {
  const plan = resolveReporterPlan(config);
  // 使用 --add-reporter 而非 --reporter：后者会替换配置文件中的全量 CTRF reporter。
  const args = ['playwright', 'test', '--config', join(root, 'playwright.config.ts'), `--add-reporter=${plan.agent}`];
  if (isolated.length) args.push('--grep-invert', isolated.join('|'));
  return args;
}

export function resolveBrowserBackend(env = process.env) {
  const raw = String(env.OTEST_CDP_ENDPOINT || '').trim();
  if (!raw) return { mode: 'launch', endpoint: null };
  let url;
  try { url = new URL(raw); } catch { throw new OtestError('OTEST_CDP_ENDPOINT must be an absolute URL'); }
  if (!['http:', 'https:'].includes(url.protocol)) throw new OtestError('OTEST_CDP_ENDPOINT must be http(s)');
  return { mode: 'cdp', endpoint: url.origin };
}

export async function probeCdpEndpoint(endpoint, options = {}) {
  const timeoutMs = options.timeoutMs ?? CDP_PROBE_TIMEOUT_MS;
  const fetchImpl = options.fetchImpl ?? globalThis.fetch;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const response = await fetchImpl(`${endpoint}/json/version`, { signal: controller.signal });
    return Boolean(response && response.ok);
  } catch { return false; } finally { clearTimeout(timer); }
}

// CDP 连接禁止关闭用户的浏览器；清理责任归端点启动方。
export function createBrowserBackend(playwright, options = {}) {
  const env = options.env ?? process.env;
  const plan = resolveBrowserBackend(env);
  return {
    plan,
    async open() {
      if (plan.mode === 'launch') {
        const browser = await playwright.chromium.launch(options.launchOptions);
        return { browser, close: async () => browser.close() };
      }
      const probe = options.probe ?? probeCdpEndpoint;
      if (!await probe(plan.endpoint, options.probeOptions)) throw new OtestError(`CDP endpoint unreachable: ${plan.endpoint}`, 2);
      const browser = await playwright.chromium.connectOverCDP(plan.endpoint);
      return { browser, close: async () => {} };
    },
  };
}

// Lane 1 启动前的快速失败：CDP 不可达时不进入 Playwright，也不回退 launch。
export async function preflightBrowserBackend(env = process.env, options = {}) {
  const plan = resolveBrowserBackend(env);
  if (plan.mode === 'launch') return plan;
  const probe = options.probe ?? probeCdpEndpoint;
  if (!await probe(plan.endpoint, options.probeOptions)) throw new OtestError(`CDP endpoint unreachable: ${plan.endpoint}`, 2);
  return plan;
}

export function validateRuntimeConfig(config) {
  if (!config || typeof config !== 'object') throw new OtestError('runtime config must be object');
  if (config.schemaVersion !== '2.6.0') throw new OtestError('schemaVersion must be 2.6.0');
  const execution = config.execution || {};
  if (typeof execution.devtoolsMcpEnabled !== 'boolean') throw new OtestError('execution.devtoolsMcpEnabled must be boolean');
  if (execution.devtoolsMcpEnabled) {
    const flags = execution.devtoolsMcpRequiredFlags;
    if (!Array.isArray(flags)) throw new OtestError('execution.devtoolsMcpRequiredFlags required');
    for (const required of DEVTOOLS_MCP_REQUIRED_FLAGS) if (!flags.includes(required)) throw new OtestError(`devtools MCP missing ${required}`);
    const bound = String(execution.devtoolsMcpMinVersion || '').match(/^>\s*(\d+\.\d+\.\d+)$/)?.[1];
    if (!bound || compareVersions(bound, DEVTOOLS_MCP_MIN_SAFE_VERSION) < 0) throw new OtestError(`devtoolsMcpMinVersion must be > ${DEVTOOLS_MCP_MIN_SAFE_VERSION}`);
  }
  return { devtoolsMcpEnabled: execution.devtoolsMcpEnabled === true };
}

export function emitResult(verdict, payload, json) {
  if (json) process.stdout.write(JSON.stringify({ verdict, ...payload }) + '\n');
  else process.stdout.write(`${verdict}: ${payload.message ?? JSON.stringify(payload)}\n`);
  process.exitCode = exitCodeFor(verdict);
}

function validateShape(value, schema, path = '') {
  if (schema === 'string' && typeof value !== 'string') throw new OtestError(`${path} must be string`);
  if (schema === 'number' && typeof value !== 'number') throw new OtestError(`${path} must be number`);
  if (schema === 'boolean' && typeof value !== 'boolean') throw new OtestError(`${path} must be boolean`);
  if (schema === 'array' && !Array.isArray(value)) throw new OtestError(`${path} must be array`);
  if (schema && typeof schema === 'object') {
    if (!value || typeof value !== 'object' || Array.isArray(value)) throw new OtestError(`${path} must be object`);
    for (const key of Object.keys(value)) if (!(key in schema)) throw new OtestError(`unknown config key: ${path ? `${path}.` : ''}${key}`);
    for (const [key, child] of Object.entries(schema)) if (value[key] !== undefined) validateShape(value[key], child, path ? `${path}.${key}` : key);
  }
}

export function resolveInsideRoot(root, path) {
  const base = resolve(root);
  const target = resolve(base, path);
  const rel = relative(base, target);
  if (rel.startsWith('..') || isAbsolute(rel)) throw new OtestError(`path outside root: ${path}`);
  const realBase = realpathSync(base);
  let cursor = target;
  const lstatExists = path => { try { lstatSync(path); return true; } catch { return false; } };
  while (!lstatExists(cursor) && cursor !== base) cursor = dirname(cursor);
  let realCursor;
  try { realCursor = realpathSync(cursor); } catch { throw new OtestError(`path escapes root through broken symlink: ${path}`); }
  const realRel = relative(realBase, realCursor);
  if (realRel.startsWith('..') || isAbsolute(realRel)) throw new OtestError(`path escapes root through symlink: ${path}`);
  return target;
}

export async function loadConfig(root, explicitPath) {
  root = resolve(root);
  const runtimePath = join(root, '.onepress/config.json');
  if (await exists(runtimePath)) {
    let runtime;
    try { runtime = JSON.parse(await readFile(runtimePath, 'utf8')); }
    catch (error) { throw new OtestError(`cannot read runtime config: ${error.message}`); }
    validateRuntimeConfig(runtime);
  }
  const path = explicitPath ? resolveInsideRoot(root, explicitPath) : resolveInsideRoot(root, '.onepress/otest/otest.config.json');
  let config;
  try { config = JSON.parse(await readFile(path, 'utf8')); }
  catch (error) { throw new OtestError(`cannot read config: ${error.message}`); }
  validateShape(config, CONFIG_SCHEMA);
  for (const key of ['target', 'readonlyGuard', 'execution', 'quarantine', 'lanes', 'defectBridge']) if (!config[key] || typeof config[key] !== 'object') throw new OtestError(`missing config section: ${key}`);
  if (config.schemaVersion !== '2.6.0') throw new OtestError(`unsupported schemaVersion: ${config.schemaVersion}`);
  if (!['staging', 'prod'].includes(config.target.environment)) throw new OtestError(`invalid target.environment: ${config.target.environment}`);
  if (config.defectBridge.mode !== 'draft-only') throw new OtestError('defectBridge.mode must be draft-only');
  if (config.defectBridge.forbidAssertionWeakening !== true) throw new OtestError('defectBridge.forbidAssertionWeakening must be true');
  if (!['P0', 'P1', 'P2', 'error'].includes(config.defectBridge.minSeverity)) throw new OtestError('invalid defectBridge.minSeverity');
  if (config.lanes.webmcpExperimentalProbe === true) throw new OtestError('webmcpExperimentalProbe is not supported');
  if (!Number.isInteger(config.execution.retries) || config.execution.retries < 0 || config.execution.retries > 10) throw new OtestError('execution.retries must be 0..10');
  if (!['isolated', 'traditional'].includes(config.execution.retryStrategy)) throw new OtestError('invalid execution.retryStrategy');
  if (!['on-first-retry', 'retain-on-failure', 'off'].includes(config.execution.trace)) throw new OtestError('invalid execution.trace');
  if (!['wcag21aa', 'wcag22aa'].includes(config.execution.a11y.standard)) throw new OtestError('invalid execution.a11y.standard');
  if (!config.execution.a11y.colorSchemes.length || !config.execution.a11y.colorSchemes.every(item => ['light', 'dark'].includes(item))) throw new OtestError('invalid execution.a11y.colorSchemes');
  if (!config.execution.a11y.failOnImpact.length || !config.execution.a11y.failOnImpact.every(item => ['minor', 'moderate', 'serious', 'critical'].includes(item))) throw new OtestError('invalid execution.a11y.failOnImpact');
  if (!Array.isArray(config.execution.fullReporters || FULL_REPORTERS)) throw new OtestError('execution.fullReporters must be array');
  resolveReporterPlan(config);
  if (config.readonlyGuard.enabled !== true) throw new OtestError('readonlyGuard.enabled must be true');
  if (config.readonlyGuard.trpc.blockPostMutations !== true) throw new OtestError('readonlyGuard.trpc.blockPostMutations must be true');
  if (!Number.isInteger(config.quarantine.slidingWindowRuns) || config.quarantine.slidingWindowRuns < 1 || config.quarantine.slidingWindowRuns > 100) throw new OtestError('quarantine.slidingWindowRuns must be 1..100');
  if (!Number.isFinite(config.quarantine.flakeRateThreshold) || config.quarantine.flakeRateThreshold < 0 || config.quarantine.flakeRateThreshold > 1) throw new OtestError('quarantine.flakeRateThreshold must be 0..1');
  if (!Number.isInteger(config.quarantine.slaDays) || config.quarantine.slaDays < 1 || config.quarantine.slaDays > 30) throw new OtestError('quarantine.slaDays must be 1..30');
  if (!Number.isInteger(config.lanes.lane2MaxCliSteps) || config.lanes.lane2MaxCliSteps < 1 || config.lanes.lane2MaxCliSteps > 10) throw new OtestError('lanes.lane2MaxCliSteps must be 1..10');
  if (config.lanes.lane3RequireExplicitFlag !== true) throw new OtestError('lanes.lane3RequireExplicitFlag must be true');
  if (!Number.isInteger(config.lanes.maxRounds) || config.lanes.maxRounds < 1 || config.lanes.maxRounds > 30) throw new OtestError('lanes.maxRounds must be 1..30');
  for (const key of ['devtoolsMcpFlags', 'playwrightMcpFlags', 'allowedUrlPatterns']) if (!config.lanes[key].every(item => typeof item === 'string')) throw new OtestError(`lanes.${key} must contain strings`);
  for (const key of ['authStatePath']) if (config.target[key]) resolveInsideRoot(root, config.target[key]);
  if (config.quarantine.registryPath) resolveInsideRoot(root, config.quarantine.registryPath);
  if (config.defectBridge.dedupLedgerPath) resolveInsideRoot(root, config.defectBridge.dedupLedgerPath);
  return config;
}

export function sanitizeUrl(value) {
  try { const url = new URL(value); return url.origin + url.pathname; }
  catch { return String(value).split(/[?#]/)[0].replace(/^([a-z][a-z0-9+.-]*:\/\/)[^@/]*@/i, '$1'); }
}

export async function createRunDir(root) {
  const runId = `run-${new Date().toISOString().replace(/[-:.TZ]/g, '')}-${randomBytes(4).toString('hex')}`;
  const dir = resolveInsideRoot(root, `.onepress/otest-runs/${runId}`);
  await mkdir(dir, { recursive: true });
  return { runId, dir };
}

export async function initProject(root, force = false) {
  root = resolve(root);
  const files = ['otest.config.json', 'contracts/example.contract.ts', 'playwright.config.ts', 'tests/otest/fixtures.ts', 'tests/otest/guard.spec.ts', 'tests/otest/seed.spec.ts', 'tests/otest/smoke/smoke.spec.ts', 'tests/otest/a11y/smoke.spec.ts'];
  const targets = files.map(rel => rel === 'otest.config.json' ? join(root, '.onepress/otest/otest.config.json') : rel === 'playwright.config.ts' ? join(root, rel) : join(root, rel.startsWith('tests/') ? rel : `.onepress/otest/${rel}`));
  if (!force) {
    const conflicts = [];
    for (const target of targets) if (await exists(target)) conflicts.push(target);
    const testDir = join(root, 'tests/otest');
    if (await exists(testDir) && (await readdir(testDir)).length) conflicts.push(testDir);
    if (conflicts.length) throw new OtestError(`already initialized or target exists: ${conflicts.join(', ')}`);
  }
  for (let i = 0; i < files.length; i++) {
    targets[i] = resolveInsideRoot(root, targets[i]);
    await mkdir(dirname(targets[i]), { recursive: true });
    await copyFile(join(TEMPLATES, files[i]), targets[i]);
  }
  const ignorePath = resolveInsideRoot(root, '.gitignore');
  const rules = ['.onepress/otest-runs/', '.onepress/otest/.auth/', 'test-results/', 'playwright-report/'];
  let ignore = await exists(ignorePath) ? await readFile(ignorePath, 'utf8') : '';
  const nl = String.fromCharCode(10);
  const lines = ignore.split(nl).map(line => line.endsWith(String.fromCharCode(13)) ? line.slice(0, -1) : line);
  for (const rule of rules) if (!lines.includes(rule)) ignore += `${ignore && !ignore.endsWith(nl) ? nl : ''}${rule}${nl}`;
  await writeFile(ignorePath, ignore);
  await mkdir(join(root, '.onepress/otest'), { recursive: true });
  await writeFile(resolveInsideRoot(root, '.onepress/otest/quarantine.json'), JSON.stringify({ tests: {} }, null, 2));
  await writeFile(resolveInsideRoot(root, '.onepress/otest/defect-ledger.json'), JSON.stringify({ defects: [] }, null, 2));
  return { initialized: true, files };
}

function compareVersions(a, b) {
  const pa = String(a).split('.').map(Number), pb = String(b).split('.').map(Number);
  for (let i = 0; i < 3; i++) if ((pa[i] || 0) !== (pb[i] || 0)) return (pa[i] || 0) - (pb[i] || 0);
  return 0;
}

export function classifyPlaywright(version) {
  const v = String(version).trim().replace(/^Version\s+/i, '').replace(/^v/, '').match(/^\d+\.\d+\.\d+/)?.[0] || '0.0.0';
  return { version: v, trace: compareVersions(v, '1.59.0') >= 0, traceCli: false, browser: false, isolation: compareVersions(v, '1.62.0') >= 0 ? 'isolated' : 'traditional', preprocess: compareVersions(v, '1.62.0') >= 0, indexedDB: false, opfs: false, webmcp: false, lane2: compareVersions(v, '1.59.0') >= 0 };
}

export function capabilityMatrix(nodeVersion, playwrightVersion) {
  const nodeOk = compareVersions(nodeVersion, '22.0.0') >= 0;
  return { ok: nodeOk, node: nodeVersion, playwright: classifyPlaywright(playwrightVersion) };
}

const capabilityCache = new Map();
export async function detectCapabilities(cwd = process.cwd(), exec = spawnSync) {
  cwd = resolve(cwd);
  if (!capabilityCache.has(cwd)) {
    const probe = exec('npx', ['--no-install', 'playwright', '--version'], { cwd, encoding: 'utf8', timeout: 5000 });
    const trace = exec('npx', ['--no-install', 'playwright', 'show-trace', '--help'], { cwd, encoding: 'utf8', timeout: 5000 });
    const capabilities = capabilityMatrix(process.versions.node, probe.stdout?.trim() || '0.0.0');
    capabilities.playwright.traceCli = trace.status === 0;
    capabilityCache.set(cwd, capabilities);
  }
  return capabilityCache.get(cwd);
}

export function applyBrowserProbe(capabilities, probe) {
  const next = structuredClone(capabilities);
  for (const key of ['browser', 'indexedDB', 'opfs', 'webmcp']) if (typeof probe?.[key] === 'boolean') next.playwright[key] = probe[key];
  next.playwright.probe = 'runtime';
  return next;
}

export async function preflight(cwd, config, dependencies = {}) {
  cwd = resolve(cwd);
  const exec = dependencies.exec || spawnSync;
  let capabilities = await detectCapabilities(cwd, exec);
  if (!capabilities.ok) throw new OtestError('Node 22+ is required');
  if (!await exists(join(cwd, 'tests/otest'))) throw new OtestError('no tests/otest suite; run /otest-init');
  if (!config?.target?.baseUrlEnv) throw new OtestError('target.baseUrlEnv is required');
  const configPath = config.__path || join(cwd, '.onepress/otest/otest.config.json');
  const list = exec('npx', ['--no-install', 'playwright', 'test', '--config', join(cwd, 'playwright.config.ts'), '--list', '--reporter=json'], { cwd, encoding: 'utf8', env: { ...process.env, OTEST_CONFIG_PATH: configPath, OTEST_ENV: config.target.environment } });
  if (list.status !== 0) throw new OtestError(`playwright preflight failed: ${(list.stderr || list.stdout || '').slice(0, 500)}`);
  let listed;
  try { listed = JSON.parse(list.stdout.slice(list.stdout.indexOf('{'), list.stdout.lastIndexOf('}') + 1)); }
  catch { throw new OtestError('playwright preflight returned invalid test discovery JSON'); }
  const discoveredFiles = [];
  const visit = node => {
    if (!node || typeof node !== 'object') return;
    if (typeof node.file === 'string') discoveredFiles.push(node.file);
    for (const key of ['suites', 'tests', 'children']) if (Array.isArray(node[key])) for (const child of node[key]) visit(child);
  };
  visit(listed);
  if (!discoveredFiles.length) throw new OtestError('playwright preflight discovered no tests');
  for (const file of new Set(discoveredFiles)) {
    const rel = relative(cwd, resolve(cwd, file)).replace(/\\/g, '/');
    if (rel.startsWith('../') || isAbsolute(rel) || !rel.startsWith('tests/otest/')) throw new OtestError(`playwright preflight discovered test outside tests/otest: ${file}`);
  }
  const script = `import('playwright').then(async ({ chromium }) => { const browser = await chromium.launch({ headless: true }); try { const page = await browser.newPage(); console.log(JSON.stringify(await page.evaluate(() => ({ browser: true, indexedDB: typeof indexedDB !== 'undefined', opfs: !!navigator.storage?.getDirectory, webmcp: !!document.modelContext || !!navigator.modelContext })))); } finally { await browser.close(); } }).catch(error => { console.error(error.message); process.exit(2); });`;
  const browser = exec(process.execPath, ['--input-type=module', '-e', script], { cwd, encoding: 'utf8', timeout: 20000 });
  if (browser.status !== 0) throw new OtestError(`browser preflight failed: ${(browser.stderr || browser.stdout || '').slice(0, 500)}`);
  let probe;
  try { probe = JSON.parse(browser.stdout.trim().split(/\r?\n/).at(-1)); } catch { throw new OtestError('browser preflight returned invalid capability data'); }
  capabilities = applyBrowserProbe(capabilities, probe);
  capabilityCache.set(cwd, capabilities);
  return { ok: true, capabilities };
}

function globToRegExp(pattern) {
  let out = '^';
  for (let i = 0; i < pattern.length; i++) {
    const char = pattern[i];
    if (char === '*' && pattern[i + 1] === '*') {
      if (pattern[i + 2] === '/') { out += '(?:.*/)?'; i += 2; }
      else { out += '.*'; i++; }
    } else if (char === '*') out += '[^/]*';
    else out += char.replace(/[.+?^${}()|[\]\\]/g, '\\$&');
  }
  return new RegExp(out + '$');
}

function matchesEndpoint(url, patterns = []) {
  let candidate = url;
  try { const parsed = new URL(url); candidate = parsed.origin + parsed.pathname; } catch { /* use raw value */ }
  return patterns.some(pattern => globToRegExp(pattern).test(candidate));
}

export function parseGraphQL(body, config = {}) {
  const text = String(body || '').trim();
  if (text && !text.startsWith('{') && !text.startsWith('[')) return { operation: graphQLOperation({ query: text }, config) };
  let parsed;
  try { parsed = JSON.parse(body); } catch { return { operation: 'unknown' }; }
  if (Array.isArray(parsed)) return parsed.length && parsed.every(item => isReadOnlyGraphQL(item, config)) ? { operation: 'query' } : { operation: 'unknown' };
  return { operation: graphQLOperation(parsed, config) };
}

function graphQLOperation(value, config) {
  if (!value || typeof value !== 'object') return 'unknown';
  const hash = value.extensions?.persistedQuery?.sha256Hash;
  if (hash) return (config.persistedQueryReadAllowlist || []).includes(hash) ? 'query' : 'unknown';
  if (typeof value.query !== 'string') return 'unknown';
  const doc = value.query;
  const operations = [...doc.matchAll(/(^|[\s{])(query|mutation|subscription)(?:\s+([_A-Za-z][_0-9A-Za-z]*))?/g)].map(match => ({ type: match[2], name: match[3] }));
  if (!operations.length && /^\s*\{/.test(doc)) operations.push({ type: 'query', name: undefined });
  if (!operations.length) return 'unknown';
  let selected;
  if (value.operationName) selected = operations.find(op => op.name === value.operationName);
  else if (operations.length === 1) selected = operations[0];
  else return 'unknown';
  if (!selected) return 'unknown';
  if (selected.type === 'mutation' && config.blockMutations !== false) return 'mutation';
  if (selected.type === 'subscription' && config.blockSubscriptions !== false) return 'subscription';
  if (selected.type === 'query' && config.allowQueryOperations === false) return 'unknown';
  return selected.type;
}

function isReadOnlyGraphQL(value, config) { return graphQLOperation(value, config) === 'query'; }

function isReadOnlyTRPC(url, allowlist = [], blockPostMutations = true) {
  const procedures = new URL(url).pathname.split('/').pop()?.split(',') || [];
  return procedures.length > 0 && procedures.every(name => allowlist.includes(name) && (!blockPostMutations || !/(?:save|update|delete|create|remove|set|mutate)/i.test(name)));
}

export function classifyRequest(request, config) {
  const method = String(request.method || 'GET').toUpperCase();
  const url = request.url || '';
  const guard = config.readonlyGuard || {};
  let parsedUrl;
  try { parsedUrl = new URL(url); } catch { return { allow: false, protocol: 'invalid-url' }; }
  const expectedOrigin = process.env.OTEST_TARGET_ORIGIN || config.target?.origin;
  const endpointPatterns = [...(guard.graphql?.endpoints || []), ...(guard.trpc?.endpoints || [])];
  const matchingPatterns = endpointPatterns.filter(pattern => matchesEndpoint(url, [pattern]));
  const originAllowed = matchingPatterns.some(pattern => { if (!/^https?:\/\//.test(pattern)) return false; try { return new URL(pattern.replace(/\*\*/g, 'x')).origin === parsedUrl.origin; } catch { return false; } });
  if (expectedOrigin && parsedUrl.origin !== expectedOrigin && !originAllowed) return { allow: false, protocol: 'cross-origin' };
  if (matchesEndpoint(url, guard.graphql?.endpoints || ['**/graphql'])) {
    const body = request.body || parsedUrl.searchParams.get('query') || '';
    const operation = parseGraphQL(body, guard.graphql || {}).operation;
    return { allow: operation === 'query', protocol: 'graphql', operation };
  }
  if (matchesEndpoint(url, guard.trpc?.endpoints || ['**/api/trpc/**'])) {
    const allow = method === 'GET' || (method === 'POST' && isReadOnlyTRPC(url, guard.trpc?.readOnlyProcedures || [], guard.trpc?.blockPostMutations !== false));
    return { allow, protocol: 'trpc' };
  }
  const safeMethods = new Set((guard.allowedMethods || ['GET', 'HEAD', 'OPTIONS']).filter(item => ['GET', 'HEAD', 'OPTIONS'].includes(item)));
  if (safeMethods.has(method)) return { allow: true, protocol: 'rest' };
  if (method === 'POST' && (guard.allowPostPaths || []).includes(parsedUrl.pathname)) {
    const allow = config.target?.environment === 'staging';
    return { allow, protocol: 'rest-allowlist' };
  }
  return { allow: false, protocol: 'rest' };
}

export function createGuardContext(config) { return config.readonlyGuard?.blockServiceWorkers === false ? {} : { serviceWorkers: 'block' }; }

async function persistGuardState(path, state) {
  if (!path) return;
  await mkdir(dirname(path), { recursive: true });
  await writeFile(path, JSON.stringify(state));
}

export async function aggregateGuardStates(dir) {
  const state = { blockedWrites: 0, events: [] };
  if (!await exists(dir)) return state;
  for (const entry of await readdir(dir)) {
    if (!entry.startsWith('guard-state.') || !entry.endsWith('.json')) continue;
    try { const part = JSON.parse(await readFile(join(dir, entry), 'utf8')); state.blockedWrites += part.blockedWrites || 0; state.events.push(...(part.events || [])); } catch { /* ignore incomplete worker shard */ }
  }
  return state;
}

export async function collectTraceFiles(dir) {
  if (!await exists(dir)) return [];
  const files = [];
  async function walk(current) {
    for (const entry of await readdir(current, { withFileTypes: true })) {
      const path = join(current, entry.name);
      if (entry.isDirectory()) await walk(path);
      else if (entry.isFile() && entry.name.endsWith('.zip')) files.push(path);
    }
  }
  await walk(dir);
  return files.sort();
}

async function alignPacketWithSarif(runDir, packet) {
  let sarif;
  try { sarif = JSON.parse(await readFile(join(runDir, 'results.sarif'), 'utf8')); } catch { throw new OtestError('trace/sarif evidence missing'); }
  const results = (sarif.runs || []).flatMap(run => run.results || []);
  if (results.some(item => item.partialFingerprints?.primaryLocationLineHash === packet.fingerprint)) return packet;
  const candidates = results.filter(item => item.ruleId === packet.rule_id && item.locations?.[0]?.physicalLocation?.artifactLocation?.uri === packet.spec_path);
  const messageMatches = candidates.filter(item => packet.errors?.some(error => String(item.message?.text || '').includes(error)));
  const candidateFingerprints = new Set(candidates.map(item => item.partialFingerprints?.primaryLocationLineHash).filter(Boolean));
  const messageFingerprints = new Set(messageMatches.map(item => item.partialFingerprints?.primaryLocationLineHash).filter(Boolean));
  const match = candidateFingerprints.size === 1 ? candidates[0] : messageFingerprints.size === 1 ? messageMatches[0] : null;
  if (!match?.partialFingerprints?.primaryLocationLineHash) throw new OtestError('trace/sarif fingerprint mismatch');
  return { ...packet, fingerprint: match.partialFingerprints.primaryLocationLineHash };
}

export async function triageRun(root, runId, config = {}) {
  root = resolve(root);
  if (!RUN_ID.test(runId)) throw new OtestError(`invalid run id: ${runId}`);
  const runDir = resolveInsideRoot(root, `.onepress/otest-runs/${runId}`);
  let run;
  try { run = JSON.parse(await readFile(join(runDir, 'run.json'), 'utf8')); } catch { throw new OtestError('run metadata missing or invalid'); }
  if (run.verdict !== 'FAIL' || run.executed !== true || !Array.isArray(run.failedTests) || !run.failedTests.length) throw new OtestError('triage requires an executed FAIL run');
  const traces = await collectTraceFiles(join(runDir, 'traces'));
  if (!traces.length) throw new OtestError('trace missing');
  const packetPath = join(runDir, 'failure-packets/packet.json');
  const maxActions = config.lanes?.lane2MaxCliSteps || 10;
  let lastError;
  for (const tracePath of traces) {
    try {
      const packet = await alignPacketWithSarif(runDir, await validateTracePacket({ tracePath, maxActions }));
      if (packet.flaky !== false) throw new OtestError('flaky evidence is not eligible for triage');
      await mkdir(dirname(packetPath), { recursive: true });
      await writeFile(packetPath, JSON.stringify(packet, null, 2));
      return { run_id: runId, packet, trace_path: tracePath };
    } catch (error) { lastError = error; }
  }
  throw lastError || new OtestError('trace validation failed');
}

const CRC_TABLE = Array.from({ length: 256 }, (_, index) => {
  let value = index;
  for (let bit = 0; bit < 8; bit++) value = (value >>> 1) ^ (value & 1 ? 0xedb88320 : 0);
  return value >>> 0;
});

function crc32(buffer) {
  let crc = 0xffffffff;
  for (const byte of buffer) crc = (crc >>> 8) ^ CRC_TABLE[(crc ^ byte) & 0xff];
  return (crc ^ 0xffffffff) >>> 0;
}

export async function readTraceZip(tracePath) {
  if (!tracePath || !await exists(tracePath)) throw new OtestError('trace missing');
  const handle = await readFile(tracePath);
  if (handle.length < 22 || handle.subarray(0, 4).toString('hex') !== '504b0304') throw new OtestError('trace is not a valid zip');
  const signature = Buffer.from('504b0506', 'hex');
  let eocd = handle.length - 22;
  while (eocd >= Math.max(0, handle.length - 22 - 65535) && !handle.subarray(eocd, eocd + 4).equals(signature)) eocd--;
  if (eocd < 0 || eocd + 22 + handle.readUInt16LE(eocd + 20) !== handle.length) throw new OtestError('trace zip end record missing');
  if (handle.readUInt16LE(eocd + 4) !== 0 || handle.readUInt16LE(eocd + 6) !== 0) throw new OtestError('multi-disk trace zip unsupported');
  const entries = handle.readUInt16LE(eocd + 10);
  const centralSize = handle.readUInt32LE(eocd + 12);
  const centralOffset = handle.readUInt32LE(eocd + 16);
  if (entries < 1 || entries > 10000 || centralOffset + centralSize !== eocd) throw new OtestError('trace zip central directory incomplete');
  if (centralOffset < 4 || centralOffset + centralSize > handle.length) throw new OtestError('trace zip central directory out of bounds');
  const files = [];
  let cursor = centralOffset, localEnd = 0, totalSize = 0;
  for (let index = 0; index < entries; index++) {
    if (cursor + 46 > centralOffset + centralSize || handle.readUInt32LE(cursor) !== 0x02014b50) throw new OtestError('trace zip central entry invalid');
    const flags = handle.readUInt16LE(cursor + 8), method = handle.readUInt16LE(cursor + 10);
    const checksum = handle.readUInt32LE(cursor + 16), compressedSize = handle.readUInt32LE(cursor + 20), size = handle.readUInt32LE(cursor + 24);
    const nameLength = handle.readUInt16LE(cursor + 28), extraLength = handle.readUInt16LE(cursor + 30), commentLength = handle.readUInt16LE(cursor + 32);
    const localOffset = handle.readUInt32LE(cursor + 42);
    if (flags & 1 || ![0, 8].includes(method) || compressedSize === 0xffffffff || size === 0xffffffff) throw new OtestError('trace zip entry unsupported');
    const nameStart = cursor + 46, nameEnd = nameStart + nameLength;
    if (nameEnd + extraLength + commentLength > centralOffset + centralSize) throw new OtestError('trace zip entry name out of bounds');
    const name = handle.subarray(nameStart, nameEnd).toString('utf8');
    if (!name || name.includes('\\') || name.startsWith('/') || name.split('/').includes('..')) throw new OtestError('trace zip entry path invalid');
    if (localOffset + 30 > handle.length || handle.readUInt32LE(localOffset) !== 0x04034b50) throw new OtestError('trace zip local header missing');
    if (handle.readUInt16LE(localOffset + 6) !== flags || handle.readUInt16LE(localOffset + 8) !== method) throw new OtestError('trace zip local header mismatch');
    const localNameLength = handle.readUInt16LE(localOffset + 26), localExtraLength = handle.readUInt16LE(localOffset + 28);
    const dataStart = localOffset + 30 + localNameLength + localExtraLength, dataEnd = dataStart + compressedSize;
    if (dataEnd > centralOffset || handle.subarray(localOffset + 30, localOffset + 30 + localNameLength).toString('utf8') !== name) throw new OtestError('trace zip local entry incomplete');
    if (!(flags & 8) && (handle.readUInt32LE(localOffset + 14) !== checksum || handle.readUInt32LE(localOffset + 18) !== compressedSize || handle.readUInt32LE(localOffset + 22) !== size)) throw new OtestError('trace zip local sizes mismatch');
    const compressed = handle.subarray(dataStart, dataEnd);
    let data;
    try { data = method === 8 ? inflateRawSync(compressed, { maxOutputLength: 512 * 1024 * 1024 }) : compressed; } catch { throw new OtestError('trace zip entry decompression failed'); }
    if (data.length !== size || crc32(data) !== checksum) throw new OtestError('trace zip entry checksum mismatch');
    totalSize += size;
    if (totalSize > 512 * 1024 * 1024) throw new OtestError('trace zip expanded size exceeds limit');
    files.push({ name, data });
    localEnd = Math.max(localEnd, dataEnd);
    cursor = nameEnd + extraLength + commentLength;
  }
  if (cursor !== centralOffset + centralSize || localEnd > centralOffset) throw new OtestError('trace zip directory overlap');
  return files;
}

export async function rebuildFailurePacket(entries, maxActions = 10) {
  const actions = [], errors = [], stacks = [];
  for (const entry of entries.filter(item => item.name.endsWith('.trace'))) {
    for (const line of entry.data.toString('utf8').split(/\r?\n/).filter(Boolean)) {
      let event;
      try { event = JSON.parse(line); } catch { continue; }
      if (event.type === 'before' && event.apiName && actions.length < maxActions) actions.push(safeLabel(event.apiName, 'trace-action'));
      if (event.type === 'after' && event.error) {
        const message = typeof event.error === 'string' ? event.error : event.error.message;
        const stack = typeof event.error === 'string' ? event.error : event.error.stack;
        if (message) errors.push(String(message));
        if (stack) stacks.push(String(stack));
      }
    }
  }
  if (!errors.length) throw new OtestError('trace contains no failure evidence');
  const spec = stacks.join('\n').match(/(?:tests|pack|src)\/[^:\n]+\.(?:[cm]?[jt]s|[jt]sx)/)?.[0] || 'tests/otest/unknown.spec.ts';
  const frames = stacks.join('\n').split(/\r?\n/).filter(line => /^\s*at\s/.test(line)).slice(0, 3);
  const packet = await buildFailurePacket({ severity: 'P1', flaky: false, errors, actions });
  packet.spec_path = spec;
  packet.rule_id = 'otest/assertion';
  packet.fingerprint = fingerprint({ spec_path: spec, rule_id: packet.rule_id, normalized_error_msg: errors.slice(0, 3).join(' | '), top3_app_frames: frames });
  packet.rebuilt = true;
  return packet;
}

export async function validateTracePacket({ tracePath, packetPath, maxActions = 10 }) {
  const entries = await readTraceZip(tracePath);
  if (!entries.some(entry => entry.name.endsWith('.trace'))) throw new OtestError('trace contains no trace events');
  if (packetPath && await exists(packetPath)) {
    let packet;
    try { packet = JSON.parse(await readFile(packetPath, 'utf8')); } catch { throw new OtestError('invalid failure packet'); }
    if (!packet || typeof packet.flaky !== 'boolean' || typeof packet.fingerprint !== 'string' || !packet.severity) throw new OtestError('invalid failure packet');
    return packet;
  }
  return rebuildFailurePacket(entries, maxActions);
}

const GUARD_CLEANUP = Symbol('onepress.readonlyGuard.cleanup');
const GUARD_RESTORATIONS = Symbol('onepress.readonlyGuard.restorations');
const guardStates = new WeakMap();
const stateContexts = new WeakMap();
const activeGuardStates = new WeakSet();
let activeReadonlyGuards = 0;

export function isReadonlyGuardActive() { return activeReadonlyGuards > 0; }

export const GUARD_BOOTSTRAP_SOURCE = String.raw`
import { createRequire } from 'node:module';
import { pathToFileURL } from 'node:url';
const require = createRequire(pathToFileURL(process.cwd() + '/'));
const playwrightModules = [];
try { playwrightModules.push(require('playwright')); } catch (error) { if (error.code !== 'MODULE_NOT_FOUND') throw error; }
const requireFromTest = createRequire(require.resolve('@playwright/test'));
playwrightModules.push(requireFromTest('playwright'));
const kernel = await import(pathToFileURL(process.cwd() + '/scripts/onepress-otest.mjs').href);
if (typeof kernel.isReadonlyGuardActive !== 'function') throw new Error('readonly guard kernel is unavailable');
const methods = ['launch', 'launchPersistentContext', 'launchServer', 'connect', 'connectOverCDP', '_connect'];
const patchedPrototypes = new Set();
for (const playwright of playwrightModules) {
  for (const browserType of [playwright.chromium, playwright.firefox, playwright.webkit]) {
    if (!browserType) continue;
    const prototype = Object.getPrototypeOf(browserType);
    if (patchedPrototypes.has(prototype)) continue;
    patchedPrototypes.add(prototype);
    for (const method of methods) {
      const original = prototype[method];
      if (typeof original !== 'function') continue;
      const wrapped = function (...args) {
        if (kernel.isReadonlyGuardActive()) throw new Error('browser context creation is disabled by readonly guard');
        return Reflect.apply(original, this, args);
      };
      Object.defineProperty(prototype, method, { configurable: true, writable: true, value: wrapped });
    }
  }
}
`;

export function restoreReadonlyGuard(state) {
  if (!state || !activeGuardStates.has(state)) return;
  activeGuardStates.delete(state);
  try {
    const cleanup = state[GUARD_CLEANUP];
    if (typeof cleanup === 'function') cleanup();
  } finally {
    activeReadonlyGuards = Math.max(0, activeReadonlyGuards - 1);
    const context = stateContexts.get(state);
    if (context) guardStates.delete(context);
    stateContexts.delete(state);
  }
}

export function disableApiRequestAccess(context, target) {
  const rawContext = capabilityRaw.get(context) || context;
  const state = guardStates.get(rawContext);
  if (!state) throw new OtestError('readonly guard is not installed');
  if (!target && state.apiAccessDisabled) return;
  state.apiAccessDisabled = true;
  const restorations = state[GUARD_RESTORATIONS];
  const patched = state.apiPatchedRequests || (state.apiPatchedRequests = new WeakSet());
  const forbid = () => { throw new OtestError('API request access is disabled by readonly guard'); };
  const patch = owner => {
    if (!owner) return;
    const request = owner.request;
    if (!request || patched.has(request)) return;
    patched.add(request);
    for (const method of ['post', 'put', 'patch', 'delete', 'fetch']) {
      const own = Object.getOwnPropertyDescriptor(request, method);
      if (own) Object.defineProperty(request, method, { configurable: true, writable: true, value: forbid });
      else request[method] = forbid;
      restorations.push(() => { if (own) Object.defineProperty(request, method, own); else delete request[method]; });
      const prototype = Object.getPrototypeOf(request);
      const inherited = prototype && Object.getOwnPropertyDescriptor(prototype, method);
      if (inherited) {
        Object.defineProperty(prototype, method, { configurable: true, writable: true, value: forbid });
        restorations.push(() => Object.defineProperty(prototype, method, inherited));
      }
    }
  };
  if (target) patch(capabilityRaw.get(target) || target);
  else { patch(rawContext); for (const page of rawContext.pages()) patch(page); }
}

const capabilityStates = new WeakMap();
const capabilityRaw = new WeakMap();
const rawCapabilityStates = new WeakMap();
const browserCapabilityStates = new WeakMap();
const graphStates = new WeakMap();

const graphReturnKinds = {
  page: 'page', context: 'context', frame: 'frame', frames: 'frames', mainFrame: 'frame',
  locator: 'locator', frameLocator: 'frameLocator', response: 'response', request: 'request',
  first: 'locator', last: 'locator', nth: 'locator', childFrames: 'frames', parentFrame: 'frame',
  elementHandle: 'elementHandle', elementHandles: 'elementHandles', $: 'elementHandle', $$: 'elementHandles', ownerFrame: 'frame',
  opener: 'page', newPage: 'page', pages: 'pages', contexts: 'contexts',
  goto: 'response', reload: 'response', goBack: 'response', goForward: 'response', waitForNavigation: 'response',
  waitForResponse: 'response', waitForRequest: 'request', waitForDownload: 'download', waitForFileChooser: 'fileChooser'
};

const eventKindMap = {
  context: { page: 'page', request: 'request', response: 'response', framenavigated: 'frame', requestfailed: 'request', requestfinished: 'request' },
  page: { popup: 'page', close: 'page', crash: 'page', request: 'request', response: 'response', framenavigated: 'frame', download: 'download', filechooser: 'fileChooser', worker: 'worker', serviceworker: 'worker', dialog: 'dialog', console: 'console', requestfailed: 'request', requestfinished: 'request' },
  browser: { context: 'context' }
};

function capabilityForbidden(kind, property) {
  if (typeof property !== 'string') return false;
  if (property.startsWith('_')) return true;
  if ((kind === 'context' || kind === 'page') && property === 'request') return true;
  if (kind === 'context' && property === 'browser') return true;
  if (kind === 'browser' && (property === 'newContext' || property === 'newPage' || property === 'newBrowserCDPSession' || property === 'browserType')) return true;
  if (kind === 'context' && property === 'newCDPSession') return true;
  return ['route', 'unroute', 'unrouteAll'].includes(property);
}

function wrapGraphByKind(value, kind, state) {
  if (value === null || value === undefined || typeof value !== 'object') return value;
  if (Array.isArray(value)) {
    const itemKind = kind === 'frames' ? 'frame' : kind === 'pages' ? 'page' : kind === 'contexts' ? 'context' : kind;
    return value.map(item => wrapGraphByKind(item, itemKind, state));
  }
  if (capabilityStates.has(value) || graphStates.has(value)) return value;
  if (kind === 'page') return createCapabilityProxy(value, 'page', state);
  if (kind === 'context') {
    const existing = rawCapabilityStates.get(value);
    return existing?.contextProxy || createContextCapability(value);
  }
  if (kind === 'browser') return createBrowserCapability(value);
  return createGraphProxy(value, kind, state);
}

function wrapGraphResult(value, kind, state) {
  if (value && typeof value.then === 'function') return value.then(result => wrapGraphByKind(result, kind, state));
  return wrapGraphByKind(value, kind, state);
}

function wrapEventValue(ownerKind, event, value, state) {
  const kind = eventKindMap[ownerKind]?.[event];
  return kind ? wrapGraphByKind(value, kind, state) : value;
}

function wrapListener(ownerKind, event, listener, state) {
  return typeof listener === 'function' ? value => listener(wrapEventValue(ownerKind, event, value, state)) : listener;
}

function wrapWaitForEvent(target, ownerKind, state, event, args) {
  const wrappedArgs = args.map(argument => {
    if (typeof argument === 'function') return value => argument(wrapEventValue(ownerKind, event, value, state));
    if (argument && typeof argument === 'object' && typeof argument.predicate === 'function') return { ...argument, predicate: value => argument.predicate(wrapEventValue(ownerKind, event, value, state)) };
    return argument;
  });
  return target.waitForEvent(event, ...wrappedArgs).then(value => wrapEventValue(ownerKind, event, value, state));
}

function createGraphProxy(raw, kind, state) {
  const proxy = new Proxy(raw, {
    get(target, property) {
      if (state.started && typeof property === 'string' && property.startsWith('_')) throw new OtestError(`Playwright ${kind}.${property} is disabled by readonly guard`);
      const returnKind = graphReturnKinds[property];
      if (returnKind) return (...args) => wrapGraphResult(target[property](...args), returnKind, state);
      if (property === 'waitForEvent') return (event, ...args) => wrapWaitForEvent(target, kind, state, event, args);
      if (['on', 'once', 'addListener'].includes(property)) return (event, listener, ...args) => { target[property](event, wrapListener(kind, event, listener, state), ...args); return proxy; };
      const value = Reflect.get(target, property, target);
      return typeof value === 'function' ? value.bind(target) : value;
    },
    getPrototypeOf(target) { return state.started ? null : Reflect.getPrototypeOf(target); },
    getOwnPropertyDescriptor(target, property) {
      if (state.started && typeof property === 'string' && property.startsWith('_')) throw new OtestError(`Playwright ${kind}.${property} is disabled by readonly guard`);
      return Reflect.getOwnPropertyDescriptor(target, property);
    },
    has(target, property) { return !(state.started && typeof property === 'string' && property.startsWith('_')) && Reflect.has(target, property); },
    ownKeys(target) { const keys = Reflect.ownKeys(target); return state.started ? keys.filter(key => !(typeof key === 'string' && key.startsWith('_'))) : keys; },
    set(target, property, value) { if (state.started) throw new OtestError('Playwright capability mutation is disabled by readonly guard'); return Reflect.set(target, property, value, target); },
    defineProperty(target, property, descriptor) { if (state.started) throw new OtestError('Playwright capability mutation is disabled by readonly guard'); return Reflect.defineProperty(target, property, descriptor); },
    deleteProperty(target, property) { if (state.started) throw new OtestError('Playwright capability mutation is disabled by readonly guard'); return Reflect.deleteProperty(target, property); }
  });
  graphStates.set(proxy, state);
  return proxy;
}

function createCapabilityProxy(raw, kind, state) {
  let proxy;
  const wrapPage = page => wrapGraphByKind(page, 'page', state);
  const wrapContext = context => wrapGraphByKind(context, 'context', state);
  const browserProxy = () => {
    if (state.browserProxy) return state.browserProxy;
    state.browserProxy = createBrowserCapability(raw.browser());
    return state.browserProxy;
  };
  proxy = new Proxy(raw, {
    get(target, property) {
      if (state.started && capabilityForbidden(kind, property)) throw new OtestError(`Playwright ${kind}.${String(property)} is disabled by readonly guard`);
      if (kind === 'context') {
        if (property === 'newPage') return async (...args) => wrapPage(await target.newPage(...args));
        if (property === 'pages') return () => target.pages().map(wrapPage);
        if (property === 'browser') return browserProxy;
        if (property === 'context') return () => proxy;
      }
      if (kind === 'page' && property === 'context') return () => state.contextProxy;
      if (kind === 'browser' && !state.started && (property === 'newContext' || property === 'newPage')) return target[property].bind(target);
      if (property === 'waitForEvent') return (event, ...args) => wrapWaitForEvent(target, kind, state, event, args);
      if (['on', 'once', 'addListener'].includes(property)) return (event, listener, ...args) => { target[property](event, wrapListener(kind, event, listener, state), ...args); return proxy; };
      const returnKind = graphReturnKinds[property];
      if (returnKind) return (...args) => wrapGraphResult(target[property](...args), returnKind, state);
      const value = Reflect.get(target, property, target);
      return typeof value === 'function' ? value.bind(target) : value;
    },
    getPrototypeOf(target) { return state.started ? null : Reflect.getPrototypeOf(target); },
    getOwnPropertyDescriptor(target, property) {
      if (state.started && capabilityForbidden(kind, property)) throw new OtestError(`Playwright ${kind}.${String(property)} is disabled by readonly guard`);
      return Reflect.getOwnPropertyDescriptor(target, property);
    },
    has(target, property) { return !(state.started && capabilityForbidden(kind, property)) && Reflect.has(target, property); },
    ownKeys(target) { const keys = Reflect.ownKeys(target); return state.started ? keys.filter(key => !capabilityForbidden(kind, key)) : keys; },
    set(target, property, value) { if (state.started) throw new OtestError('Playwright capability mutation is disabled by readonly guard'); return Reflect.set(target, property, value, target); },
    defineProperty(target, property, descriptor) { if (state.started) throw new OtestError('Playwright capability mutation is disabled by readonly guard'); return Reflect.defineProperty(target, property, descriptor); },
    deleteProperty(target, property) { if (state.started) throw new OtestError('Playwright capability mutation is disabled by readonly guard'); return Reflect.deleteProperty(target, property); }
  });
  capabilityStates.set(proxy, state);
  capabilityRaw.set(proxy, raw);
  capabilityRaw.set(raw, raw);
  rawCapabilityStates.set(raw, state);
  state.proxy = proxy;
  if (!state.raw) state.raw = raw;
  if (!state.kind) state.kind = kind;
  return proxy;
}

export function createBrowserCapability(browser) {
  const existing = browserCapabilityStates.get(browser);
  if (existing) return existing.proxy;
  const state = { started: false };
  state.proxy = createCapabilityProxy(browser, 'browser', state);
  browserCapabilityStates.set(browser, state);
  return state.proxy;
}

export function createContextCapability(context) {
  const state = { started: false };
  state.contextProxy = createCapabilityProxy(context, 'context', state);
  return state.contextProxy;
}

export function createPageCapability(page, contextProxy) {
  const state = capabilityStates.get(contextProxy);
  if (!state) throw new OtestError('readonly guard context capability proxy is missing');
  if (capabilityStates.has(page)) return page;
  return createCapabilityProxy(page, 'page', state);
}

export function startCapabilityProxy(proxy) {
  const state = capabilityStates.get(proxy);
  if (!state) throw new OtestError('readonly guard capability proxy is missing');
  state.started = true;
  if (state.kind === 'context') {
    const browserState = browserCapabilityStates.get((capabilityRaw.get(state.raw) || state.raw).browser());
    if (browserState) browserState.started = true;
  }
}

export async function installReadonlyGuard(context, config, state = { blockedWrites: 0, events: [] }, statePath) {
  if (config?.readonlyGuard?.enabled !== true) throw new OtestError('readonlyGuard.enabled must be true');
  if (activeGuardStates.has(state)) throw new OtestError('readonly guard state is already active');
  await context.route('**/*', async route => {
    const request = route.request();
    const decision = classifyRequest({ method: request.method(), url: request.url(), body: request.postData() }, config);
    if (decision.allow) return route.continue();
    state.blockedWrites++;
    state.events.push({ method: request.method(), path: new URL(request.url()).pathname, protocol: decision.protocol, rule: decision.operation || 'blocked' });
    await persistGuardState(statePath, state);
    return route.abort('blockedbyclient');
  });

  const restorations = [];
  const forbidGuardMutation = () => { throw new OtestError('readonly guard routes cannot be removed or overridden'); };
  const forbidContextCreation = () => { throw new OtestError('browser context creation is disabled by readonly guard'); };
  const patchPrototype = (prototype, methods, replacement) => {
    if (!prototype) return;
    for (const method of methods) {
      if (typeof prototype[method] !== 'function') continue;
      const own = Object.prototype.hasOwnProperty.call(prototype, method);
      const original = prototype[method];
      Object.defineProperty(prototype, method, { configurable: true, writable: true, value: replacement });
      restorations.push(() => { if (own) Object.defineProperty(prototype, method, { configurable: true, writable: true, value: original }); else delete prototype[method]; });
    }
  };

  patchPrototype(Object.getPrototypeOf(context), ['route', 'unroute', 'unrouteAll', 'newCDPSession'], forbidGuardMutation);
  patchPrototype(Object.getPrototypeOf(context.browser()), ['newContext', 'newPage', 'newBrowserCDPSession'], forbidContextCreation);
  patchPrototype(Object.getPrototypeOf(context.browser().browserType()), ['launch', 'launchPersistentContext', 'launchServer', 'connect', 'connectOverCDP'], forbidContextCreation);
  context.unrouteAll = forbidGuardMutation;
  context.unroute = forbidGuardMutation;
  context.route = forbidGuardMutation;
  const routesDescriptor = Object.getOwnPropertyDescriptor(context, '_routes');
  if (Array.isArray(context._routes)) {
    const routes = context._routes;
    const mutators = new Set(['push', 'pop', 'shift', 'unshift', 'splice', 'sort', 'reverse', 'copyWithin', 'fill']);
    const guardedRoutes = new Proxy(routes, {
      set: forbidGuardMutation,
      deleteProperty: forbidGuardMutation,
      defineProperty: forbidGuardMutation,
      get(target, property, receiver) {
        if (mutators.has(property)) return forbidGuardMutation;
        const value = Reflect.get(target, property, receiver);
        return typeof value === 'function' ? value.bind(target) : value;
      }
    });
    Object.defineProperty(context, '_routes', { configurable: true, writable: false, value: guardedRoutes });
    restorations.push(() => { if (routesDescriptor) Object.defineProperty(context, '_routes', routesDescriptor); else delete context._routes; });
  }

  const protectedPages = new WeakSet();
  const protectPage = page => {
    if (!page || protectedPages.has(page)) return;
    protectedPages.add(page);
    patchPrototype(Object.getPrototypeOf(page), ['route', 'unroute', 'unrouteAll'], forbidGuardMutation);
    page.route = forbidGuardMutation;
    page.unrouteAll = forbidGuardMutation;
    page.unroute = forbidGuardMutation;
    if (state.apiAccessDisabled) disableApiRequestAccess(context, page);
  };
  for (const page of context.pages()) protectPage(page);
  context.on('page', protectPage);
  state[GUARD_RESTORATIONS] = restorations;
  state[GUARD_CLEANUP] = () => { for (const restore of restorations.reverse()) restore(); };
  activeReadonlyGuards++;
  activeGuardStates.add(state);
  guardStates.set(context, state);
  stateContexts.set(state, context);
  return state;
}

export function validateContract(response, schema) {
  const result = schema.safeParse(response);
  return result.success ? { success: true, data: result.data } : { success: false, issues: result.error.issues };
}

export function summarizeA11y(violations) {
  const failed = violations.some(item => ['critical', 'serious'].includes(item.impact));
  return { failed, violations };
}

export async function readCTRF(input) {
  let report;
  try { report = typeof input === 'string' ? JSON.parse(await readFile(input, 'utf8')) : input; } catch (error) { throw new OtestError(`invalid CTRF report: ${error.message}`); }
  const results = report?.results;
  if (report?.reportFormat !== 'CTRF' || !/^\d+\.\d+\.\d+$/.test(report?.specVersion || '')) throw new OtestError('invalid CTRF report: reportFormat/specVersion required');
  if (!results || !Array.isArray(results.tests) || results.tests.length === 0) throw new OtestError('invalid CTRF report: non-empty tests required');
  if (!results.tool || typeof results.tool.name !== 'string' || !results.tool.name || !results.summary || typeof results.summary !== 'object') throw new OtestError('invalid CTRF report: tool/summary required');
  for (const key of ['tests', 'passed', 'failed', 'skipped', 'pending', 'other', 'start', 'stop']) if (!Number.isInteger(results.summary[key]) || results.summary[key] < 0) throw new OtestError(`invalid CTRF report: summary.${key}`);
  if (results.summary.stop < results.summary.start) throw new OtestError('invalid CTRF report: summary timing');
  const tests = results.tests;
  const validStatuses = new Set(['passed', 'failed', 'skipped', 'pending', 'other']);
  if (tests.some(item => !item || typeof item.name !== 'string' || !item.name || !validStatuses.has(item.status) || !Number.isInteger(item.duration) || item.duration < 0)) throw new OtestError('invalid CTRF report: test name/status/duration');
  if (tests.some(item => item.filePath !== undefined && typeof item.filePath !== 'string')) throw new OtestError('invalid CTRF report: filePath');
  if (tests.some(item => item.retries !== undefined && (!Number.isInteger(item.retries) || item.retries < 0))) throw new OtestError('invalid CTRF report: retries');
  const counts = Object.fromEntries([...validStatuses].map(status => [status, tests.filter(item => item.status === status).length]));
  for (const status of validStatuses) if (results.summary[status] !== counts[status]) throw new OtestError(`invalid CTRF report: summary.${status} count mismatch`);
  if (results.summary.tests !== tests.length) throw new OtestError('invalid CTRF report: summary.tests count mismatch');
  const flaky = tests.filter(item => item.flaky === true).length;
  if (results.summary.flaky !== undefined && results.summary.flaky !== flaky) throw new OtestError('invalid CTRF report: summary.flaky count mismatch');
  if (tests.every(item => item.status === 'skipped' || item.status === 'pending')) throw new OtestError('invalid CTRF report: no executed tests');
  return { total: tests.length, passed: counts.passed, failed: counts.failed, flaky };
}

export function buildSARIF(results) {
  return { $schema: 'https://json.schemastore.org/sarif-2.1.0.json', version: '2.1.0', runs: [{ tool: { driver: { name: 'onepress-otest', rules: [] } }, results: results.map(item => ({ ruleId: item.ruleId, message: { text: redactText(item.message) }, locations: [{ physicalLocation: { artifactLocation: { uri: item.uri } } }], partialFingerprints: { primaryLocationLineHash: item.fingerprint } })) }] };
}

export function redactText(value) {
  return String(value ?? '')
    .replace(/authorization\s*[:=]\s*bearer\s+[A-Za-z0-9._~+/-]+/gi, 'Authorization: [redacted]')
    .replace(/(authorization|cookie|set-cookie)\s*[:=]\s*[^\s,;]+/gi, '$1: [redacted]')
    .replace(/Bearer\s+[A-Za-z0-9._~+/-]+/gi, 'Bearer [redacted]')
    .replace(/(token|password|secret)=([^\s&]+)/gi, '$1=[redacted]');
}

function safeLabel(value, fallback) {
  const text = redactText(value);
  if (/secret|password|authorization|cookie|page text|response body|request body|[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}|\{[^}]*\}|<html/i.test(text)) return fallback;
  return text.slice(0, 300);
}

function safeEvidenceText(value) {
  const text = redactText(value);
  const sensitive = text.search(/page text|response body|request body|[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}|\{[^}]*\}|<html/i);
  return (sensitive >= 0 ? text.slice(0, sensitive) : text).replace(/[;,\s]+$/, '').slice(0, 300) || 'redacted-test-failure';
}

function safeFilePath(value, root, fallback = 'tests/otest/redacted.spec.ts') {
  let path = String(value || fallback).replace(/\\/g, '/');
  if (isAbsolute(path)) path = relative(resolve(root), path);
  if (!path || path.startsWith('..') || isAbsolute(path)) path = fallback;
  return safeLabel(path, fallback);
}

export function normalizeTestResults(tests, root = process.cwd()) {
  return (tests || []).map(item => {
    let ruleId = item.ruleId;
    let count = Number(item.a11yViolations) || 0;
    let a11yRules = [];
    const attachment = (item.attachments || []).find(entry => entry.name === 'axe-violations');
    if (attachment?.body) {
      try {
        const violations = JSON.parse(Buffer.from(attachment.body, 'base64').toString('utf8'));
        if (!Array.isArray(violations)) throw new Error('not an array');
        const counts = new Map();
        for (const violation of violations) if (typeof violation?.id === 'string' && /^[a-z0-9-]+$/i.test(violation.id)) counts.set(violation.id, (counts.get(violation.id) || 0) + 1);
        a11yRules = [...counts].map(([id, total]) => ({ ruleId: `axe/${id}`, count: total }));
        if (a11yRules.length) { ruleId = a11yRules[0].ruleId; count = violations.length; }
      } catch { /* malformed attachments are not evidence */ }
    }
    if (!ruleId) {
      const match = String(item.message || '').match(/axe\/([a-z0-9-]+):(\d+)/i);
      if (match) { ruleId = `axe/${match[1]}`; count = Number(match[2]); a11yRules = [{ ruleId, count }]; }
    }
    return { ...item, name: safeLabel(item.name, 'redacted-test'), message: item.message === undefined ? undefined : safeLabel(item.message, 'redacted-test-failure'), filePath: safeFilePath(item.filePath || item.file, root), ruleId, a11yViolations: count, a11yRules };
  });
}

export function sanitizeCTRF(report, root = process.cwd()) {
  const tests = normalizeTestResults(report.results.tests, root).map(item => {
    const standard = Object.fromEntries(Object.entries(item).filter(([key, value]) => ['name','status','flaky','retries','duration','start','stop','filePath'].includes(key) && (typeof value !== 'string' || value.length < 500)));
    const otest = { ruleId: item.ruleId, message: item.message, a11yViolations: item.a11yViolations, a11yRules: item.a11yRules };
    if (otest.ruleId || otest.message || otest.a11yViolations || otest.a11yRules.length) standard.extra = { otest };
    return standard;
  });
  const summary = Object.fromEntries(['tests','passed','failed','skipped','pending','other','flaky','start','stop','duration'].filter(key => report.results.summary[key] !== undefined).map(key => [key, report.results.summary[key]]));
  const tool = { name: safeLabel(report.results.tool.name, 'playwright') };
  if (typeof report.results.tool.version === 'string') tool.version = safeLabel(report.results.tool.version, 'unknown');
  return { reportFormat: report.reportFormat, specVersion: report.specVersion, results: { tool, summary, tests } };
}

export function serializePlaywrightLog(result) {
  return { exitCode: result.status ?? 2, signal: result.signal || null, error: result.error ? safeLabel(result.error.message, 'playwright-runtime-error') : null };
}

export async function assertGuardWired(root) {
  root = resolve(root);
  const files = [];
  async function walk(dir) {
    for (const entry of await readdir(dir, { withFileTypes: true })) {
      const path = join(dir, entry.name);
      if (entry.isDirectory()) await walk(path);
      else if (/\.(spec|test)\.(?:[cm]?[jt]s|[jt]sx)$/.test(entry.name)) files.push(path);
    }
  }
  await walk(join(root, 'tests/otest'));
  if (!files.length) throw new OtestError('no Otest specs found');

  const extensions = ['', '.ts', '.tsx', '.js', '.jsx', '.mts', '.cts', '.mjs', '.cjs'];
  const trustedFixture = resolve(root, 'tests/otest/fixtures');
  const trustedKernel = resolve(root, 'scripts/onepress-otest.mjs');
  const canonicalFixture = resolve(root, 'tests/otest/fixtures.ts');
  const canonicalFixtureBytes = await readFile(join(TEMPLATES, 'tests/otest/fixtures.ts'));
  const stripComments = text => text.replace(/\/\*[\s\S]*?\*\//g, '').replace(/(^|[^:])\/\/.*$/gm, '$1');
  const decodeModuleSpecifier = value => value.replace(/\\(?:u\{([0-9a-fA-F]+)\}|u([0-9a-fA-F]{4})|x([0-9a-fA-F]{2})|([\\'"`]))/g, (_match, codePoint, unicode, hex, simple) => {
    if (codePoint) return String.fromCodePoint(parseInt(codePoint, 16));
    if (unicode) return String.fromCharCode(parseInt(unicode, 16));
    if (hex) return String.fromCharCode(parseInt(hex, 16));
    return simple;
  });
  const moduleSpecifiers = text => [...text.matchAll(/\b(?:import|export)\s+(?:[^'";]*?\s+from\s*)?['"]([^'"]+)['"]/g)].map(match => decodeModuleSpecifier(match[1]));
  const isPlaywrightFactory = specifier => /^(?:playwright|playwright-core)(?:\/|$)/.test(specifier);
  async function resolveModule(importer, specifier) {
    if (!specifier.startsWith('.')) return null;
    const base = resolve(dirname(importer), specifier);
    const candidates = [base, ...extensions.slice(1).map(extension => base + extension), ...extensions.slice(1).map(extension => join(base, `index${extension}`))];
    for (const candidate of candidates) {
      if (!await exists(candidate)) continue;
      try { if (!(await stat(candidate)).isFile()) continue; } catch { continue; }
      return resolveInsideRoot(root, candidate);
    }
    return null;
  }
  function isTrustedFixture(path) {
    return path?.startsWith(trustedFixture) && extensions.includes(path.slice(trustedFixture.length));
  }

  const scanned = new Set();
  async function scanModule(file, isSpec = false) {
    if (scanned.has(file)) return;
    scanned.add(file);
    if (file === canonicalFixture || file === trustedKernel) return;
    const text = stripComments(await readFile(file, 'utf8'));
    if (/\b(?:import\s*\(|require\s*(?:\(|\.\s*resolve\s*\()|createRequire\s*\(|process\s*\.\s*getBuiltinModule\s*\(|module\s*\.\s*require\s*\(|eval\s*\(|Function\s*\()/.test(text)) throw new OtestError(`indirect module loading forbidden: ${file}`);
    for (const specifier of moduleSpecifiers(text)) {
      if (isPlaywrightFactory(specifier)) throw new OtestError(`Playwright browser factory import forbidden: ${file}`);
      if (!isSpec && specifier === '@playwright/test') throw new OtestError(`base test import forbidden in helper: ${file}`);
      const resolved = await resolveModule(file, specifier);
      if (resolved) await scanModule(resolved);
    }
    if (/\b(?:unrouteAll|unroute)\s*\(/.test(text) || /\b(?:context|page)\s*\.\s*route\s*\(/.test(text)) throw new OtestError(`readonly guard route mutation forbidden: ${file}`);
    if (/\b_routes\b/.test(text)) throw new OtestError(`readonly guard internal route state forbidden: ${file}`);
    if (/\b(?:context|page)\s*(?:\.\s*request|\[\s*['"]request['"]\s*\])/.test(text) || /\{\s*request\s*\}\s*=\s*(?:context|page)\b/.test(text)) throw new OtestError(`API request fixture forbidden: ${file}`);
  }

  let hasRuntimeProbe = false;
  for (const file of files) {
    const text = stripComments(await readFile(file, 'utf8'));
    const specifiers = moduleSpecifiers(text);
    if (specifiers.includes('@playwright/test') || /\b(?:import\s*\(|require\s*(?:\(|\.\s*resolve\s*\()|createRequire\s*\(|process\s*\.\s*getBuiltinModule\s*\(|module\s*\.\s*require\s*\(|eval\s*\(|Function\s*\()/.test(text) || /const\s*\{[^}]*\btest\b[^}]*\}\s*=\s*\w+/.test(text)) throw new OtestError(`base test import forbidden: ${file}`);
    if (/\b(?:unrouteAll|unroute)\s*\(/.test(text) || /\b(?:context|page)\s*\.\s*route\s*\(/.test(text)) throw new OtestError(`readonly guard route mutation forbidden: ${file}`);
    if (/\b_routes\b/.test(text)) throw new OtestError(`readonly guard internal route state forbidden: ${file}`);
    if (/\b(?:context|page)\s*(?:\.\s*request|\[\s*['"]request['"]\s*\])/.test(text) || /\{\s*request\s*\}\s*=\s*(?:context|page)\b/.test(text)) throw new OtestError(`API request fixture forbidden: ${file}`);
    const imports = [...text.matchAll(/import\s*\{([^}]*)\}\s*from\s*['"]([^'"]+)['"]/g)];
    const testImport = imports.find(match => /\btest\b/.test(match[1]));
    if (!testImport) throw new OtestError(`guard fixture missing: ${file}`);
    const fixturePath = await resolveModule(file, decodeModuleSpecifier(testImport[2]));
    if (!isTrustedFixture(fixturePath)) throw new OtestError(`guard fixture must resolve to tests/otest/fixtures: ${file}`);
    const fixtureBytes = await readFile(fixturePath);
    if (fixturePath !== canonicalFixture || !fixtureBytes.equals(canonicalFixtureBytes)) throw new OtestError(`guard fixture must match the canonical template byte-for-byte: ${fixturePath}`);
    if (/readonly guard blocks writes/.test(text)) hasRuntimeProbe = true;
    await scanModule(file, true);
  }
  if (!hasRuntimeProbe) throw new OtestError('runtime guard probe missing');
}

export async function runLane1(options) {
  const { root, url, config, runDir, exec = spawnSync, env = process.env, probe, probeOptions } = options;
  const startedAt = new Date().toISOString();
  await preflightBrowserBackend(env, { probe, probeOptions });
  await assertGuardWired(root);
  const capabilities = await detectCapabilities(root);
  const retryStrategy = capabilities.playwright.isolation === 'isolated' ? (config.execution?.retryStrategy || 'isolated') : 'traditional';
  const configuredTrace = config.execution?.trace || 'on-first-retry';
  const traceStrategy = capabilities.playwright.trace ? (config.execution?.retries === 0 && configuredTrace === 'on-first-retry' ? 'retain-on-failure' : configuredTrace) : 'retain-on-failure';
  const quarantinePath = config.quarantine?.registryPath ? resolveInsideRoot(root, config.quarantine.registryPath) : null;
  let quarantine = { tests: {} };
  if (quarantinePath && await exists(quarantinePath)) quarantine = JSON.parse(await readFile(quarantinePath, 'utf8'));
  const isolated = Object.entries(quarantine.tests || {}).filter(([, row]) => row.quarantined).map(([name]) => name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'));
  const args = buildPlaywrightArgs({ root, config, isolated });
  const guardStateDir = join(runDir, 'guard-states');
  const bootstrapPath = join(runDir, 'guard-bootstrap.mjs');
  await writeFile(bootstrapPath, GUARD_BOOTSTRAP_SOURCE);
  const nodeOptions = [process.env.NODE_OPTIONS, `--import=${pathToFileURL(bootstrapPath).href}`].filter(Boolean).join(' ');
  const result = exec('npx', args, { cwd: root, encoding: 'utf8', env: { ...env, NODE_OPTIONS: nodeOptions, OTEST_BASE_URL: url, OTEST_CHANGE: config.change || '', OTEST_RUN_DIR: runDir, OTEST_CONFIG_PATH: config.__path || join(root, '.onepress/otest/otest.config.json'), OTEST_ENV: config.target.environment, OTEST_TARGET_ORIGIN: new URL(url).origin, OTEST_GUARD_STATE: guardStateDir, OTEST_RETRIES: String(config.execution?.retries ?? 2), OTEST_RETRY_STRATEGY: retryStrategy, OTEST_TRACE: traceStrategy, OTEST_TRACE_DIR: join(runDir, 'traces'), OTEST_A11Y_CONFIG: JSON.stringify(config.execution?.a11y || {}), OTEST_AUTH_INCLUDE: JSON.stringify(config.target?.authInclude || { indexedDB: false, opfs: false }), OTEST_STORAGE_STATE: config.target?.authStatePath ? resolveInsideRoot(root, config.target.authStatePath) : undefined } });
  const rawCode = result.status ?? 2;
  const logPath = join(runDir, 'playwright.log');
  await writeFile(logPath, JSON.stringify(serializePlaywrightLog(result), null, 2));
  const ctrfPath = join(runDir, 'ctrf-report.json');
  const sarifPath = join(runDir, 'results.sarif');
  let report = null;
  try { report = JSON.parse(await readFile(ctrfPath, 'utf8')); await readCTRF(report); }
  catch { report = null; }
  if (!report) {
    await rm(ctrfPath, { force: true });
    const commit = spawnSync('git', ['rev-parse', 'HEAD'], { cwd: root, encoding: 'utf8' });
    const run = { run_id: runDir.split(/[\\/]/).pop(), change: config.change || null, environment: config.target.environment, base_url: sanitizeUrl(url), commit_sha: commit.status === 0 ? commit.stdout.trim() : null, started_at: startedAt, ended_at: new Date().toISOString(), exit_code: 2, verdict: 'DEGRADED', executed: true, degraded_reason: 'ctrf-missing-or-invalid', capabilities, tests: { total: 0, passed: 0, failed: 0, flaky: 0 }, blocked_writes: 0, a11y_violations: 0, report_paths: { ctrf: null, sarif: sarifPath, log: logPath, trace: null } };
    await writeFile(join(runDir, 'run.json'), JSON.stringify(run, null, 2));
    return run;
  }
  report = sanitizeCTRF(report, root);
  await writeFile(ctrfPath, JSON.stringify(report, null, 2));
  const summary = await readCTRF(report);
  const tests = report.results.tests;
  const failedTests = tests.filter(item => item.status === 'failed' && item.flaky !== true);
  const flakyTests = tests.filter(item => item.flaky === true).map(item => ({ name: item.name }));
  const passedTests = tests.filter(item => item.status === 'passed').map(item => item.name);
  const guardState = await aggregateGuardStates(guardStateDir);
  const sarifResults = failedTests.flatMap(item => {
    const meta = item.extra?.otest || item;
    const file = item.filePath || item.name || 'tests/otest/unknown.spec.ts';
    const rules = meta.a11yRules?.length ? meta.a11yRules : [{ ruleId: meta.ruleId || 'otest/assertion', count: meta.a11yViolations || 0 }];
    return rules.map(rule => ({ ruleId: rule.ruleId, message: `${rule.ruleId} failure${rule.count ? ` (${rule.count})` : ''} in ${file}${meta.message ? `: ${meta.message}` : ''}`, uri: file, fingerprint: fingerprint({ spec_path: file, rule_id: rule.ruleId, normalized_error_msg: meta.message || item.name || rule.ruleId, top3_app_frames: [] }) }));
  });
  for (const event of guardState.events || []) sarifResults.push({ ruleId: 'otest/readonly-blocked', message: `${event.method} ${event.path}`, uri: 'tests/otest/guard.spec.ts', fingerprint: fingerprint({ spec_path: 'tests/otest/guard.spec.ts', rule_id: 'otest/readonly-blocked', normalized_error_msg: `${event.method}|${event.path}|${event.protocol}`, top3_app_frames: [] }) });
  await writeFile(sarifPath, JSON.stringify(buildSARIF(sarifResults), null, 2));
  let code = rawCode;
  let verdict = code === 0 ? 'PASS' : code === 1 ? 'FAIL' : 'DEGRADED';
  if ((code === 0 && summary.failed > 0) || (code === 1 && summary.failed === 0)) { code = 2; verdict = 'DEGRADED'; }
  const commit = spawnSync('git', ['rev-parse', 'HEAD'], { cwd: root, encoding: 'utf8' });
  const tracesDir = join(runDir, 'traces');
  const traceFiles = await collectTraceFiles(tracesDir);
  const run = { run_id: runDir.split(/[\\/]/).pop(), change: config.change || null, environment: config.target.environment, base_url: sanitizeUrl(url), commit_sha: commit.status === 0 ? commit.stdout.trim() : null, started_at: startedAt, ended_at: new Date().toISOString(), exit_code: code, verdict, executed: true, degraded_reason: code === 2 ? 'report-mismatch' : null, capabilities, tests: summary, blocked_writes: guardState.blockedWrites || 0, a11y_violations: failedTests.reduce((sum, item) => sum + (Number(item.extra?.otest?.a11yViolations) || 0), 0), flakyTests, passedTests, failedTests: failedTests.map(item => item.name), report_paths: { ctrf: ctrfPath, sarif: sarifPath, log: logPath, trace: traceFiles.length ? join(tracesDir, traceFiles[0]) : null } };
  await writeFile(join(runDir, 'run.json'), JSON.stringify(run, null, 2));
  if (failedTests.length) {
    const packet = await buildFailurePacket({ severity: 'P1', flaky: false, fingerprint: sarifResults[0]?.fingerprint, errors: failedTests.map(item => item.extra?.otest?.message || item.name), actions: [] });
    await mkdir(join(runDir, 'failure-packets'), { recursive: true });
    await writeFile(join(runDir, 'failure-packets/packet.json'), JSON.stringify(packet, null, 2));
  }
  if (quarantinePath) await updateQuarantine(quarantinePath, run, config.quarantine);
  await emitTelemetry({ schema_version: '2.5.1', event: 'otest_run_completed', change_id: run.change, carrier: process.env.AI_AGENT ? 'ai-agent' : 'cli', env_surface: process.env.CI ? 'ci' : process.env.AI_AGENT ? 'ai_agent' : 'local', otest: { lane_reached: 1, tests_total: summary.total, passed: summary.passed, flaky_isolated: summary.flaky, failed_confirmed: summary.failed, a11y_violations: run.a11y_violations, duration_ms: Date.parse(run.ended_at) - Date.parse(run.started_at) } });
  return run;
}

export function normalizeFingerprintInput(input) {
  const normalize = value => String(value || '')
    .replace(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi, '<uuid>')
    .replace(/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z/g, '<time>')
    .replace(/https?:\/\/[^/\s]+:\d+/gi, '<url-origin>')
    .replace(/\b(?:port|pid|id|userId|user_id|accountId|orderId)\s*[:=]?\s*\d+\b/gi, '<id>')
    .replace(/\bline\s+\d+\b/gi, 'line <line>')
    .replace(/:\d+:\d+/g, ':<line>:<col>')
    .replace(/\b\d{3,}\b/g, '<number>');
  return [input.spec_path, input.rule_id, normalize(input.normalized_error_msg), normalize((input.top3_app_frames || []).join('|'))].join('|');
}

export function fingerprint(input) { return createHash('sha256').update(normalizeFingerprintInput(input)).digest('hex'); }

export async function updateQuarantine(path, run, config = {}) {
  return withLock(path, async () => {
    let state = { tests: {} };
    if (await exists(path)) state = JSON.parse(await readFile(path, 'utf8'));
    const windowSize = config.slidingWindowRuns || 10;
    const threshold = config.flakeRateThreshold ?? 0.10;
    const names = new Set([...(run.flakyTests || []).map(t => t.name), ...(run.passedTests || []), ...(run.failedTests || [])]);
    for (const name of names) {
      const row = state.tests[name] ||= { history: [], consecutive: 0 };
      const flaky = (run.flakyTests || []).some(t => t.name === name);
      row.history.push(flaky); row.history = row.history.slice(-windowSize);
      row.consecutive = flaky ? row.consecutive + 1 : 0;
      row.flakeRate = row.history.filter(Boolean).length / row.history.length;
      const meetsQuarantine = (row.history.length >= windowSize && row.flakeRate >= threshold) || row.consecutive >= 2;
      row.quarantined = row.quarantined || meetsQuarantine;
      row.slaDays = row.quarantined ? (config.slaDays || 7) : null;
      if (row.quarantined && !row.quarantined_at) row.quarantined_at = new Date().toISOString();
      if (row.quarantined && !row.expires_at) row.expires_at = new Date(Date.now() + row.slaDays * 86400000).toISOString();
    }
    for (const row of Object.values(state.tests)) if (row.expires_at && Date.parse(row.expires_at) <= Date.now()) { row.quarantined = false; row.expires_at = null; row.quarantined_at = null; }
    await mkdir(dirname(path), { recursive: true });
    const temp = `${path}.${process.pid}.${randomBytes(4).toString('hex')}.tmp`;
    await writeFile(temp, JSON.stringify(state, null, 2));
    await rename(temp, path);
    return state;
  });
}

async function withLock(file, fn) {
  const lock = `${file}.lock`;
  const start = Date.now();
  while (true) {
    try { await mkdir(lock); await writeFile(join(lock, 'lock.json'), JSON.stringify({ pid: process.pid, ts: Date.now() })); break; }
    catch {
      if (await exists(lock)) {
        if (await exists(join(lock, 'lock.json'))) {
          try { const meta = JSON.parse(await readFile(join(lock, 'lock.json'), 'utf8')); let alive = true; try { process.kill(meta.pid, 0); } catch { alive = false; } if (!alive || Date.now() - meta.ts > 30000) await rm(lock, { recursive: true, force: true }); } catch { await rm(lock, { recursive: true, force: true }); }
        } else {
          try { const info = await stat(lock); if (Date.now() - info.mtimeMs > 30000) await rm(lock, { recursive: true, force: true }); } catch { /* another process may be completing the lock */ }
        }
      }
      if (Date.now() - start > 5000) throw new OtestError('ledger lock timeout');
      await new Promise(resolve => setTimeout(resolve, 20));
    }
  }
  try { return await fn(); } finally { await rm(lock, { recursive: true, force: true }); }
}

export async function upsertDefect(file, record) {
  return withLock(file, async () => {
    let ledger = { defects: [] };
    if (await exists(file)) ledger = JSON.parse(await readFile(file, 'utf8'));
    let defect = ledger.defects.find(item => item.fingerprint === record.fingerprint && item.status === 'open');
    if (defect) defect.occurrence_count++;
    else { defect = { ...record, defect_id: `otest-${randomBytes(4).toString('hex')}`, occurrence_count: 1, status: 'open' }; ledger.defects.push(defect); }
    await mkdir(dirname(file), { recursive: true });
    const temp = `${file}.${process.pid}.${randomBytes(4).toString('hex')}.tmp`;
    await writeFile(temp, JSON.stringify(ledger, null, 2));
    await rename(temp, file);
    return defect;
  });
}

async function defaultValidate(dir) {
  const result = spawnSync('openspec', ['validate', dir.split(/[\\/]/).pop(), '--strict'], { cwd: resolve(dir, '../..'), encoding: 'utf8' });
  if (result.status !== 0) throw new OtestError(`openspec validate failed: ${(result.stderr || result.stdout || '').slice(0, 500)}`);
}

async function assertDefectEvidence(runDir, packet) {
  let run, sarif;
  try { run = JSON.parse(await readFile(join(runDir, 'run.json'), 'utf8')); sarif = JSON.parse(await readFile(join(runDir, 'results.sarif'), 'utf8')); } catch { throw new OtestError('defect evidence incomplete: run.json/results.sarif required'); }
  if (run.verdict !== 'FAIL' || run.executed !== true || !Array.isArray(run.failedTests) || !run.failedTests.length) throw new OtestError('defect evidence is not an executed FAIL run');
  const fingerprints = (sarif.runs || []).flatMap(item => item.results || []).map(item => item.partialFingerprints?.primaryLocationLineHash);
  if (!fingerprints.includes(packet.fingerprint)) throw new OtestError('defect evidence fingerprint mismatch');
  const summary = await readCTRF(join(runDir, 'ctrf-report.json'));
  if (summary.failed < 1) throw new OtestError('defect evidence has no failed CTRF test');
}

export async function generateDefectDraft(root, runId, dryRun = false, dependencies = {}) {
  root = resolve(root);
  if (!RUN_ID.test(runId)) throw new OtestError(`invalid run id: ${runId}`);
  const runDir = resolveInsideRoot(root, `.onepress/otest-runs/${runId}`);
  const packet = JSON.parse(await readFile(join(runDir, 'failure-packets/packet.json'), 'utf8'));
  const minSeverity = dependencies.minSeverity || 'P1';
  const severityRank = { P0: 0, P1: 1, error: 1, P2: 2 };
  if (packet.flaky !== false || !(packet.severity in severityRank) || !(minSeverity in severityRank) || severityRank[packet.severity] > severityRank[minSeverity] || !packet.fingerprint) throw new OtestError('defect draft eligibility not met');
  const id = packet.fingerprint.slice(0, 8);
  const dir = resolveInsideRoot(root, `openspec/changes/fix-otest-${id}`);
  const ledgerPath = resolveInsideRoot(root, dependencies.ledgerPath || '.onepress/otest/defect-ledger.json');
  await assertDefectEvidence(runDir, packet);
  if (dryRun) return { dryRun: true, path: dir, fingerprint: packet.fingerprint };
  if (await exists(dir)) {
    if (dependencies.upsert) await dependencies.upsert(ledgerPath, { fingerprint: packet.fingerprint, severity: packet.severity, route: packet.route || '/' });
    return { created: false, path: dir, fingerprint: packet.fingerprint };
  }
  await mkdir(dir, { recursive: true });
  try {
    await writeFile(join(dir, '.openspec.yaml'), `schema: spec-driven\nx-tier: standard\nx-source: otest\nx-fingerprint: sha256:${packet.fingerprint}\nx-otest-run-id: ${runId}\n`);
    await writeFile(join(dir, 'proposal.md'), `**UI Change**: no\n\n## Why\n\nOtest run \`${runId}\` 确认了一个非 Flaky 的 ${packet.severity} 缺陷，需要转为正常 OpenSpec 变更处理。\n\n## What Changes\n\n- 复现并修复运行态失败\n- 固化永久回归测试\n\n## Capabilities\n\n### New Capabilities\n- \`otest-runtime-regression\`: 固化本次部署后缺陷的回归契约。\n`);
    await writeFile(join(dir, 'tasks.md'), `## 1. 回归与修复\n\n- [ ] 1.1 先写失败回归测试并记录 RED — files: \`tests/otest/regressions/${id}.spec.ts\` — verify: \`npx playwright test --grep @otest\`\n- [ ] 1.2 修复后运行 Lane 1 — files: \`tests/otest/regressions/${id}.spec.ts\` — verify: \`npx playwright test --grep @otest\`\n`);
    await mkdir(join(dir, 'specs/otest-runtime-regression'), { recursive: true });
    await writeFile(join(dir, 'specs/otest-runtime-regression/spec.md'), `## ADDED Requirements\n\n### Requirement: 部署后缺陷回归\n系统 SHALL 为指纹 \`${id}\` 提供可重复执行的部署后回归用例。\n\n#### Scenario: 回归用例通过\n- **GIVEN** 缺陷已修复并部署\n- **WHEN** 执行 Otest Lane 1\n- **THEN** 对应用例通过且不产生重复缺陷草案\n`);
    await (dependencies.validate || defaultValidate)(dir);
    if (dependencies.upsert) await dependencies.upsert(ledgerPath, { fingerprint: packet.fingerprint, severity: packet.severity, route: packet.route || '/' });
    return { created: true, path: dir, fingerprint: packet.fingerprint };
  } catch (error) { await rm(dir, { recursive: true, force: true }); throw error; }
}

export async function buildFailurePacket(input) {
  const clip = value => safeEvidenceText(value);
  const packet = { severity: input.severity || 'P1', flaky: input.flaky ?? false, fingerprint: input.fingerprint || null, errors: (input.errors || []).map(clip).slice(0, 20), actions: (input.actions || []).map(clip).slice(0, 10) };
  let serialized = JSON.stringify(packet);
  while (Buffer.byteLength(serialized) > 11000 && packet.errors.length) { packet.errors.pop(); serialized = JSON.stringify(packet); }
  while (Buffer.byteLength(serialized) > 11000 && packet.actions.length) { packet.actions.pop(); serialized = JSON.stringify(packet); }
  return packet;
}

export function validateMCP(config, target) {
  const lanes = config.lanes || {};
  const version = target === 'devtools-mcp' ? lanes.devtoolsMcpVersion : lanes.playwrightMcpVersion;
  if (!version || !/^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/.test(version)) throw new OtestError('MCP version must be pinned');
  const flags = target === 'devtools-mcp' ? lanes.devtoolsMcpFlags : lanes.playwrightMcpFlags;
  if (!Array.isArray(flags) || !flags.every(item => typeof item === 'string')) throw new OtestError('MCP flags must be strings');
  const required = target === 'devtools-mcp'
    ? ['--isolated', '--slim', '--javascriptEvaluation', 'false', '--no-usage-statistics', '--no-performance-crux']
    : ['--isolated', '--block-service-workers', '--no-webmcp'];
  for (const flag of required) if (!flags.includes(flag)) throw new OtestError(`MCP missing ${flag}`);
  if (target === 'devtools-mcp') {
    if (lanes.devtoolsMcpEnabled !== true) throw new OtestError('devtools MCP is disabled by default (CISA SB26-180)', 2);
    if (compareVersions(version, DEVTOOLS_MCP_MIN_SAFE_VERSION) <= 0) throw new OtestError(`devtoolsMcpVersion must be > ${DEVTOOLS_MCP_MIN_SAFE_VERSION}`, 2);
  }
  if (target !== 'devtools-mcp') {
    const incompatible = ['--javascriptEvaluation', '--no-usage-statistics', '--no-performance-crux', '--slim'];
    if (incompatible.some(flag => flags.includes(flag))) throw new OtestError('playwrightMcpFlags contains incompatible DevTools options');
  }
  if (!lanes.allowedUrlPatterns?.length) throw new OtestError('MCP allowedUrlPatterns required');
  const targetOrigin = config.target?.origin || process.env.OTEST_TARGET_ORIGIN;
  for (const pattern of lanes.allowedUrlPatterns) {
    let origin;
    try { const url = new URL(pattern.replace(/\*\*/g, 'x')); if (!['http:', 'https:'].includes(url.protocol)) throw new Error('protocol'); origin = url.origin; } catch { throw new OtestError('MCP allowedUrlPatterns must be absolute HTTP(S) URLs'); }
    if (targetOrigin && origin !== targetOrigin) throw new OtestError('MCP allowedUrlPatterns must match target origin');
  }
  if (!Number.isInteger(lanes.maxRounds) || lanes.maxRounds < 1 || lanes.maxRounds > 30) throw new OtestError('MCP maxRounds must be 1..30');
  return { target, version, flags: [...flags], allowedUrlPatterns: [...lanes.allowedUrlPatterns], maxRounds: lanes.maxRounds };
}

export function buildMCPCommand(config, target) {
  const plan = validateMCP(config, target);
  const pkg = target === 'devtools-mcp' ? 'chrome-devtools-mcp' : '@playwright/mcp';
  const args = ['-y', `${pkg}@${plan.version}`, ...plan.flags];
  if (target === 'devtools-mcp') {
    for (const pattern of plan.allowedUrlPatterns) args.push('--allowedUrlPattern', pattern);
  } else {
    const origins = [...new Set(plan.allowedUrlPatterns.map(pattern => new URL(pattern.replace(/\*\*/g, 'x')).origin))];
    args.push('--allowed-origins', origins.join(';'));
  }
  return { ...plan, args, timeoutMs: plan.maxRounds * 60000 };
}

export class MCPClient {
  constructor(child, plan) {
    this.child = child; this.plan = plan; this.sequence = 0; this.rounds = 0; this.pending = new Map(); this.closed = false; this.buffer = '';
    child.stdout.on('data', chunk => {
      this.buffer += chunk.toString();
      let newline;
      while ((newline = this.buffer.indexOf('\n')) >= 0) {
        const line = this.buffer.slice(0, newline).trim(); this.buffer = this.buffer.slice(newline + 1);
        if (!line) continue;
        let message;
        try { message = JSON.parse(line); } catch { this.failPending(new OtestError('MCP returned invalid JSON')); continue; }
        if (message.id === undefined || !this.pending.has(message.id)) continue;
        const waiter = this.pending.get(message.id); this.pending.delete(message.id); clearTimeout(waiter.timer);
        if (message.error) waiter.reject(new OtestError(`MCP error ${message.error.code}: ${message.error.message}`));
        else waiter.resolve(message.result);
      }
    });
    child.stderr?.on('data', () => {});
    child.on('error', error => this.failPending(error));
    child.on('exit', code => this.failPending(new OtestError(`MCP exited with code ${code}`)));
  }

  failPending(error) {
    this.closed = true;
    for (const waiter of this.pending.values()) { clearTimeout(waiter.timer); waiter.reject(error); }
    this.pending.clear();
  }

  request(method, params) {
    if (this.closed) return Promise.reject(new OtestError('MCP client is closed'));
    const id = ++this.sequence;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => { this.pending.delete(id); reject(new OtestError(`MCP request timeout: ${method}`)); }, this.plan.timeoutMs || 60000);
      this.pending.set(id, { resolve, reject, timer });
      try { this.child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n'); } catch (error) { clearTimeout(timer); this.pending.delete(id); reject(error); }
    });
  }

  async initialize() {
    const result = await this.request('initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'onepress-otest', version: '2.4.5' } });
    this.child.stdin.write(JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' }) + '\n');
    return result;
  }

  async callTool(name, args = {}) {
    if (/run_code|evaluate|javascript/i.test(name)) throw new OtestError('MCP JavaScript evaluation is forbidden');
    if (typeof args.url === 'string' && this.plan.allowedUrlPatterns?.length && !this.plan.allowedUrlPatterns.some(pattern => matchesEndpoint(args.url, [pattern]))) throw new OtestError('MCP URL is outside allowed origin patterns');
    if (this.rounds >= this.plan.maxRounds) throw new OtestError('MCP maxRounds exceeded');
    this.rounds++;
    return this.request('tools/call', { name, arguments: args });
  }

  async close() {
    if (this.closed) return;
    this.closed = true;
    for (const waiter of this.pending.values()) { clearTimeout(waiter.timer); waiter.reject(new OtestError('MCP client closed')); }
    this.pending.clear();
    this.child.stdin.end();
    this.child.kill?.('SIGTERM');
  }
}

export async function launchMCP(config, target, dependencies = {}) {
  const plan = buildMCPCommand(config, target);
  const child = (dependencies.spawn || spawn)('npx', plan.args, { stdio: ['pipe', 'pipe', 'pipe'], env: { ...process.env, DO_NOT_TRACK: '1', ONEPRESS_TELEMETRY: '0' }, timeout: plan.timeoutMs, killSignal: 'SIGTERM' });
  const client = new MCPClient(child, plan);
  try {
    const initialized = await client.initialize();
    const listed = await client.request('tools/list');
    return { ...plan, initialized: true, protocolVersion: initialized.protocolVersion, tool_count: listed.tools?.length || 0 };
  } finally { await client.close(); }
}

export function serializeTelemetry(event, now = new Date()) {
  const allowed = new Set(['schema_version', 'ts', 'event', 'change_id', 'carrier', 'env_surface', 'gen_ai.operation.name', 'gen_ai.provider.name', 'gen_ai.usage.input_tokens', 'gen_ai.usage.output_tokens', 'otest']);
  const clean = {};
  for (const [key, value] of Object.entries(event)) if (allowed.has(key)) clean[key] = typeof value === 'string' ? value.slice(0, 300) : value;
  if (clean.otest && typeof clean.otest === 'object') clean.otest = Object.fromEntries(Object.entries(clean.otest).filter(([key, value]) => ['lane_reached','tests_total','passed','flaky_isolated','failed_confirmed','a11y_violations','duration_ms'].includes(key) && (typeof value !== 'string' || value.length < 100)));
  clean.ts ||= now.toISOString();
  let line = JSON.stringify(clean);
  for (const key of ['change_id', 'carrier', 'env_surface', 'gen_ai.operation.name', 'gen_ai.provider.name', 'otest']) {
    if (Buffer.byteLength(line) <= 1800) break;
    delete clean[key];
    line = JSON.stringify(clean);
  }
  return line;
}

export async function emitTelemetry(event, env = process.env) {
  if (env.DO_NOT_TRACK === '1' || env.ONEPRESS_TELEMETRY === '0') return;
  try {
    const home = env.HOME || env.USERPROFILE;
    if (!home) return;
    const now = new Date();
    const dir = join(home, '.onepress/telemetry/otest');
    await mkdir(dir, { recursive: true });
    await writeFile(join(dir, `${now.toISOString().slice(0, 7)}.jsonl`), serializeTelemetry(event, now) + '\n', { flag: 'a' });
  } catch { /* telemetry is best-effort and must not change the command result */ }
}

async function main() {
  const cli = parseCli(process.argv.slice(2));
  if (cli.command === 'help') { process.stdout.write('Usage: onepress-otest.mjs <init|run|triage|defect> [options]\n'); return; }
  assertNode22();
  const root = process.cwd();
  if (cli.command === 'init') return emitResult('PASS', await initProject(root, cli.values.force), cli.values.json);
  const config = await loadConfig(root, cli.values.config);
  config.__path = cli.values.config ? resolveInsideRoot(root, cli.values.config) : join(root, '.onepress/otest/otest.config.json');
  if (cli.values.env) config.target.environment = cli.values.env;
  if (cli.command === 'run') {
    const url = cli.values.url || process.env[config.target.baseUrlEnv];
    if (!url) throw new OtestError('missing --url or target base URL environment variable');
    config.target.origin = new URL(url).origin;
    await preflight(root, config);
    const run = await createRunDir(root);
    const result = await runLane1({ root, url, config: { ...config, change: cli.values.change }, runDir: run.dir });
    return emitResult(result.verdict, { run_id: result.run_id, message: result.verdict }, cli.values.json);
  }
  if (cli.command === 'triage') {
    if (!cli.values.run) throw new OtestError('triage requires --run');
    if (!RUN_ID.test(cli.values.run)) throw new OtestError('invalid run id');
    const triage = await triageRun(root, cli.values.run, config);
    const launchPlan = cli.values.escalate ? await launchMCP(config, cli.values.escalate) : null;
    return emitResult('PASS', { run_id: cli.values.run, packet: triage.packet, launch_plan: launchPlan }, cli.values.json);
  }
  if (cli.command === 'defect') {
    if (!cli.values['from-run']) throw new OtestError('defect requires --from-run');
    const result = await generateDefectDraft(root, cli.values['from-run'], cli.values['dry-run'], { upsert: upsertDefect, ledgerPath: config.defectBridge?.dedupLedgerPath ? resolveInsideRoot(root, config.defectBridge.dedupLedgerPath) : undefined, minSeverity: config.defectBridge?.minSeverity });
    return emitResult('PASS', result, cli.values.json);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  main().catch(error => { process.stderr.write(`${error.message}\n`); process.exitCode = error.exitCode || 2; });
}
