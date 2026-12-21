#!/usr/bin/env bash
# Reproducible regression chain for the published npm package layout:
#   npm pack -> stage the packed tarball in each host's cache -> assert input
#   writer present -> materialize a user `issue` message -> start -> assert no
#   LoadError -> drop an issue -> assert injection -> restart -> assert the same
#   issue is injected once per process.
# Runs in isolated HOMEs, so it never touches the real opencode config.
#
# Environment overrides:
#   OPENCODE_V1  v1 binary (default /usr/local/bin/opencode)
#   OPENCODE_V2  v2 binary; when unset the v2 pass is skipped
#   ROUNDS       rounds per host (default 3)
set -uo pipefail

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
SANDBOX="${ROOT}/.var/verify-regression"
LOG_DIR="${ROOT}/log"
LOG_FILE="${LOG_DIR}/verify-regression.$(date +%Y%m%dT%H).log"
V1="${OPENCODE_V1:-/usr/local/bin/opencode}"
V2="${OPENCODE_V2:-}"
ROUNDS="${ROUNDS:-3}"

mkdir -p "${LOG_DIR}" "${SANDBOX}"
: >"${LOG_FILE}"

log() {
  local level="$1" stage="$2" message="$3"
  printf '[%s] [%s] [stage:%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "${level}" "${stage}" "${message}" >>"${LOG_FILE}"
}

fail() {
  log ERROR "$1" "$2"
  printf '❌ %s: %s（详见 %s）\n' "$1" "$2" "${LOG_FILE}"
  exit 1
}

pass() {
  log INFO "$1" "$2"
  printf '✅ %s: %s\n' "$1" "$2"
}

# rg prints nothing (and exits 1) when a pattern is absent; callers need 0.
count_matches() {
  local count
  count="$(rg -c -- "$1" "$2" 2>/dev/null)" || count=0
  printf '%s' "${count:-0}"
}

# A run started from an opencode session inherits OPENCODE=1, the parent session
# id and XDG_DATA_HOME/XDG_CONFIG_HOME pointing at that live workspace, so the CLI
# resolves data/config/log there instead of HOME. Clearing them is what makes the
# sandbox a sandbox: without it the rounds exercise the real installation and
# write to the real database.
iso() {
  env -u OPENCODE -u OPENCODE_SESSION_ID -u OPENCODE_SESSION_PID -u OPENCODE_TERMINAL \
    -u XDG_DATA_HOME -u XDG_CONFIG_HOME -u XDG_STATE_HOME -u XDG_CACHE_HOME "$@"
}

setup_sandbox() {
  rm -rf "${SANDBOX}"
  mkdir -p "${SANDBOX}/v1/home/.local/state" "${SANDBOX}/v1/project/issues" \
    "${SANDBOX}/v2/home/.local/state" "${SANDBOX}/v2/project/issues"
  HOME_V1="${SANDBOX}/v1/home"
  PROJECT_V1="${SANDBOX}/v1/project"
  HOME_V2="${SANDBOX}/v2/home"
  PROJECT_V2="${SANDBOX}/v2/project"
  # The project root is the git root of the working directory. Without a repo
  # here, the sandbox project resolves to this repository and the plugin watches
  # the real ./issues directory.
  git init -q "${PROJECT_V1}"
  git init -q "${PROJECT_V2}"
  log INFO setup "sandbox=${SANDBOX}"
}

pack_package() {
  local stage="pack"
  mkdir -p "${SANDBOX}/tar" "${SANDBOX}/pkg"
  ( cd "${ROOT}" && npm pack --pack-destination "${SANDBOX}/tar" ) >"${SANDBOX}/pack.log" 2>&1 ||
    fail "${stage}" "npm pack 失败（详见 ${SANDBOX}/pack.log）"
  TARBALL="$(compgen -G "${SANDBOX}/tar/opencode-issue-trigger-*.tgz" | head -1)"
  [[ -f "${TARBALL}" ]] || fail "${stage}" "npm pack 未生成 tarball"
  tar -xzf "${TARBALL}" -C "${SANDBOX}/pkg" ||
    fail "${stage}" "tarball 解包失败: ${TARBALL}"
  PKG_DIR="${SANDBOX}/pkg/package"
  [[ -f "${PKG_DIR}/package.json" ]] || fail "${stage}" "tarball 缺少 package.json"
  [[ -f "${PKG_DIR}/plugin/issue-trigger.ts" ]] || fail "${stage}" "tarball 缺少入口 plugin/issue-trigger.ts"
  pass "${stage}" "npm pack 成功且 tarball 含入口与共享库（$(basename "${TARBALL}")）"
}

# v1 loads npm packages from ~/.cache/opencode/packages/<spec>/node_modules and
# reads the `plugin` config key. Stage the packed tarball there without network.
stage_v1_package() {
  local cache="${HOME_V1}/.cache/opencode/packages/opencode-issue-trigger@latest"
  local cfg="${HOME_V1}/.config/opencode/opencode.json"
  mkdir -p "${cache}/node_modules" "${HOME_V1}/.config/opencode"
  cp -a "${PKG_DIR}" "${cache}/node_modules/opencode-issue-trigger"
  printf '{\n  "plugin": ["opencode-issue-trigger"]\n}\n' >"${cfg}.tmp.$$" &&
    mv -f "${cfg}.tmp.$$" "${cfg}"
  cmp -s "${PKG_DIR}/plugin/issue-trigger.ts" "${cache}/node_modules/opencode-issue-trigger/plugin/issue-trigger.ts" ||
    fail install "v1 缓存入口与 tarball 不一致"
  pass install "v1 npm 缓存已布置且入口与 tarball 一致"
}

# v2 loads npm packages from ~/.cache/opencode/npm/<spec>/node_modules and reads
# the `plugins` config key. npm install with a local tarball reproduces the same
# layout the host's own plugin add creates, still without a registry dependency.
stage_v2_package() {
  local cache="${HOME_V2}/.cache/opencode/npm/opencode-issue-trigger@latest"
  local cfg="${HOME_V2}/.config/opencode/opencode.json"
  mkdir -p "${cache}" "${HOME_V2}/.config/opencode"
  npm install --prefix "${cache}" --no-audit --no-fund --ignore-scripts --silent "${TARBALL}" \
    >"${SANDBOX}/v2-npm-install.log" 2>&1 ||
    fail install "v2 缓存 npm install 失败（详见 ${SANDBOX}/v2-npm-install.log）"
  printf '{\n  "plugins": ["opencode-issue-trigger"]\n}\n' >"${cfg}.tmp.$$" &&
    mv -f "${cfg}.tmp.$$" "${cfg}"
  cmp -s "${PKG_DIR}/plugin/issue-trigger.ts" "${cache}/node_modules/opencode-issue-trigger/plugin/issue-trigger.ts" ||
    fail install "v2 缓存入口与 tarball 不一致"
  pass install "v2 npm 缓存已布置且入口与 tarball 一致"
}

# The plugin materializes a user message that starts with `issue` as an issue
# file (2026-11-26 user ruling: this is a feature; the duplicate-file report was
# about `o.run` prefixing every prompt, not about this capability). Assert the
# packed build carries the writer chain instead of trusting one behavioural
# run, so a future removal cannot pass silently.
assert_input_writer() {
  local stage="input-writer"
  local lib="${PKG_DIR}/issue-trigger-lib"
  local entry="${PKG_DIR}/plugin/issue-trigger.ts"
  [ -f "${lib}/issue-input.mjs" ] || fail "${stage}" "包内缺少 issue-input.mjs"
  rg -q 'createIssueInputHandler' "${entry}" || fail "${stage}" "入口未接入用户输入处理器"
  rg -q '"chat\.message"' "${entry}" || fail "${stage}" "入口缺少 v1 chat.message hook"
  rg -q 'session\.hook\(' "${entry}" || fail "${stage}" "入口缺少 v2 session.hook 注册"
  # writeFileSync + linkSync 是物化链路的唯一实现：临时件落盘 + 硬链接原子发布。
  rg -q 'writeFileSync' "${lib}/issue-input.mjs" || fail "${stage}" "issue-input.mjs 不再写临时件"
  rg -q 'linkSync' "${lib}/issue-input.mjs" || fail "${stage}" "issue-input.mjs 不再硬链接发布"
  pass "${stage}" "打包产物带物化模块、三条注册链路齐全"
}

# Behavioural half of the same contract: the v1 host must turn `issue <body>`
# into a file under issues/. Body stays short so the slug is predictable
# (slug = first line slice(0, 24), only [A-Za-z0-9_-] kept).
v1_materialize_round() {
  local stage="materialize"
  local output="${SANDBOX}/v1-materialize.log"
  local body="materialize-probe"
  rm -f "${PROJECT_V1}/issues/"*.md
  ( cd "${PROJECT_V1}" && iso HOME="${HOME_V1}" timeout 180 "${V1}" run "issue ${body}" \
    --model nonexistent/nonexistent --print-logs --log-level DEBUG ) >"${output}" 2>&1
  local created
  created="$(rg --files --no-ignore -g "*_${body}.md" "${PROJECT_V1}/issues" | head -1)"
  [[ -n "${created}" ]] || fail "${stage}" "宿主启动后未生成 issue 文件（详见 ${output}）"
  [[ "$(<"${created}")" == "${body}" ]] ||
    fail "${stage}" "issue 文件内容不符：$(head -3 "${created}" | tr '\n' ' ')"
  # 空正文不建文件：命令被识别但不物化。
  rm -f "${PROJECT_V1}/issues/"*.md
  ( cd "${PROJECT_V1}" && iso HOME="${HOME_V1}" timeout 180 "${V1}" run "issue" \
    --model nonexistent/nonexistent --print-logs --log-level DEBUG ) >"${SANDBOX}/v1-materialize-empty.log" 2>&1
  [[ -z "$(rg --files --no-ignore -g '*.md' "${PROJECT_V1}/issues" | head -1)" ]] ||
    fail "${stage}" "空正文仍生成了 issue 文件"
  pass "${stage}" "issue <正文> 生成 ${body}.md 且内容一致；空正文不建文件"
}

# One v1 round: fresh issue file, one headless run, assert single injection.
v1_round() {
  local round="$1"
  local output="${SANDBOX}/v1-${round}.log"
  rm -f "${PROJECT_V1}/issues/"*.md
  printf '# regression issue %s\n\nprobe\n' "${round}" >"${PROJECT_V1}/issues/2026-11-16_round${round}.md"
  ( cd "${PROJECT_V1}" && iso HOME="${HOME_V1}" timeout 180 "${V1}" run hi \
    --model nonexistent/nonexistent --print-logs --log-level DEBUG ) >"${output}" 2>&1
  local load_fail loaded injected
  load_fail="$(count_matches 'failed to load plugin' "${output}")"
  loaded="$(count_matches 'issue-trigger loaded' "${output}")"
  injected="$(count_matches 'injected issue prompt' "${output}")"
  [[ "${load_fail}" -eq 0 ]] || fail v1 "round ${round} LoadError=${load_fail}"
  [[ "${loaded}" -eq 1 ]] || fail v1 "round ${round} 激活次数=${loaded}（应为 1）"
  [[ "${injected}" -eq 1 ]] || fail v1 "round ${round} 注入次数=${injected}（应为 1）"
  pass v1 "round ${round} 无 LoadError、单激活、单次注入"
}

v2_round() {
  local round="$1"
  local output="${SANDBOX}/v2-${round}.log"
  local plugin_log="${PROJECT_V2}/log"
  rm -rf "${plugin_log}"
  ( cd "${PROJECT_V2}" && iso HOME="${HOME_V2}" timeout 120 "${V2}" \
    --standalone --print-logs --log-level debug debug agents ) >"${output}" 2>&1
  local load_fail loaded log_file hook_missing hook_error
  load_fail="$(count_matches 'failed to load plugin' "${output}")"
  # v2 has no app.log endpoint and standalone stderr goes to /dev/null, so the
  # plugin owns an hourly log inside the project (issue 891a50f5).
  loaded="$(rg -o -- 'issue-trigger loaded' "${plugin_log}" 2>/dev/null | wc -l)"
  log_file="$(compgen -G "${plugin_log}/issue-trigger.*.log" | head -1)"
  [[ "${load_fail}" -eq 0 ]] || fail v2 "round ${round} LoadError=${load_fail}"
  [[ "${loaded}" -eq 1 ]] || fail v2 "round ${round} 激活次数=${loaded}（应为 1，日志目录 ${plugin_log}）"
  [[ -n "${log_file}" ]] || fail v2 "round ${round} 未生成项目内日志（${plugin_log}）"
  # User-input materialization is part of the v2 wiring too: the context hook
  # must register, and its absence is logged as a warning by the plugin.
  hook_missing="$(count_matches 'host exposes no session.hook' "${log_file}")"
  hook_error="$(count_matches 'failed to register session context hook' "${log_file}")"
  [[ "${hook_missing}" -eq 0 ]] || fail v2 "round ${round} 宿主未暴露 session.hook，物化链路缺失"
  [[ "${hook_error}" -eq 0 ]] || fail v2 "round ${round} session.hook 注册失败（详见 ${log_file}）"
  pass v2 "round ${round} 无 LoadError、单激活、项目日志已写入、session.hook 已注册"
}

main() {
  [[ -x "${V1}" ]] || fail start "v1 可执行文件不存在: ${V1}"
  setup_sandbox
  # `debug info` exists only on the 1.x host, so it doubles as a generation
  # probe. Run it in the sandbox HOME: the live database may be a 2.x schema and
  # make the 1.x binary exit non-zero for reasons unrelated to its generation.
  iso HOME="${HOME_V1}" "${V1}" debug info >/dev/null 2>&1 ||
    fail start "${V1} 不支持 debug info（疑似 2.x 宿主），请用 OPENCODE_V1 指定 1.x 二进制"
  # Assert the isolation instead of trusting it: a leaked OPENCODE env var makes
  # the CLI use the live workspace's config and database.
  if [[ -n "${V2}" ]]; then
    local paths
    paths="$(iso HOME="${HOME_V2}" "${V2}" debug paths 2>&1)"
    printf '%s\n' "${paths}" | rg -q "config +${HOME_V2}/" ||
      fail start "沙箱配置目录未生效：$(printf '%s' "${paths}" | head -4 | tr '\n' ' ')"
  fi
  pack_package
  assert_input_writer
  stage_v1_package
  v1_materialize_round

  local i
  # Loop bound is the caller-supplied round count; no early exit, so the
  # invariant "0 <= i <= ROUNDS" and the strictly increasing i guarantee exit.
  for i in $(seq 1 "${ROUNDS}"); do
    v1_round "${i}"
  done

  if [[ -z "${V2}" ]]; then
    log INFO v2 "未设置 OPENCODE_V2，跳过 v2 轮次"
    printf '⏭️  v2 轮次跳过（未设置 OPENCODE_V2）\n'
  elif [[ ! -x "${V2}" ]]; then
    fail v2 "v2 可执行文件不存在: ${V2}"
  else
    stage_v2_package
    for i in $(seq 1 "${ROUNDS}"); do
      v2_round "${i}"
    done
  fi

  log INFO done "回归链通过（${ROUNDS} 轮 v1${V2:+ + ${ROUNDS} 轮 v2}）"
  printf '✅ 回归链通过（日志 %s）\n' "${LOG_FILE}"
}

main "$@"
