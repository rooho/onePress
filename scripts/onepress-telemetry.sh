#!/usr/bin/env bash
# onepress-telemetry.sh — onePress 本地遥测（M1 基线）
#
#   bash scripts/onepress-telemetry.sh <subcommand> [args]
#
# 子命令：
#   emit <event> [--status <s>] [--step <name>] [--change <name>] [--payload <json>] [--no-telemetry]
#   step <start|finish> <name> [--status <s>] [--change <name>]
#   report [--format md|json] [--since <date>] [--live-only]
#   show [--last <n>]
#   prune [--keep 12m]
#   status
#   export --format otlp-json --out <file>
#
# 默认零网络、仅本地 JSONL（~/.onepress/telemetry/YYYY-MM.jsonl）。
# 测试接缝：ONEPRESS_TELEMETRY_NOW 覆盖当前时间，ONEPRESS_SESSION_ID 透传会话标识。
# 退出码：0 成功；2 参数或子命令错误。

set -uo pipefail

TELEMETRY_V=1
LINE_LIMIT=2048
MAX_BYTES=5242880
DEFAULT_KEEP_MONTHS=12
# 可被外部输入撑大的字段：超限即丢弃，保证单行 2,048 B 是硬上限。
SESSION_LIMIT=128
STATUS_LIMIT=40
STEP_LIMIT=96
VERSION_LIMIT=32
# change 契约：^[a-z0-9][a-z0-9-]{0,95}$（kebab-case，最长 96 字符）。
CHANGE_LIMIT=96
SUBCOMMANDS="emit step report show prune status export"
# 稳定事件目录（M1）：未知事件名必须拒绝，避免指标被脏名字污染。
EVENT_CATALOG="install.start install.finish gate.finish gate.result evidence.finish verify.finish review.round churn.finish tdd.finish finalize.finish archive.finish step.start step.finish"
# 信封固定来源标记；历史事件缺该键时读取端归为 legacy。
SOURCE_JSON=',"source":"live"'

# payload 白名单：只允许元数据类标量字段。
PAYLOAD_KEYS="gate change harness mode scope stage round passed failed skipped total ok rate"

# heuristic_v2 权重：ceil(ascii/4.0 + sym/2.2 + 1.35*non_ascii)，按 Unicode 码点分类。
TOKEN_ASCII_DIV=4.0
TOKEN_SYM_DIV=2.2
TOKEN_NON_ASCII_WEIGHT=1.35

# 四级判定的单一常量源：真实 CI 平台变量与本地 AI 代理标识。
CI_ENV_VARS="GITHUB_ACTIONS GITLAB_CI CIRCLECI JENKINS_URL BUILDKITE TF_BUILD TEAMCITY_VERSION APPVEYOR TRAVIS DRONE BITBUCKET_BUILD_NUMBER CODEBUILD_BUILD_ID"
AGENT_ENV_VARS="AI_AGENT CLAUDECODE CURSOR_AGENT OPENCODE TRAE_PROJECT_DIR QODER_CONFIG_DIR"

# 关闭原因字符串：供 status / 测试 / 文档共用。
REASON_FLAG="flag"
REASON_ENV="env"
REASON_DNT="do-not-track"
REASON_CI="ci"
REASON_CONFIG="config"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STORAGE_DIR="$HOME/.onepress"
TELEMETRY_DIR="$STORAGE_DIR/telemetry"
# 只读/测试场景可用 ONEPRESS_TELEMETRY_ROOT 同时隔离遥测与匿名状态。
if [ -n "${ONEPRESS_TELEMETRY_ROOT:-}" ]; then
  STORAGE_DIR="${ONEPRESS_TELEMETRY_ROOT%/}"
  TELEMETRY_DIR="$STORAGE_DIR"
fi
SPOOL_DIR="$TELEMETRY_DIR/spool"

ENVELOPE_MONTH=""
ENVELOPE_LINE=""
TELEMETRY_FLAG=0
SURFACE=""
TOKEN_IN_JSON="null"
TOKEN_OUT_JSON="null"
TOKEN_METHOD_JSON="null"
CURRENT_ROUND=""
CURRENT_CHANGE=""
FIT_PAYLOAD=""
FIT_TRUNCATED=0

usage() {
  cat <<'EOF'
Usage:
  bash scripts/onepress-telemetry.sh emit <event> [--status <s>] [--step <name>]
       [--change <name>] [--payload <json>] [--duration-ms <n>] [--no-telemetry]
  bash scripts/onepress-telemetry.sh step <start|finish> <name> [--status <s>] [--change <name>]
  bash scripts/onepress-telemetry.sh report [--format md|json] [--since <date>] [--live-only]
  bash scripts/onepress-telemetry.sh show [--last <n>]
  bash scripts/onepress-telemetry.sh prune [--keep 12m]
  bash scripts/onepress-telemetry.sh status
  bash scripts/onepress-telemetry.sh export --format otlp-json --out <file>
EOF
  printf '\nSubcommands: %s\n' "$SUBCOMMANDS"
}

is_subcommand() {
  case " $SUBCOMMANDS " in
    *" $1 "*) return 0 ;;
  esac
  return 1
}

is_event_name() {
  case " $EVENT_CATALOG " in
    *" $1 "*) return 0 ;;
  esac
  return 1
}

# dispatch <sub> [args] —— 子命令注册表即 SUBCOMMANDS，实现函数名为 cmd_<sub>。
dispatch() {
  local sub="$1"
  shift
  if ! is_subcommand "$sub"; then
    printf 'unknown subcommand: %s\n' "$sub" >&2
    usage >&2
    return 2
  fi
  "cmd_$sub" "$@"
}

# ---------- 基础工具 ----------

# json_escape <text> —— 剔除全部 C0 控制字符与 DEL，并转义反斜杠与双引号。
json_escape() {
  printf '%s' "$1" | LC_ALL=C tr -d '\000-\037\177' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

byte_len() {
  printf '%s' "$1" | wc -c | tr -d ' '
}

# env_value <name> —— 读取环境变量并去掉 CRLF 注入的尾部 \r；未设置返回空串。
env_value() {
  printf '%s' "${!1:-}" | tr -d '\r'
}

sha256_hex() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 | cut -d' ' -f1
  else
    openssl dgst -sha256 | sed 's/^.*= //'
  fi
}

rand_hex() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex "$1"
  else
    od -An -tx1 -N "$1" /dev/urandom | tr -d ' \n'
  fi
}

uuid() {
  if [ -r /proc/sys/kernel/random/uuid ]; then
    tr 'A-Z' 'a-z' < /proc/sys/kernel/random/uuid | tr -d '\r\n'
  elif command -v uuidgen >/dev/null 2>&1; then
    uuidgen | tr 'A-Z' 'a-z'
  else
    local h
    h="$(rand_hex 16)"
    printf '%s-%s-%s-%s-%s\n' "${h:0:8}" "${h:8:4}" "${h:12:4}" "${h:16:4}" "${h:20:12}"
  fi
}

onepress_version() {
  local v=""
  if [ -f "$ROOT/VERSION" ]; then
    v="$(head -n 1 "$ROOT/VERSION" | tr -d '\r\n')"
  fi
  [ -n "$v" ] || v="unknown"
  printf '%s\n' "$v"
}

now_ts() {
  if [ -n "${ONEPRESS_TELEMETRY_NOW:-}" ]; then
    printf '%s\n' "$ONEPRESS_TELEMETRY_NOW"
  else
    date +%Y-%m-%dT%H:%M:%S%z
  fi
}

# normalize_ts <ts> —— 把 +0800 形式补成 +08:00，其余原样返回。
normalize_ts() {
  case "$1" in
    ????-??-??T??:??:??[+-][0-9][0-9][0-9][0-9])
      local head="" off=""
      head="${1%?????}"
      off="${1#"$head"}"
      printf '%s%s:%s\n' "$head" "${off%??}" "${off#???}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# ts_month <ts> —— 从 ISO 时间取 YYYY-MM；无法识别时返回 1（调用方静默放弃）。
ts_month() {
  case "$1" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T*)
      printf '%s\n' "${1:0:7}" ;;
    *) return 1 ;;
  esac
}

# ---------- 匿名标识 ----------

ensure_install_id() {
  local f="$STORAGE_DIR/install_id" id=""
  if [ -s "$f" ]; then
    id="$(tr -d '\r\n' < "$f")"
    printf '%s\n' "$id"
    return 0
  fi
  mkdir -p "$STORAGE_DIR" 2>/dev/null || return 1
  id="$(uuid)"
  [ -n "$id" ] || return 1
  printf '%s\n' "$id" > "$f" 2>/dev/null || return 1
  printf '%s\n' "$id"
}

ensure_salt() {
  local f="$STORAGE_DIR/salt" salt=""
  if [ -s "$f" ]; then
    salt="$(tr -d '\r\n' < "$f")"
    printf '%s\n' "$salt"
    return 0
  fi
  mkdir -p "$STORAGE_DIR" 2>/dev/null || return 1
  salt="$(rand_hex 32)"
  [ -n "$salt" ] || return 1
  printf '%s\n' "$salt" > "$f" 2>/dev/null || return 1
  printf '%s\n' "$salt"
}

project_id() {
  local salt=""
  salt="$(ensure_salt)" || return 1
  printf '%s:%s' "$salt" "$(pwd -P)" | sha256_hex | cut -c1-12
}

# ---------- Token 估算 ----------

# estimate_tokens <text> —— heuristic_v2：按 Unicode 码点分类后加权，零外部依赖。
# ascii = [A-Za-z0-9] 码点；sym = 其余 ASCII（含空白与符号）；non_ascii = 码点 > 127。
# 非 ASCII 码点用「非 ASCII 字节数 - UTF-8 续字节数」统计，避免按字节高估。
estimate_tokens() {
  local text="$1" total="0" nonascii_bytes="0" cont_bytes="0"
  local non_ascii="0" ascii_alnum="0" ascii_total="0" sym="0"
  total="$(printf '%s' "$text" | wc -c | tr -d ' ')"
  [ "$total" -gt 0 ] || { printf '0'; return 0; }
  nonascii_bytes="$(printf '%s' "$text" | LC_ALL=C tr -cd '\200-\377' | wc -c | tr -d ' ')"
  cont_bytes="$(printf '%s' "$text" | LC_ALL=C tr -cd '\200-\277' | wc -c | tr -d ' ')"
  non_ascii=$((nonascii_bytes - cont_bytes))
  [ "$non_ascii" -ge 0 ] || non_ascii=0
  ascii_alnum="$(printf '%s' "$text" | LC_ALL=C tr -cd 'A-Za-z0-9' | wc -c | tr -d ' ')"
  ascii_total=$((total - nonascii_bytes))
  [ "$ascii_total" -ge 0 ] || ascii_total=0
  sym=$((ascii_total - ascii_alnum))
  [ "$sym" -ge 0 ] || sym=0
  awk -v a="$ascii_alnum" -v s="$sym" -v n="$non_ascii" \
    -v ad="$TOKEN_ASCII_DIV" -v sd="$TOKEN_SYM_DIV" -v nw="$TOKEN_NON_ASCII_WEIGHT" 'BEGIN {
      v = a / ad + s / sd + nw * n
      i = int(v)
      if (v > i) i++
      printf "%d", i
    }'
}

# resolve_token <raw> <method> —— 返回 token 估算的 JSON 字面量。
resolve_token() {
  local raw="$1" method="$2"
  if [ -z "$raw" ]; then
    printf 'null'
    return 0
  fi
  if [ "$method" = "harness_native" ]; then
    case "$raw" in
      ''|*[!0-9]*) printf 'null' ;;
      *) printf '%s' "$raw" ;;
    esac
    return 0
  fi
  estimate_tokens "$raw"
}

# ---------- 关闭开关 ----------

# config_disabled —— 配置 telemetry.enabled=false 时返回 0。
# 只读 ~/.onepress/config.yaml 的 telemetry: 段，命中 privacy 硬否决。
config_disabled() {
  local cfg="$STORAGE_DIR/config.yaml"
  [ -f "$cfg" ] || return 1
  tr -d '\r' < "$cfg" 2>/dev/null | awk '
    /^telemetry:[[:space:]]*$/ { in_t = 1; next }
    /^[^[:space:]#]/ { in_t = 0 }
    in_t && /^[[:space:]]+enabled:[[:space:]]*(false|0|off|no)[[:space:]]*(#.*)?$/ { found = 1 }
    END { exit(found ? 0 : 1) }'
}

# ci_detected —— 12 个真实 CI 平台变量任一非空即命中（裸 CI=true 不在其列）。
ci_detected() {
  local name value
  for name in $CI_ENV_VARS; do
    value="$(env_value "$name")"
    [ -z "$value" ] || return 0
  done
  return 1
}

# agent_detected —— 本地 AI 代理标识：AI_AGENT 优先，兼容变量任一非空且非关闭值即命中。
agent_detected() {
  local name value low
  for name in $AGENT_ENV_VARS; do
    value="$(env_value "$name")"
    [ -n "$value" ] || continue
    low="$(printf '%s' "$value" | tr 'A-Z' 'a-z')"
    case "$low" in
      0|false|off|no) continue ;;
    esac
    return 0
  done
  return 1
}

# telemetry_surface —— 代理会话标记 agent，其余 local。
telemetry_surface() {
  if agent_detected; then
    printf 'agent'
  else
    printf 'local'
  fi
}

# disabled_reason —— 四级判定，按优先级返回关闭来源，开启时返回空串。
# 1. 隐私硬否决：flag / ONEPRESS_TELEMETRY=0|off / DO_NOT_TRACK / config
# 2. 真实 CI 变量：仅 ONEPRESS_TELEMETRY_FORCE=1|true 可覆写
# 3. 本地代理 → surface=agent；4. 其余 → surface=local
# on / FORCE 只能解除 CI 跳过，MUST NOT 越过隐私否决。
disabled_reason() {
  local value=""
  if [ "$TELEMETRY_FLAG" = "1" ]; then
    printf '%s' "$REASON_FLAG"
    return 0
  fi
  value="$(env_value ONEPRESS_TELEMETRY | tr 'A-Z' 'a-z')"
  case "$value" in
    0|off|false) printf '%s' "$REASON_ENV"; return 0 ;;
  esac
  value="$(env_value DO_NOT_TRACK | tr 'A-Z' 'a-z')"
  case "$value" in
    1|true|yes|on) printf '%s' "$REASON_DNT"; return 0 ;;
  esac
  if config_disabled; then
    printf '%s' "$REASON_CONFIG"
    return 0
  fi
  if ci_detected; then
    value="$(env_value ONEPRESS_TELEMETRY_FORCE | tr 'A-Z' 'a-z')"
    case "$value" in
      1|true) ;;
      *) printf '%s' "$REASON_CI"; return 0 ;;
    esac
  fi
  printf ''
}

# ---------- 分片与轮转 ----------

# shard_files —— 按时间升序列出分片（YYYY-MM.jsonl 为当月最新，YYYY-MM.NNN.jsonl 为历史封存）。
shard_files() {
  [ -d "$TELEMETRY_DIR" ] || return 0
  ls -1 "$TELEMETRY_DIR" 2>/dev/null | LC_ALL=C sort | while IFS= read -r name; do
    case "$name" in
      [0-9][0-9][0-9][0-9]-[0-9][0-9].jsonl|[0-9][0-9][0-9][0-9]-[0-9][0-9].[0-9][0-9][0-9].jsonl)
        printf '%s/%s\n' "$TELEMETRY_DIR" "$name" ;;
    esac
  done
}

# rotate_if_needed <YYYY-MM> —— 当月分片超 5 MB 时封存为下一个 NNN 序号，不动历史分片。
rotate_if_needed() {
  local month="$1" base="" n=1 shard=""
  base="$TELEMETRY_DIR/$month.jsonl"
  [ -f "$base" ] || return 0
  [ "$(wc -c < "$base" | tr -d ' ')" -gt "$MAX_BYTES" ] || return 0
  while :; do
    shard="$TELEMETRY_DIR/$month.$(printf '%03d' "$n").jsonl"
    [ -f "$shard" ] || break
    n=$((n + 1))
  done
  mv "$base" "$shard" 2>/dev/null || return 0
  return 0
}

# month_index <YYYY-MM> —— 转为可比较的月份序号。
month_index() {
  local month="$1" y="" m=""
  case "$month" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]) ;;
    *) return 1 ;;
  esac
  y="${month%%-*}"
  m="${month#*-}"
  m="${m#0}"
  [ -n "$m" ] || m=0
  printf '%s' $((y * 12 + m - 1))
}

# ---------- 信封 ----------

# filter_payload <json> —— 按白名单裁剪 payload：未知键、嵌套对象、含路径的值一律丢弃。
# 纯 awk 实现，不依赖 jq。隐私闸采用"先证明合法再放行"：键必须是完整带引号的标识符，
# 值必须是数字/布尔/null 或完整字符串；字符串中出现路径分隔符、盘符、~、..、
# file: 或 URL 编码分隔符（%2f/%5c）一律丢弃。这也是 JSON 合法性闸：不合法即丢弃。
filter_payload() {
  printf '%s' "$1" | awk -v wl="$PAYLOAD_KEYS" '
    function trim(s) {
      sub(/^[ \t\r\n]+/, "", s); sub(/[ \t\r\n]+$/, "", s)
      return s
    }
    # safe_value <json-scalar> —— 1 表示可安全落盘；严格到不合法即拒绝。
    function safe_value(v,   inner, low) {
      if (v == "true" || v == "false" || v == "null") return 1
      if (v ~ /^-?[0-9]+([.][0-9]+)?$/) return 1
      if (v !~ /^".*"$/) return 0
      inner = substr(v, 2, length(v) - 2)
      if (inner ~ /(^|[^\\])"/) return 0
      if (inner ~ /[[:cntrl:]]/) return 0
      if (inner ~ /[\\\/]/) return 0
      if (inner ~ /^~/) return 0
      if (inner ~ /^[A-Za-z]:/) return 0
      if (inner ~ /[.][.]/) return 0
      low = tolower(inner)
      if (low ~ /^file:/) return 0
      if (low ~ /%2f|%5c/) return 0
      return 1
    }
    function emit_pair(p,   i, c, key, rest, v) {
      p = trim(p)
      if (p == "" || substr(p, 1, 1) != "\"") return
      key = ""
      i = 2
      while (i <= length(p)) {
        c = substr(p, i, 1)
        if (c == "\\") return
        if (c == "\"") break
        key = key c
        if (length(key) > 32) return
        i++
      }
      if (i > length(p)) return
      rest = trim(substr(p, i + 1))
      if (substr(rest, 1, 1) != ":") return
      v = trim(substr(rest, 2))
      if (!(key in allowed)) return
      if (length(v) == 0 || length(v) > 4096) return
      if (!safe_value(v)) return
      if (out != "") out = out ","
      out = out "\"" key "\":" v
    }
    BEGIN {
      n = split(wl, wk, " ")
      for (i = 1; i <= n; i++) allowed[wk[i]] = 1
      depth = 0; instr = 0; esc = 0; pair = ""; out = ""
    }
    {
      line = $0
      for (i = 1; i <= length(line); i++) {
        c = substr(line, i, 1)
        if (instr) {
          pair = pair c
          if (esc) esc = 0
          else if (c == "\\") esc = 1
          else if (c == "\"") instr = 0
          continue
        }
        if (c == "\"") { instr = 1; pair = pair c; continue }
        if (c == "{") { depth++; if (depth > 1) pair = pair c; continue }
        if (c == "[") { if (depth >= 1) pair = pair c; depth++; continue }
        if (c == "]") { if (depth > 1) pair = pair c; depth--; continue }
        if (c == "}") {
          if (depth == 1) { emit_pair(pair); pair = "" }
          else if (depth > 1) pair = pair c
          depth--
          continue
        }
        if (c == "," && depth == 1) { emit_pair(pair); pair = ""; continue }
        if (depth >= 1) pair = pair c
      }
    }
    END { if (out != "") printf "{%s}", out }
  '
}

# bounded_field <value> <max-bytes> —— 超限返回空串，调用方按缺失处理。
bounded_field() {
  if [ "$(byte_len "$1")" -le "$2" ]; then
    printf '%s' "$1"
  fi
}

# is_valid_change <name> —— 1 表示不合法：^[a-z0-9][a-z0-9-]{0,95}$。
is_valid_change() {
  [ -n "$1" ] || return 1
  [ "${#1}" -le "$CHANGE_LIMIT" ] || return 1
  case "$1" in
    [!a-z0-9]*) return 1 ;;
    *[!a-z0-9-]*) return 1 ;;
  esac
  return 0
}

# resolve_change <cli> —— 生效变更名：--change 优先，其次 ONEPRESS_CHANGE。
resolve_change() {
  if [ -n "$1" ]; then
    printf '%s' "$1"
    return 0
  fi
  printf '%s' "$(env_value ONEPRESS_CHANGE)"
}

# payload_pairs —— 把一级对象拆成每行一个 "key":value 对（字符串内逗号安全）。
payload_pairs() {
  awk '
    BEGIN { depth = 0; instr = 0; esc = 0; pair = "" }
    {
      line = $0
      for (i = 1; i <= length(line); i++) {
        c = substr(line, i, 1)
        if (instr) {
          pair = pair c
          if (esc) esc = 0
          else if (c == "\\") esc = 1
          else if (c == "\"") instr = 0
          continue
        }
        if (c == "\"") { instr = 1; pair = pair c; continue }
        if (c == "{") { if (depth >= 1) pair = pair c; depth++; continue }
        if (c == "[") { if (depth >= 1) pair = pair c; depth++; continue }
        if (c == "]") { if (depth > 1) pair = pair c; depth--; continue }
        if (c == "}") {
          if (depth == 1) { if (pair != "") print pair; pair = "" }
          else if (depth > 1) pair = pair c
          depth--
          continue
        }
        if (c == "," && depth == 1) { if (pair != "") print pair; pair = ""; continue }
        if (depth >= 1) pair = pair c
      }
    }'
}

# truncate_pair <pair> <max-bytes> —— 只截断字符串值，保持键名与 JSON 合法。
# 截断后剔除不完整的 UTF-8 尾部，避免把多字节码点切成非法字节。
truncate_pair() {
  local pair="$1" max="$2" prefix="" value="" plen=0 room=0 cut=0
  local tailbytes="" arr=() m=0 last=0 j=0 b=0 need=0 have=0 valid=1
  case "$pair" in
    \"*\") ;;
    *) return 0 ;;
  esac
  case "$pair" in
    *\":\"*) ;;
    *) return 0 ;;
  esac
  prefix="$(printf '%s' "$pair" | sed 's/:".*$//')"
  value="$(printf '%s' "$pair" | sed 's/^[^:]*:"//; s/"$//')"
  plen=$(( $(byte_len "$prefix") + 3 ))
  room=$((max - plen - 1))
  [ "$room" -ge 0 ] || return 0
  if [ "$(byte_len "$value")" -gt "$room" ]; then
    value="$(printf '%s' "$value" | dd bs=1 count="$room" 2>/dev/null)"
    cut=1
  fi
  # 只在截断后修复尾部：完整字符以续字节结尾是合法的，必须按 lead 字节长度判断。
  while [ "$cut" = 1 ] && [ -n "$value" ]; do
    tailbytes="$(printf '%s' "$value" | tail -c 4 | od -An -tu1 | tr -s ' \n' ' ')"
    arr=($tailbytes)
    m=${#arr[@]}
    [ "$m" -gt 0 ] || break
    last="${arr[$((m - 1))]}"
    if [ "$last" -lt 128 ]; then
      break
    fi
    if [ "$last" -ge 192 ]; then
      value="$(printf '%s' "$value" | dd bs=1 count=$(( $(byte_len "$value") - 1 )) 2>/dev/null)"
      continue
    fi
    valid=0
    j=$((m - 2))
    while [ "$j" -ge 0 ]; do
      b="${arr[$j]}"
      if [ "$b" -lt 128 ]; then
        break
      fi
      if [ "$b" -ge 192 ]; then
        if [ "$b" -le 223 ]; then need=2
        elif [ "$b" -le 239 ]; then need=3
        elif [ "$b" -le 247 ]; then need=4
        else need=1; fi
        have=$((m - j))
        if [ "$have" -ge "$need" ]; then valid=1; fi
        break
      fi
      j=$((j - 1))
    done
    [ "$valid" = 1 ] && break
    value="$(printf '%s' "$value" | dd bs=1 count=$(( $(byte_len "$value") - 1 )) 2>/dev/null)"
  done
  printf '%s:"%s"' "$prefix" "$value"
}

# fit_payload <fixed-before-payload> <filtered-json>
# 把 payload 裁到单行上限内：整行放得下则原样保留；否则按白名单从尾部丢弃字段，
# 只剩一个字段仍放不下时按字节截断该字符串值。结果写入 FIT_PAYLOAD/FIT_TRUNCATED。
fit_payload() {
  local fixed="$1" payload="$2" fixed_len=0 full_len=0 budget=0
  local pairs="" pair="" out="" used=0 add=0
  FIT_PAYLOAD=""
  FIT_TRUNCATED=0
  fixed_len="$(byte_len "$fixed")"
  full_len=$((fixed_len + 11 + $(byte_len "$payload") + 1))
  if [ "$full_len" -le "$LINE_LIMIT" ]; then
    FIT_PAYLOAD="$payload"
    return 0
  fi
  FIT_TRUNCATED=1
  budget=$((LINE_LIMIT - fixed_len - 11 - 20))
  [ "$budget" -gt 0 ] || return 0
  pairs="$(printf '%s' "$payload" | payload_pairs)"
  [ -n "$pairs" ] || return 0
  while IFS= read -r pair; do
    [ -n "$pair" ] || continue
    if [ -n "$out" ]; then
      add=$(( $(byte_len "$pair") + 1 ))
    else
      add="$(byte_len "$pair")"
    fi
    if [ $((used + add)) -le "$budget" ]; then
      out="$out${out:+,}$pair"
      used=$((used + add))
      continue
    fi
    if [ -z "$out" ]; then
      out="$(truncate_pair "$pair" "$budget")"
    fi
    break
  done <<EOF
$pairs
EOF
  FIT_PAYLOAD=""
  [ -z "$out" ] || FIT_PAYLOAD="{$out}"
  return 0
}

# need_val <sub> <option> <argc> —— 选项缺值时统一返回 2。
# 否则 `shift 2` 在参数不足时不减少 $#，会陷入 while 死循环。
need_val() {
  [ "$3" -ge 2 ] && return 0
  printf '%s: %s needs a value\n' "$1" "$2" >&2
  return 2
}

# build_envelope <event> <status> [step] [duration_ms] [payload]
# 成功时把单行 JSON 写入 $ENVELOPE_LINE、分片月份写入 $ENVELOPE_MONTH。
# 不用命令替换：子 shell 会丢掉这两个全局变量。
# 2,048 B 是硬上限：session_id / status / step / version 与 payload 任一超限都会降级，
# 最终降不下时就只保留必填字段并标 truncated。
build_envelope() {
  local event="$1" status="${2:-unknown}" step="${3:-}" duration="${4:-}" payload="${5:-}"
  local ts="" month="" install_id="" pid="" version="" sid="" sid_low=""
  local session_json="null" session_dropped=0 prefix="" tail="" base="" extra="" line=""
  local truncated=0 surface="$SURFACE" change_json="" change_dropped=0
  [ -n "$surface" ] || surface="local"
  ts="$(bounded_field "$(normalize_ts "$(now_ts)")" 35)"
  [ -n "$ts" ] || return 1
  month="$(ts_month "$ts")" || return 1
  install_id="$(bounded_field "$(ensure_install_id)" 64)"
  [ -n "$install_id" ] || return 1
  pid="$(project_id)" || return 1
  version="$(bounded_field "$(onepress_version)" "$VERSION_LIMIT")"
  [ -n "$version" ] || version="unknown"
  status="$(bounded_field "$status" "$STATUS_LIMIT")"
  [ -n "$status" ] || status="unknown"
  step="$(bounded_field "$step" "$STEP_LIMIT")"
  if [ -n "${ONEPRESS_SESSION_ID:-}" ]; then
    # session_id 由宿主注入，同样不得携带路径信息（隐私闸不只管 payload）。
    sid_low="$(printf '%s' "$ONEPRESS_SESSION_ID" | LC_ALL=C tr 'A-Z' 'a-z')"
    case "$sid_low" in
      *\\*|*/*|~*|*..*|*%2f*|*%5c*|[a-z]:*) session_dropped=1 ;;
      *)
        sid="$(json_escape "$ONEPRESS_SESSION_ID")"
        if [ -n "$sid" ] && [ "$(byte_len "$sid")" -le "$SESSION_LIMIT" ]; then
          session_json="\"$sid\""
        else
          session_dropped=1
        fi
        ;;
    esac
  fi
  case "$duration" in
    ''|*[!0-9]*) duration="" ;;
  esac
  [ -z "$duration" ] || [ "${#duration}" -le 12 ] || duration=""
  if [ -n "$CURRENT_CHANGE" ]; then
    if is_valid_change "$CURRENT_CHANGE"; then
      change_json=",\"change\":\"$(json_escape "$CURRENT_CHANGE")\""
    else
      # 非法归属只丢弃 change 键，事件照常落盘并标记截断。
      change_dropped=1
    fi
  fi
  prefix="$(printf '{"telemetry_v":%s,"event":"%s","ts":"%s","install_id":"%s","project_id":"%s"' \
    "$TELEMETRY_V" "$(json_escape "$event")" "$(json_escape "$ts")" \
    "$(json_escape "$install_id")" "$(json_escape "$pid")")"
  tail="$(printf '%s%s,"onepress":"%s","status":"%s","surface":"%s","token_in_est":%s,"token_out_est":%s,"token_est_method":%s' \
    "$SOURCE_JSON" "$change_json" \
    "$(json_escape "$version")" "$(json_escape "$status")" "$surface" \
    "$TOKEN_IN_JSON" "$TOKEN_OUT_JSON" "$TOKEN_METHOD_JSON")"
  base="$prefix,\"session_id\":$session_json$tail"
  [ -n "$step" ] && extra="$extra,\"step\":\"$(json_escape "$step")\""
  [ -n "$duration" ] && extra="$extra,\"duration_ms\":$duration"
  [ -n "$CURRENT_ROUND" ] && extra="$extra,\"round\":$CURRENT_ROUND"
  if [ -n "$payload" ]; then
    payload="$(filter_payload "$payload")"
  fi
  if [ -n "$payload" ]; then
    fit_payload "$base$extra" "$payload"
    if [ -n "$FIT_PAYLOAD" ]; then
      extra="$extra,\"payload\":$FIT_PAYLOAD"
    fi
    [ "$FIT_TRUNCATED" = 1 ] && truncated=1
  fi
  [ "$session_dropped" = 1 ] && truncated=1
  [ "$change_dropped" = 1 ] && truncated=1
  line="$base$extra}"
  [ "$truncated" = 1 ] && line="$base$extra,\"truncated\":true}"
  if [ "$(byte_len "$line")" -gt "$LINE_LIMIT" ]; then
    # session_id 是唯一可由环境注入的超长字段：先丢弃它，保留其余元数据。
    base="$prefix,\"session_id\":null$tail"
    extra=""
    [ -n "$step" ] && extra="$extra,\"step\":\"$(json_escape "$step")\""
    [ -n "$duration" ] && extra="$extra,\"duration_ms\":$duration"
    [ -n "$CURRENT_ROUND" ] && extra="$extra,\"round\":$CURRENT_ROUND"
    line="$base$extra,\"truncated\":true}"
  fi
  if [ "$(byte_len "$line")" -gt "$LINE_LIMIT" ]; then
    # 最终兜底：只保留固定长度的必填字段，绝不超限。
    line="$prefix,\"session_id\":null,\"source\":\"live\",\"onepress\":\"unknown\",\"status\":\"unknown\",\"surface\":\"$surface\",\"token_in_est\":null,\"token_out_est\":null,\"token_est_method\":null,\"truncated\":true}"
  fi
  ENVELOPE_MONTH="$month"
  ENVELOPE_LINE="$line"
  return 0
}

# emit_event <event> <status> [step] [duration_ms] [payload]
# 任何写入失败都静默返回 0：遥测 MUST NOT 阻断主流程。
emit_event() {
  local reason=""
  reason="$(disabled_reason)"
  [ -z "$reason" ] || return 0
  SURFACE="$(telemetry_surface)"
  build_envelope "$@" || return 0
  [ -n "$ENVELOPE_LINE" ] || return 0
  [ -n "$ENVELOPE_MONTH" ] || return 0
  mkdir -p "$TELEMETRY_DIR" 2>/dev/null || return 0
  [ -w "$TELEMETRY_DIR" ] || return 0
  rotate_if_needed "$ENVELOPE_MONTH"
  printf '%s\n' "$ENVELOPE_LINE" >> "$TELEMETRY_DIR/$ENVELOPE_MONTH.jsonl" 2>/dev/null || return 0
  return 0
}

# ---------- 子命令 ----------

cmd_emit() {
  local event="" status="unknown" step="" duration="" payload="" round="" change=""
  local token_in="" token_out="" token_method="heuristic_v2"
  TOKEN_IN_JSON="null"
  TOKEN_OUT_JSON="null"
  TOKEN_METHOD_JSON="null"
  CURRENT_ROUND=""
  CURRENT_CHANGE=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --status)      need_val emit --status "$#" || return 2; status="${2:-}"; shift 2 ;;
      --step)        need_val emit --step "$#" || return 2; step="${2:-}"; shift 2 ;;
      --change)      need_val emit --change "$#" || return 2; change="${2:-}"; shift 2 ;;
      --round)       need_val emit --round "$#" || return 2; round="${2:-}"; shift 2 ;;
      --duration-ms) need_val emit --duration-ms "$#" || return 2; duration="${2:-}"; shift 2 ;;
      --payload)     need_val emit --payload "$#" || return 2; payload="${2:-}"; shift 2 ;;
      --token-in)    need_val emit --token-in "$#" || return 2; token_in="${2:-}"; shift 2 ;;
      --token-out)   need_val emit --token-out "$#" || return 2; token_out="${2:-}"; shift 2 ;;
      --token-method) need_val emit --token-method "$#" || return 2; token_method="${2:-}"; shift 2 ;;
      --no-telemetry) shift ;;
      -h|--help) usage; return 0 ;;
      -*) printf 'emit: unknown option: %s\n' "$1" >&2; return 2 ;;
      *) event="$1"; shift ;;
    esac
  done
  case "$round" in
    ''|*[!0-9]*) round="" ;;
  esac
  CURRENT_ROUND="$round"
  CURRENT_CHANGE="$(resolve_change "$change")"
  if [ -z "$event" ]; then
    printf 'emit: missing event name\n' >&2
    usage >&2
    return 2
  fi
  if ! is_event_name "$event"; then
    printf 'emit: unknown event: %s\n' "$event" >&2
    printf 'emit: legal events: %s\n' "$EVENT_CATALOG" >&2
    return 2
  fi
  if [ -n "$token_in" ] || [ -n "$token_out" ]; then
    TOKEN_IN_JSON="$(resolve_token "$token_in" "$token_method")"
    TOKEN_OUT_JSON="$(resolve_token "$token_out" "$token_method")"
    if [ "$token_method" = "harness_native" ]; then
      TOKEN_METHOD_JSON="\"harness_native\""
    else
      TOKEN_METHOD_JSON="\"heuristic_v2\""
    fi
  fi
  emit_event "$event" "$status" "$step" "$duration" "$payload"
}

cmd_step() {
  local phase="${1:-}" name="${2:-}"
  [ $# -ge 2 ] && shift 2
  case "$phase" in
    start|finish) ;;
    *) printf 'step: expected start|finish\n' >&2; return 2 ;;
  esac
  if [ -z "$name" ]; then
    printf 'step: missing step name\n' >&2
    return 2
  fi
  cmd_emit "step.$phase" --step "$name" "$@"
}

# ---------- 聚合 ----------

# all_main_lines —— 按时间序输出全部分片内容。
all_main_lines() {
  local f=""
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    cat "$f"
  done <<EOF
$(shard_files)
EOF
}

# spool_lines —— 输出 spool 目录下所有未合并的事件。
spool_lines() {
  [ -d "$SPOOL_DIR" ] || return 0
  local f=""
  for f in "$SPOOL_DIR"/*.jsonl; do
    [ -f "$f" ] || continue
    cat "$f"
  done
}

# event_key —— 从 stdin 事件行提取去重键 install_id|ts|event|change|step|round|payload。
event_key() {
  awk '
    function key(line,   id, ts, ev, ch, st, r, ix, pl) {
      id = ""; ts = ""; ev = ""; ch = ""; st = ""; r = ""; pl = ""
      if (match(line, /"install_id":"[^"]*"/)) id = substr(line, RSTART + 14, RLENGTH - 15)
      if (match(line, /"ts":"[^"]*"/)) ts = substr(line, RSTART + 6, RLENGTH - 7)
      if (match(line, /"event":"[^"]*"/)) ev = substr(line, RSTART + 9, RLENGTH - 10)
      if (match(line, /"change":"[^"]*"/)) ch = substr(line, RSTART + 10, RLENGTH - 11)
      if (match(line, /"step":"[^"]*"/)) st = substr(line, RSTART + 8, RLENGTH - 9)
      if (match(line, /"round":[0-9]+/)) r = substr(line, RSTART + 8, RLENGTH - 8)
      ix = index(line, "\"payload\":")
      if (ix > 0) {
        pl = substr(line, ix)
        sub(/,"truncated":[a-z]+}$/, "}", pl)
      }
      return id "|" ts "|" ev "|" ch "|" st "|" r "|" pl
    }
    { print key($0) }'
}

# dedupe_by_key —— 按去重键（install_id|ts|event|change|step|round|payload）只保留首次出现的事件行。
dedupe_by_key() {
  awk '
    function key(line,   id, ts, ev, ch, st, r, ix, pl) {
      id = ""; ts = ""; ev = ""; ch = ""; st = ""; r = ""; pl = ""
      if (match(line, /"install_id":"[^"]*"/)) id = substr(line, RSTART + 14, RLENGTH - 15)
      if (match(line, /"ts":"[^"]*"/)) ts = substr(line, RSTART + 6, RLENGTH - 7)
      if (match(line, /"event":"[^"]*"/)) ev = substr(line, RSTART + 9, RLENGTH - 10)
      if (match(line, /"change":"[^"]*"/)) ch = substr(line, RSTART + 10, RLENGTH - 11)
      if (match(line, /"step":"[^"]*"/)) st = substr(line, RSTART + 8, RLENGTH - 9)
      if (match(line, /"round":[0-9]+/)) r = substr(line, RSTART + 8, RLENGTH - 8)
      ix = index(line, "\"payload\":")
      if (ix > 0) {
        pl = substr(line, ix)
        sub(/,"truncated":[a-z]+}$/, "}", pl)
      }
      return id "|" ts "|" ev "|" ch "|" st "|" r "|" pl
    }
    {
      k = key($0)
      if (k in seen) next
      seen[k] = 1
      print
    }'
}

# line_month <line> —— 从事件行取 YYYY-MM。
line_month() {
  local ts=""
  ts="$(printf '%s\n' "$1" | awk '{ if (match($0, /"ts":"[^"]+"/)) print substr($0, RSTART + 6, RLENGTH - 7) }')"
  [ -n "$ts" ] || return 1
  ts_month "$ts"
}

# compact_spool —— 把 spool 事件合并进对应月分片（按去重键去重），成功后清空 spool。
compact_spool() {
  [ -d "$SPOOL_DIR" ] || return 0
  local keyfile="$TELEMETRY_DIR/.spool-keys" f="" line="" key="" month=""
  : > "$keyfile" 2>/dev/null || return 0
  all_main_lines | event_key | sort -u > "$keyfile" 2>/dev/null || return 0
  for f in "$SPOOL_DIR"/*.jsonl; do
    [ -f "$f" ] || continue
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      key="$(printf '%s\n' "$line" | event_key)"
      [ -n "$key" ] || continue
      if grep -Fxq "$key" "$keyfile" 2>/dev/null; then continue; fi
      printf '%s\n' "$key" >> "$keyfile"
      month="$(line_month "$line")" || continue
      printf '%s\n' "$line" >> "$TELEMETRY_DIR/$month.jsonl" 2>/dev/null || true
    done < "$f"
    rm -f "$f"
  done
  rm -f "$keyfile"
  rmdir "$SPOOL_DIR" 2>/dev/null || true
  return 0
}

# report_events <since> —— 输出通过 since 过滤的本地事件行（spool 合并见 2.11）。
report_events() {
  local since="$1"
  {
    all_main_lines
    spool_lines
  } | dedupe_by_key | awk -v since="$since" '
      {
        if (since != "") {
          if (!match($0, /"ts":"[^"]+"/)) next
          ts = substr($0, RSTART + 6, RLENGTH - 7)
          if (ts < since) next
        }
        print
      }'
}

# report_metrics —— 从 stdin 事件行聚合 M1 指标，每行输出「键 值」。
# 只喂 live 子集；legacy 与 replay 永不进入分母。
report_metrics() {
  awk '
    function pct(k, n) {
      if (n == 0) return "null"
      return sprintf("%.1f", k * 100 / n)
    }
    {
      ev = ""; st = ""; rd = ""
      if (match($0, /"event":"[^"]*"/)) ev = substr($0, RSTART + 9, RLENGTH - 10)
      if (match($0, /"status":"[^"]*"/)) st = substr($0, RSTART + 10, RLENGTH - 11)
      if (match($0, /"round":[0-9]+/)) rd = substr($0, RSTART + 8, RLENGTH - 8)
      total++
      if (ev == "install.finish") { ni++; if (st == "pass") ni_ok++ }
      else if (ev == "gate.finish") { ng++; if (st != "pass") ng_bad++ }
      else if (ev == "evidence.finish" && rd == "1") { ne++; if (st == "pass") ne_ok++ }
      else if (ev == "step.finish" && match($0, /"duration_ms":[0-9]+/)) {
        d[++nd] = substr($0, RSTART + 14, RLENGTH - 14) + 0
      }
    }
    END {
      for (i = 2; i <= nd; i++) {
        v = d[i]; j = i - 1
        while (j >= 1 && d[j] > v) { d[j + 1] = d[j]; j-- }
        d[j + 1] = v
      }
      p50 = "null"; p90 = "null"
      if (nd > 0) {
        if (nd % 2 == 1) p50 = sprintf("%.1f", d[(nd + 1) / 2])
        else p50 = sprintf("%.1f", (d[nd / 2] + d[nd / 2 + 1]) / 2)
        idx = int((9 * nd + 9) / 10)
        if (idx < 1) idx = 1
        if (idx > nd) idx = nd
        p90 = sprintf("%.1f", d[idx])
      }
      printf "events %d\ninstall_finish %d\ngate_finish %d\nevidence_finish_round1 %d\nstep_finish %d\ninstall_success_rate %s\ngate_failure_rate %s\nevidence_first_pass_rate %s\nstep_duration_p50_ms %s\nstep_duration_p90_ms %s\n", \
        total, ni, ng, ne, nd, pct(ni_ok, ni), pct(ng_bad, ng), pct(ne_ok, ne), p50, p90
    }'
}

# count_lines —— 统计 stdin 行数（空输入为 0）。
count_lines() { awk 'END { print NR + 0 }'; }

# report_live_lines / report_legacy_lines <since> —— 按 source 分流。
report_live_lines() { report_events "$1" | grep -F '"source":"live"' || true; }
report_legacy_lines() { report_events "$1" | grep -v -F '"source":"live"' || true; }

# report_surface <now-ts> —— 从 stdin 的 live 事件行计算观测门与 M2 指标。
report_surface() {
  awk -v now="$1" '
    function civil_days(y, m, d,   era, yoe, doy, doe) {
      if (m <= 2) y -= 1
      era = int((y >= 0 ? y : y - 399) / 400)
      yoe = y - era * 400
      doy = int((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5) + d - 1
      doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
      return era * 146097 + doe - 719468
    }
    function epoch_seconds(ts,   y, mo, d, h, mi, s, tz, off) {
      if (ts !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T/) return 0
      y = substr(ts, 1, 4) + 0; mo = substr(ts, 6, 2) + 0; d = substr(ts, 9, 2) + 0
      h = substr(ts, 12, 2) + 0; mi = substr(ts, 15, 2) + 0; s = substr(ts, 18, 2) + 0
      s = civil_days(y, mo, d) * 86400 + h * 3600 + mi * 60 + s
      tz = substr(ts, 20, 1)
      if (tz == "+" || tz == "-") {
        off = (substr(ts, 21, 2) + 0) * 3600
        if (substr(ts, 23, 1) == ":") off += (substr(ts, 24, 2) + 0) * 60
        else off += (substr(ts, 23, 2) + 0) * 60
        if (tz == "+") s -= off; else s += off
      }
      return s
    }
    {
      if ($0 !~ /"source":"live"/) next
      ev = ""; st = ""; ch = ""; ts = ""
      if (match($0, /"event":"[^"]*"/)) ev = substr($0, RSTART + 9, RLENGTH - 10)
      if (match($0, /"status":"[^"]*"/)) st = substr($0, RSTART + 10, RLENGTH - 11)
      if (match($0, /"change":"[^"]*"/)) ch = substr($0, RSTART + 10, RLENGTH - 11)
      # M2 指标消费全部 live 事件；变更归属只影响观测门计数。
      if (ev == "review.round" && match($0, /"round":[0-9]+/)) {
        r = substr($0, RSTART + 8, RLENGTH - 8) + 0
        if (!has_round || r > max_round) max_round = r
        has_round = 1
      }
      if (ev == "churn.finish") {
        cf = 0; ct = 0
        if (match($0, /"failed":[0-9]+/)) cf = substr($0, RSTART + 9, RLENGTH - 9) + 0
        if (match($0, /"total":[0-9]+/)) ct = substr($0, RSTART + 8, RLENGTH - 8) + 0
        if (ct > 0) { churn_total += ct; churn_failed += cf }
      }
      if (ev == "tdd.finish") {
        has_tdd = 1
        if (match($0, /"passed":[0-9]+/)) tpass += substr($0, RSTART + 9, RLENGTH - 9) + 0
        if (match($0, /"failed":[0-9]+/)) tfail += substr($0, RSTART + 9, RLENGTH - 9) + 0
      }
      if (ch == "" || length(ch) > 96 || ch !~ /^[a-z0-9][a-z0-9-]*$/) next
      n_attr++
      if (!(ch in seen)) { seen[ch] = 1; n_changes++ }
      if (match($0, /"ts":"[^"]*"/)) ts = substr($0, RSTART + 6, RLENGTH - 7)
      # 最早事件按绝对时间比较；字符串字典序在混合时区偏移下会错算窗口。
      if (ts != "") {
        e = epoch_seconds(ts)
        if (e > 0 && (first_epoch == 0 || e < first_epoch)) first_epoch = e
      }
      if (ev == "verify.finish" && st == "pass" && !(ch in vseen)) { vseen[ch] = 1; n_verified++ }
    }
    END {
      wd = 0
      if (first_epoch > 0) {
        b = epoch_seconds(now)
        if (b > first_epoch) wd = int((b - first_epoch) / 86400)
      }
      printf "live_events %d\nlive_changes %d\nverified_changes %d\nwindow_days %d\n", \
        n_attr + 0, n_changes + 0, n_verified + 0, wd
      if (has_round) printf "review_rounds %d\n", max_round
      else printf "review_rounds null\n"
      if (churn_total > 0) printf "churn_rate %.1f\n", churn_failed * 100 / churn_total
      else printf "churn_rate null\n"
      if (tpass + tfail > 0) printf "tdd_coverage %.1f\n", tpass * 100 / (tpass + tfail)
      else printf "tdd_coverage null\n"
      rs = ""
      if (n_changes < 5) rs = rs (rs == "" ? "" : ",") "live_changes<5"
      if (n_attr < 29) rs = rs (rs == "" ? "" : ",") "live_events<29"
      if (n_verified < 5) rs = rs (rs == "" ? "" : ",") "verified_changes<5"
      if (wd < 14) rs = rs (rs == "" ? "" : ",") "window_days<14"
      printf "reasons %s\n", rs
    }'
}

# replay_tier_zero —— live-only 时的分层零值（0 / null），供文本协议消费。
replay_tier_zero() {
  printf 'replay_tier_fast_changes 0\nreplay_tier_fast_ok 0\nreplay_tier_fast_token_in_total 0\nreplay_tier_fast_token_in_mean null\n'
  printf 'replay_tier_standard_changes 0\nreplay_tier_standard_ok 0\nreplay_tier_standard_token_in_total 0\nreplay_tier_standard_token_in_mean null\n'
  printf 'replay_tier_strict_changes 0\nreplay_tier_strict_ok 0\nreplay_tier_strict_token_in_total 0\nreplay_tier_strict_token_in_mean null\n'
  printf 'replay_tier_coverage 0.0000\nreplay_unclassified 0\n'
}

# report_replay <live-only|full> —— 只读回放基线；缺失或损坏按 available=false 处理。
# 分层口径：tier_source=default 或 tier 缺失/未知一律计入 unclassified，不进任何桶。
report_replay() {
  local mode="$1" f="$TELEMETRY_DIR/replay/replay.jsonl"
  if [ "$mode" = "live-only" ]; then
    printf 'replay_available 0\nreplay_reason live-only\nreplay_changes 0\nreplay_ok 0\nreplay_token_in_total 0\nreplay_token_in_mean 0\n'
    replay_tier_zero
    return 0
  fi
  if [ ! -f "$f" ]; then
    printf 'replay_available 0\nreplay_reason missing\nreplay_changes 0\nreplay_ok 0\nreplay_token_in_total 0\nreplay_token_in_mean 0\n'
    return 0
  fi
  awk '
    function tier_line(tier,   mean) {
      if (num[tier] > 0) mean = int(sum[tier] / num[tier] + 0.5) ""
      else mean = "null"
      printf "replay_tier_%s_changes %d\nreplay_tier_%s_ok %d\nreplay_tier_%s_token_in_total %d\nreplay_tier_%s_token_in_mean %s\n", \
        tier, cnt[tier] + 0, tier, okc[tier] + 0, tier, total[tier] + 0, tier, mean
    }
    {
      if ($0 !~ /"source":"replay"/) next
      n++
      is_ok = ($0 ~ /"status":"(ok|pass)"/) ? 1 : 0
      if (is_ok) ok_total++
      tok = 0; t = 0
      if (match($0, /"token_in_est":[0-9]+/)) { t = substr($0, RSTART + 15, RLENGTH - 15) + 0; tok = 1 }
      tin += t
      tier = ""; src = ""
      if (match($0, /"tier_source":"[^"]*"/)) src = substr($0, RSTART + 15, RLENGTH - 16)
      if (match($0, /"tier":"[^"]*"/)) tier = substr($0, RSTART + 8, RLENGTH - 9)
      if (src == "metadata" || src == "backfill-2.4.3") cov++
      if ((tier == "fast" || tier == "standard" || tier == "strict") && src != "" && src != "default") {
        cnt[tier]++
        if (tok) total[tier] += t
        if (is_ok) {
          okc[tier]++
          if (tok) { sum[tier] += t; num[tier]++ }
        }
      } else {
        unc++
      }
    }
    END {
      printf "replay_available 1\nreplay_changes %d\nreplay_ok %d\nreplay_token_in_total %d\n", n + 0, ok_total + 0, tin + 0
      if (n > 0) printf "replay_token_in_mean %d\n", int(tin / n + 0.5)
      else printf "replay_token_in_mean 0\n"
      tier_line("fast"); tier_line("standard"); tier_line("strict")
      if (n > 0) printf "replay_tier_coverage %.4f\n", int(cov * 10000 / n) / 10000
      else printf "replay_tier_coverage 0.0000\n"
      printf "replay_unclassified %d\n", unc + 0
    }' "$f"
}

cmd_report() {
  local format="md" since="" key="" val=""
  local r_events=0 r_install=0 r_gate=0 r_evidence=0 r_step=0
  local r_install_rate="null" r_gate_rate="null" r_evidence_rate="null"
  local r_p50="null" r_p90="null" since_json="null"
  local r_live=0 r_legacy=0 r_replay=0 live_only=0 mode="full"
  local r_review="null" r_churn="null" r_tdd="null"
  local g_live_changes=0 g_verified=0 g_live_events=0 g_window=0 g_reasons="" g_met="false"
  local rp_available="0" rp_reason="" rp_changes=0 rp_ok=0 rp_total=0 rp_mean=0
  local rp_cov="0.0000" rp_unc=0
  local rp_fast_c=0 rp_fast_ok=0 rp_fast_total=0 rp_fast_mean="null"
  local rp_standard_c=0 rp_standard_ok=0 rp_standard_total=0 rp_standard_mean="null"
  local rp_strict_c=0 rp_strict_ok=0 rp_strict_total=0 rp_strict_mean="null"
  while [ $# -gt 0 ]; do
    case "$1" in
      --format) need_val report --format "$#" || return 2; format="${2:-}"; shift 2 ;;
      --since)  need_val report --since "$#" || return 2; since="${2:-}"; shift 2 ;;
      --live-only) live_only=1; shift ;;
      -h|--help) usage; return 0 ;;
      *) printf 'report: unknown option: %s\n' "$1" >&2; return 2 ;;
    esac
  done
  case "$format" in
    md|json) ;;
    *) printf 'report: expected --format md|json\n' >&2; return 2 ;;
  esac
  if [ -n "$since" ]; then
    since_json="\"$(json_escape "$since")\""
  fi
  [ "$live_only" = 1 ] && mode="live-only"
  while read -r key val; do
    [ -n "$key" ] || continue
    case "$key" in
      events)                  r_events="$val" ;;
      install_finish)          r_install="$val" ;;
      gate_finish)             r_gate="$val" ;;
      evidence_finish_round1)  r_evidence="$val" ;;
      step_finish)             r_step="$val" ;;
      install_success_rate)    r_install_rate="$val" ;;
      gate_failure_rate)       r_gate_rate="$val" ;;
      evidence_first_pass_rate) r_evidence_rate="$val" ;;
      step_duration_p50_ms)    r_p50="$val" ;;
      step_duration_p90_ms)    r_p90="$val" ;;
    esac
  done <<EOF
$(report_live_lines "$since" | report_metrics)
EOF
  # 顶层 events 保持总数；live 指标只消费 live 子集，legacy 永不进分母。
  r_events="$(report_events "$since" | count_lines)"
  r_live="$(report_live_lines "$since" | count_lines)"
  r_legacy=$((r_events - r_live))
  while read -r key val; do
    [ -n "$key" ] || continue
    case "$key" in
      live_events)      g_live_events="$val" ;;
      live_changes)     g_live_changes="$val" ;;
      verified_changes) g_verified="$val" ;;
      window_days)      g_window="$val" ;;
      review_rounds)    r_review="$val" ;;
      churn_rate)       r_churn="$val" ;;
      tdd_coverage)     r_tdd="$val" ;;
      reasons)          g_reasons="$val" ;;
    esac
  done <<EOF
$(report_live_lines "$since" | report_surface "$(normalize_ts "$(now_ts)")")
EOF
  [ -z "$g_reasons" ] && g_met="true"
  while read -r key val; do
    [ -n "$key" ] || continue
    case "$key" in
      replay_available)       rp_available="$val" ;;
      replay_reason)          rp_reason="$val" ;;
      replay_changes)         rp_changes="$val" ;;
      replay_ok)              rp_ok="$val" ;;
      replay_token_in_total)  rp_total="$val" ;;
      replay_token_in_mean)   rp_mean="$val" ;;
      replay_tier_coverage)   rp_cov="$val" ;;
      replay_unclassified)    rp_unc="$val" ;;
      replay_tier_fast_changes)    rp_fast_c="$val" ;;
      replay_tier_fast_ok)         rp_fast_ok="$val" ;;
      replay_tier_fast_token_in_total) rp_fast_total="$val" ;;
      replay_tier_fast_token_in_mean)  rp_fast_mean="$val" ;;
      replay_tier_standard_changes)    rp_standard_c="$val" ;;
      replay_tier_standard_ok)         rp_standard_ok="$val" ;;
      replay_tier_standard_token_in_total) rp_standard_total="$val" ;;
      replay_tier_standard_token_in_mean)  rp_standard_mean="$val" ;;
      replay_tier_strict_changes)    rp_strict_c="$val" ;;
      replay_tier_strict_ok)         rp_strict_ok="$val" ;;
      replay_tier_strict_token_in_total) rp_strict_total="$val" ;;
      replay_tier_strict_token_in_mean)  rp_strict_mean="$val" ;;
    esac
  done <<EOF
$(report_replay "$mode")
EOF
  # 主分片里混入的 replay 行归 replay 源，既不进 live 也不进 legacy。
  local r_replay_main=0
  r_replay_main="$(report_events "$since" | grep -c -F '"source":"replay"' || true)"
  [ -n "$r_replay_main" ] || r_replay_main=0
  r_legacy=$((r_events - r_live - r_replay_main))
  if [ "$rp_available" = "1" ]; then
    r_replay=$((rp_changes + r_replay_main))
  else
    r_replay="$r_replay_main"
  fi
  # gate.result 按门禁号聚合（spec 要求），未出现的门禁不声明。
  local gate_json="{}" gate_stats="" gid="" gpart="" gsep=""
  gate_stats="$(report_live_lines "$since" | awk '
    /"event":"gate.result"/ {
      g = ""; st = ""
      if (match($0, /"gate":"[^"]*"/)) g = substr($0, RSTART + 8, RLENGTH - 9)
      if (g == "") next
      if (match($0, /"status":"[^"]*"/)) st = substr($0, RSTART + 10, RLENGTH - 11)
      if (st == "") st = "unknown"
      cnt[g " " st]++
    }
    END { for (k in cnt) print k, cnt[k] }')"
  if [ -n "$gate_stats" ]; then
    gate_json="{"
    for gid in 0 0.5 1 2 3 4 5 6 7 8; do
      gpart="$(printf '%s\n' "$gate_stats" | awk -v g="$gid" '$1 == g { printf "%s\"%s\":%d", (m++ ? "," : ""), $2, $3 }')"
      [ -n "$gpart" ] || continue
      gate_json="$gate_json$gsep\"$gid\":{$gpart}"
      gsep=","
    done
    gate_json="$gate_json}"
  fi
  local reasons_json="[]" replay_json="{\"available\":false}"
  if [ -n "$g_reasons" ]; then
    reasons_json="[\"$(printf '%s' "$g_reasons" | sed 's/,/","/g')\"]"
  fi
  local tiers_json="{\"fast\":{\"changes\":$rp_fast_c,\"ok\":$rp_fast_ok,\"token_in_total\":$rp_fast_total,\"token_in_mean\":$rp_fast_mean},\"standard\":{\"changes\":$rp_standard_c,\"ok\":$rp_standard_ok,\"token_in_total\":$rp_standard_total,\"token_in_mean\":$rp_standard_mean},\"strict\":{\"changes\":$rp_strict_c,\"ok\":$rp_strict_ok,\"token_in_total\":$rp_strict_total,\"token_in_mean\":$rp_strict_mean}}"
  if [ "$rp_available" = "1" ]; then
    replay_json="{\"changes\":$rp_changes,\"ok\":$rp_ok,\"token_in_total\":$rp_total,\"token_in_mean\":$rp_mean,\"tier_coverage\":$rp_cov,\"tiers\":$tiers_json,\"unclassified\":$rp_unc,\"available\":true}"
  elif [ "$rp_reason" = "live-only" ]; then
    replay_json="{\"available\":false,\"reason\":\"live-only\",\"tier_coverage\":$rp_cov,\"tiers\":$tiers_json,\"unclassified\":$rp_unc}"
  elif [ -n "$rp_reason" ]; then
    replay_json="{\"available\":false,\"reason\":\"$rp_reason\"}"
  fi
  if [ "$format" = "json" ]; then
    printf '{\n'
    printf '  "events": %s,\n' "$r_events"
    printf '  "since": %s,\n' "$since_json"
    printf '  "counts": {\n'
    printf '    "install_finish": %s,\n' "$r_install"
    printf '    "gate_finish": %s,\n' "$r_gate"
    printf '    "evidence_finish_round1": %s,\n' "$r_evidence"
    printf '    "step_finish": %s\n' "$r_step"
    printf '  },\n'
    printf '  "sources": {"live": %s, "legacy": %s, "replay": %s},\n' "$r_live" "$r_legacy" "$r_replay"
    printf '  "live_metrics": {\n'
    printf '    "install_success_rate": %s,\n' "$r_install_rate"
    printf '    "gate_failure_rate": %s,\n' "$r_gate_rate"
    printf '    "evidence_first_pass_rate": %s,\n' "$r_evidence_rate"
    printf '    "step_duration_p50_ms": %s,\n' "$r_p50"
    printf '    "step_duration_p90_ms": %s\n' "$r_p90"
    printf '  },\n'
    printf '  "m2_metrics": {\n'
    printf '    "review_rounds": %s,\n' "$r_review"
    printf '    "churn_rate": %s,\n' "$r_churn"
    printf '    "tdd_coverage": %s\n' "$r_tdd"
    printf '  },\n'
    printf '  "gate_results": %s,\n' "$gate_json"
    printf '  "replay_baseline": %s,\n' "$replay_json"
    printf '  "observation_gate": {\n'
    printf '    "met": %s,\n' "$g_met"
    printf '    "live_changes": %s,\n' "$g_live_changes"
    printf '    "verified_changes": %s,\n' "$g_verified"
    printf '    "live_events": %s,\n' "$g_live_events"
    printf '    "window_days": %s,\n' "$g_window"
    printf '    "thresholds": {"min_live_changes": 5, "min_live_events": 29, "min_window_days": 14},\n'
    printf '    "reasons": %s\n' "$reasons_json"
    printf '  }\n'
    printf '}\n'
  else
    # 未知率输出 null，不伪造 0.0%
    pct_fmt() { if [ "$1" = "null" ]; then printf 'null'; else printf '%s%%' "$1"; fi; }
    printf '# onePress telemetry report\n\n'
    printf '## Live\n\n'
    printf '| 指标 | 值 |\n|---|---|\n'
    printf '| 事件总数 | %s |\n' "$r_events"
    printf '| 安装成功数 / 总数 | %s / %s |\n' "$(pct_fmt "$r_install_rate")" "$r_install"
    printf '| 门禁失败率 | %s |\n' "$(pct_fmt "$r_gate_rate")"
    printf '| 证据首轮通过率 | %s |\n' "$(pct_fmt "$r_evidence_rate")"
    printf '| 步骤耗时 p50 | %s ms |\n' "$r_p50"
    printf '| 步骤耗时 p90 | %s ms |\n' "$r_p90"
    printf '| 冷审轮次 | %s |\n' "$r_review"
    printf '| churn | %s |\n' "$r_churn"
    printf '| TDD 覆盖率 | %s |\n\n' "$r_tdd"
    printf '## Legacy\n\n'
    printf -- '- legacy 事件数：%s（不参与 live 指标与观测门）\n\n' "$r_legacy"
    printf '## Replay\n\n'
    if [ "$rp_available" = "1" ]; then
      printf -- '- 基线变更：%s（成功 %s）\n' "$rp_changes" "$rp_ok"
      printf -- '- 基线 token_in：合计 %s，均值 %s\n' "$rp_total" "$rp_mean"
      printf -- '- 分层覆盖率：%s（未分类 %s）\n' "$rp_cov" "$rp_unc"
      printf -- '- fast：%s 条，成功 %s，token_in 均值 %s\n' "$rp_fast_c" "$rp_fast_ok" "$rp_fast_mean"
      printf -- '- standard：%s 条，成功 %s，token_in 均值 %s\n' "$rp_standard_c" "$rp_standard_ok" "$rp_standard_mean"
      printf -- '- strict：%s 条，成功 %s，token_in 均值 %s\n\n' "$rp_strict_c" "$rp_strict_ok" "$rp_strict_mean"
    else
      printf -- '- 不可用（%s）\n\n' "${rp_reason:-missing}"
    fi
    printf '## 观测门\n\n'
    printf -- '- met：%s\n' "$g_met"
    printf -- '- live_changes：%s（阈值 5）\n' "$g_live_changes"
    printf -- '- live_events：%s（阈值 29）\n' "$g_live_events"
    printf -- '- verified_changes：%s（阈值 5）\n' "$g_verified"
    printf -- '- window_days：%s（阈值 14）\n' "$g_window"
    printf -- '- reasons：%s\n' "${g_reasons:-none}"
  fi
  return 0
}

cmd_show() {
  local last=20 f=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --last) need_val show --last "$#" || return 2; last="${2:-}"; shift 2 ;;
      -h|--help) usage; return 0 ;;
      *) printf 'show: unknown option: %s\n' "$1" >&2; return 2 ;;
    esac
  done
  case "$last" in
    ''|*[!0-9]*) printf 'show: --last expects a positive integer\n' >&2; return 2 ;;
  esac
  [ "$last" -gt 0 ] || { printf 'show: --last expects a positive integer\n' >&2; return 2; }
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    cat "$f"
  done <<EOF | tail -n "$last"
$(shard_files)
EOF
  return 0
}

cmd_prune() {
  local keep="${DEFAULT_KEEP_MONTHS}m" months="" current_idx=0 cutoff=0 f="" name="" idx=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --keep) need_val prune --keep "$#" || return 2; keep="${2:-}"; shift 2 ;;
      -h|--help) usage; return 0 ;;
      *) printf 'prune: unknown option: %s\n' "$1" >&2; return 2 ;;
    esac
  done
  case "$keep" in
    *m) months="${keep%m}" ;;
    *) months="" ;;
  esac
  case "$months" in
    ''|*[!0-9]*) printf 'prune: --keep expects <n>m\n' >&2; return 2 ;;
  esac
  [ "$months" -gt 0 ] || { printf 'prune: --keep expects <n>m\n' >&2; return 2; }
  current_idx="$(month_index "$(ts_month "$(normalize_ts "$(now_ts)")")")" || return 0
  cutoff=$((current_idx - months + 1))
  compact_spool
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    name="${f##*/}"
    idx="$(month_index "${name:0:7}")" || continue
    if [ "$idx" -lt "$cutoff" ]; then rm -f "$f"; fi
  done <<EOF
$(shard_files)
EOF
  return 0
}

cmd_status() {
  local reason=""
  reason="$(disabled_reason)"
  if [ -n "$reason" ]; then
    printf 'telemetry: disabled (%s)\n' "$reason"
  else
    printf 'telemetry: enabled\n'
  fi
  return 0
}

# cmd_export --format otlp-json --out <file>
# 只读本地 JSONL（含 spool，按去重键合并），按 OTel GenAI 语义映射后落盘；零网络。
# 没有时长且没有 Token 的事件不是 GenAI 操作，不进入 spans（不伪造 0）。
cmd_export() {
  local format="otlp-json" out="" tmp=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --format) need_val export --format "$#" || return 2; format="${2:-}"; shift 2 ;;
      --out)    need_val export --out "$#" || return 2; out="${2:-}"; shift 2 ;;
      -h|--help) usage; return 0 ;;
      *) printf 'export: unknown option: %s\n' "$1" >&2; return 2 ;;
    esac
  done
  case "$format" in
    otlp-json) ;;
    *) printf 'export: expected --format otlp-json\n' >&2; return 2 ;;
  esac
  if [ -z "$out" ]; then
    printf 'export: missing --out <file>\n' >&2
    return 2
  fi
  mkdir -p "$(dirname "$out")" 2>/dev/null || {
    printf 'export: cannot create directory for %s\n' "$out" >&2
    return 1
  }
  tmp="$out.tmp.$$"
  {
    printf '{\n  "resourceSpans": [\n    {\n'
    printf '      "resource": {"attributes": [{"key": "gen_ai.workflow.name", "value": {"stringValue": "onepress"}}]},\n'
    printf '      "scopeSpans": [\n        {\n'
    printf '          "scope": {"name": "onepress.telemetry", "version": "%s"},\n' "$TELEMETRY_V"
    printf '          "spans": [\n'
    report_events "" | LC_ALL=C awk '
      # Howard Hinnant civil_from_days 逆向算法：无外部 date 依赖。
      function days_from_civil(y, m, d,   era, yoe, doy, doe) {
        if (m <= 2) y -= 1
        era = int((y >= 0 ? y : y - 399) / 400)
        yoe = y - era * 400
        doy = int((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5) + d - 1
        doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
        return era * 146097 + doe - 719468
      }
      function epoch_seconds(ts,   y, mo, d, h, mi, s, tz, off) {
        if (ts !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T/) return 0
        y = substr(ts, 1, 4) + 0; mo = substr(ts, 6, 2) + 0; d = substr(ts, 9, 2) + 0
        h = substr(ts, 12, 2) + 0; mi = substr(ts, 15, 2) + 0; s = substr(ts, 18, 2) + 0
        s = days_from_civil(y, mo, d) * 86400 + h * 3600 + mi * 60 + s
        tz = substr(ts, 20, 1)
        if (tz == "+" || tz == "-") {
          off = (substr(ts, 21, 2) + 0) * 3600 + (substr(ts, 24, 2) + 0) * 60
          if (tz == "+") s -= off; else s += off
        }
        return s
      }
      # 提取 JSON 字符串内容；保留原有转义，便于直接回写。
      function sval(line, key,   start, i, c, esc, out, klen) {
        klen = length(key)
        start = index(line, "\"" key "\":\"")
        if (start == 0) return ""
        i = start + klen + 4
        out = ""; esc = 0
        while (i <= length(line)) {
          c = substr(line, i, 1)
          if (esc) { out = out c; esc = 0; i++; continue }
          if (c == "\\") { out = out c; esc = 1; i++; continue }
          if (c == "\"") break
          out = out c
          i++
        }
        return out
      }
      function nval(line, key,   start, rest) {
        start = index(line, "\"" key "\":")
        if (start == 0) return ""
        rest = substr(line, start + length(key) + 3)
        if (match(rest, /^-?[0-9]+/)) return substr(rest, RSTART, RLENGTH)
        return ""
      }
      # 稳定但唯一的 spanId：双 32 位滚动哈希，避免同 trace 内 spanId 重复。
      function hex32(n,   s, i, d) {
        s = ""
        for (i = 0; i < 8; i++) {
          d = n % 16
          s = substr("0123456789abcdef", d + 1, 1) s
          n = int(n / 16)
        }
        return s
      }
      function span_id(s,   i, c, h1, h2, code) {
        h1 = 2166136261; h2 = 2166136261
        for (i = 1; i <= length(s); i++) {
          code = index("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_.:|", substr(s, i, 1))
          if (code == 0) code = 95
          h1 = ((h1 + code) * 16777619) % 4294967296
          h2 = ((h2 * 33) + code) % 4294967296
        }
        return hex32(h1) hex32(h2)
      }
      {
        ev = sval($0, "event"); st = sval($0, "status")
        sid = sval($0, "session_id"); iid = sval($0, "install_id")
        ts = sval($0, "ts")
        dur = nval($0, "duration_ms")
        tin = nval($0, "token_in_est"); tout = nval($0, "token_out_est")
        if (dur == "" && tin == "" && tout == "") next
        secs = epoch_seconds(ts)
        startns = (secs "") "000000000"
        if (dur == "") endns = startns
        else endns = ((secs * 1000 + dur) "") "000000"
        at = "{\"key\": \"gen_ai.operation.name\", \"value\": {\"stringValue\": \"" ev "\"}}"
        at = at ",{\"key\": \"gen_ai.workflow.name\", \"value\": {\"stringValue\": \"onepress\"}}"
        if (st != "") at = at ",{\"key\": \"onepress.status\", \"value\": {\"stringValue\": \"" st "\"}}"
        if (sid != "") at = at ",{\"key\": \"gen_ai.conversation.id\", \"value\": {\"stringValue\": \"" sid "\"}}"
        if (dur != "") {
          at = at ",{\"key\": \"gen_ai.client.operation.duration\", \"value\": {\"doubleValue\": " sprintf("%.3f", dur / 1000) "}}"
          at = at ",{\"key\": \"gen_ai.client.operation.duration_ms\", \"value\": {\"intValue\": \"" dur "\"}}"
        }
        if (tin != "") at = at ",{\"key\": \"gen_ai.usage.input_tokens\", \"value\": {\"intValue\": \"" tin "\"}}"
        if (tout != "") at = at ",{\"key\": \"gen_ai.usage.output_tokens\", \"value\": {\"intValue\": \"" tout "\"}}"
        trace = "00000000000000000000000000000000"; span = "0000000000000000"
        if (iid != "") {
          gsub(/-/, "", iid)
          if (length(iid) >= 32) trace = substr(iid, 1, 32)
        }
        span = span_id(ev "|" ts "|" startns)
        if (n++) printf ",\n"
        printf "            {\"traceId\": \"%s\", \"spanId\": \"%s\", \"name\": \"%s\", \"kind\": 1, \"startTimeUnixNano\": \"%s\", \"endTimeUnixNano\": \"%s\", \"attributes\": [%s]}", trace, span, ev, startns, endns, at
      }
      END { if (n > 0) printf "\n" }
    '
    printf '          ]\n        }\n      ]\n    }\n  ]\n}\n'
  } > "$tmp" 2>/dev/null || {
    rm -f "$tmp"
    printf 'export: write failed: %s\n' "$out" >&2
    return 1
  }
  mv -f "$tmp" "$out" 2>/dev/null || {
    rm -f "$tmp"
    printf 'export: cannot replace %s\n' "$out" >&2
    return 1
  }
  return 0
}

main() {
  local sub="${1:-}" arg=""
  for arg in "$@"; do
    if [ "$arg" = "--no-telemetry" ]; then TELEMETRY_FLAG=1; fi
  done
  case "$sub" in
    -h|--help|help) usage; return 0 ;;
    "") usage >&2; return 2 ;;
    *) dispatch "$@" ;;
  esac
}

main "$@"
exit $?
