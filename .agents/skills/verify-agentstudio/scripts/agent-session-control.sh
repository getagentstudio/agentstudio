#!/bin/bash
# Collect one pane-less CLI invocation against a J1-owned debug socket (O1).
set -euo pipefail
# shellcheck source=/dev/null
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/debug-lifecycle.sh"

session_control_help() {
  cat <<'HELP'
agent-session-control.sh --help | --self-test
agent-session-control.sh invoke RUN_DIR NEW_LABEL FIXTURE_SESSION_UUIDV7 METHOD [ARG ...]

Use two fresh fixture Codex session IDs on the same host. Reuse each ID only for
that fixture session. Use the declared build's CLI syntax and disposable inputs.
The helper calls the matched CLI on the J1-owned socket without a pre-supplied
token. Human approval and independent pane/terminal readback are separate steps.
Live invocation requires VERIFY_AGENT_SESSION_RUN_AUTHORIZED=1 and a run grant.
A receipt stores the CLI exit and sanitized structured stdout. Exit 0 does not
establish approval, isolation, or execution. See agent-session-control.md.
HELP
}

session_control_valid_label() { [[ "$1" =~ ^[a-z][a-z0-9-]{0,63}$ ]]; }
session_control_supported_method() {
  case "$1" in
    workspace.list|tab.list|pane.list|pane.snapshot|pane.start|pane.restore|terminal.status|terminal.snapshot|terminal.wait|terminal.send|actions.run|actions.status|window.render|command.execute) return 0 ;;
    *) return 1 ;;
  esac
}

session_control_sanitize() {
  jq -ces '
    def credential_field:
      if type == "string" then test("token|secret|credential|bearer"; "i") else false end;
    if length == 1 and (.[0] | type) == "object" then
      .[0] as $response |
      {redactedFieldCount: ([$response | paths | select(.[-1] | credential_field)] | length),
       receipt: ($response | walk(if type == "object" then
         with_entries(select(.key | credential_field | not))
       else . end))}
    else error("expected a single JSON object") end' 2>/dev/null
}

session_control_pane_less_cli() (
  unset CLAUDE_CODE_SESSION_ID CURSOR_CONVERSATION_ID AGY_CONVERSATION_ID CODEX_THREAD_ID
  unset ZMX_DIR ZMX_SESSION ZMX_SESSION_PREFIX
  verify_scrub_agent_environment
  local fixture_session="$1" cli_path="$2" socket_path="$3"
  shift 3
  CODEX_THREAD_ID="$fixture_session" "$cli_path" --socket "$socket_path" "$@"
)

session_control_invoke() {
  local run_directory="$1" label="$2" fixture_session="$3" method="$4"
  local socket_directory socket_path cli_path receipt_directory
  local -a invocation_status
  shift 4
  [ "${VERIFY_AGENT_SESSION_RUN_AUTHORIZED:-0}" = 1 ] ||
    { verify_fail "A separate Stage 2 or Stage 3 CLI run grant is required"; return 1; }
  session_control_valid_label "$label" && verify_validate_correlation "$fixture_session" &&
    session_control_supported_method "$method" ||
    { verify_fail "Invalid label, fixture session UUIDv7, or journey method"; return 2; }
  verify_owned_live "$run_directory" || return
  socket_directory="$VERIFY_DATA_ROOT/ipc-socket"
  socket_path="$socket_directory/agentstudio.sock"
  cli_path="${VERIFY_EXECUTABLE%/MacOS/AgentStudio}/Helpers/agentstudio"
  [ -d "$socket_directory" ] && [ "$(cd "$socket_directory" && pwd -P)" = "$socket_directory" ] &&
    [ -S "$socket_path" ] && [ ! -L "$socket_path" ] && [ -x "$cli_path" ] && [ ! -L "$cli_path" ] ||
    { verify_fail "Owned default debug socket or matching CLI unavailable"; return 1; }
  receipt_directory="$VERIFY_RUN_DIR/agent-session-$label"
  (umask 077; mkdir "$receipt_directory") ||
    { verify_fail "Use a fresh label for each invocation"; return 1; }
  jq -n --arg method "$method" --arg session "$fixture_session" --arg commit "$VERIFY_SOURCE_COMMIT" \
    --arg marker "$VERIFY_MARKER" \
    '{method:$method,fixtureSession:$session,sourceCommit:$commit,marker:$marker}' > "$receipt_directory/request.json"
  date -u +%Y-%m-%dT%H:%M:%SZ > "$receipt_directory/started"
  # Capture each status before another command overwrites PIPESTATUS. Raw
  # stderr and non-JSON stdout can carry credentials and never reach a file.
  if session_control_pane_less_cli "$fixture_session" "$cli_path" "$socket_path" "$method" "$@" 2>/dev/null |
      session_control_sanitize > "$receipt_directory/response.json"; then
    invocation_status=("${PIPESTATUS[@]}")
  else
    invocation_status=("${PIPESTATUS[@]}")
  fi
  date -u +%Y-%m-%dT%H:%M:%SZ > "$receipt_directory/ended"
  printf '%s\n' "${invocation_status[0]}" > "$receipt_directory/cli.rc"
  printf '%s\n' "${invocation_status[1]}" > "$receipt_directory/structured-output.rc"
  verify_owned_live "$run_directory" || return
  printf 'CLI receipt retained at %s\n' "$receipt_directory"
  [ "${invocation_status[0]}" -eq 0 ] || return "${invocation_status[0]}"
  [ "${invocation_status[1]}" -eq 0 ] || verify_fail "No usable structured stdout"
}

session_control_self_test() {
  local actual
  actual="$(printf '%s\n' '{"correlationId":"fixture","outcomes":[{"applied":true,"sessionToken":"a"}],"Credential":"b"}' |
    session_control_sanitize)"
  [ "$actual" = '{"redactedFieldCount":2,"receipt":{"correlationId":"fixture","outcomes":[{"applied":true}]}}' ]
  if printf '%s\n' 'raw diagnostic' | session_control_sanitize; then return 1; fi
  if printf '%s\n' '{}' '{}' | session_control_sanitize; then return 1; fi
  session_control_valid_label workspace-discovery
  if session_control_valid_label ../outside; then return 1; fi
  verify_validate_correlation 00000000-0000-7000-8000-000000000001
  if verify_validate_correlation 00000000-0000-4000-8000-000000000001; then return 1; fi
  session_control_supported_method pane.restore
  session_control_supported_method tab.list
  if session_control_supported_method auth.login; then return 1; fi
  AGENTSTUDIO_PANE_TOKEN=fixture AGENTSTUDIO_IPC_DEBUG_TOKEN_ESCROW=fixture CLAUDE_CODE_SESSION_ID=fixture \
    session_control_pane_less_cli sample-session session_control_fixture_cli owned-socket pane.list
  printf '11 passed, 0 failed; receipt filtering, caller isolation and input guards\n'
}

session_control_fixture_cli() {
  [ "$#" -eq 3 ] && [ "$1" = --socket ] && [ "$2" = owned-socket ] && [ "$3" = pane.list ] &&
    [ "${CODEX_THREAD_ID:-}" = sample-session ] && [ -z "${AGENTSTUDIO_PANE_TOKEN:-}" ] &&
    [ -z "${AGENTSTUDIO_IPC_DEBUG_TOKEN_ESCROW:-}" ] && [ -z "${CLAUDE_CODE_SESSION_ID:-}" ]
}

case "${1:---help}" in
  --help) session_control_help ;;
  --self-test) session_control_self_test ;;
  invoke)
    [ "$#" -ge 5 ] || { session_control_help >&2; exit 2; }
    verify_require_root
    shift
    session_control_invoke "$@"
    ;;
  *) session_control_help >&2; exit 2 ;;
esac
