#!/usr/bin/env bash
# onepress-design-lint.sh —— 确定性 design.md 契约检查（D-01～D-10）。
#
# 用法:
#   onepress-design-lint.sh --change <change-dir> [--tier standard|strict|fast]
#                           [--strict] [--json] [--no-validate] [--root <repo-root>]
#
# 退出码: 0 = 仅 Tier B / 通过; 1 = Tier A 失败; 2 = 参数或用法错误。
# --json 时 stdout 只输出一个 JSON 对象，人类可读日志走 stderr。
set -uo pipefail

CHANGE_DIR=""
TIER_OVERRIDE=""
STRICT=0
JSON_OUT=0
NO_VALIDATE=0
ROOT_OVERRIDE=""

usage() {
  sed -n '3,9p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
}

log() { printf '%s\n' "$*" >&2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --change)
      [ $# -ge 2 ] || usage
      CHANGE_DIR="$2"
      shift 2
      ;;
    --tier)
      [ $# -ge 2 ] || usage
      case "$2" in
        standard|strict|fast) TIER_OVERRIDE="$2" ;;
        *) usage ;;
      esac
      shift 2
      ;;
    --root)
      [ $# -ge 2 ] || usage
      ROOT_OVERRIDE="$2"
      shift 2
      ;;
    --strict) STRICT=1; shift ;;
    --json) JSON_OUT=1; shift ;;
    --no-validate) NO_VALIDATE=1; shift ;;
    -h|--help) sed -n '3,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) usage ;;
  esac
done

[ -n "$CHANGE_DIR" ] || usage
[ -d "$CHANGE_DIR" ] || usage

CHANGE_DIR="$(cd "$CHANGE_DIR" && pwd)"
CHANGE_NAME="$(basename "$CHANGE_DIR")"

if [ -n "$ROOT_OVERRIDE" ]; then
  ROOT="$(cd "$ROOT_OVERRIDE" && pwd)"
else
  case "$CHANGE_DIR" in
    */openspec/changes/*) ROOT="${CHANGE_DIR%/openspec/changes/*}" ;;
    *) ROOT="$(pwd)" ;;
  esac
fi

YAML="$CHANGE_DIR/.openspec.yaml"
DESIGN="$CHANGE_DIR/design.md"
TASKS="$CHANGE_DIR/tasks.md"
PROPOSAL="$CHANGE_DIR/proposal.md"
SPECS_DIR="$CHANGE_DIR/specs"

# ---------- tier 与 review tracks ----------
TIER="standard"
TIER_INVALID=0
TIER_RAW=""
TIER_LINE=0
TRACKS_INVALID=0
TRACKS_BAD=""
TRACKS_LINE=0

# yaml_scalar <raw> —— 去掉行尾注释、成对引号与首尾空白。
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

parse_metadata() {
  [ -f "$YAML" ] || return 0
  local raw val inline tok tokens
  if grep -qE '^[[:space:]]*x-tier:' "$YAML"; then
    TIER_RAW="$(sed -n 's/^[[:space:]]*x-tier:[[:space:]]*//p' "$YAML" | head -1)"
    TIER_LINE="$(grep -nE '^[[:space:]]*x-tier:' "$YAML" | head -1 | cut -d: -f1)"
    val="$(yaml_scalar "$TIER_RAW")"
    case "$val" in
      fast|standard|strict) TIER="$val" ;;
      *) TIER_INVALID=1 ;;
    esac
  fi
  if grep -qE '^[[:space:]]*x-review-tracks:' "$YAML"; then
    TRACKS_LINE="$(grep -nE '^[[:space:]]*x-review-tracks:' "$YAML" | head -1 | cut -d: -f1)"
    inline="$(sed -n 's/^[[:space:]]*x-review-tracks:[[:space:]]*//p' "$YAML" | head -1 \
      | sed 's/[[:space:]]#.*$//; s/^[[:space:]]*//; s/[[:space:]]*$//')"
    case "$inline" in
      ''|'['*) : ;;
      *) TRACKS_INVALID=1; TRACKS_BAD='(not a sequence)' ;;
    esac
    tokens="$(collect_track_tokens "$YAML")"
    if [ -z "$inline" ] && [ -z "$tokens" ]; then
      TRACKS_INVALID=1; TRACKS_BAD='(not a sequence)'
    fi
    for tok in $tokens; do
      case "$tok" in
        arch|ui) ;;
        *) TRACKS_INVALID=1; TRACKS_BAD="${TRACKS_BAD:+$TRACKS_BAD, }$tok" ;;
      esac
    done
  fi
}

parse_metadata
if [ -n "$TIER_OVERRIDE" ]; then
  TIER="$TIER_OVERRIDE"
fi

# check_metadata —— 元数据非法时按 D-01 记 Tier A；缺键不产生 finding。
check_metadata() {
  if [ "$TIER_INVALID" = 1 ]; then
    add_a D-01 ".openspec.yaml" "${TIER_LINE:-0}" \
      "invalid x-tier '$(yaml_scalar "$TIER_RAW")'; allowed values: fast|standard|strict"
  fi
  if [ "$TRACKS_INVALID" = 1 ]; then
    add_a D-01 ".openspec.yaml" "${TRACKS_LINE:-0}" \
      "x-review-tracks must be a sequence of {arch, ui}; invalid token(s): $TRACKS_BAD"
  fi
}

TMPDIR_BASE="${TMPDIR:-/tmp}"
WORKDIR="$(mktemp -d "$TMPDIR_BASE/design-lint.XXXXXX")" || exit 1
trap 'rm -rf "$WORKDIR"' EXIT

TIER_A_FILE="$WORKDIR/tier_a"
TIER_B_FILE="$WORKDIR/tier_b"
SUPPRESSED_FILE="$WORKDIR/suppressed"
SUPPLIST_FILE="$WORKDIR/suppression_list"
EVALUATED_FILE="$WORKDIR/evaluated"
: > "$TIER_A_FILE"
: > "$TIER_B_FILE"
: > "$SUPPRESSED_FILE"
: > "$SUPPLIST_FILE"
: > "$EVALUATED_FILE"

# 记录: rule<TAB>file<TAB>line<TAB>message
record() {
  local file="$1" rule="$2" path="$3" line="$4" msg="$5"
  printf '%s\t%s\t%s\t%s\n' "$rule" "$path" "${line:-0}" "$msg" >> "$file"
}
suppression_of() {
  local rule="$1" path="$2" line="$3"
  case "$rule" in
    D-01|D-02|D-06) return 0 ;;
  esac
  [ -f "$SUPPLIST_FILE" ] || return 0
  suppression_state "$rule" "$path" "${line:-0}"
}
add_a() {
  local rule="$1" path="$2" line="$3" msg="$4" state=""
  state="$(suppression_of "$rule" "$path" "$line")"
  case "$state" in
    active)
      record "$SUPPRESSED_FILE" "$rule" "$path" "$line" "$msg"
      return 0
      ;;
    expired)
      record "$TIER_B_FILE" "$rule" "$path" "$line" "$msg (suppression expired)"
      return 0
      ;;
  esac
  record "$TIER_A_FILE" "$rule" "$path" "$line" "$msg"
}
add_b() {
  local rule="$1" path="$2" line="$3" msg="$4" state=""
  state="$(suppression_of "$rule" "$path" "$line")"
  case "$state" in
    active)
      record "$SUPPRESSED_FILE" "$rule" "$path" "$line" "$msg"
      return 0
      ;;
    expired)
      record "$TIER_B_FILE" "$rule" "$path" "$line" "$msg (suppression expired)"
      return 0
      ;;
  esac
  record "$TIER_B_FILE" "$rule" "$path" "$line" "$msg"
}

# ---------- evaluated 采集 ----------
# 规则函数在"前置条件不满足而跳过"时置 RULE_SKIPPED=1；分派处统一记录。
RULE_SKIPPED=0
mark_evaluated() {
  printf '%s\n' "$1" >> "$EVALUATED_FILE"
}
run_check() {
  local rule="$1" fn="$2"
  RULE_SKIPPED=0
  "$fn"
  [ "$RULE_SKIPPED" = 1 ] || mark_evaluated "$rule"
}

UTF8_LOCALE=""
for loc in C.UTF-8 en_US.UTF-8 en_US.utf8; do
  if locale -a 2>/dev/null | grep -qix "$loc"; then
    UTF8_LOCALE="$loc"
    break
  fi
done
[ -n "$UTF8_LOCALE" ] || UTF8_LOCALE=C

count_chars() {
  LC_ALL="$UTF8_LOCALE" wc -m | tr -d ' '
}

# section_body <file> <number> —— 输出编号 H2 段正文（不含标题）。
section_body() {
  awk -v num="$2" '
    $0 ~ ("^##[[:space:]]+" num "\\.") { f = 1; next }
    f && /^##[[:space:]]/ { exit }
    f { print }
  ' "$1"
}

# clean_section —— 去掉 HTML 注释（可跨行），保留其余正文。
clean_section() {
  awk '
    BEGIN { inc = 0 }
    {
      line = $0
      out = ""
      while (1) {
        if (inc) {
          if (match(line, /-->/)) {
            line = substr(line, RSTART + RLENGTH)
            inc = 0
            continue
          }
          line = ""
          break
        }
        if (match(line, /<!--/)) {
          out = out substr(line, 1, RSTART - 1)
          line = substr(line, RSTART + RLENGTH)
          if (match(line, /-->/)) {
            line = substr(line, RSTART + RLENGTH)
            continue
          }
          inc = 1
          break
        }
        out = out line
        break
      }
      print out
    }
  '
}

section_heading_pattern() {
  case "$1" in
    0) printf '^##[[:space:]]+0\\.[[:space:]]+Immutable Implementation Guardrails[[:space:]]*$' ;;
    1) printf '^##[[:space:]]+1\\.[[:space:]]+Context & Non-Goals[[:space:]]*$' ;;
    2) printf '^##[[:space:]]+2\\.[[:space:]]+System Invariants[[:space:]]*$' ;;
    3) printf '^##[[:space:]]+3\\.[[:space:]]+Interface & Data Contracts[[:space:]]*$' ;;
    4) printf '^##[[:space:]]+4\\.[[:space:]]+Failure Modes & Degradation[[:space:]]*$' ;;
    5) printf '^##[[:space:]]+5\\.[[:space:]]+Rejected Alternatives & Trade-offs[[:space:]]*$' ;;
    6) printf '^##[[:space:]]+6\\.[[:space:]]+Rollback, Migration & Observability[[:space:]]*$' ;;
  esac
}

section_title() {
  case "$1" in
    0) printf 'Immutable Implementation Guardrails' ;;
    1) printf 'Context & Non-Goals' ;;
    2) printf 'System Invariants' ;;
    3) printf 'Interface & Data Contracts' ;;
    4) printf 'Failure Modes & Degradation' ;;
    5) printf 'Rejected Alternatives & Trade-offs' ;;
    6) printf 'Rollback, Migration & Observability' ;;
  esac
}

section_chars() {
  section_body "$1" "$2" | clean_section | tr -d '[:space:]' | count_chars
}

# ---------- D-01: 必填段与正文长度 ----------
check_d01() {
  if [ ! -f "$DESIGN" ]; then
    if [ "$TIER" = fast ]; then
      if [ "$TRACKS_INVALID" = 1 ]; then
        return 0
      fi
      log 'D-01 SKIP: fast change without design.md'
      RULE_SKIPPED=1
      return 0
    fi
    add_a D-01 "design.md" 0 "missing design.md (tier $TIER)"
    return 0
  fi

  local required
  case "$TIER" in
    strict) required="0 1 2 3 4 5" ;;
    *) required="0 1 2 3 4" ;;
  esac

  local n chars title pat
  for n in $required; do
    pat="$(section_heading_pattern "$n")"
    title="$(section_title "$n")"
    if ! grep -qE "$pat" "$DESIGN"; then
      add_a D-01 "design.md" 0 "missing ## $n. $title"
      continue
    fi
    chars="$(section_chars "$DESIGN" "$n")"
    if [ "$chars" -lt 80 ]; then
      add_a D-01 "design.md" 0 "## $n. $title has only $chars characters (>=80 required)"
    fi
  done

  # §6 可选；存在时校验正文。
  if grep -qE "$(section_heading_pattern 6)" "$DESIGN"; then
    chars="$(section_chars "$DESIGN" 6)"
    if [ "$chars" -lt 80 ]; then
      add_a D-01 "design.md" 0 "## 6. $(section_title 6) has only $chars characters (>=80 required)"
    fi
  fi
}

# ---------- D-07: 诚实度结构（默认 Tier B，--strict 升 Tier A） ----------
d07_add() {
  local msg="$1" line="${2:-0}"
  if [ "$STRICT" = 1 ]; then
    add_a D-07 "design.md" "$line" "$msg"
  else
    add_b D-07 "design.md" "$line" "$msg"
  fi
}

# heading_line <number> —— 编号 H2 标题的行号；缺失时输出 0。
heading_line() {
  local n
  n="$(grep -nE "^##[[:space:]]+$1\\." "$DESIGN" 2>/dev/null | head -1 | cut -d: -f1)"
  printf '%s' "${n:-0}"
}

# has_empty_subsection <section-text> <heading-regex>
# 只有标题、没有实质正文（注释、空行、表格分隔行与表头不算正文）时返回 0。
has_empty_subsection() {
  printf '%s\n' "$1" | awk -v pat="$2" '
    $0 ~ pat { print "@@"; open = 1; next }
    open && /^#{2,3}[[:space:]]/ { open = 0; next }
    open { print }
  ' | clean_section | awk '
    function flush() { if (open && !content) empty = 1; open = 0; content = 0; hdr = 0 }
    /^@@$/ { flush(); open = 1; next }
    /^[[:space:]]*$/ { next }
    /^\|[[:space:]:|-]+$/ { next }
    /^\|/ { if (!hdr) { hdr = 1 } else { content = 1 } ; next }
    { content = 1 }
    END { flush(); exit(empty ? 0 : 1) }
  '
}

check_d07() {
  [ -f "$DESIGN" ] || { RULE_SKIPPED=1; return 0; }

  local s0 s0_line s5 s5_line s4 s4_line guard rows
  s0_line="$(heading_line 0)"
  s5_line="$(heading_line 5)"
  s4_line="$(heading_line 4)"

  s0="$(section_body "$DESIGN" 0)"
  guard="$(printf '%s\n' "$s0" | grep -c 'MUST NOT')"
  if [ "${guard:-0}" -lt 2 ]; then
    d07_add "§0 needs at least 2 MUST NOT guardrails (found $guard)" "$s0_line"
  fi

  s5="$(section_body "$DESIGN" 5)"
  if [ -n "$s5" ]; then
    if ! printf '%s\n' "$s5" | grep -qE '^###[[:space:]]+ADR-'; then
      d07_add '§5 needs an ADR subsection (### ADR-001)' "$s5_line"
    elif has_empty_subsection "$s5" '^###[[:space:]]+ADR-'; then
      d07_add '§5 ADR subsection has a heading but no content' "$s5_line"
    fi
    if ! printf '%s\n' "$s5" | grep -qE '^###[[:space:]]+Risks[[:space:]]*/[[:space:]]*Trade-offs'; then
      d07_add '§5 needs a Risks / Trade-offs cost subsection' "$s5_line"
    elif has_empty_subsection "$s5" '^###[[:space:]]+Risks[[:space:]]*/[[:space:]]*Trade-offs'; then
      d07_add '§5 Risks / Trade-offs subsection has a heading but no cost entry' "$s5_line"
    fi
  fi

  s4="$(section_body "$DESIGN" 4)"
  rows="$(printf '%s\n' "$s4" | awk '
    /^\|/ {
      if (!header) { header = 1; next }
      if ($0 ~ /^\|[[:space:]:|-]+$/) next
      n++
    }
    END { print n + 0 }
  ')"
  if [ "${rows:-0}" -lt 3 ]; then
    d07_add "§4 needs at least 3 failure-mode rows (found ${rows:-0})" "$s4_line"
  fi
}

# ---------- D-02: 未决占位符（跳过围栏代码块与行内 code span） ----------
D02_FILE="$WORKDIR/d02"
: > "$D02_FILE"

d02_scan_file() {
  local file="$1" rel="$2"
  [ -f "$file" ] || return 0
  awk -v path="$rel" '
    function strip_code(s,   out, i, n, c, inb) {
      out = ""
      inb = 0
      n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == "`") {
          while (i <= n && substr(s, i, 1) == "`") i++
          i--
          inb = 1 - inb
          continue
        }
        if (!inb) out = out c
      }
      return out
    }
    function known_tag(n) {
      split("div span p a ul ol li table thead tbody tfoot tr td th code pre br hr img input button form label select option textarea script style h1 h2 h3 h4 h5 h6 strong em b i u s small sub sup blockquote details summary figure figcaption main section header footer nav article aside video audio iframe canvas svg path g circle rect line polyline polygon ellipse text tspan defs use kbd mark time wbr dl dt dd template slot", known, " ")
      for (k in known) if (known[k] == n) return 1
      return 0
    }
    {
      line = $0
      if (line ~ /^[[:space:]]*(```|~~~)/) { fence = !fence; next }
      if (fence) next

      if (incomment) {
        if (match(line, /-->/)) { line = substr(line, RSTART + RLENGTH); incomment = 0 }
        else { next }
      }
      while (match(line, /<!--/)) {
        pre = substr(line, 1, RSTART - 1)
        rest = substr(line, RSTART + RLENGTH)
        if (match(rest, /-->/)) {
          line = pre substr(rest, RSTART + RLENGTH)
          continue
        }
        line = pre
        incomment = 1
        break
      }

      s = strip_code(line)
      low = tolower(s)
      if (low ~ /(^|[^a-z0-9_])(todo|tbd|tktk)([^a-z0-9_]|$)/) {
        printf "%s\t%d\t%s\n", path, NR, "TODO/TBD"
      }
      if (s ~ /\?\?\?/) {
        printf "%s\t%d\t%s\n", path, NR, "???"
      }
      rest = s
      while (match(rest, /<[^<>]*>/)) {
        tok = substr(rest, RSTART, RLENGTH)
        inner = substr(tok, 2, RLENGTH - 2)
        rest = substr(rest, RSTART + RLENGTH)
        if (inner == "") {
          printf "%s\t%d\t%s\n", path, NR, "<>"
          continue
        }
        if (inner ~ /^[A-Za-z][A-Za-z0-9+.-]*:\/\//) continue
        if (inner ~ /^[^ <>]+@[^ <>]+$/) continue
        name = inner
        sub(/^\//, "", name)
        sub(/[[:space:]].*$/, "", name)
        sub(/\/$/, "", name)
        name = tolower(name)
        if (name ~ /^[a-z][a-z0-9-]*$/ && known_tag(name)) continue
        printf "%s\t%d\t%s\n", path, NR, tok
      }
    }
  ' "$file" >> "$D02_FILE"
}

check_d02() {
  d02_scan_file "$PROPOSAL" "proposal.md"
  d02_scan_file "$DESIGN" "design.md"
  d02_scan_file "$TASKS" "tasks.md"
  if [ -d "$SPECS_DIR" ]; then
    local spec rel
    for spec in "$SPECS_DIR"/*/spec.md; do
      [ -f "$spec" ] || continue
      rel="${spec#"$CHANGE_DIR"/}"
      d02_scan_file "$spec" "$rel"
    done
  fi

  local path line token
  while IFS=$'\t' read -r path line token; do
    [ -n "$path" ] || continue
    add_a D-02 "$path" "$line" "unresolved placeholder '$token'"
  done < "$D02_FILE"
}

# ---------- D-10: UI 路由信号（只读，不改变退出码） ----------
compute_ui_track() {
  ui_track_required=false
  local ext_re='\.(vue|tsx|jsx|css|scss)([^A-Za-z0-9_]|$)'
  if [ -f "$TASKS" ] && grep -qE "$ext_re" "$TASKS"; then
    ui_track_required=true
  fi
  if [ -f "$DESIGN" ] && grep -qE "$ext_re" "$DESIGN"; then
    ui_track_required=true
  fi
  if [ -f "$YAML" ] && grep -qE '^[[:space:]]*x-review-tracks:' "$YAML"; then
    if collect_track_tokens "$YAML" | grep -qx 'ui'; then
      ui_track_required=true
    fi
  fi
}

# ---------- D-03/D-04: 需求锚点、悬空引用与孤立任务 ----------
ANCHORS_FILE="$WORKDIR/anchors"
collect_anchors() {
  : > "$ANCHORS_FILE"
  [ -d "$SPECS_DIR" ] || return 0
  local spec cap rel
  for spec in "$SPECS_DIR"/*/spec.md; do
    [ -f "$spec" ] || continue
    cap="$(basename "$(dirname "$spec")")"
    case "$spec" in
      "$CHANGE_DIR"/*) rel="${spec#"$CHANGE_DIR"/}" ;;
      *) rel="$(basename "$spec")" ;;
    esac
    awk -v cap="$cap" -v rel="$rel" '
      /^### Requirement:/ {
        n++
        title = $0
        sub(/^### Requirement:[[:space:]]*/, "", title)
        printf "%s#%d\t%s\t%s\t%d\n", cap, n, title, rel, NR
      }
    ' "$spec" >> "$ANCHORS_FILE"
  done
}

check_d03() {
  [ -s "$ANCHORS_FILE" ] || { RULE_SKIPPED=1; return 0; }
  if [ ! -f "$TASKS" ]; then
    add_a D-03 "tasks.md" 0 "tasks.md missing; requirements cannot be traced"
    return 0
  fi
  local anch title rel ln
  while IFS=$'\t' read -r anch title rel ln; do
    [ -n "$anch" ] || continue
    if grep -Fq "[req:$anch]" "$TASKS"; then
      continue
    fi
    if [ -n "$title" ] && grep -Fq "$title" "$TASKS"; then
      continue
    fi
    add_a D-03 "$rel" "${ln:-0}" "requirement $anch is not covered by any task"
  done < "$ANCHORS_FILE"
}

check_d04() {
  [ -f "$TASKS" ] || { RULE_SKIPPED=1; return 0; }

  cut -f1 "$ANCHORS_FILE" > "$WORKDIR/anchor_ids" 2>/dev/null || : > "$WORKDIR/anchor_ids"

  local ref refs ln rest
  while IFS=: read -r ln rest; do
    [ -n "$ln" ] || continue
    refs="$(printf '%s\n' "$rest" | grep -o '\[req:[^]]*\]' | sed 's/^\[req://; s/\]$//' | sort -u)"
    while IFS= read -r ref; do
      [ -n "$ref" ] || continue
      if ! grep -Fxq "$ref" "$WORKDIR/anchor_ids"; then
        add_a D-04 "tasks.md" "$ln" "dangling requirement reference: [req:$ref]"
      fi
    done <<< "$refs"
  done < <(grep -n '\[req:' "$TASKS" 2>/dev/null || true)

  if [ -f "$DESIGN" ]; then
    section_body "$DESIGN" 2 | grep -o 'INV-[0-9][0-9]*' | sort -u > "$WORKDIR/inv_defs"
  else
    : > "$WORKDIR/inv_defs"
  fi
  while IFS=: read -r ln rest; do
    [ -n "$ln" ] || continue
    refs="$(printf '%s\n' "$rest" | grep -o 'INV-[0-9][0-9]*' | sort -u)"
    while IFS= read -r ref; do
      [ -n "$ref" ] || continue
      if [ ! -s "$WORKDIR/inv_defs" ] || ! grep -Fxq "$ref" "$WORKDIR/inv_defs"; then
        add_a D-04 "tasks.md" "$ln" "undefined invariant reference: $ref"
      fi
    done <<< "$refs"
  done < <(grep -n 'INV-[0-9][0-9]*' "$TASKS" 2>/dev/null || true)

  awk '/^- \[[ xX]\] [0-9]+\.[0-9]+/ { print NR "\t" $0 }' "$TASKS" > "$WORKDIR/tasklines"
  local line matched title anch anchor_rest
  while IFS=$'\t' read -r ln line; do
    [ -n "$ln" ] || continue
    case "$line" in
      *'[req:'*) continue ;;
    esac
    matched=0
    while IFS=$'\t' read -r anch title anchor_rest; do
      [ -n "$title" ] || continue
      case "$line" in
        *"$title"*) matched=1; break ;;
      esac
    done < "$ANCHORS_FILE"
    [ "$matched" = 1 ] && continue
    if printf '%s' "$line" | grep -qiE '文档|配置|测试|归档|版本|doc|docs|config|test|tests|archive|version|release|readme|changelog'; then
      continue
    fi
    add_b D-04 "tasks.md" "$ln" "task is not linked to any requirement"
  done < "$WORKDIR/tasklines"
}

# ---------- D-05: 路径存在性与新建脚本可执行位 ----------
check_d05() {
  [ -f "$TASKS" ] || { RULE_SKIPPED=1; return 0; }
  local ln rest p block

  while IFS=: read -r ln rest; do
    [ -n "$ln" ] || continue
    printf '%s\n' "$rest" | grep -o '`[^`]*`' | tr -d '`' | grep -v '[[:space:]]' | sort -u > "$WORKDIR/d05_paths"
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      case "$p" in
        *'*'*|*'?'*) continue ;;
      esac
      if [ ! -e "$ROOT/$p" ] && [ ! -e "$CHANGE_DIR/$p" ]; then
        add_a D-05 "tasks.md" "$ln" "modified path does not exist: $p"
      fi
    done < "$WORKDIR/d05_paths"
  done < <(grep -nE '(Modify|修改)' "$TASKS" 2>/dev/null || true)

  while IFS=: read -r ln rest; do
    [ -n "$ln" ] || continue
    printf '%s\n' "$rest" | grep -o '`[^`]*\.sh`' | tr -d '`' | grep -v '[[:space:]]' | sort -u > "$WORKDIR/d05_new_sh"
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      block="$(sed -n "${ln},$((ln + 3))p" "$TASKS")"
      if ! printf '%s\n' "$block" | grep -qE 'chmod \+x|100755'; then
        add_a D-05 "tasks.md" "$ln" "new shell script lacks executable-bit acceptance: $p"
      fi
    done < "$WORKDIR/d05_new_sh"
  done < <(grep -nE '(Create|新建|创建)' "$TASKS" 2>/dev/null || true)
}

# ---------- D-06: openspec 严格校验 ----------
check_d06() {
  [ "$NO_VALIDATE" = 1 ] && { RULE_SKIPPED=1; return 0; }
  if ! command -v openspec >/dev/null 2>&1; then
    add_b D-06 "design-lint" 0 "openspec CLI not found; strict validation skipped"
    return 0
  fi
  local out
  out="$(cd "$ROOT" 2>/dev/null && openspec validate "$CHANGE_NAME" --strict --json 2>&1)"
  if [ $? -ne 0 ]; then
    add_a D-06 "design-lint" 0 "openspec validate --strict failed for $CHANGE_NAME"
  fi
}

# ---------- 抑制语法与到期 ----------
TODAY="$(date +%Y-%m-%d)"

valid_date() {
  case "$1" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
    *) return 1 ;;
  esac
  local m d
  m="${1#*-}"
  m="${m%%-*}"
  d="${1##*-}"
  [ "$m" -ge 1 ] && [ "$m" -le 12 ] && [ "$d" -ge 1 ] && [ "$d" -le 31 ]
}

suppression_state() {
  local rule="$1" path="$2" line="$3"
  [ -f "$SUPPLIST_FILE" ] || return 0
  local srule spath sline sexpires sstate active=0 expired=0
  while IFS=$'\t' read -r srule spath sline sexpires sstate; do
    [ "$srule" = "$rule" ] || continue
    [ "$spath" = "$path" ] || continue
    if [ "$sline" = "$line" ] || { [ "$line" -gt 0 ] && [ "$sline" -eq $((line - 1)) ]; }; then
      if [ "$sstate" = active ]; then
        active=1
      else
        expired=1
      fi
    fi
  done < "$SUPPLIST_FILE"
  if [ "$active" = 1 ]; then
    printf 'active'
  elif [ "$expired" = 1 ]; then
    printf 'expired'
  fi
}

parse_suppressions() {
  local file rel ln content rule reason expires state
  : > "$WORKDIR/suppression_raw"
  : > "$SUPPLIST_FILE"
  {
    printf '%s\n' "$PROPOSAL"
    printf '%s\n' "$DESIGN"
    printf '%s\n' "$TASKS"
    for file in "$SPECS_DIR"/*/spec.md; do
      [ -f "$file" ] && printf '%s\n' "$file"
    done
  } > "$WORKDIR/suppression_sources"

  while IFS= read -r file; do
    [ -f "$file" ] || continue
    case "$file" in
      "$CHANGE_DIR"/*) rel="${file#"$CHANGE_DIR"/}" ;;
      *) rel="$(basename "$file")" ;;
    esac
    grep -n 'onepress-lint-ignore:' "$file" 2>/dev/null | while IFS=: read -r ln content; do
      printf '%s\t%s\t%s\n' "$rel" "$ln" "$content"
    done >> "$WORKDIR/suppression_raw"
  done < "$WORKDIR/suppression_sources"

  while IFS=$'\t' read -r rel ln content; do
    [ -n "$rel" ] || continue
    rule="$(printf '%s' "$content" | sed -n 's/.*onepress-lint-ignore:[[:space:]]*\(D-[0-9][0-9]\).*/\1/p')"
    reason="$(printf '%s' "$content" | sed -n 's/.*reason="\([^"]*\)".*/\1/p')"
    expires="$(printf '%s' "$content" | sed -n 's/.*expires="\([^"]*\)".*/\1/p')"
    if [ -z "$rule" ] || [ -z "$reason" ] || ! valid_date "$expires"; then
      record "$TIER_A_FILE" "SUPPRESSION" "$rel" "$ln" "invalid suppression: rule, reason and a valid expires are required"
      continue
    fi
    case "$rule" in
      D-01|D-02|D-06)
        log "suppression ignored: $rule cannot be suppressed"
        continue
        ;;
    esac
    state=active
    if [ "$expires" \< "$TODAY" ]; then
      state=expired
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$rule" "$rel" "$ln" "$expires" "$state" >> "$SUPPLIST_FILE"
  done < "$WORKDIR/suppression_raw"
}

# ---------- D-08: 未量化模糊词（Tier B，Top-15） ----------
VAGUE_WORDS="快速 尽快 足够 若干 适当 合理 尽量 尽可能 大约 大概 较好 更快 更小 更少 大幅 少量 大量 fast quickly sufficient appropriate reasonable several roughly approximately soon adequate"

check_d08() {
  : > "$WORKDIR/d08_raw"
  local w file rel
  for w in $VAGUE_WORDS; do
    for file in "$PROPOSAL" "$DESIGN"; do
      [ -f "$file" ] || continue
      case "$file" in
        "$CHANGE_DIR"/*) rel="${file#"$CHANGE_DIR"/}" ;;
        *) rel="$(basename "$file")" ;;
      esac
      awk -v w="$w" -v path="$rel" '
        /^[[:space:]]*(```|~~~)/ { fence = !fence; next }
        fence { next }
        {
          line = $0
          pos = 1
          while (1) {
            idx = index(substr(line, pos), w)
            if (idx == 0) break
            start = pos + idx - 1
            leftchar = (start > 1) ? substr(line, start - 1, 1) : ""
            rightchar = substr(line, start + length(w), 1)
            if (w ~ /^[A-Za-z]+$/ && (leftchar ~ /[A-Za-z0-9_]/ || rightchar ~ /[A-Za-z0-9_]/)) {
              pos = start + length(w)
              continue
            }
            if (leftchar == "/" || rightchar == "/") {
              pos = start + length(w)
              continue
            }
            left_start = start - 30
            if (left_start < 1) left_start = 1
            left = substr(line, left_start, start - left_start)
            right = substr(line, start + length(w), 30)
            win = left right
            if (win ~ /[0-9]/ || win ~ /%|≤|≥|<|>|ms|毫秒|秒|分钟|小时|次|条|行|个|倍/) {
              pos = start + length(w)
              continue
            }
            n++
            if (first == 0) first = NR
            pos = start + length(w)
          }
        }
        END { if (n > 0) printf "%d\t%s\t%s\t%d\n", n, w, path, first }
      ' "$file" >> "$WORKDIR/d08_raw"
    done
  done

  sort -rn -k1,1 "$WORKDIR/d08_raw" | head -15 > "$WORKDIR/d08_top"
  local count word path first
  while IFS=$'\t' read -r count word path first; do
    [ -n "$word" ] || continue
    add_b D-08 "$path" "$first" "unquantified vague term '$word' (x$count)"
  done < "$WORKDIR/d08_top"
}

# ---------- D-09: 近似标题漂移（Tier B，上限 50） ----------
KNOWN_HEADINGS="Immutable Implementation Guardrails|Context & Non-Goals|System Invariants|Interface & Data Contracts|Failure Modes & Degradation|Rejected Alternatives & Trade-offs|Rollback, Migration & Observability|Goals / Non-Goals|Decisions|Risks / Trade-offs|Migration Plan|Open Questions|Context"

check_d09() {
  [ -f "$DESIGN" ] || { RULE_SKIPPED=1; return 0; }
  awk -v known="$KNOWN_HEADINGS" '
    function lev(a, b,   la, lb, i, j, cost, d) {
      la = length(a)
      lb = length(b)
      for (i = 0; i <= la; i++) d[i, 0] = i
      for (j = 0; j <= lb; j++) d[0, j] = j
      for (i = 1; i <= la; i++) {
        for (j = 1; j <= lb; j++) {
          cost = (substr(a, i, 1) == substr(b, j, 1)) ? 0 : 1
          d[i, j] = d[i-1, j] + 1
          if (d[i, j-1] + 1 < d[i, j]) d[i, j] = d[i, j-1] + 1
          if (d[i-1, j-1] + cost < d[i, j]) d[i, j] = d[i-1, j-1] + cost
        }
      }
      return d[la, lb]
    }
    /^##[[:space:]]+/ {
      h = $0
      sub(/^##[[:space:]]+/, "", h)
      sub(/[[:space:]]+$/, "", h)
      sub(/^[0-9]+\.[[:space:]]*/, "", h)
      nk = split(known, arr, "|")
      exact = 0
      best = 999
      for (k = 1; k <= nk; k++) {
        if (h == arr[k]) { exact = 1; break }
        dd = lev(h, arr[k])
        if (dd < best) best = dd
      }
      if (!exact && best > 0 && best <= 2) printf "%d\t%s\t%d\n", NR, h, best
    }
  ' "$DESIGN" > "$WORKDIR/d09_raw"

  head -50 "$WORKDIR/d09_raw" > "$WORKDIR/d09_top"
  local ln heading dist
  while IFS=$'\t' read -r ln heading dist; do
    [ -n "$heading" ] || continue
    add_b D-09 "design.md" "$ln" "heading '$heading' is $dist edit(s) from a known anchor"
  done < "$WORKDIR/d09_top"
}

# ---------- 执行 ----------
parse_suppressions
collect_anchors
check_metadata
run_check D-01 check_d01
run_check D-07 check_d07
run_check D-02 check_d02
run_check D-03 check_d03
run_check D-04 check_d04
run_check D-05 check_d05
run_check D-06 check_d06
run_check D-08 check_d08
run_check D-09 check_d09
compute_ui_track

json_records() {
  awk -F'\t' '
    function esc(s) {
      gsub(/\\/, "\\\\", s)
      gsub(/"/, "\\\"", s)
      gsub(/\t/, " ", s)
      return s
    }
    BEGIN { first = 1 }
    {
      if (!first) printf ","
      first = 0
      line = ($3 == "" ? 0 : $3)
      printf "{\"rule\":\"%s\",\"file\":\"%s\",\"line\":%s,\"message\":\"%s\"}", esc($1), esc($2), line, esc($4)
    }
  ' "$1"
}

count_records() {
  awk 'END { print NR + 0 }' "$1"
}

emit_json() {
  local a b s pass fail warn found items
  a="$(json_records "$TIER_A_FILE")"
  b="$(json_records "$TIER_B_FILE")"
  s="$(json_records "$SUPPRESSED_FILE")"
  fail="$(count_records "$TIER_A_FILE")"
  warn="$(count_records "$TIER_B_FILE")"
  found="$(cat "$TIER_A_FILE" "$TIER_B_FILE" | cut -f1 | grep -E '^D-[0-9]+$' | sort -u | wc -l | tr -d ' ')"
  pass=$((10 - found))
  [ "$pass" -ge 0 ] || pass=0
  items="$(sort -u "$EVALUATED_FILE" | grep -E '^D-[0-9]+$' \
    | awk 'BEGIN { first = 1 } { if (!first) printf ","; first = 0; printf "\"%s\"", $0 }')"
  printf '{"change":"%s","tier":"%s","ui_track_required":%s,"tier_a":[%s],"tier_b":[%s],"suppressed":[%s],"counts":{"pass":%d,"warn":%d,"fail":%d},"evaluated":[%s]}\n' \
    "$(printf '%s' "$CHANGE_NAME" | sed 's/\\/\\\\/g; s/"/\\"/g')" \
    "$TIER" "$ui_track_required" "$a" "$b" "$s" "$pass" "$warn" "$fail" "$items"
}

if [ "$JSON_OUT" = 1 ]; then
  emit_json
else
  while IFS=$'\t' read -r rule file line msg; do
    [ -n "$rule" ] || continue
    log "FAIL [$rule] $msg"
  done < "$TIER_A_FILE"
  while IFS=$'\t' read -r rule file line msg; do
    [ -n "$rule" ] || continue
    log "WARN [$rule] $msg"
  done < "$TIER_B_FILE"
  printf 'design-lint: %s (tier=%s)\n' "$CHANGE_NAME" "$TIER"
fi

if [ -s "$TIER_A_FILE" ]; then
  exit 1
fi
exit 0
