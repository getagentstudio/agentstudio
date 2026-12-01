# J16 — resource-and-mainactor-proof

Oracle: `docs/specs/2026-11-28-agent-control-and-recovery/specification.html`,
R13–R14, `verification.html` O3/U7, and `program-design.html`'s scheduling and
publication boundaries. Separate source/lint, idle, snapshot and burst
verdicts. A clean idle sample alone cannot establish the others.

## Match the 20-pane idle runs

Use the declared baseline and candidate binary/CLI receipts on the same Mac
and configuration. Launch each via J1 under its own grant. J1's standard
launcher and lock write under the worktree and its default home debug root.
If a run is restricted to other roots, obtain an authorized compatible
launch and ownership route before creating state.

If a prior journey populated the granted debug root, set
`VERIFY_J1_DATA_LEAF` to a new short lowercase alphanumeric name under
that root for this idle run. Keep the same value for J1 health, the sampler,
and quit. The launcher creates the data, zmx and IPC state in that child
directory while keeping the matched app and CLI bundle in the parent debug root.

Starting from matching empty disposable workspaces, use J1's command route
with fresh correlations to establish exactly 20 active terminal panes. Match
the baseline's topology for the candidate. For one pane per tab, use J1's
`newTab` route in one window. Record topology, runtime readiness for every pane,
and absence of other stimuli or concurrent test/build load during the window.
Keep configuration, visibility, trace tags, collector mode, zmx behavior
and workload equal between baseline and candidate. Set the start point before
the run so the existing periodic capture cannot land in only one window.
Keep a record of any capture, trace stall, system sleep or workload overlap
that invalidates the idle condition.

```bash
VERIFY_RESOURCE_RUN_AUTHORIZED=1 \
  /bin/bash .agents/skills/verify-agentstudio/scripts/resource-and-mainactor-proof.sh \
  idle "$RUN" "$DECLARED_BUILD_COMMIT"
```

The driver reads Darwin `proc_pid_rusage` before and after a monotonic
60-second wait, verifies matching PID start and counters, and records the same
20 terminal IDs at both edges. Use the returned `o3-idle/receipt.json` plus J1's
provenance, pane readiness and workload record. Report app process CPU as
percentage of one core, and package-idle and interrupt wakeups separately.
Do not add the two wakeup counters or round a positive count down to zero.
Compare on the matched run for roughly zero CPU delta and zero added
package-idle wakeups/sec. The adopted design gives no numeric CPU tolerance.
Report raw values and surface any ambiguous nonzero result for adjudication.
Child process counters and host-wide wakeups are outside this measurement.

## Snapshot and quit window

Retain marker-scoped `ScrollbackPerformanceRecording` start/end/quit-deadline
facts for a ready 20-pane launch and the actual path's per-pane detector
attribution. Use the normal J1 quit for `captureForQuit`. Collect the owning
pass completion and PID retirement. Compute p95 for the 20 detector samples,
requiring <2 ms off-main per pane and no detector work on MainActor, and
verify completion within the existing quit budget. The current pass recorder
reports aggregate duration and disposition totals. It cannot by itself
establish per-pane detector p95 or MainActor attribution. Keep those cells
UNKNOWN until the candidate trace supplies the corresponding measurements.

## Real CLI and grant burst

Inspect `scripts/verify-sidebar-performance-workload.sh --help` and
the `--baseline`, `--candidate`, `--channel` and `--lane` selectors in
`scripts/perf-report.sh` before choosing the pinned marker-scoped route.
Check that it includes the exact O3 workload. The existing sidebar driver's
product fixture/workload does not on its own constitute a 50-call, active-grant
run. From J14/J15, establish a real active 5-minute grant in a disposable
candidate app, then drive 50 completed correlated discovery calls during the
grant and retain their receipts. Keep one marked idle/pre-grant period, the
active window and a post-revoke or expiry/disconnect period. Observe lease
closure and the next fresh approval request before comparing retained memory.

Join the run marker and completed workload to
`AgentStudioInteractionPerformanceProbe`,
`AgentStudioProcessMemorySampler` and the `perf:report` windows.
Use publication samples for <1 ms, MainActor stalls for zero >16 ms,
and matched post-closure physical-footprint trends for zero retained
growth. A generic CPU sample does not resolve a missing publication span.
Use the normal run's explicit paths and grants for trace/collector access and
cleanup. A missing exact workload/marker join, instrumentation signal or live
approval route leaves its corresponding metric UNKNOWN.

For the static portion, inspect the changed paths for polling, global PID
scans, off-main I/O and snapshot work, and atom publication-only behavior.
Retain the actual architecture-lint receipt separately. Document software,
host, run and fixture provenance for both targets and keep raw measurements
through J1's owned retirement.
