#!/usr/bin/env node
import { readFile, writeFile, mkdir, readdir } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const COMMANDS = ['init', 'run', 'triage', 'defect'];
const SKILLS = [
  {
    name: 'onepress-otest',
    references: ['readonly-guard-and-contracts.md', 'lane2-trace-cli-playbook.md', 'lane3-mcp-security-and-webmcp.md'],
  },
  {
    name: 'onepress-ui-shadcn',
    references: ['tokens-and-a11y.md'],
  },
];
const REFERENCES = SKILLS[0].references;

// 单一载体定义：claude 的投影落在仓库根 .claude/，其余四个落在 pack/<carrier>/。
const CARRIERS = [
  { name: 'claude', base: root => join(resolve(root, '..'), '.claude'), skill: true },
  { name: 'cursor', base: root => join(resolve(root), 'cursor'), skill: true },
  { name: 'qoder', base: root => join(resolve(root), 'qoder'), skill: false },
  { name: 'opencode', base: root => join(resolve(root), 'opencode'), skill: false },
  { name: 'trae', base: root => join(resolve(root), 'trae'), skill: false },
];

export const CARRIER_NAMES = CARRIERS.map(carrier => carrier.name);

async function exists(path) { try { await readFile(path); return true; } catch { return false; } }

export async function validateSSOT(packRoot) {
  const root = resolve(packRoot);
  const skill = join(root, 'agents/skills/onepress-otest/SKILL.md');
  const refs = REFERENCES.map(name => join(root, 'agents/skills/onepress-otest/references', name));
  const commands = COMMANDS.map(name => join(root, 'shared/commands', `otest-${name}.md`));
  const files = [skill, ...refs, ...commands];
  const missing = [];
  for (const file of files) if (!await exists(file)) missing.push(file);
  const version = (await readFile(join(root, 'VERSION'), 'utf8')).trim();
  const errors = [];
  if (missing.length) errors.push(`missing SSOT files: ${missing.join(', ')}`);
  if (missing.length) return { ok: false, count: files.length, errors };
  const text = await readFile(skill, 'utf8');
  if (!text.includes(`onepress-version: "${version}"`)) errors.push('onepress-version drift');
  if (!/^name:\s*onepress-otest\s*$/m.test(text)) errors.push('name must be onepress-otest');
  if (text.split('\n').length >= 500) errors.push('SKILL.md must be <500 lines');
  const cjk = (text.match(/[\u3400-\u9fff]/g) || []).length;
  const estimatedTokens = Math.ceil(text.length / 4) + cjk;
  if (estimatedTokens >= 5000) errors.push(`SKILL.md token budget exceeded: ${estimatedTokens}`);
  const commandFiles = await readdir(join(root, 'shared/commands'));
  if (commandFiles.sort().join(',') !== COMMANDS.map(name => `otest-${name}.md`).sort().join(',')) errors.push('shared/commands must contain exactly four Otest templates');
  const skillRootFiles = await readdir(join(root, 'agents/skills/onepress-otest'));
  if (skillRootFiles.sort().join(',') !== 'SKILL.md,references') errors.push('skill root must contain only SKILL.md and references/');
  const refFiles = await readdir(join(root, 'agents/skills/onepress-otest/references'));
  if (refFiles.sort().join(',') !== [...REFERENCES].sort().join(',')) errors.push('references must contain exactly three files');
  for (const ref of refs) {
    const body = await readFile(ref, 'utf8');
    if (/references\/[^`\n]+\//.test(body)) errors.push(`nested reference in ${ref}`);
  }
  const expectedCommands = COMMANDS.map(name => `otest-${name}.md`).sort();
  for (const carrier of CARRIERS) {
    let names = [];
    try { names = (await readdir(join(carrier.base(root), 'commands'))).filter(name => /^otest-.*\.md$/.test(name)).sort(); } catch { /* projections may not be generated yet */ }
    if (names.length && names.join(',') !== expectedCommands.join(',')) errors.push(`extra or missing carrier projection: ${carrier.name}/commands (${names.join(', ')})`);
    if (!carrier.skill) continue;
    let skillNames = [];
    try { skillNames = (await readdir(join(carrier.base(root), 'skills/onepress-otest'))).sort(); } catch { /* projections may not be generated yet */ }
    if (skillNames.length && skillNames.join(',') !== 'SKILL.md,references') errors.push(`extra or missing carrier projection: ${carrier.name}/skills/onepress-otest (${skillNames.join(', ')})`);
    let refNames = [];
    try { refNames = (await readdir(join(carrier.base(root), 'skills/onepress-otest/references'))).sort(); } catch { /* projections may not be generated yet */ }
    if (refNames.length && refNames.join(',') !== [...REFERENCES].sort().join(',')) errors.push(`extra or missing carrier projection: ${carrier.name}/skills/onepress-otest/references (${refNames.join(', ')})`);
  }
  return { ok: errors.length === 0, count: files.length, errors };
}

export async function generateCarrierAssets(packRoot, check = false) {
  const root = resolve(packRoot);
  const validation = await validateSSOT(root);
  if (!validation.ok) throw new Error(validation.errors.join('; '));
  for (const skill of SKILLS) {
    if (!await exists(join(root, 'agents/skills', skill.name, 'SKILL.md'))) throw new Error(`missing SSOT skill: ${skill.name}`);
  }
  const outputs = [];
  for (const carrier of CARRIERS) {
    const base = carrier.base(root);
    for (const command of COMMANDS) {
      const source = join(root, 'shared/commands', `otest-${command}.md`);
      const target = join(base, 'commands', `otest-${command}.md`);
      outputs.push([source, target]);
    }
    if (!carrier.skill) continue;
    for (const skill of SKILLS) {
      const sourceDir = join(root, 'agents/skills', skill.name);
      const targetDir = join(base, 'skills', skill.name);
      outputs.push([join(sourceDir, 'SKILL.md'), join(targetDir, 'SKILL.md')]);
      for (const ref of skill.references) outputs.push([join(sourceDir, 'references', ref), join(targetDir, 'references', ref)]);
    }
  }
  const changed = [];
  for (const [source, target] of outputs) {
    const content = await readFile(source, 'utf8');
    const current = await exists(target) ? await readFile(target, 'utf8') : null;
    if (current !== content) { changed.push(target); if (!check) { await mkdir(dirname(target), { recursive: true }); await writeFile(target, content); } }
  }
  return { changed };
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const check = process.argv.includes('--check');
  generateCarrierAssets(resolve(HERE, '..'), check).then(result => {
    if (check && result.changed.length) { console.error(result.changed.join('\n')); process.exitCode = 1; }
    else console.log(check ? 'carrier assets: up to date' : `carrier assets: ${result.changed.length} changed`);
  }).catch(error => { console.error(error.message); process.exitCode = 1; });
}
