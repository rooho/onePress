#!/usr/bin/env bash
# onepress-review-lint.sh — 校验编码前 review 工件与双轨状态机
#
#   bash scripts/onepress-review-lint.sh --change openspec/changes/<change> [--quiet]
#
# 规则：
#   - x-tier 缺省 standard；fast 零轮评审且禁止 review.md
#   - standard/strict 必须有 review.md，Result 为 PASS；无 x-tier 的
#     历史变更可保留 SKIP (UI Change: no)，记 legacy WARN 放行
#   - Track A 校验 design/specs/plan 哈希；Track B 额外校验
#     ui-spec / sandbox 哈希与 Review-Status
# 退出码：0 通过；1 失败；2 参数错误。

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHANGE=""
QUIET=0

usage() {
  cat <<'EOF'
Usage: bash scripts/onepress-review-lint.sh --change openspec/changes/<change> [--quiet]

  fast      zero LLM rounds; review.md must not exist
  standard  Track A required; review.md Result: PASS
  strict    Track A required; review.md Result: PASS

Exit codes: 0 pass; 1 fail; 2 bad arguments.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --change) CHANGE="${2:-}"; shift 2 ;;
    --quiet)  QUIET=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; usage; exit 2 ;;
  esac
done

# 遥测埋点：任何退出路径都写 1 条 step.finish；有 change 目录时再写 1 条 review.round。
_telemetry_on_exit() {
  local rc=$?
  local status=pass
  [ "$rc" -eq 0 ] || status=fail
  local change_arg=()
  [ -n "${DIR:-}" ] && change_arg=(--change "$(basename "$DIR")")
  bash "${BASH_SOURCE[0]%/*}/onepress-telemetry.sh" emit step.finish \
    --status "$status" --step review-lint "${change_arg[@]}" \
    --duration-ms "$((SECONDS * 1000))" \
    --payload "{\"failed\":${FAILURES:-0}}" >/dev/null 2>&1 || true

  [ -n "${DIR:-}" ] || return 0
  local name="" round=""
  name="$(basename "$DIR")"
  round="${LATEST_ROUND:-}"
  round="${round##*/round-}"
  round="${round%.md}"
  case "$round" in
    ''|*[!0-9]*) round="" ;;
  esac
  local -a args=(emit review.round --status "$status" --change "$name"
    --payload "{\"failed\":${FAILURES:-0}}")
  [ -n "$round" ] && args+=(--round "$round")
  bash "${BASH_SOURCE[0]%/*}/onepress-telemetry.sh" "${args[@]}" >/dev/null 2>&1 || true
}
trap _telemetry_on_exit EXIT

[ -n "$CHANGE" ] || { usage >&2; exit 2; }
case "$CHANGE" in
  /*) DIR="$CHANGE" ;;
  *)  DIR="$ROOT/$CHANGE" ;;
esac
DIR="${DIR%/}"
[ -d "$DIR" ] || { printf 'change directory not found: %s\n' "$DIR" >&2; exit 2; }

FAILURES=0
fail() { printf '  [FAIL] %s\n' "$1"; FAILURES=$((FAILURES + 1)); }
pass() { [ "$QUIET" = 1 ] || printf '  [PASS] %s\n' "$1"; }
note() { [ "$QUIET" = 1 ] || printf '         %s\n' "$1"; }
warn() { [ "$QUIET" = 1 ] || printf '  [WARN] %s\n' "$1"; }

hash_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    openssl dgst -sha256 "$1" | sed -E 's/^.*= //'
  fi
}

# hash_tree <dir> —— 目录内 *.md 按路径排序后逐文件取哈希，再对清单整体取哈希。
hash_tree() {
  local base="$1" tmp rc
  tmp="$(mktemp "${TMPDIR:-/tmp}/onepress-tree.XXXXXX")" || return 1
  {
    find "$base" -type f -name '*.md' 2>/dev/null | LC_ALL=C sort | while IFS= read -r f; do
      printf '%s  %s\n' "$(hash_of "$f")" "${f#"$base"/}"
    done
  } > "$tmp"
  hash_of "$tmp"
  rc=$?
  rm -f "$tmp"
  return $rc
}

field_hash() {
  sed -nE "s/^- \*\*$1\*\*:[[:space:]]*\`?([0-9a-fA-F]{64})\`?.*$/\1/p" "$DIR/review.md" | head -1
}

yaml_scalar() {
  printf '%s' "$1" \
    | sed 's/[[:space:]]#.*$//' \
    | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' \
    | sed 's/^"\(.*\)"$/\1/; s/^'"'"'\(.*\)'"'"'$/\1/'
}

# collect_track_tokens <yaml> —— 输出 x-review-tracks 的每个 token。
collect_track_tokens() {
  awk '
    /^[[:space:]]*x-review-tracks:/ {
      v = $0
      sub(/^[[:space:]]*x-review-tracks:[[:space:]]*/, "", v)
      sub(/[[:space:]]#.*$/, "", v)
      sub(/[[:space:]]+$/, "", v)
      if (v ~ /^\[/) {
        gsub(/[][,]/, " ", v)
        n = split(v, parts, " ")
        for (i = 1; i <= n; i++) if (parts[i] != "") print parts[i]
      } else if (v != "") {
        print v
      }
      f = 1
      next
    }
    f && /^[[:space:]]*-[[:space:]]*/ {
      t = $0
      sub(/^[[:space:]]*-[[:space:]]*/, "", t)
      print t
      next
    }
    f && /^[[:space:]]*#/ { next }
    f && /^[[:space:]]*$/ { next }
    f { f = 0 }
  ' "$1" 2>/dev/null | while IFS= read -r t; do printf '%s\n' "$(yaml_scalar "$t")"; done
}

# ---------- 元数据：x-tier / x-review-tracks ----------

META="$DIR/.openspec.yaml"
HAS_TIER=0
TIER=standard
TIER_RAW=""
TIER_INVALID=0
TRACK_TOKENS=""

if [ -f "$META" ]; then
  if grep -qE '^[[:space:]]*x-tier:' "$META"; then
    HAS_TIER=1
    TIER_RAW="$(sed -n 's/^[[:space:]]*x-tier:[[:space:]]*//p' "$META" | head -1)"
    TIER="$(yaml_scalar "$TIER_RAW")"
    case "$TIER" in
      fast|standard|strict) ;;
      *) TIER_INVALID=1; TIER=standard ;;
    esac
  fi
  if grep -qE '^[[:space:]]*x-review-tracks:' "$META"; then
    TRACK_TOKENS="$(collect_track_tokens "$META")"
  fi
fi

[ "$TIER_INVALID" = 0 ] || \
  fail "invalid x-tier '$(yaml_scalar "$TIER_RAW")'; allowed values: fast|standard|strict"

# 项目级台账：只有标准 <repo>/openspec/changes/<change> 布局才解析仓库根。
LEDGER=""
case "$DIR" in
  */openspec/changes/*)
    LEDGER="${DIR%%/openspec/changes/*}/openspec/review-learnings.md"
    ;;
esac

# ui_signal —— tasks.md / design.md 出现 UI 扩展名、tracks 含 ui，或已生成 UI 资产。
ui_signal() {
  local ext_re='\.(vue|tsx|jsx|css|scss)([^A-Za-z0-9_]|$)'
  if [ -f "$DIR/tasks.md" ] && grep -qE "$ext_re" "$DIR/tasks.md"; then return 0; fi
  if [ -f "$DIR/design.md" ] && grep -qE "$ext_re" "$DIR/design.md"; then return 0; fi
  if printf '%s\n' "$TRACK_TOKENS" | grep -qx 'ui'; then return 0; fi
  if [ -f "$DIR/ui-spec.md" ] || [ -f "$DIR/sandbox-preview.html" ]; then return 0; fi
  return 1
}

# ---------- 基础契约 ----------

[ -f "$DIR/proposal.md" ] || fail '缺少 proposal.md'

UI_CHANGE="$(grep -m1 -oE '\*\*UI Change\*\*:[[:space:]]*(yes|no)' "$DIR/proposal.md" 2>/dev/null | grep -oE '(yes|no)$' || true)"
[ -n "$UI_CHANGE" ] || fail 'proposal.md 缺少 **UI Change**: yes|no'

if [ "$TIER" = "fast" ]; then
  TRACKS="none"
  ROUND_CAP=0
else
  if ui_signal; then TRACKS="A+B"; else TRACKS="A"; fi
  case "$TIER" in
    strict) ROUND_CAP=3 ;;
    *)      ROUND_CAP=2 ;;
  esac
fi
printf 'route -> Tier: %s | Tracks: %s | Round-Cap: %s\n' "$TIER" "$TRACKS" "$ROUND_CAP"

# ---------- fast：零轮评审 ----------

if [ "$TIER" = "fast" ]; then
  if [ -f "$DIR/review.md" ]; then
    fail 'fast 变更遗留 review.md（stale）：删除该文件；fast tier 不生成通行证'
  else
    pass 'fast tier：零轮评审，无 review.md'
  fi
  printf '\nreview-lint: %d failed\n' "$FAILURES"
  [ "$FAILURES" -eq 0 ]
  exit $?
fi

# ---------- standard / strict ----------

# 五元组：P0/P1 行的 artifact_line_anchor / concrete_counterexample /
# falsification_check 任一为空或 "-" 占位即判定失败。
ROUND_FILES="$(ls "$DIR"/.review/round-*.md 2>/dev/null || true)"
if [ -n "$ROUND_FILES" ]; then
  while IFS= read -r rf; do
    [ -n "$rf" ] || continue
    bad_rows="$(awk '
      {
        line = $0
        if (line !~ /^[[:space:]]*\|/) { in_t = 0; next }
        gsub(/\\\|/, "\001", line)
        n = split(line, f, "|")
        for (i = 2; i < n; i++) {
          gsub(/^[[:space:]]+/, "", f[i])
          gsub(/[[:space:]]+$/, "", f[i])
          gsub(/[`*]/, "", f[i])
        }
        h = tolower(f[4])
        if (h == "级别" || h == "severity") { in_t = 1; nf_t = n; next }
        if (!in_t) next
        if (n != nf_t) {
          h4 = tolower(f[4])
          if (f[2] ~ /^-+$/ && f[2] != "") {
            printf "BADCOLS\t%s\t（期望 %d 列，实际 %d 列）\n", "(separator)", nf_t, n
            next
          }
          if (f[2] == "#" || h4 ~ /^(级别|severity|value|status|kind|备注)$/) {
            in_t = 0; next
          }
          printf "BADCOLS\t%s\t（期望 %d 列，实际 %d 列）\n", f[2], nf_t, n
          next
        }
        id = f[2]; rawsev = f[4]
        if (id == "#" || id == "" || id ~ /^-+$/) next
        sev = toupper(rawsev)
        if (sev !~ /^P[0-9]/) { in_t = 0; next }
        if (sev !~ /^P[0-3]/) {
          printf "BADSEV\t%s\t%s\n", id, rawsev
          next
        }
        sev = substr(sev, 1, 2)
        if (sev != "P0" && sev != "P1") next
        missing = ""
        if (f[5] == "" || f[5] == "-") missing = missing " artifact_line_anchor"
        if (f[6] == "" || f[6] == "-") missing = missing " concrete_counterexample"
        if (f[7] == "" || f[7] == "-") missing = missing " falsification_check"
        if (missing != "") printf "BADROW\t%s\t%s\n", id, missing
      }' "$rf")"
    if [ -n "$bad_rows" ]; then
      while IFS=$'\t' read -r ftag fid fdetail; do
        [ -n "$ftag" ] || continue
        case "$ftag" in
          BADSEV)  fail "finding $fid 的级别 '$fdetail' 非法（允许 P0–P3）" ;;
          BADCOLS) fail "finding $fid 的列数与 Findings 表头不一致$fdetail" ;;
          BADROW)  fail "finding $fid 缺少${fdetail}（P0/P1 五元组不完整）" ;;
        esac
      done <<< "$bad_rows"
    fi
  done <<< "$ROUND_FILES"
fi

# ---------- 轮次、R2 冻结、饱和早停与熔断 ----------

round_field() {
  awk -v key="$1" '
    $0 ~ "^- (\\*\\*)?" key "(\\*\\*)?:" {
      v = $0
      sub("^- (\\*\\*)?" key "(\\*\\*)?:[[:space:]]*", "", v)
      gsub(/`/, "", v)
      sub(/[[:space:]]+$/, "", v)
      print v
      exit
    }' "$2" 2>/dev/null
}

# p2_fingerprints <round-file> —— 输出 `<Track>::<anchor-file>` 指纹。
p2_fingerprints() {
  awk '
    {
      line = $0
      if (line !~ /^[[:space:]]*\|/) { in_t = 0; next }
      gsub(/\\\|/, "\001", line)
      n = split(line, f, "|")
      for (i = 2; i < n; i++) {
        gsub(/^[[:space:]]+/, "", f[i])
        gsub(/[[:space:]]+$/, "", f[i])
        gsub(/[`*]/, "", f[i])
      }
      h = tolower(f[4])
      if (h == "级别" || h == "severity") { in_t = 1; nf_t = n; next }
      if (!in_t || n != nf_t) next
      id = f[2]; track = f[3]; sev = toupper(f[4]); anchor = f[5]
      if (id == "#" || id == "" || id ~ /^-+$/) next
      if (sev !~ /^P2/) next
      gsub(/[[:space:]]/, "", anchor)
      sub(/[:#]L?[0-9]+.*$/, "", anchor)
      if (anchor == "") anchor = "(none)"
      printf "%s::%s\n", track, anchor
    }' "$1" 2>/dev/null
}

ROUND_LIST=""
if [ -n "$ROUND_FILES" ]; then
  ROUND_LIST="$(printf '%s\n' "$ROUND_FILES" | awk '{ n = $0; sub(/^.*\/round-/, "", n); sub(/\.md$/, "", n); if (n ~ /^[0-9]+$/) print n "\t" $0 }' | sort -n | cut -f2-)"
fi
ROUND_COUNT="$(printf '%s\n' "$ROUND_LIST" | grep -c . || true)"

if [ "$ROUND_COUNT" -gt "$ROUND_CAP" ]; then
  fail "round cap exceeded：Tier=$TIER Round-Cap=$ROUND_CAP，实际 $ROUND_COUNT 轮"
fi

if [ "$TIER" = "strict" ] && [ -f "$DIR/.review/round-3.md" ]; then
  if grep -qE '^-[[:space:]]+(\*\*)?Human-Grant(\*\*)?:[[:space:]]*[^[:space:]-]' "$DIR/.review/round-3.md"; then
    pass 'strict 第 3 轮 Human-Grant 已记录'
  else
    fail 'strict 第 3 轮缺少 Human-Grant'
  fi
fi

if [ -f "$DIR/.review/round-2.md" ]; then
  r2_scope="$(round_field Scope "$DIR/.review/round-2.md")"
  if [ "$r2_scope" = "diff-only" ]; then
    pass 'R2 Scope: diff-only'
  else
    fail "R2 MUST 为 Scope: diff-only（实际：${r2_scope:-缺失}）"
  fi

  r1_fp="$(p2_fingerprints "$DIR/.review/round-1.md")"
  r2_fp="$(p2_fingerprints "$DIR/.review/round-2.md")"
  new_fp="$(comm -13 \
    <(printf '%s\n' "$r1_fp" | grep . | LC_ALL=C sort -u) \
    <(printf '%s\n' "$r2_fp" | grep . | LC_ALL=C sort -u) 2>/dev/null | grep . || true)"
  if [ -n "$new_fp" ]; then
    fail "R2 新增未登记 P2：$(printf '%s' "$new_fp" | tr '\n' ' ')"
  else
    pass 'R2 未新增未登记 P2'
  fi

  if grep -q 'early-stop=yes' "$DIR/.review/round-1.md" 2>/dev/null; then
    fail 'round-1 已 early-stop=yes，MUST NOT 再发起 R2'
  fi
fi

if [ -n "$ROUND_LIST" ]; then
  while IFS= read -r rf; do
    [ -n "$rf" ] || continue
    if grep -q 'early-stop=yes' "$rf" 2>/dev/null; then
      dt="$(sed -nE 's/.*_t=([0-9]+(\.[0-9]+)?).*/\1/p' "$rf" | head -1)"
      if [ -z "$dt" ]; then
        fail "$(basename "$rf") 的 Saturation 缺少 Δ_t"
      elif awk -v d="$dt" 'BEGIN { exit !(d < 0.08) }'; then
        pass "$(basename "$rf") early-stop Δ_t=$dt"
      else
        fail "$(basename "$rf") early-stop 要求 Δ_t < 0.08（实际 $dt）"
      fi
    fi
  done <<< "$ROUND_LIST"
fi

ESCALATED=0
LATEST_ROUND=""
if [ -n "$ROUND_LIST" ]; then
  LATEST_ROUND="$(printf '%s\n' "$ROUND_LIST" | tail -1)"
  if [ "$(round_field Conclusion "$LATEST_ROUND")" = "ESCALATE" ]; then
    ESCALATED=1
    if [ -f "$DIR/.review/decision-card.md" ]; then
      pass 'ESCALATE 已写 .review/decision-card.md'
    else
      fail 'ESCALATE MUST 写 .review/decision-card.md'
    fi
    if [ -f "$DIR/review.md" ]; then
      fail 'ESCALATE 轮次 MUST NOT 生成 review.md'
    fi
  fi
fi

# ---------- 误报抑制台账 ----------

SUPPRESSED_FPS=""
if [ -n "$LEDGER" ] && [ -f "$LEDGER" ]; then
  if ! grep -qE '^## Conventions[[:space:]]*$' "$LEDGER"; then
    fail 'review-learnings.md 缺少 ## Conventions 区'
  fi
  if ! grep -qE '^## Suppressions[[:space:]]*$' "$LEDGER"; then
    fail 'review-learnings.md 缺少 ## Suppressions 区'
  else
    header="$(awk '/^## Suppressions/{f=1;next} /^## /{f=0} f && /^[[:space:]]*\|/ {print; exit}' "$LEDGER")"
    if [ -z "$header" ]; then
      fail 'review-learnings.md 的 Suppressions 缺表格'
    else
      for col in Fingerprint Reason Expires; do
        printf '%s' "$header" | grep -q "$col" || fail "Suppressions 表缺 $col 列"
      done
    fi

    rows="$(awk -F'|' -v today="$(date +%F)" '
      /^## Suppressions/ { f = 1; next }
      /^## / { if (f) exit }
      f && /^[[:space:]]*\|/ {
        for (i = 2; i < NF; i++) {
          gsub(/^[[:space:]]+/, "", $i)
          gsub(/[[:space:]]+$/, "", $i)
          gsub(/`/, "", $i)
        }
        if ($2 == "Fingerprint") {
          for (i = 2; i < NF; i++) {
            if ($i == "Fingerprint") fp = i
            if ($i == "Expires") ex = i
          }
          next
        }
        if ($2 == "" || $2 ~ /^-+$/) next
        if (fp == "" || ex == "") { printf "BAD\t%s\tmissing Expires column\n", $2; next }
        e = $ex
        if (e == "" || e == "-") { printf "BAD\t%s\tmissing Expires\n", $2; next }
        if (e !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) {
          printf "BAD\t%s\tinvalid Expires %s\n", $2, e
          next
        }
        if (e >= today) printf "OK\t%s\n", $2
      }' "$LEDGER")"

    while IFS=$'\t' read -r tag fp detail; do
      [ -n "$tag" ] || continue
      if [ "$tag" = "BAD" ]; then
        fail "Suppressions 行 $fp：$detail"
      else
        SUPPRESSED_FPS="${SUPPRESSED_FPS}${fp}
"
      fi
    done <<< "$rows"
  fi
fi

# 未关闭的 P0/P1（最新一轮）必须先命中有效抑制，否则阻断。
if [ "$ESCALATED" = 0 ] && [ -n "$LATEST_ROUND" ]; then
  open_rows="$(awk '
    {
      line = $0
      if (line !~ /^[[:space:]]*\|/) { in_t = 0; next }
      gsub(/\\\|/, "\001", line)
      n = split(line, f, "|")
      for (i = 2; i < n; i++) {
        gsub(/^[[:space:]]+/, "", f[i])
        gsub(/[[:space:]]+$/, "", f[i])
        gsub(/[`*]/, "", f[i])
      }
      h = tolower(f[4])
      if (h == "级别" || h == "severity") { in_t = 1; nf_t = n; next }
      if (!in_t || n != nf_t) next
      id = f[2]; track = f[3]; sev = toupper(f[4]); anchor = f[5]
      if (id == "#" || id == "" || id ~ /^-+$/) next
      if (sev !~ /^P[01]/) next
      gsub(/[[:space:]]/, "", anchor)
      sub(/[:#]L?[0-9]+.*$/, "", anchor)
      if (anchor == "") anchor = "(none)"
      printf "%s\t%s::%s\n", id, track, anchor
    }' "$LATEST_ROUND")"
  unresolved=""
  while IFS=$'\t' read -r fid ffp; do
    [ -n "$fid" ] || continue
    printf '%s' "$SUPPRESSED_FPS" | grep -qxF "$ffp" && continue
    unresolved="$unresolved $fid"
  done <<< "$open_rows"
  if [ -n "$unresolved" ]; then
    fail "存在未关闭的 P0/P1：$unresolved"
  else
    pass '无未关闭 P0/P1'
  fi
fi

UI_REVIEW=0
if [ "$TRACKS" = "A+B" ]; then UI_REVIEW=1; fi

# 最新一轮结论只允许 PASS / FAIL / ESCALATE；FAIL 轮次不得留下 review.md。
if [ -n "$LATEST_ROUND" ] && [ "$ESCALATED" = 0 ]; then
  latest_conclusion="$(round_field Conclusion "$LATEST_ROUND")"
  case "$latest_conclusion" in
    PASS|FAIL|ESCALATE) ;;
    "") fail '最新轮次缺少 Conclusion' ;;
    *) fail "最新轮次 Conclusion '$latest_conclusion' 非法（允许 PASS|FAIL|ESCALATE）" ;;
  esac
  if [ "$latest_conclusion" = "FAIL" ] && [ -f "$DIR/review.md" ]; then
    fail '失败轮次 MUST NOT 生成 review.md：删除后重跑'
  fi
fi

REVIEW_OK=0
if [ "$ESCALATED" = 1 ]; then
  pass 'Conclusion: ESCALATE（不生成 review.md）'
elif [ ! -f "$DIR/review.md" ]; then
  fail 'review.md missing（standard/strict 必须有 Result: PASS 的通行证）'
else
  if grep -qE '^- \*\*Result\*\*:[[:space:]]*`?SKIP \(UI Change: no\)' "$DIR/review.md"; then
    if [ "$HAS_TIER" = 0 ]; then
      warn 'legacy review.md：Result: SKIP (UI Change: no) 且无 x-tier，按历史变更放行'
      REVIEW_OK=0
    else
      fail 'Result: SKIP (UI Change: no) 已废弃；standard/strict 必须 PASS，fast 不得生成 review.md'
    fi
  elif grep -qE '^- \*\*Result\*\*:[[:space:]]*`?PASS' "$DIR/review.md"; then
    pass 'Result: PASS'
    REVIEW_OK=1
  else
    fail 'review.md 的 Result 既不是 PASS 也不是 legacy SKIP'
  fi
fi

if [ "$REVIEW_OK" = 1 ]; then
  if grep -qE '\*\*P0\*\*:[[:space:]]*`?0`?([^0-9]|$)' "$DIR/review.md"; then
    pass 'P0: 0'
  else
    fail 'review.md 的 P0 不是 0'
  fi
  if grep -qE '\*\*P1\*\*:[[:space:]]*`?0`?([^0-9]|$)' "$DIR/review.md"; then
    pass 'P1: 0'
  else
    fail 'review.md 的 P1 不是 0'
  fi

  check_hash() {
    local file="$1" field="$2" recorded expected
    [ -f "$DIR/review.md" ] || return 0
    [ -f "$DIR/$file" ] || return 0
    recorded="$(field_hash "$field")"
    expected="$(hash_of "$DIR/$file")"
    if [ -z "$recorded" ]; then
      fail "review.md 缺少 $field"
    elif [ "$recorded" != "$expected" ]; then
      fail "$file 已变化（review.md 过期）：记录 ${recorded:0:12}…，当前 ${expected:0:12}…"
    else
      pass "$field 与 $file 一致"
    fi
  }

  check_hash_tree() {
    local dir="$1" field="$2" recorded expected
    [ -f "$DIR/review.md" ] || return 0
    [ -d "$DIR/$dir" ] || return 0
    recorded="$(field_hash "$field")"
    expected="$(hash_tree "$DIR/$dir")"
    if [ -z "$recorded" ]; then
      fail "review.md 缺少 $field"
    elif [ "$recorded" != "$expected" ]; then
      fail "$dir/** 已变化（review.md 过期）：记录 ${recorded:0:12}…，当前 ${expected:0:12}…"
    else
      pass "$field 与 $dir/** 一致"
    fi
  }

  # 通行证字段与 tier / tracks / 轮次一致（spec: review.md MUST 含这些字段）。
  r_tier="$(round_field Tier "$DIR/review.md")"
  r_tracks="$(round_field Tracks "$DIR/review.md")"
  r_round_raw="$(round_field Round "$DIR/review.md")"
  r_round="$(printf '%s' "$r_round_raw" | sed -nE 's/^([0-9]+).*/\1/p')"
  r_cap="$(round_field Round-Cap "$DIR/review.md")"
  r_sat="$(round_field Saturation "$DIR/review.md")"
  [ "$r_tier" = "$TIER" ] || fail "review.md 的 Tier 应为 $TIER（实际：${r_tier:-缺失}）"
  [ "$r_tracks" = "$TRACKS" ] || fail "review.md 的 Tracks 应为 $TRACKS（实际：${r_tracks:-缺失}）"
  [ "$r_cap" = "$ROUND_CAP" ] || fail "review.md 的 Round-Cap 应为 $ROUND_CAP（实际：${r_cap:-缺失}）"
  expected_round="$ROUND_COUNT"
  [ "$expected_round" -ge 1 ] || expected_round=1
  [ "$r_round" = "$expected_round" ] || fail "review.md 的 Round 应为 $expected_round（实际：${r_round_raw:-缺失}）"
  if [ -z "$r_sat" ]; then
    fail 'review.md 缺少 Saturation'
  fi

  # Track A 的哈希对所有 PASS 通行证强制；Track B 在其上追加 UI 资产与人类签署。
  for f in design.md plan.md; do
    [ -f "$DIR/$f" ] || fail "Track A 缺少 $f"
  done
  [ -d "$DIR/specs" ] || fail 'Track A 缺少 specs/'
  check_hash design.md design-sha256
  check_hash plan.md plan-sha256
  if [ -d "$DIR/specs" ]; then
    check_hash_tree specs specs-sha256
  fi

  if [ "$UI_REVIEW" = 1 ]; then
    for f in ui-spec.md sandbox-preview.html; do
      [ -f "$DIR/$f" ] || fail "缺少 $f"
    done
    if [ -f "$DIR/ui-spec.md" ]; then
      if grep -qE '^> Review-Status: APPROVED[[:space:]]*$' "$DIR/ui-spec.md"; then
        pass 'Review-Status: APPROVED'
      else
        fail 'ui-spec.md 的 Review-Status 不是 APPROVED（需由人类签署）'
      fi
    fi
    if grep -qE '^- \*\*L3\*\*:[[:space:]]*`?APPROVED' "$DIR/review.md"; then
      pass 'L3: APPROVED'
    else
      fail 'review.md 的 L3 不是 APPROVED'
    fi
    check_hash ui-spec.md ui-spec-sha256
    check_hash sandbox-preview.html sandbox-sha256
  fi
fi

printf '\nreview-lint: %d failed\n' "$FAILURES"
[ "$FAILURES" -eq 0 ]
