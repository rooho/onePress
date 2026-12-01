#!/usr/bin/env bash
# onePress verification evidence lint (no runtime dependencies).
#
# Usage:
#   bash scripts/onepress-evidence-lint.sh --change openspec/changes/<name>
#   bash scripts/onepress-evidence-lint.sh <path/to/verification-evidence.md>
#
# Checks the V2.2 evidence contract: required sections, fresh command
# output blocks with exit codes, an evidence table, zero Critical /
# Important findings, no speculative wording, and UI gate evidence when
# ui-spec.md exists. Exit 0 when there is no FAIL; otherwise 1.
set -uo pipefail

usage() {
  cat <<'EOF'
Usage:
  bash scripts/onepress-evidence-lint.sh --change openspec/changes/<name> [--legacy]
  bash scripts/onepress-evidence-lint.sh <path/to/verification-evidence.md>

Checks the V2.2 verification evidence contract. --legacy downgrades missing
v8 fields (Review Round / Reviewed Range / Ledger) to WARN. Exit 0 when
there is no FAIL; otherwise 1.
EOF
}

CHANGE_DIR=""
REPORT=""
LEGACY=0
TDD_COUNTS=""
TDD_COUNTS_VALID=0

while [ $# -gt 0 ]; do
  case "$1" in
    --change)
      [ $# -ge 2 ] && [ -n "$2" ] || { printf 'missing value for --change\n' >&2; exit 2; }
      CHANGE_DIR="$2"
      shift 2
      ;;
    --legacy)
      LEGACY=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      printf 'unknown option: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
    *)
      REPORT="$1"
      shift
      ;;
  esac
done

# evidence_round —— 冷审轮次由台账派生（**Review Round**: N）。
# 没有台账时不写 round："未知"不能被当成"第一轮"，否则首轮通过率会被污染。
evidence_round() {
  local round=""
  if [ -n "${ONEPRESS_EVIDENCE_ROUND:-}" ]; then
    round="$ONEPRESS_EVIDENCE_ROUND"
  elif [ -n "${CHANGE_DIR:-}" ] && [ -f "$CHANGE_DIR/review-ledger.md" ]; then
    # 规范字段是 **review_round**（模板/verify 均用此名）；兼用旧写法 **Review Round**。
    round="$(tr -d '\r' < "$CHANGE_DIR/review-ledger.md" \
      | sed -nE 's/^\*\*(review_round|Review Round)\*\*:[[:space:]]*`?([0-9]+)`?.*$/\2/p' \
      | head -n 1)"
  fi
  case "$round" in
    ''|*[!0-9]*) return 0 ;;
  esac
  printf '%s' "$round"
}

# tdd_counts <apply.md> —— 统计 passed/failed/skipped。
# 优先读取唯一 TDD Evidence 表；历史四列表按兼容模式读取。
# 没有统计表时回退到旧编号任务块。歧义输入返回非零，不发射猜测计数。
tdd_counts() {
  [ -f "$1" ] || return 0
  awk '
    function trim(s) {
      gsub(/^[[:space:]\r]+|[[:space:]\r]+$/, "", s)
      return s
    }
    function clean(s) {
      s = trim(s)
      gsub(/^`|`$/, "", s)
      return trim(s)
    }
    function fail(message) {
      printf "[tdd-evidence] %s\n", message > "/dev/stderr"
      invalid = 1
      exit 1
    }
    function has_evidence(s) {
      s = clean(s)
      if (s == "" || s == "—" || s == "-" || s == "N/A" || tolower(s) == "none") return 0
      if (tolower(s) ~ /应该能通过|看起来正确|看起来没问题|理论上(能|可以|应该)|probably|should pass|looks (good|correct)/) return 0
      return 1
    }
    function count_structured(task, status, red, green) {
      status = toupper(status)
      if (status == "PASS") {
        if (!has_evidence(red) || !has_evidence(green)) fail("PASS task " task " requires explicit RED/GREEN evidence")
        passed++
      } else if (status == "FAIL") {
        failed++
      } else if (status == "N/A") {
        if (!has_evidence(red) && !has_evidence(green)) fail("N/A task " task " requires a reason")
        skipped++
      } else {
        fail("invalid status for task " task ": " status)
      }
    }
    function flush_legacy() {
      if (block == "") return
      legacy_blocks[++n_legacy] = block
      block = ""
    }
    # count_legacy —— 只有不存在权威统计表时才调用；按任务号查重后计数。
    function count_legacy(   i, b, id) {
      for (i = 1; i <= n_legacy; i++) {
        b = legacy_blocks[i]
        id = b
        sub(/^- \[[ x]\] /, "", id)
        sub(/[[:space:]].*$/, "", id)
        if (id != "") {
          if (id in l_seen) fail("duplicate task id: " id)
          l_seen[id] = 1
        }
        if (b ~ /TDD:[ ]*N\/A/) l_skipped++
        else if (b ~ /RED:/ && b ~ /GREEN:/) l_passed++
        else if (b ~ /GREEN:/) l_failed++
      }
    }
    /^##[[:space:]]+TDD Evidence[[:space:]]*$/ {
      if (tdd_headings > 0) fail("multiple TDD Evidence sections")
      tdd_headings++
      in_tdd = 1
      in_table = 0
      in_exceptions = 0
      next
    }
    /^##[[:space:]]/ && in_tdd {
      in_tdd = 0
      in_table = 0
      in_exceptions = 0
    }
    in_tdd && /^\*\*TDD exceptions/ {
      in_exceptions = 1
      in_table = 0
      next
    }
    in_exceptions && /TDD:[ ]*N\/A/ { x_skipped++; next }
    in_tdd && !in_exceptions && /^[[:space:]]*Task[[:space:]]*\|/ {
      fail("TDD Evidence table header must start with a pipe")
    }
    in_tdd && !in_exceptions && /^\|/ {
      n = split($0, cells, /\|/)
      count = n - 2
      first = clean(cells[2])
      if (first == "Task") {
        if (table_kind != "") fail("multiple TDD Evidence tables")
        if (count == 4 && clean(cells[3]) == "Status" && clean(cells[4]) == "RED" && clean(cells[5]) == "GREEN") {
          table_kind = "structured"
        } else if (count == 4 && clean(cells[3]) ~ /^RED/ && clean(cells[4]) ~ /^GREEN/ && clean(cells[5]) ~ /^REFACTOR/) {
          table_kind = "historical"
        } else {
          fail("invalid TDD Evidence table columns (expected Task, Status, RED, GREEN)")
        }
        in_table = 1
        next
      }
      if (table_kind == "" && count == 4 && clean(cells[3]) == "Status") {
        fail("unrecognized TDD Evidence table header: first column must be Task")
      }
      if (table_kind == "" || !in_table) next
      if (clean(cells[2]) ~ /^:?-+:?$/ && clean(cells[3]) ~ /^:?-+:?$/) next
      if (count != 4) fail("invalid TDD Evidence table row columns")
      task = clean(cells[2])
      if (task == "") fail("empty task id in TDD Evidence table")
      if (task in seen) fail("duplicate task id: " task)
      seen[task] = 1
      if (table_kind == "structured") {
        count_structured(task, clean(cells[3]), clean(cells[4]), clean(cells[5]))
      } else {
        red = clean(cells[3])
        green = clean(cells[4])
        if (red ~ /TDD:[ ]*N\/A/) skipped++
        else if (has_evidence(red) && has_evidence(green)) passed++
        else if (has_evidence(green)) failed++
        else fail("historical task " task " requires RED/GREEN evidence")
      }
      next
    }
    in_tdd && table_kind != "" && in_table && $0 !~ /^\|/ && $0 !~ /^[[:space:]]*$/ { in_table = 0 }
    /^- \[[ x]\] [0-9]/ { flush_legacy(); block = $0; next }
    { if (block != "") block = block "\n" $0 }
    END {
      if (invalid) exit 1
      if (table_kind == "") {
        flush_legacy()
        count_legacy()
        passed = l_passed
        failed = l_failed
        skipped = l_skipped + x_skipped
      } else {
        skipped += x_skipped
      }
      printf "%d %d %d\n", passed + 0, failed + 0, skipped + 0
    }
  ' "$1"
}

# 遥测埋点：任何退出路径都写 1 条事件；失败静默，不改变退出码。
_telemetry_on_exit() {
  local rc=$?
  local status=pass
  local round=""
  [ "$rc" -eq 0 ] || status=fail
  round="$(evidence_round)"
  local -a args=(emit evidence.finish --status "$status" --duration-ms "$((SECONDS * 1000))")
  [ -n "$round" ] && args+=(--round "$round")
  [ -n "${CHANGE_DIR:-}" ] && args+=(--change "$(basename "$CHANGE_DIR")")
  args+=(--payload "{\"passed\":${PASS:-0},\"failed\":${FAIL:-0}}")
  bash "${BASH_SOURCE[0]%/*}/onepress-telemetry.sh" "${args[@]}" >/dev/null 2>&1 || true

  # apply.md 缺失时不发 tdd.finish（无 TDD 记录不等于覆盖率 0）。
  [ "${TDD_COUNTS_VALID:-0}" = "1" ] || return 0
  local passed=0 failed=0 skipped=0 tdd_status=pass
  read -r passed failed skipped <<EOF
$TDD_COUNTS
EOF
  [ "${failed:-0}" -gt 0 ] && tdd_status=fail
  local -a targs=(emit tdd.finish --status "$tdd_status" --change "$(basename "$CHANGE_DIR")"
    --payload "{\"passed\":${passed:-0},\"failed\":${failed:-0},\"skipped\":${skipped:-0}}")
  [ -n "$round" ] && targs+=(--round "$round")
  bash "${BASH_SOURCE[0]%/*}/onepress-telemetry.sh" "${targs[@]}" >/dev/null 2>&1 || true
}
trap _telemetry_on_exit EXIT

if [ -n "$CHANGE_DIR" ]; then
  CHANGE_DIR="${CHANGE_DIR%/}"
  REPORT="$CHANGE_DIR/verification-evidence.md"
fi
if [ -z "$REPORT" ]; then
  usage >&2
  exit 2
fi
if [ -d "$REPORT" ]; then
  REPORT="${REPORT%/}/verification-evidence.md"
fi
if [ -z "$CHANGE_DIR" ]; then
  CHANGE_DIR="$(dirname "$REPORT")"
fi
if [ ! -f "$REPORT" ]; then
  printf '[FAIL] verification-evidence.md not found: %s\n' "$REPORT" >&2
  exit 1
fi
if [ -f "$CHANGE_DIR/apply.md" ]; then
  if ! TDD_COUNTS="$(tdd_counts "$CHANGE_DIR/apply.md")"; then
    exit 1
  fi
  TDD_COUNTS_VALID=1
fi

TEXT="$(tr -d '\r' < "$REPORT")"
if [ -z "${TEXT//[[:space:]]/}" ]; then
  printf '[FAIL] verification-evidence.md is empty: %s\n' "$REPORT" >&2
  exit 1
fi

PASS=0
FAIL=0

ok()   { printf '  [PASS] %s\n' "$1"; PASS=$((PASS + 1)); }
bad()  { printf '  [FAIL] %s\n' "$1" >&2; FAIL=$((FAIL + 1)); }
skip() { printf '  [SKIP] %s\n' "$1"; }
warn() { printf '  [WARN] %s\n' "$1"; }

printf 'evidence-lint: %s\n' "$REPORT"

echo '== required sections =='
for section in '1\. Commands' '2\. Fresh Command Results' '3\. Evidence Table' '4\. Cold-Context Review' 'Overall Decision'; do
  if printf '%s\n' "$TEXT" | grep -qE "^##[[:space:]]+${section}[[:space:]]*$"; then
    ok "section: ## $section"
  else
    bad "missing section: ## $section"
  fi
done

echo '== fresh command output blocks =='
BLOCK_STATS="$(printf '%s\n' "$TEXT" | awk '
  /^```text[[:space:]]*$/ { in_block = 1; code = -1; next }
  /^```[[:space:]]*$/ {
    if (in_block && code >= 0) { n++; if (code == 0) z++; else nz++ }
    in_block = 0
    next
  }
  in_block && match($0, /exit code: [0-9]+/) {
    code = substr($0, RSTART + 11, RLENGTH - 11) + 0
  }
  END { print n + 0, z + 0, nz + 0 }
')"
read -r BLOCK_COUNT ZERO_BLOCKS NONZERO_BLOCKS <<< "$BLOCK_STATS"
if [ "${BLOCK_COUNT:-0}" -ge 2 ]; then
  ok "text blocks with exit code: $BLOCK_COUNT (>= 2)"
else
  bad "text blocks with exit code: ${BLOCK_COUNT:-0} (need at least 2)"
fi
if [ "${ZERO_BLOCKS:-0}" -ge 1 ]; then
  ok "text blocks with exit code 0: $ZERO_BLOCKS"
else
  bad 'no text block shows a successful (exit code 0) command'
fi

EXCLUSION_BLOCK="$(printf '%s\n' "$TEXT" | awk '
  /^\*\*Warnings \/ exclusions\*\*/ { f = 1; next }
  f && /^##[[:space:]]/ { exit }
  f { print }
')"
HAS_EXCLUSION=0
if printf '%s\n' "$EXCLUSION_BLOCK" | grep -qE '^[[:space:]]*[-*][[:space:]]+'; then
  if ! printf '%s\n' "$EXCLUSION_BLOCK" | grep -qiE 'none'; then
    HAS_EXCLUSION=1
  fi
fi
if [ "${NONZERO_BLOCKS:-0}" -gt 0 ] && [ "$HAS_EXCLUSION" = 0 ]; then
  bad "$NONZERO_BLOCKS text block(s) have a non-zero exit code with no exclusion rule"
else
  ok "non-zero exit blocks: ${NONZERO_BLOCKS:-0} (exclusion: $HAS_EXCLUSION)"
fi

echo '== evidence table =='
TABLE_STATS="$(printf '%s\n' "$TEXT" | awk -F'|' '
  /^\|/ {
    e = $4
    gsub(/^[[:space:]`]+|[[:space:]`]+$/, "", e)
    if (e ~ /^[0-9]+$/) { n++; if (e == 0) z++; else nz++ }
  }
  END { print n + 0, z + 0, nz + 0 }
')"
read -r TABLE_ROWS ZERO_ROWS NONZERO_ROWS <<< "$TABLE_STATS"
if [ "${ZERO_ROWS:-0}" -ge 1 ]; then
  ok "evidence table rows with exit code 0: $ZERO_ROWS (of ${TABLE_ROWS:-0})"
else
  bad 'evidence table has no row with exit code 0'
fi
if [ "${NONZERO_ROWS:-0}" -gt 0 ] && [ "$HAS_EXCLUSION" = 0 ]; then
  bad "$NONZERO_ROWS evidence table row(s) have a non-zero exit code with no exclusion rule"
else
  ok "non-zero evidence rows: ${NONZERO_ROWS:-0} (exclusion: $HAS_EXCLUSION)"
fi

echo '== speculative wording =='
BANNED="$(printf '%s\n' "$TEXT" | grep -nE '应该能通过|看起来正确|看起来没问题|理论上(能|可以|应该)|probably|should pass|looks (good|correct)|I think it works' || true)"
if [ -n "$BANNED" ]; then
  bad 'speculative wording found'
  printf '%s\n' "$BANNED" | head -10 | sed 's/^/           /'
else
  ok 'no speculative wording'
fi

echo '== unresolved template placeholders =='
if printf '%s\n' "$TEXT" | grep -qE '<change-name>|<exact command>|exit code: <'; then
  bad 'unresolved template placeholders found'
else
  ok 'no unresolved placeholders'
fi

echo '== cold-context review =='
if printf '%s\n' "$TEXT" | grep -qE '^- ?\**Mode\**[[:space:]]*:[[:space:]]*`?(subagent|human-fresh-session)`?[[:space:]]*$'; then
  ok 'Mode: subagent|human-fresh-session'
else
  bad 'missing or invalid Mode (expected subagent|human-fresh-session)'
fi
CRIT="$(printf '%s\n' "$TEXT" | grep -m1 -oE '^- ?\**Critical\**[[:space:]]*:[[:space:]]*`?[0-9]+`?' | grep -oE '[0-9]+' || true)"
IMP="$(printf '%s\n' "$TEXT" | grep -m1 -oE '^- ?\**Important\**[[:space:]]*:[[:space:]]*`?[0-9]+`?' | grep -oE '[0-9]+' || true)"
if [ -z "$CRIT" ]; then
  bad 'missing "- **Critical**: <n>" line'
elif [ "$CRIT" = "0" ]; then
  ok 'Critical: 0'
else
  bad "Critical: $CRIT (must be 0)"
fi
if [ -z "$IMP" ]; then
  bad 'missing "- **Important**: <n>" line'
elif [ "$IMP" = "0" ]; then
  ok 'Important: 0'
else
  bad "Important: $IMP (must be 0)"
fi

if printf '%s\n' "$TEXT" | grep -qE '^\*\*Validation Level\*\*:'; then
  ok 'Validation Level present'
  if printf '%s\n' "$TEXT" | grep -qE '^\*\*Validation Level\*\*:.*downgraded'; then
    if printf '%s\n' "$TEXT" | grep -qiE 'alternative|替代证据'; then
      ok 'downgraded report lists alternative evidence'
    else
      bad 'downgraded report must list alternative evidence'
    fi
  fi
else
  bad 'missing **Validation Level**: line'
fi

echo '== review range fields =='
field_present() { printf '%s\n' "$TEXT" | grep -qE "^-?[[:space:]]*\*\*$1\*\*:"; }
for f in 'Review Round' 'Reviewed Range' 'Ledger'; do
  if field_present "$f"; then
    ok "field: $f"
  elif [ "$LEGACY" = 1 ]; then
    warn "field: $f missing (legacy)"
  else
    bad "missing '- **$f**:' line"
  fi
done

RANGE_VAL="$(printf '%s\n' "$TEXT" | sed -n 's/^-*[[:space:]]*\*\*Reviewed Range\*\*:[[:space:]]*`\{0,1\}\([^`]*\)`\{0,1\}.*/\1/p' | head -1)"
if [ -n "$RANGE_VAL" ] && printf '%s\n' "$TEXT" | grep -qE '^- \[[xX]\].*PASS'; then
  case "$RANGE_VAL" in
    full*) ok 'PASS round uses a full range' ;;
    *) bad "PASS round MUST record 'Reviewed Range: full ...' (got '$RANGE_VAL')" ;;
  esac
fi

echo '== summary block size =='
OVERSIZE="$(printf '%s\n' "$TEXT" | awk '
  /^```text[[:space:]]*$/ { inb = 1; n = 0; haslog = 0; next }
  /^```[[:space:]]*$/ {
    if (inb && n > 40 && !haslog) printf "%d\n", n
    inb = 0; next
  }
  inb { n++; if ($0 ~ /^log: /) haslog = 1 }')"
if [ -n "$OVERSIZE" ]; then
  bad "result block(s) exceed 40 lines without a 'log:' line: $(printf '%s' "$OVERSIZE" | tr '\n' ' ')"
else
  ok 'result blocks are summarized (<=40 lines or carry log:)'
fi

echo '== doc sync =='
BASE_VAL="$(printf '%s\n' "$TEXT" | sed -n 's/^-*[[:space:]]*\*\*BASE_SHA\*\*:[[:space:]]*`\{0,1\}\([^`]*\)`\{0,1\}.*/\1/p' | head -1)"
HEAD_VAL="$(printf '%s\n' "$TEXT" | sed -n 's/^-*[[:space:]]*\*\*HEAD_SHA\*\*:[[:space:]]*`\{0,1\}\([^`]*\)`\{0,1\}.*/\1/p' | head -1)"
if [ -n "$BASE_VAL" ] && [ -n "$HEAD_VAL" ] \
   && git -C "$CHANGE_DIR" rev-parse --git-dir >/dev/null 2>&1 \
   && git -C "$CHANGE_DIR" cat-file -e "$BASE_VAL^{commit}" 2>/dev/null \
   && git -C "$CHANGE_DIR" cat-file -e "$HEAD_VAL^{commit}" 2>/dev/null; then
  CHANGED_FILES="$(git -C "$CHANGE_DIR" diff --name-only "$BASE_VAL..$HEAD_VAL" 2>/dev/null || true)"
  IMPL_N="$(printf '%s\n' "$CHANGED_FILES" | grep -vE '(^|/)openspec/|\.md$' | grep -c . || true)"
  DOC_N="$(printf '%s\n' "$CHANGED_FILES" | grep -E '(^|/)design\.md$|(^|/)specs/.*\.md$' | grep -c . || true)"
  if [ "${IMPL_N:-0}" -gt 0 ] && [ "${DOC_N:-0}" -eq 0 ]; then
    if printf '%s\n' "$EXCLUSION_BLOCK" | grep -qiE 'doc-sync:'; then
      ok "doc-sync declared ($IMPL_N implementation files changed without doc updates)"
    else
      bad "$IMPL_N implementation file(s) changed without design/spec updates; add a 'doc-sync:' line under Warnings / exclusions"
    fi
  else
    ok "doc-sync: no drift (impl=$IMPL_N docs=$DOC_N)"
  fi
else
  skip 'doc-sync (git range not resolvable)'
fi

echo '== UI gate evidence =='
if [ -f "$CHANGE_DIR/ui-spec.md" ]; then
  if printf '%s\n' "$(tr -d '\r' < "$CHANGE_DIR/ui-spec.md")" | grep -qE '^> Review-Status: APPROVED[[:space:]]*$'; then
    ok 'ui-spec.md Review-Status: APPROVED'
  else
    bad 'ui-spec.md Review-Status is not APPROVED'
  fi
  if printf '%s\n' "$TEXT" | awk '
    /^```text[[:space:]]*$/ { in_block = 1; has_cmd = 0; has_ok = 0; next }
    /^```[[:space:]]*$/ { if (in_block && has_cmd && has_ok) found = 1; in_block = 0; next }
    in_block && /onepress-gate\.sh/ { has_cmd = 1 }
    in_block && /exit code: 0/ { has_ok = 1 }
    END { exit(found ? 0 : 1) }
  '; then
    ok 'onepress-gate.sh ran with exit code 0'
  else
    bad 'missing onepress-gate.sh output block with exit code 0'
  fi
else
  skip 'no ui-spec.md (non-UI change)'
fi

echo '== overall decision =='
if printf '%s\n' "$TEXT" | grep -qE '^- \[[xX]\] .*FAIL'; then
  bad 'Overall Decision is FAIL'
elif printf '%s\n' "$TEXT" | grep -qE '^- \[[xX]\] .*PASS'; then
  ok 'Overall Decision is PASS'
else
  bad 'Overall Decision has no checked PASS/FAIL item'
fi

printf '\nRESULT: %d passed, %d failed\n' "$PASS" "$FAIL"
if [ "$FAIL" -gt 0 ]; then
  exit 1
fi
exit 0
