#!/bin/bash
# O3 idle interval. The other O3 windows use the product's trace harnesses.
set -euo pipefail
# shellcheck source=/dev/null
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/debug-lifecycle.sh"

resource_proof_help() {
  cat <<'HELP'
resource-and-mainactor-proof.sh --help | --self-test
resource-and-mainactor-proof.sh idle RUN_DIR DECLARED_BUILD_COMMIT

Requires VERIFY_RESOURCE_RUN_AUTHORIZED=1, a separate baseline or candidate
run grant, a J1-owned debug app and 20 ready, disposable terminal panes.
Samples Darwin process counters at the edges of one 60-second idle window.
Checks the same 20 active terminal IDs and J1 incarnation on both edges.
Use the same topology, workload and host across paired baseline/candidate runs.
No timed grant, fixture creation, snapshot trigger, app launch or quit occurs
in this driver. See resource-and-mainactor-proof.md for those observations.
HELP
}

resource_proof_pane_ids() {
  jq -ces '
    if length == 1 and (.[0].panes | type) == "array" then
      .[0].panes | map(select(.residency == "active")) |
      if all(.[]; .contentKind == "terminal") then map(.id | ascii_downcase) | sort
      else error("active pane set includes a nonterminal pane") end |
      if length == 20 and (unique | length) == 20 and
        all(.[]; test("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"))
      then . else error("need 20 distinct active terminal panes") end
    else error("need one pane.list detail object") end'
}

resource_proof_compile() {
  /usr/bin/xcrun --sdk macosx clang -std=c17 -D_DARWIN_C_SOURCE -O2 -Wall -Wextra -Werror \
    "$VERIFY_SCRIPT_DIR/proc-rusage-idle.c" -o "$1"
}

resource_proof_idle() {
  local run_directory="$1" declared_commit="$2" proof_directory sampler
  [ "${VERIFY_RESOURCE_RUN_AUTHORIZED:-0}" = 1 ] ||
    { verify_fail "Missing resource proof run grant"; return 1; }
  verify_owned_live "$run_directory" || return
  [[ "$declared_commit" =~ ^[a-fA-F0-9]{40}$ ]] && [ "$declared_commit" = "$VERIFY_SOURCE_COMMIT" ] ||
    { verify_fail "Declared commit does not match the owned launch"; return 1; }
  proof_directory="$VERIFY_RUN_DIR/o3-idle"
  (umask 077; mkdir "$proof_directory") ||
    { verify_fail "An idle evidence directory already exists for this launch"; return 1; }
  sampler="$proof_directory/proc-rusage-idle"
  verify_logged o3-compile resource_proof_compile "$sampler" || return
  verify_logged o3-before verify_debug_cli pane.list || return
  resource_proof_pane_ids < "$VERIFY_LAST_LOG.stdout" > "$proof_directory/panes-before.json" || return
  verify_owned_live "$run_directory" || return
  verify_logged o3-rusage "$sampler" "$VERIFY_PID" || return
  cp "$VERIFY_LAST_LOG.stdout" "$proof_directory/counters.json" || return
  verify_owned_live "$run_directory" || return
  verify_logged o3-after verify_debug_cli pane.list || return
  resource_proof_pane_ids < "$VERIFY_LAST_LOG.stdout" > "$proof_directory/panes-after.json" || return
  cmp -s "$proof_directory/panes-before.json" "$proof_directory/panes-after.json" ||
    { verify_fail "Active terminal set changed across the interval"; return 1; }
  verify_owned_live "$run_directory" || return
  jq -n --arg commit "$declared_commit" --arg marker "$VERIFY_MARKER" \
    --slurpfile panes "$proof_directory/panes-after.json" --slurpfile sample "$proof_directory/counters.json" \
    '{sourceCommit:$commit,marker:$marker,terminalPaneIds:$panes[0],sample:$sample[0]}' > "$proof_directory/receipt.json"
  printf 'O3 idle receipt at %s/receipt.json\n' "$proof_directory"
}

resource_proof_self_test() (
  local sampler positive
  sampler="$(mktemp -t agentstudio-o3-sampler)"
  trap 'rm -f -- "$sampler"' EXIT
  resource_proof_compile "$sampler"
  "$sampler" --self-test
  positive="$(jq -nc '{panes:[range(10;30) | {id:("a0000000-0000-7000-8000-0000000000" + tostring),
    contentKind:"terminal",residency:"active"}]}')"
  [ "$(printf '%s\n' "$positive" | resource_proof_pane_ids | jq length)" = 20 ]
  if jq -c '.panes[0].id = .panes[1].id' <<< "$positive" | resource_proof_pane_ids 2>/dev/null; then return 1; fi
  if jq -c '.panes[0].residency = "pendingUndo"' <<< "$positive" | resource_proof_pane_ids 2>/dev/null; then return 1; fi
  printf '3 passed, 0 failed; pane population evidence guards\n'
)

case "${1:---help}" in
  --help) resource_proof_help ;;
  --self-test) resource_proof_self_test ;;
  idle)
    [ "$#" -eq 3 ] || { resource_proof_help >&2; exit 2; }
    verify_require_root
    shift
    resource_proof_idle "$@"
    ;;
  *) resource_proof_help >&2; exit 2 ;;
esac
