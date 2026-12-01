# J14 — agent-session-control

Oracle: `docs/specs/2026-11-28-agent-control-and-recovery/specification.html`,
R1–R8, R12, C1–C4, and `verification.html`, O1/U1–U5/U8. Follow J15 for the
human decision and completion Notice. Pair the CLI exit and receipt with a
readback of the addressed pane or workspace. This journey is draft until
driven on a declared build.

## Set up two caller sessions

Launch and confirm health through J1 on the declared build. Establish two
disposable workspaces with individually returned IDs and spare terminal panes.
Keep readbacks of the starting topology. Allocate two fresh UUIDv7 fixture
session IDs A and B on the same host. Use dedicated fixture identities and
verify the pinned client resolves `CODEX_THREAD_ID` and keeps its private
session cache in a granted location. The driver scrubs inherited pane, session
and debug-escrow credentials and supplies a fixture `CODEX_THREAD_ID`. It uses
the launched app's exact socket and the CLI in its bundle. Using a J1
debug-authorized readback to establish pane-less caller access would bypass the
claim under test.

```bash
VERIFY_AGENT_SESSION_RUN_AUTHORIZED=1 \
  /bin/bash .agents/skills/verify-agentstudio/scripts/agent-session-control.sh \
  invoke "$RUN" a-discovery "$FIXTURE_SESSION_A" workspace.list
```

Use the pinned CLI descriptor and actual returned handles for parameterized
methods. Use fresh UUIDv7 correlations for new operations. Reuse a correlation
only for the deliberate idempotency or status case. Record tested command and
arguments separately with disposable values, leaving out tokens, credentials,
and escrow. A receipt stores the two process statuses, the sanitized structured
stdout and the count of sensitive field names removed. Require no such fields
on discovery, and use a disposable terminal nonce to check the discovery
payload contains no terminal text. If the CLI offers no structured failure
output, capture the safe refusal reason from the UI or product's typed evidence
before making a verdict. Keep the caller readbacks distinct from J1's
independent observer readbacks.

## Drive and compare

1. From A, run `workspace.list`, `pane.list`, and one direct pane discovery
   read. Check correct disposable handles, zero pending approval, and no
   persistent or visual mutation. From a pane-less caller, and separately from
   an owned pane-bound fixture, exercise cross-pane `terminal.send`, status,
   snapshot and wait. Retain the preapproval state and typed decision.
   Pane-bound stimuli use the real pane-origin route and stay separate from
   this pane-less driver.
2. Start A's targeted `pane.start` in workspace 1 as a tracked, separate CLI
   process. Observe the owner pending fact and confirm that call has not
   returned before the decision. Have the granted human operator allow a
   workspace grant. Verify the returned pane ID and actual placement, CWD,
   launch identity and usable terminal. Confirm an invalid CWD leaves no pane.
   Exercise approved `pane.restore` with J3; inspect exact per-pane results.
3. From a new CLI process with A's same fixture identity, check the next
   workspace 1 guarded call succeeds with no fresh pending request. A call in
   workspace 2 and B's call in workspace 1 must each request approval and leave
   the original target unchanged while pending. Use a distinct correlation for
   each real call. Repeat sibling isolation for two honest fixture session IDs
   sharing the same pane credential through the actual pane-origin route.
   Separately check an anonymous caller has no implicit cache entry and only
   an explicitly presented grant credential allows reuse. Keep credentials out
   of the receipts. Reject a refused action even during an active whole-app
   grant. For the close negative, target only the owned caller pane and retain
   its before/after state. Cover Revoke and natural expiry through J15.
4. Submit one correlated four-step batch. Once its pending fact is visible
   and before approval, change the durable target of step 2 using the granted
   app action. Retain the before/after target readbacks. Step 3 depends on 2,
   and step 4 is independent. Require step 1 `applied`, 2 `skippedStale`,
   3 `dependencySkipped`, 4 `applied`. Confirm zero mutation from 2 and 3,
   the actual effects of 1 and 4, and the same ordered outcomes in the original
   CLI result and native completion Notice. For a status read/replay with the
   same correlation, verify zero duplicate effects.

Use the product's bounded approval wait to finish owned CLI children. Decline
or finish all pending requests and revoke any fixture grant through J15 when
it is in scope. Record unresolved children or unavailable owner decisions.
Leave app retirement to J1.

Batch 1 read-only discovery can stand on its own. Guarded native approvals and
completion Notices need WS4 or a separately declared real approval route.
Label an owner-approved standalone local two-session fixture as such. Router
wrapper coverage needs a separately declared isolated Router route. Remote and
different-UID checks use their own test or explicit live grant.
