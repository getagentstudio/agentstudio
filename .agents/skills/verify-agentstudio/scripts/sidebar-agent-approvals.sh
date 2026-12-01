#!/bin/bash
# Capture native O1 approval states through the existing PID-bound drivers.
set -euo pipefail
# shellcheck source=/dev/null
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/debug-lifecycle.sh"

approval_capture_help() {
  cat <<'HELP'
sidebar-agent-approvals.sh --help | --self-test
sidebar-agent-approvals.sh inventory RUN_DIR NEW_LABEL
sidebar-agent-approvals.sh capture RUN_DIR NEW_LABEL NATIVE_WINDOW_ID
sidebar-agent-approvals.sh render RUN_DIR WINDOW_UUID NEW_LABEL [SESSION_PANE_UUID]

Use on a separately granted, unlocked J1-owned debug app. Inventory once, then
capture the numeric native window containing the popover opened from
agentApprovalsToolbarControl (popover identifier: agent-approvals.popover).
Use render for the settled app content frame. The driver does not click,
approve, revoke, or infer what the original PNG shows.
HELP
}

approval_capture_valid_label() { [[ "$1" =~ ^[a-z][a-z0-9-]{0,63}$ ]]; }
approval_capture_valid_native_window() { [[ "$1" =~ ^[1-9][0-9]*$ ]]; }

approval_capture_native() {
  local operation="$1" run_directory="$2" label="$3" window_id="${4:-}" evidence_path
  approval_capture_valid_label "$label" || { verify_fail "Invalid evidence label"; return 2; }
  if [ "$operation" = capture ]; then
    approval_capture_valid_native_window "$window_id" ||
      { verify_fail "Need the native window ID from inventory"; return 2; }
  fi
  verify_owned_live "$run_directory" || return
  evidence_path="$VERIFY_RUN_DIR/sidebar-approval-$label"
  case "$operation" in
    inventory)
      verify_logged approval-inventory /bin/bash "$VERIFY_SCRIPT_DIR/pane-chrome.sh" inventory \
        "$VERIFY_PID" "$VERIFY_EXECUTABLE" "$VERIFY_PROCESS_START" "$evidence_path.json"
      ;;
    capture)
      verify_logged approval-capture /bin/bash "$VERIFY_SCRIPT_DIR/pane-chrome.sh" capture \
        "$VERIFY_PID" "$window_id" "$VERIFY_EXECUTABLE" "$VERIFY_PROCESS_START" "$evidence_path.png"
      ;;
  esac
}

approval_capture_self_test() {
  approval_capture_valid_label approval-popover
  if approval_capture_valid_label ../outside; then return 1; fi
  approval_capture_valid_native_window 123
  if approval_capture_valid_native_window 0; then return 1; fi
  if approval_capture_valid_native_window 1x; then return 1; fi
  printf '5 passed, 0 failed; capture input guards\n'
}

case "${1:---help}" in
  --help) approval_capture_help ;;
  --self-test) approval_capture_self_test ;;
  inventory)
    [ "$#" -eq 3 ] || { approval_capture_help >&2; exit 2; }
    verify_require_root
    approval_capture_native "$@"
    ;;
  capture)
    [ "$#" -eq 4 ] || { approval_capture_help >&2; exit 2; }
    verify_require_root
    approval_capture_native "$@"
    ;;
  render)
    shift
    /bin/bash "$VERIFY_SCRIPT_DIR/window-frame.sh" render "$@"
    ;;
  *) approval_capture_help >&2; exit 2 ;;
esac
