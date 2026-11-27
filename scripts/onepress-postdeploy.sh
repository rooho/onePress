#!/usr/bin/env bash
# onepress-postdeploy.sh — 部署后验证唯一入口（run / register-defect / to-openspec / doctor）。
#
# 退出码：0 全部通过；1 检出缺陷；2 参数、环境或依赖错误。
set -uo pipefail

USAGE='Usage:
  onepress-postdeploy.sh run --url <URL> [--env staging|prod] [--lane 1|2|3]
                             [--storage-state <path>] [--trace <zip>] [--report-dir <dir>]
                             [--json] [--allow-writes --i-understand-risk]
  onepress-postdeploy.sh register-defect --route <path> --category <enum>
                             [--env staging|prod] [--module-span <a,b>] [--trace <zip>]
  onepress-postdeploy.sh to-openspec <defect_id> [--capability <name>] [--ui]
  onepress-postdeploy.sh doctor

Exit codes: 0 pass; 1 defect detected; 2 bad arguments/environment/dependency.'

die() { printf '%s\n' "$1" >&2; exit 2; }

# emit_json <json> —— `--json` 模式下把机器可读对象写到 stdout（含降级出口）。
emit_json() {
  if [ "$JSON_OUT" -eq 1 ]; then printf '%s\n' "$1"; fi
}

# json_escape <value> —— 把路径等字符串安全嵌入单行 JSON。
json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

CMD="${1:-}"
[ -n "$CMD" ] || die 'missing subcommand'
case "$CMD" in
  -h|--help) printf '%s\n' "$USAGE"; exit 0 ;;
esac
shift

URL="${ONEPRESS_POSTDEPLOY_URL:-}"
ENV_NAME="${ONEPRESS_POSTDEPLOY_ENV:-staging}"
STORAGE_STATE="${ONEPRESS_POSTDEPLOY_STORAGE_STATE:-}"
LANE_RAW=1
TRACE=""
REPORT_DIR=""
JSON_OUT=0
ROUTE_RAW=""
CATEGORY=""
MODULE_SPAN=""
CAPABILITY=""
UI_CHANGE=0
ALLOW_WRITES=0
UNDERSTAND_RISK=0
POSITIONAL=""

while [ $# -gt 0 ]; do
  case "$1" in
    --url)            [ $# -ge 2 ] || die 'missing value for --url'; URL="$2"; [ -n "$URL" ] || die 'empty value for --url'; shift 2 ;;
    --env)            [ $# -ge 2 ] || die 'missing value for --env'; ENV_NAME="$2"; shift 2 ;;
    --lane)           [ $# -ge 2 ] || die 'missing value for --lane'; LANE_RAW="$2"; shift 2 ;;
    --storage-state)  [ $# -ge 2 ] || die 'missing value for --storage-state'; STORAGE_STATE="$2"; shift 2 ;;
    --trace)          [ $# -ge 2 ] || die 'missing value for --trace'; TRACE="$2"; shift 2 ;;
    --report-dir)     [ $# -ge 2 ] || die 'missing value for --report-dir'; REPORT_DIR="$2"; shift 2 ;;
    --change)         [ $# -ge 2 ] || die 'missing value for --change'; shift 2 ;;
    --route)          [ $# -ge 2 ] || die 'missing value for --route'; ROUTE_RAW="$2"; shift 2 ;;
    --category)       [ $# -ge 2 ] || die 'missing value for --category'; CATEGORY="$2"; shift 2 ;;
    --module-span)    [ $# -ge 2 ] || die 'missing value for --module-span'; MODULE_SPAN="$2"; shift 2 ;;
    --capability)     [ $# -ge 2 ] || die 'missing value for --capability'; CAPABILITY="$2"; shift 2 ;;
    --json)           JSON_OUT=1; shift ;;
    --ui)             UI_CHANGE=1; shift ;;
    --allow-writes)   ALLOW_WRITES=1; shift ;;
    --i-understand-risk) UNDERSTAND_RISK=1; shift ;;
    -h|--help)        printf '%s\n' "$USAGE"; exit 0 ;;
    -*)               die "unknown option: $1" ;;
    *)                POSITIONAL="$1"; shift ;;
  esac
done

case "$CMD" in
  run|register-defect|to-openspec|doctor) ;;
  *) die "unknown command: $CMD" ;;
esac

case "$ENV_NAME" in
  staging|prod) ;;
  *) die "--env must be staging or prod (got: $ENV_NAME)" ;;
esac

case "$LANE_RAW" in
  ''|*[!0-9]*) die "invalid --lane: $LANE_RAW (expected 1|2|3)" ;;
esac
LANE=$((10#$LANE_RAW))
case "$LANE" in
  1|2|3) ;;
  *) die "invalid --lane: $LANE (expected 1|2|3)" ;;
esac

if [ "$ALLOW_WRITES" -eq 1 ] && [ "$UNDERSTAND_RISK" -ne 1 ]; then
  die '--allow-writes requires --i-understand-risk (dual switch)'
fi

ROOT="${ONEPRESS_POSTDEPLOY_ROOT:-$PWD}"
DEFECT_DIR="$ROOT/.onepress/postdeploy"
DEFECTS="$DEFECT_DIR/defects.jsonl"

normalize_route() {
  local path="$1"
  path="${path%%\?*}"
  path="${path%%#*}"
  while [ "${#path}" -gt 1 ] && [ "${path%/}" != "$path" ]; do
    path="${path%/}"
  done
  [ -n "$path" ] || path="/"
  printf '%s' "$path"
}

register_defect() {
  local route trace_rel="" id
  route="$(normalize_route "$ROUTE_RAW")"
  case "$CATEGORY" in
    contract_null|http_error|console_error|cross_module_state|a11y_contrast) ;;
    *) die "invalid --category: $CATEGORY" ;;
  esac
  if [ -n "$TRACE" ]; then
    [ -f "$TRACE" ] || die "trace not found: $TRACE"
    case "$TRACE" in
      "$DEFECT_DIR"/*) trace_rel="${TRACE#"$DEFECT_DIR"/}" ;;
      *) trace_rel="$(basename "$TRACE")" ;;
    esac
  fi
  mkdir -p "$DEFECT_DIR" || die "cannot create $DEFECT_DIR"
  id="$(node - "$DEFECTS" "$ENV_NAME" "$route" "$CATEGORY" "$MODULE_SPAN" "$trace_rel" <<'NODE'
const fs = require('fs');
const crypto = require('crypto');

const [file, env, route, category, spanRaw, trace] = process.argv.slice(2);

let lines = [];
if (fs.existsSync(file)) {
  lines = fs.readFileSync(file, 'utf8').split('\n').filter(Boolean);
}

let id = null;
const taken = new Set();
for (const line of lines) {
  try {
    const record = JSON.parse(line);
    if (record.defect_id) taken.add(record.defect_id);
    if (record.env === env && record.route === route && record.category === category) {
      id = record.defect_id;
    }
  } catch (_) {
    /* 损坏行跳过，其余记录照常读取 */
  }
}

const created = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
if (!id) {
  const seed = [env, route, category, created].join('|');
  const base = 'pd-' + crypto.createHash('sha256').update(seed).digest('hex').slice(0, 8);
  id = base;
  let suffix = 2;
  while (taken.has(id)) {
    id = base + '-' + suffix;
    suffix += 1;
  }
}

const span = spanRaw ? spanRaw.split(',').map((item) => item.trim()).filter(Boolean) : [];
const record = {
  defect_id: id,
  env,
  route,
  module_span: span,
  category,
  trace_path: trace || null,
  contract_diff: {},
  status: 'open',
  created_at: created
};
const payload = JSON.stringify(record);
if (Buffer.byteLength(payload) > 4096) {
  console.error('register-defect: line exceeds 4 KiB');
  process.exit(2);
}
fs.appendFileSync(file, payload + '\n');
process.stdout.write(id + '\n');
NODE
)" || exit 2
  printf '%s\n' "$id"
}

to_openspec() {
  local id="$1" hex dir meta d_env d_route d_category d_span
  # 设计 §3.3：哈希碰撞时 ID 追加 `-2`；回流必须接受该后缀。
  if ! printf '%s' "$id" | grep -Eq '^pd-[0-9a-f]{8}(-[0-9]+)?$'; then
    die "invalid defect_id: $id"
  fi
  hex="${id#pd-}"
  dir="$ROOT/openspec/changes/fix-pd-$hex"
  [ -f "$DEFECTS" ] || die "defects.jsonl not found: $DEFECTS"
  meta="$(node - "$DEFECTS" "$id" <<'NODE'
const fs = require('fs');
const [file, id] = process.argv.slice(2);
const lines = fs.readFileSync(file, 'utf8').split('\n').filter(Boolean);
let found = null;
for (const line of lines) {
  try {
    const record = JSON.parse(line);
    if (record.defect_id === id) found = record;
  } catch (_) {}
}
if (!found) process.exit(3);
process.stdout.write([found.env, found.route, found.category, (found.module_span || []).join(',')].join('\t'));
NODE
)" || die "defect not found: $id"
  IFS=$'\t' read -r d_env d_route d_category d_span <<< "$meta"

  if [ -e "$dir" ]; then
    die "change already exists: fix-pd-$hex"
  fi

  local cap="$CAPABILITY" skip=no cap_label="$CAPABILITY"
  if [ -n "$cap" ]; then
    case "$cap" in
      *..*|*/*|*[[:space:]]*) die "invalid --capability: $cap" ;;
    esac
  fi
  if [ -z "$cap" ]; then
    local hits="" count=1
    if [ -d "$ROOT/openspec/specs" ]; then
      hits="$(grep -rlF --include='spec.md' -- "$d_route" "$ROOT/openspec/specs" 2>/dev/null || true)"
      count="$(printf '%s' "$hits" | grep -c . || true)"
    else
      count=0
    fi
    if [ "$count" = "1" ]; then
      cap="$(basename "$(dirname "$(printf '%s' "$hits" | head -1)")")"
      cap_label="$cap"
    else
      skip=yes
      cap_label="待人工补规范"
    fi
  fi

  local schema="spec-driven" tier="fast" ui="no"
  if [ -f "$ROOT/openspec/config.yaml" ]; then
    schema="$(sed -n 's/^[[:space:]]*schema:[[:space:]]*\([A-Za-z0-9._-]*\).*/\1/p' "$ROOT/openspec/config.yaml" | head -1)"
    [ -n "$schema" ] || schema="spec-driven"
  fi
  if [ -n "$d_span" ]; then tier="standard"; fi
  [ "$UI_CHANGE" -eq 1 ] && ui="yes"

  mkdir -p "$dir" || die "cannot create $dir"

  {
    printf '**UI Change**: %s\n\n' "$ui"
    printf '## Why\n\n'
    printf '部署后验证在 `%s` 环境访问 `%s` 时命中 `%s`，缺陷已登记为 `%s`；需要把该失败固化为规范与永久回归用例，避免同一缺陷反复回归。\n\n' \
      "$d_env" "$d_route" "$d_category" "$id"
    printf '## What Changes\n\n'
    printf -- '- From: `%s` 关键字段为空或返回异常（`%s`）\n' "$d_route" "$d_category"
    printf -- '- To: `%s` 返回非空契约，渲染层无占位符泄漏，并有 `@postdeploy` 回归用例\n\n' "$d_route"
    printf '## Capabilities\n\n'
    printf -- '- `%s`\n\n' "$cap_label"
    printf '## Impact\n\n'
    printf -- '- 目标仓 `openspec/specs/%s/spec.md` 与 `tests/postdeploy/regressions/pd-%s.spec.ts`\n' "$cap_label" "$hex"
  } > "$dir/proposal.md"

  {
    printf '## 1. 回归用例先行\n\n'
    printf -- '- [ ] 1.1 先写 `tests/postdeploy/regressions/pd-%s.spec.ts` 并确认 RED — files: `tests/postdeploy/regressions/pd-%s.spec.ts` — verify: `npx playwright test --grep @postdeploy`\n' "$hex" "$hex"
    printf '  - RED: 复现 `%s` 的 `%s` 断言失败\n' "$d_route" "$d_category"
    printf '  - GREEN: 修复后四层断言全部通过\n'
    printf '  - REFACTOR: 断言收敛到 `contract-guard.ts`\n\n'
    printf '## 2. 修复与回归\n\n'
    printf -- '- [ ] 2.1 修复 `%s` 的 `%s` — files: `%s`\n' "$d_route" "$d_category" "$d_route"
    printf -- '- [ ] 2.2 全量回归 `bash dev/scripts/run-all-verifications.sh --jobs 4 --timing`\n'
  } > "$dir/tasks.md"

  {
    printf 'schema: %s\n' "$schema"
    printf 'x-tier: %s\n' "$tier"
    printf 'x-ui-change: %s\n' "$ui"
    [ "$skip" = yes ] && printf 'skip_specs: true\n'
  } > "$dir/.openspec.yaml"

  if [ "$skip" = no ]; then
    mkdir -p "$dir/specs/$cap"
    {
      printf '## ADDED Requirements\n\n'
      printf '### Requirement: `%s` 返回非空契约\n' "$d_route"
      printf '`%s` SHALL 返回合法响应：关键字段非空且渲染层不出现占位符泄漏。\n\n' "$d_route"
      printf '#### Scenario: 访问 `%s`\n' "$d_route"
      printf -- '- **WHEN** 访问 `%s`\n' "$d_route"
      printf -- '- **THEN** 关键字段非空且不出现 `undefined` / `NaN` / `[object Object]` / `Invalid Date`\n'
    } > "$dir/specs/$cap/spec.md"
  fi

  local rc=0 log="$DEFECT_DIR/to-openspec.log"
  mkdir -p "$DEFECT_DIR"
  if command -v openspec >/dev/null 2>&1 && [ -f "$ROOT/openspec/config.yaml" ]; then
    ( cd "$ROOT" && openspec validate --type change "fix-pd-$hex" --strict ) > "$log" 2>&1 || rc=$?
  else
    printf 'Validation Level: downgraded (openspec CLI or openspec/config.yaml missing); refusing unvalidated reflow\n' >&2
    rm -rf "$dir"
    exit 2
  fi
  if [ "$rc" -ne 0 ]; then
    rm -rf "$dir"
    printf 'to-openspec: strict validation failed; directory removed\n' >&2
    head -3 "$log" >&2 || true
    exit 1
  fi
  printf '%s\n' "$dir"
}

node_major() {
  node -p 'process.versions.node.split(".")[0]' 2>/dev/null || printf '0'
}

json_parseable() {
  node -e 'JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))' "$1" >/dev/null 2>&1
}

playwright_available_in() {
  command -v npx >/dev/null 2>&1 || return 1
  ( cd "$1" && npx --no-install playwright --version ) >/dev/null 2>&1
}

sanitize_url() {
  node -e 'try{const u=new URL(process.argv[1]);process.stdout.write(u.origin+u.pathname)}catch(_){let s=String(process.argv[1]).split(/[?#]/)[0];process.stdout.write(s.replace(/^([a-z][a-z0-9+.-]*:\/\/)[^@/]*@/i,"$1"))}' "$1"
}

run_lane1() {
  local report="${REPORT_DIR:-$DEFECT_DIR/reports}"
  local config="$ROOT/dev/postdeploy/playwright.config.ts"
  if [ ! -f "$config" ]; then
    config="$ROOT/playwright.config.ts"
  fi
  if [ ! -f "$config" ]; then
    printf 'Validation Level: downgraded (no playwright.config.ts; provide a @postdeploy suite)\n' >&2
    emit_json '{"lane":1,"verdict":"downgraded","exit_code":2,"reason":"no-config"}'
    exit 2
  fi
  local project_dir
  project_dir="$(dirname "$config")"
  if ! playwright_available_in "$project_dir"; then
    printf 'Validation Level: downgraded (playwright not installed under %s; run npm ci there)\n' "$project_dir" >&2
    emit_json '{"lane":1,"verdict":"downgraded","exit_code":2,"reason":"playwright-missing"}'
    exit 2
  fi

  # 先确认确实存在 @postdeploy 用例；无测试属依赖错误（exit 2），不是检出缺陷（exit 1）。
  if ! ( cd "$project_dir" && npx playwright test --config "$config" --grep @postdeploy --list --reporter=json ) 2>/dev/null | grep -q '"specs"'; then
    printf 'Validation Level: downgraded (no @postdeploy tests found under %s)\n' "$project_dir" >&2
    emit_json '{"lane":1,"verdict":"downgraded","exit_code":2,"reason":"no-tests"}'
    exit 2
  fi

  local rc=0 verdict="fail" run_log="$report/playwright.log"
  # 报告目录不可写属环境错误（INV-06：退出 2），不能因日志重定向失败被判成缺陷。
  if ! mkdir -p "$report" 2>/dev/null || ! : >"$run_log" 2>/dev/null; then
    printf 'Validation Level: downgraded (report dir not writable: %s)\n' "$report" >&2
    emit_json "{\"lane\":1,\"verdict\":\"downgraded\",\"exit_code\":2,\"reason\":\"report-dir-not-writable\",\"report\":\"$(json_escape "$report")\"}"
    exit 2
  fi
  (
    cd "$project_dir" || exit 2
    POSTDEPLOY_URL="$URL" \
    POSTDEPLOY_ENV="$ENV_NAME" \
    POSTDEPLOY_STORAGE_STATE="$STORAGE_STATE" \
    POSTDEPLOY_ALLOWLIST="$DEFECT_DIR/allowlist.json" \
    POSTDEPLOY_ALLOW_WRITES="$ALLOW_WRITES" \
    POSTDEPLOY_REPORT_DIR="$report" \
      npx playwright test --config "$config" --grep @postdeploy
  ) >"$run_log" 2>&1 || rc=$?
  if [ "$JSON_OUT" -ne 1 ] && [ -f "$run_log" ]; then cat "$run_log"; fi

  # Playwright 对「断言失败」与「运行时/浏览器缺失」都返回 1；后者属依赖错误（设计 §4），
  # MUST 退出 2，不能被误判为「检出缺陷」。
  if [ "$rc" -ne 0 ] && grep -Eqi "executable doesn.t exist|please run the following command to download new browsers|browserType\\.launch|host system is missing dependencies|failed to install browsers|cannot find module" "$run_log" 2>/dev/null; then
    printf 'Validation Level: downgraded (playwright runtime/browser missing; see %s)\n' "$run_log" >&2
    emit_json "{\"lane\":1,\"verdict\":\"downgraded\",\"exit_code\":2,\"reason\":\"playwright-runtime-missing\",\"log\":\"$(json_escape "$run_log")\"}"
    exit 2
  fi
  [ "$rc" -eq 0 ] && verdict="pass"
  if [ "$JSON_OUT" -eq 1 ]; then
    printf '{"lane":1,"verdict":"%s","exit_code":%d,"report":"%s","log":"%s"}\n' \
      "$verdict" "$rc" "$(json_escape "$report/guard-report.json")" "$(json_escape "$run_log")"
  fi
  case "$rc" in
    0) exit 0 ;;
    1) exit 1 ;;
    *) exit 2 ;;
  esac
}

validate_mcp_config() {
  local file="$DEFECT_DIR/mcp.json"
  if [ ! -f "$file" ]; then
    emit_json '{"lane":3,"verdict":"downgraded","exit_code":2,"reason":"mcp-config-missing"}'
    die "mcp.json not found: $file"
  fi
  JSON_OUT="$JSON_OUT" node - "$file" <<'NODE' || exit 2
const fs = require('fs');
const [file] = process.argv.slice(2);
let doc;
try {
  doc = JSON.parse(fs.readFileSync(file, 'utf8'));
} catch (_) {
  console.error('mcp.json: invalid JSON');
  if (process.env.JSON_OUT === '1') {
    console.log(JSON.stringify({ lane: 3, verdict: 'downgraded', exit_code: 2, reason: 'mcp-config-invalid-json' }));
  }
  process.exit(2);
}
const errors = [];
for (const name of ['playwright_mcp', 'devtools_mcp']) {
  const entry = doc[name];
  if (!entry || typeof entry !== 'object') {
    errors.push(`${name} missing`);
    continue;
  }
  const version = String(entry.version || '');
  if (!version) errors.push(`${name}.version empty`);
  else if (/^(latest|\*|\^|~)/.test(version)) errors.push(`${name}.version=${version} (must be pinned)`);
  else if (!/^\d+\.\d+(\.\d+|\.x)$/.test(version)) errors.push(`${name}.version=${version} (must be pinned)`);
  const flags = Array.isArray(entry.flags) ? entry.flags : [];
  if (flags.indexOf('--isolated') < 0) errors.push(`${name}.flags missing --isolated`);
}
const pm = doc.playwright_mcp || {};
const pmFlags = Array.isArray(pm.flags) ? pm.flags : [];
const patternIndex = pmFlags.indexOf('--allowedUrlPattern');
if (patternIndex < 0 || !pmFlags[patternIndex + 1]) {
  errors.push('playwright_mcp.flags missing --allowedUrlPattern');
}
const rounds = doc.max_rounds;
if (!Number.isInteger(rounds) || rounds < 1 || rounds > 30) {
  errors.push(`max_rounds=${rounds} (must be 1..30)`);
}
if (errors.length > 0) {
  for (const error of errors) console.error('mcp.json: ' + error);
  if (process.env.JSON_OUT === '1') {
    console.log(JSON.stringify({ lane: 3, verdict: 'downgraded', exit_code: 2, reason: 'invalid-mcp-config' }));
  }
  process.exit(2);
}
NODE
}

run_lane2() {
  [ -f "$TRACE" ] || die "trace not found: $TRACE"
  # Playwright trace 是 zip 归档；任意文件不得被当作已解析的 trace 直接判 pass。
  if ! node -e 'const fs=require("fs");const b=Buffer.alloc(4);const fd=fs.openSync(process.argv[1],"r");fs.readSync(fd,b,0,4,0);fs.closeSync(fd);process.exit(b.toString("hex")==="504b0304"?0:1)' "$TRACE" 2>/dev/null; then
    printf 'Validation Level: downgraded (trace is not a playwright zip archive)\n' >&2
    emit_json '{"lane":2,"verdict":"downgraded","exit_code":2,"reason":"invalid-trace"}'
    exit 2
  fi
  local pdir="$ROOT/dev/postdeploy"
  [ -d "$pdir" ] || pdir="$ROOT"
  if ! playwright_available_in "$pdir"; then
    printf 'Validation Level: downgraded (playwright not installed; cannot parse trace)\n' >&2
    emit_json '{"lane":2,"verdict":"downgraded","exit_code":2,"reason":"playwright-missing"}'
    exit 2
  fi
  local slug="lane2" out bytes digest now safe_url
  [ -n "$ROUTE_RAW" ] && slug="$(normalize_route "$ROUTE_RAW" | tr '/ ' '__')"
  safe_url="$(sanitize_url "$URL")"
  mkdir -p "$DEFECT_DIR/diagnose" || die "cannot create $DEFECT_DIR/diagnose"
  out="$DEFECT_DIR/diagnose/$slug.md"
  bytes="$(wc -c < "$TRACE" | tr -d ' ')"
  digest="$(node -e 'const fs=require("fs"),c=require("crypto");process.stdout.write(c.createHash("sha256").update(fs.readFileSync(process.argv[1])).digest("hex"))' "$TRACE")"
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  {
    printf '# Lane 2 诊断摘要\n\n'
    printf -- '- 环境：%s\n' "$ENV_NAME"
    printf -- '- 入口：%s\n' "$safe_url"
    printf -- '- Trace：%s\n' "$(basename "$TRACE")"
    printf -- '- 字节数：%s\n' "$bytes"
    printf -- '- sha256：%s\n' "$digest"
    printf -- '- 生成时间：%s\n' "$now"
    printf -- '- 说明：摘要仅记录 trace 元信息；不写入请求头、Cookie、Authorization 或响应体原文。\n'
  } > "$out"
  if [ "$JSON_OUT" -eq 1 ]; then
    printf '{"lane":2,"verdict":"pass","diagnose":"%s"}\n' "$out"
  else
    printf 'diagnose: %s\n' "$out"
    printf 'npx playwright show-trace %s\n' "$TRACE"
  fi
  exit 0
}

run_lane3() {
  validate_mcp_config
  local file="$DEFECT_DIR/mcp.json"
  JSON_OUT="$JSON_OUT" node - "$file" <<'NODE'
const fs = require('fs');
const doc = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));
const pm = doc.playwright_mcp;
const dm = doc.devtools_mcp;
const commands = [
  `npx -y ${pm.package || '@playwright/mcp'}@${pm.version} ${pm.flags.join(' ')}`.trim(),
  `npx -y ${dm.package || 'chrome-devtools-mcp'}@${dm.version} ${dm.flags.join(' ')}`.trim()
];
if (process.env.JSON_OUT === '1') {
  console.log(JSON.stringify({ lane: 3, verdict: 'pass', commands }));
} else {
  console.log('lane 3: config valid');
  for (const command of commands) console.log(command);
}
NODE
  exit 0
}

doctor_check() {
  local fails=0 major allow mcp
  if [ "$JSON_OUT" -eq 1 ]; then
    exec 3>&1
    exec 1>/dev/null
  fi
  if [ -n "$URL" ]; then
    printf 'OK   url configured\n'
    if node -e 'fetch(process.argv[1],{signal:AbortSignal.timeout(3000)}).then(()=>process.exit(0)).catch(()=>process.exit(1))' "$URL" >/dev/null 2>&1; then
      printf 'OK   url reachable\n'
    else
      printf 'FAIL url unreachable: %s\n' "$URL"
      fails=$((fails + 1))
    fi
  else
    printf 'FAIL url missing (--url or ONEPRESS_POSTDEPLOY_URL)\n'
    fails=$((fails + 1))
  fi

  if [ -n "$STORAGE_STATE" ] && [ -s "$STORAGE_STATE" ]; then
    printf 'OK   storage-state readable\n'
  else
    printf 'FAIL storage-state missing or empty; export the login state first\n'
    fails=$((fails + 1))
  fi

  major="$(node_major)"
  if [ "${major:-0}" -ge 20 ] 2>/dev/null; then
    printf 'OK   node >= 20 (%s)\n' "$major"
  else
    printf 'FAIL node >= 20 (got %s)\n' "${major:-0}"
    fails=$((fails + 1))
  fi

  if command -v npx >/dev/null 2>&1; then
    printf 'OK   npx present\n'
  else
    printf 'FAIL npx missing\n'
    fails=$((fails + 1))
  fi

  allow="$ROOT/.onepress/postdeploy/allowlist.json"
  if [ -f "$allow" ]; then
    if json_parseable "$allow"; then
      printf 'OK   allowlist.json parseable\n'
    else
      printf 'FAIL allowlist.json invalid JSON\n'
      fails=$((fails + 1))
    fi
  else
    printf 'OK   allowlist.json absent (empty allowlist)\n'
  fi

  mcp="$ROOT/.onepress/postdeploy/mcp.json"
  if [ -f "$mcp" ]; then
    if ( DEFECT_DIR="$DEFECT_DIR"; validate_mcp_config ) >/dev/null 2>&1; then
      printf 'OK   mcp.json version-locked and isolated\n'
    else
      printf 'FAIL mcp.json failed version lock / isolated / max_rounds checks\n'
      fails=$((fails + 1))
    fi
  else
    printf 'OK   mcp.json absent (lane 3 requires it)\n'
  fi

  if [ "$fails" -eq 0 ]; then
    printf 'doctor: OK\n'
    if [ "$JSON_OUT" -eq 1 ]; then
      printf '{"doctor":"ok","failed_checks":0}\n' >&3
      exec 1>&3 3>&-
    fi
    return 0
  fi
  printf 'doctor: FAIL (%d checks)\n' "$fails"
  if [ "$JSON_OUT" -eq 1 ]; then
    printf '{"doctor":"fail","failed_checks":%d}\n' "$fails" >&3
    exec 1>&3 3>&-
  fi
  return 2
}

case "$CMD" in
  run)
    if [ "$LANE" -eq 2 ] && [ -z "$TRACE" ]; then
      die 'lane 2 requires --trace <zip>'
    fi
    if [ "$LANE" -ne 3 ]; then
      [ -n "$URL" ] || die 'missing --url (or ONEPRESS_POSTDEPLOY_URL)'
      [ -n "$STORAGE_STATE" ] || die 'missing --storage-state; export the login state first'
      [ -f "$STORAGE_STATE" ] || die "storage-state not found: $STORAGE_STATE"
    fi
    case "$LANE" in
      1) run_lane1 ;;
      2) run_lane2 ;;
      3) run_lane3 ;;
    esac
    ;;
  doctor)
    doctor_check
    exit $?
    ;;
  register-defect)
    [ -n "$ROUTE_RAW" ] || die 'register-defect requires --route'
    [ -n "$CATEGORY" ] || die 'register-defect requires --category'
    register_defect
    ;;
  to-openspec)
    [ -n "$POSITIONAL" ] || die 'to-openspec requires <defect_id>'
    to_openspec "$POSITIONAL"
    ;;
esac
