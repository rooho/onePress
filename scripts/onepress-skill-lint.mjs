#!/usr/bin/env node
// onePress 自有技能体积红线：SKILL.md 必须 < 20,000 字节且 < 500 行，防止压缩截断。
import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs';
import { join, relative, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

export const LIMITS = { maxBytes: 20000, maxLines: 500 };

export const SKILL_ROOTS = [
  'pack/agents/skills',
  'pack/cursor/skills',
  'pack/qoder/skills',
  'pack/trae/skills',
  'pack/opencode/skills',
  '.agents/skills',
  '.cursor/skills',
  '.qoder/skills',
  '.trae/skills',
  '.opencode/skills',
];

export function findSkillFiles(root) {
  const files = [];
  for (const rel of SKILL_ROOTS) {
    const dir = join(root, rel);
    if (!existsSync(dir)) continue;
    for (const name of readdirSync(dir)) {
      if (!name.startsWith('onepress-')) continue;
      const file = join(dir, name, 'SKILL.md');
      if (existsSync(file)) files.push(file);
    }
  }
  return [...new Set(files)];
}

export function lintSkills(root) {
  const findings = [];
  for (const file of findSkillFiles(root)) {
    const buffer = readFileSync(file);
    const bytes = buffer.length;
    const lines = buffer.toString('utf8').split('\n').length;
    if (bytes >= LIMITS.maxBytes) findings.push({ file: relative(root, file), kind: 'bytes', value: bytes });
    if (lines >= LIMITS.maxLines) findings.push({ file: relative(root, file), kind: 'lines', value: lines });
  }
  return findings;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const index = process.argv.indexOf('--root');
  const root = resolve(index >= 0 ? process.argv[index + 1] : process.cwd());
  if (!existsSync(root) || !statSync(root).isDirectory()) {
    console.error(`skill-lint: root not found: ${root}`);
    process.exit(1);
  }
  const findings = lintSkills(root);
  if (findings.length) {
    for (const finding of findings) {
      const limit = finding.kind === 'bytes' ? LIMITS.maxBytes : LIMITS.maxLines;
      console.error(`${finding.file}: ${finding.value} ${finding.kind} exceeds limit ${limit}`);
    }
    process.exit(1);
  }
  console.log(`skill-lint: ${findSkillFiles(root).length} skills OK`);
  process.exit(0);
}
