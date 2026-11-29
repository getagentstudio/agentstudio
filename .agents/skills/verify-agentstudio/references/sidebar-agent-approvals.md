# J15 — sidebar-agent-approvals

Oracle: `docs/specs/2026-11-28-agent-control-and-recovery/specification.html`,
R5–R8, R14–R15 and C4–C5, and `verification.html`, O1/O2 and U9–U10. Use J14's
real pending requests, J3's recovery fixtures and J5/J8's existing pane
surfaces. This journey is draft until WS4 and a separately granted native
drive are available.

## Observe the native surfaces

Require J1 health, a declared unlocked native route and the sole operator's
readiness. Check `visual-quality.md` and record actual content widths. After an
owner fact settles a state, render its sidebar or card content once with
`sidebar-agent-approvals.sh render`. For transient popovers, inventory the owned
PID and capture the numeric native window visibly containing the popover:

```bash
/bin/bash .agents/skills/verify-agentstudio/scripts/sidebar-agent-approvals.sh inventory "$RUN" pending-windows
/bin/bash .agents/skills/verify-agentstudio/scripts/sidebar-agent-approvals.sh capture "$RUN" pending-popover "$NATIVE_WINDOW_ID"
```

Open the original PNG. Check the correlated pending request, accessible target
and screenshot together. A layout frame behind the popover cannot establish
its contents. Use the existing native route to click controls and observe the
result. The script only collects evidence.

| State or action | Decide from the original pixels and independent effect |
| --- | --- |
| Pane-less pending | Attention row in the relevant workspace/app section, requester and action summary, `Needs you`; clicking opens the real Approval card. |
| Approval card | Correct requester, destinations and scope, clear live-daemon-stop disclosure for incompatible restore, `Approve once`, `Allow for 5 minutes` and `Deny`. Check the workspace/whole-app selection where used. |
| Approve once and Deny | One requested effect for Approve once, no grant chip. No effect for Deny, and the pending row clears when the correlated request ends. |
| Active 5-minute grant | Session label, scope, countdown and Revoke. Reconcile the chosen scope with J14's fresh-process results. |
| Revoke and expiry | Use separate cases and prove both terminal outcomes. Each removes the chip and the next guarded call again requires approval. A clock suite can establish exact duration independently. Use the owner's expiry fact for the live capture, without polling or inferring from elapsed time. Original frames must show the countdown never switches to counting up. |
| Batch completion | Open the actual completion Notice and compare its per-step outcomes and target details against J14's receipt and effects. |
| CLI start and recover | Inspect both the sidebar Panes row and ⌘R card. CLI agent identity appears before hooks, then reconciles with a verified hook. Distinguish incompatible, restoring, failed and healthy with correlated owner facts. Retain an explicit gap if a transitional frame's timing makes it unavailable. |

Preserve request correlation, owner facts, process and window identity, widths,
inventory, PNG originals and observed effects. Unavailable visual interaction,
fixture, permission, or pin is UNKNOWN for that state. Retire only the owned J1
app after all journey evidence has been retained.
