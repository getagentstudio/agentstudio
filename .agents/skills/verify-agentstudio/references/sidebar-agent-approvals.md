# J15 — sidebar-agent-approvals

Oracle: the owner's PR #682 toolbar revision and `docs/specs/2026-11-28-agent-control-and-recovery/specification.html`,
R5–R8, R14–R15 and C4–C5, and `verification.html`, O1/O2 and U9–U10. Use J14's
real pending requests, J3's recovery fixtures and J5/J8's existing pane
surfaces. This journey is draft until WS4 and a separately granted native
drive are available.

## Observe the native surfaces

Require J1 health, a declared unlocked native route and the sole operator's
readiness. Check `visual-quality.md` and record actual content widths. Render
settled sidebar and ⌘R states with `sidebar-agent-approvals.sh render`. Open the
bell in the window toolbar with accessibility identifier
`agentApprovalsToolbarControl`, between the sidebar divider and Watch Folder.
For the popover, inventory the owned PID and capture the numeric native window
visibly containing `agent-approvals.popover`:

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
| Idle and pane-less pending | Idle bell opens `agent-approvals.empty` with “No notifications yet.” Pending requests add the numeric badge to the bell. Compare sidebar frames and check that `Repos \| Panes` and `Filter...` stay in place. |
| Needs you | Inspect `agent-approvals.needs-you`, `agent-approvals.requester`, `agent-approvals.action-summary.0` and `agent-approvals.action-destination.0`. Switch requests via `agent-approvals.request.1`, `.2`, etc. Verify the claimed requester and PID, full escaped terminal input, full launch argv and cwd, named destinations with UUID suffixes, and the live-daemon-stop warning where applicable. Scroll long text and check that `agent-approvals.deny` stays available. |
| Approve once and Deny | Use `agent-approvals.approve-once` and `agent-approvals.deny`. Approve once applies one requested effect without issuing a grant. Deny applies zero effects and clears the correlated request. |
| Active 5-minute grant | Choose `agent-approvals.workspace` or `agent-approvals.all-workspaces` when offered and press `agent-approvals.allow-for-window`. Check `agent-approvals.active-access`, requester, scope, `agent-approvals.countdown.<grant-UUID>` and the Revoke button. Reconcile scope with J14's fresh-process results. |
| Revoke and expiry | Prove both terminal outcomes in separate cases using `agent-approvals.revoke.<grant-UUID>` and the owner's expiry fact. Each removes the grant row and the next guarded call asks again. Check that the countdown disappears on expiry. |
| Recent and dismissal | Inspect `agent-approvals.recent` in the same popover. Compare ordered, readable batch outcomes against J14's receipt and effects, and check for absence of raw UUID text. Press `agent-approvals.dismiss-all-notices` and confirm Recent disappears. With no pending requests or grants, the empty state appears in the same popover. |
| CLI start and recover | Inspect both the sidebar Panes row and ⌘R card. CLI agent identity appears before hooks, then reconciles with a verified hook. Distinguish incompatible, restoring, failed and healthy with correlated owner facts. Retain an explicit gap if a transitional frame's timing makes it unavailable. |

Preserve request correlation, owner facts, process and window identity, widths,
inventory, PNG originals and observed effects. Unavailable visual interaction,
fixture, permission, or pin is UNKNOWN for that state. Retire only the owned J1
app after all journey evidence has been retained.
