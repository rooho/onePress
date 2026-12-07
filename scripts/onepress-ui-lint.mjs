#!/usr/bin/env node
// onepress-ui-lint.mjs — 零依赖 UI 令牌与静态 a11y 检查器。
// 规则表驱动：原始色值、图片缺 alt、非语义点击、表单控件缺标签。
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { extname, join, relative, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

export const UI_EXTENSIONS = new Set(['.tsx', '.jsx', '.vue']);

export const IGNORED_DIRS = new Set([
  'node_modules', '.git', 'dist', 'build', '.next', 'coverage', '.onepress',
  '.worktrees', 'test-results', 'playwright-report', '.gate-test', '.cache',
]);

function lineAt(text, index) {
  return text.slice(0, index).split('\n').length;
}

function snippet(raw) {
  return raw.replace(/\s+/g, ' ').trim().slice(0, 120);
}

function tags(text, names) {
  const pattern = new RegExp(`<(${names.join('|')})\\b[^>]*>`, 'gi');
  return [...text.matchAll(pattern)].map(match => ({ name: match[1].toLowerCase(), raw: match[0], index: match.index }));
}

function rawColors(text) {
  const pattern = /(#[0-9a-fA-F]{3,8}\b|\brgba?\s*\(|\bhsla?\s*\()/g;
  return [...text.matchAll(pattern)].map(match => ({ index: match.index, raw: match[0] }));
}

function imagesWithoutAlt(text) {
  return tags(text, ['img']).filter(tag => !/\balt\s*=/.test(tag.raw));
}

function nonSemanticClicks(text) {
  const clickable = /(onClick|onclick|@click|v-on:click)/;
  const accessible = /(role\s*=|tabIndex\s*=|tabindex\s*=|onKeyDown|onKeyUp|onKeyPress|@keydown|@keyup|@keypress)/i;
  return tags(text, ['div', 'span']).filter(tag => clickable.test(tag.raw) && !accessible.test(tag.raw));
}

function formControlsWithoutLabel(text) {
  const labelTargets = new Set(
    [...text.matchAll(/<label\b[^>]*\b(?:htmlFor|for)\s*=\s*["']([^"']+)["']/gi)].map(match => match[1])
  );
  return tags(text, ['input', 'select', 'textarea']).filter(tag => {
    if (/(aria-label|aria-labelledby|title)\s*=/.test(tag.raw)) return false;
    const type = (tag.raw.match(/\btype\s*=\s*["']([^"']+)["']/i) || [])[1]?.toLowerCase();
    if (tag.name === 'input' && ['hidden', 'submit', 'button', 'reset', 'image'].includes(type)) return false;
    const id = (tag.raw.match(/\bid\s*=\s*["']([^"']+)["']/i) || [])[1];
    return !(id && labelTargets.has(id));
  });
}

export const RULES = [
  {
    id: 'raw-color',
    message: 'raw color literal; use a semantic Tailwind token',
    scan: text => rawColors(text).map(hit => ({ index: hit.index, raw: hit.raw })),
  },
  {
    id: 'img-alt',
    message: '<img> is missing alt',
    scan: text => imagesWithoutAlt(text).map(tag => ({ index: tag.index, raw: tag.raw })),
  },
  {
    id: 'non-semantic-click',
    message: 'click handler on <div>/<span> needs a semantic element, role, tabIndex and keyboard handling',
    scan: text => nonSemanticClicks(text).map(tag => ({ index: tag.index, raw: tag.raw })),
  },
  {
    id: 'form-label',
    message: 'form control is missing a label (aria-label, aria-labelledby, title, or matching <label for>)',
    scan: text => formControlsWithoutLabel(text).map(tag => ({ index: tag.index, raw: tag.raw })),
  },
];

export function lintText(text) {
  const findings = [];
  for (const rule of RULES) {
    for (const hit of rule.scan(text)) {
      findings.push({ rule: rule.id, message: rule.message, line: lineAt(text, hit.index), snippet: snippet(hit.raw) });
    }
  }
  return findings.sort((a, b) => a.line - b.line || a.rule.localeCompare(b.rule));
}

export function collectUiFiles(root) {
  const files = [];
  const walk = dir => {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      if (entry.isDirectory()) {
        if (!IGNORED_DIRS.has(entry.name)) walk(join(dir, entry.name));
        continue;
      }
      if (entry.isFile() && UI_EXTENSIONS.has(extname(entry.name))) files.push(join(dir, entry.name));
    }
  };
  walk(root);
  return files.sort();
}

export function lintFiles(root) {
  const findings = [];
  for (const file of collectUiFiles(root)) {
    const text = readFileSync(file, 'utf8');
    for (const finding of lintText(text)) findings.push({ file: relative(root, file), ...finding });
  }
  return findings;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const index = process.argv.indexOf('--root');
  const root = resolve(index >= 0 ? process.argv[index + 1] : process.cwd());
  if (!existsSync(root) || !statSync(root).isDirectory()) {
    console.error(`ui-lint: root not found: ${root}`);
    process.exit(1);
  }
  const files = collectUiFiles(root);
  const findings = lintFiles(root);
  for (const finding of findings) {
    console.error(`${finding.file}:${finding.line} [${finding.rule}] ${finding.message}: ${finding.snippet}`);
  }
  if (findings.length) {
    console.error(`ui-lint: ${files.length} files, ${findings.length} findings`);
    process.exit(1);
  }
  console.log(`ui-lint: ${files.length} files OK`);
  process.exit(0);
}
