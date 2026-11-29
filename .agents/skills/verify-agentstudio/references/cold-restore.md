# J3 — lose one owned terminal session, then observe cold replay

Require a Lead-declared prepared restore build and explicit permission for this
one-session fault. The driver takes the full build commit as an input, requires
the matching J1 launch receipt, and checks `VERIFY_RESTORE_RUN_AUTHORIZED=1`.
The selector does not grant permission; do not substitute or build a target.

The oracle is [R9](../../../../docs/specs/2026-11-28-agent-control-and-recovery/specification.html#R9),
the Lead's Batch 1 notice-order ruling, and [session restore specification
revision 13](../../../../docs/specs/2026-09-28-session-restore/2026-09-28-session-restore-specification.md)
(SR3, SR5, SR6a and SR7–SR10). After selecting the working directory, the
declared build's `ZmxBackend.coldRestoreScript` replays the saved bytes, prints
`--- restored after restart ---`, prints the composed restore notice, and
hands off to the login shell. The saved VT stream can reset the terminal and
erase earlier output, so the notice follows the replay and marker. Confirm
the script and `folderFallbackLines` in the declared build.

Agent auto-resume requires the separately declared fixtures in the O2 matrix.

Find that build's stored session-id codec (the current owner is
`Core/State/MainActor/Persistence/WorkspaceCoreRepository+PaneGraphCodecs.swift`)
and snapshot writer/reader. Confirm the `pane_content_terminal.zmx_session_id`
mapping and `<data root>/scrollback/<lowercase pane id>.vt` path before using the
driver. A missing SR7–SR10 implementation is a specific build prerequisite gap,
not permission to borrow another pin. This saved-scrollback journey uses a fresh
pane with no agent binding: R3's SR11–SR14 auto-resume cases require their own
declared fixtures; they do not replace the J3 nonce/replay proof.

## Prepare saved output and identify one owned session

1. Receive the build path/commit/configuration, then launch through J1 in a new
   run directory. Check isolated identity, background launch and CLI health.
2. Create a disposable new terminal after J1's baseline pane readback. Keep its
   pane id; do not reuse earlier persisted debug terminal processes.
3. Through `terminal.send`, print two distinct short nonce lines, e.g.
   `VERIFY_RESTORE_<run-tag>_A` then `VERIFY_RESTORE_<run-tag>_B`, followed by a
   correlated OSC title acknowledgment. Use a fresh UUIDv7 and the typed
   `titleChanged` wait/readback from J2. Capture the actual two lines and title
   by the owned PID. Fit them and the expected marker/notice/prompt in the viewport.
   An accepted send receipt is not saved output. Use no private content.
4. Normal quit is the adopted snapshot trigger. Do not sleep five minutes or
   add a debug-only capture hook. Before quit, record the **stored**, opaque zmx
   session id for the new pane, never a derivation from its pane id:

```bash
/bin/bash .agents/skills/verify-agentstudio/scripts/cold-restore.sh select "$DECLARED_BUILD_COMMIT" "$RUN" "$PANE_ID"
```

The read-only SQL is
`SELECT zmx_session_id FROM pane_content_terminal WHERE upper(pane_id)=upper('<validated UUID>');`
against the launch state's debug `core.sqlite`, owned by
`WorkspaceCoreRepository` through `AppDataPaths.coreSQLiteURL`. The driver rejects
a pane in J1's baseline, an ambiguous result or a non-UUID new session. This
records the selection; it lists/kills nothing.

## Quit, then pin the zmx namespace

Quit and confirm retirement through J1. If retirement is unobservable, leave the
session intact. The kill driver requires a nonempty snapshot at
`~/.agentstudio-db/<code>/scrollback/<lowercase-pane-id>.vt`. That metadata check
does not prove its contents; only replay of the exact nonce after restart does.
Do not read/copy arbitrary snapshot contents without a grant.

**Every zmx call must set `ZMX_DIR` from this owned launch's state file.** A debug
executable run without it uses the default root containing the owner's production
sessions (Lead-confirmed hazard, 2026-10-17). The path of the executable is not
isolation. The underlying route is:

```bash
ZMX_DIR="$AGENTSTUDIO_OBSERVABILITY_ZMX_DIR" "$DEBUG_DATA_ROOT/bin/zmx" list
ZMX_DIR="$AGENTSTUDIO_OBSERVABILITY_ZMX_DIR" "$DEBUG_DATA_ROOT/bin/zmx" kill "$EXACT_LISTED_SESSION"
```

Use the guarded steps, not an unowned/stale handoff:

```bash
/bin/bash .agents/skills/verify-agentstudio/scripts/cold-restore.sh list "$DECLARED_BUILD_COMMIT" "$RUN"
/bin/bash .agents/skills/verify-agentstudio/scripts/cold-restore.sh kill "$DECLARED_BUILD_COMMIT" "$RUN"
```

The driver checks the ownership receipt against current
`tmp/debug-observability/latest-observability.env`, proves that app retired,
requires the state-derived namespace to equal `~/.agentstudio-db/<code>/z`, rejects
symlink escapes and invokes only that data root's `bin/zmx`. A fresh successful
listing must contain the exact selected session; parsing accepts `name=`,
`session_name=` or short names, like `ZmxBackend.extractSessionName`. No glob,
prefix, default-root call, kill-all, signal or deletion. Listing can prune stale
sockets, so it belongs after app retirement, never a periodic probe or during
session startup. Failed/incomplete listing is unknown, not session absence.

`kill` records its one attempt and never retries it. Preserve its command/status
and the subsequent successful **same-root** list showing the exact session absent.
A kill receipt alone is not the absence observation. If reconciliation is needed,
leave the evidence and return to the Lead; do not repeat the fault automatically.

## Relaunch the same build and judge the visible result

Use a new J1 run directory, the same restore build and the same watch folder.
Do not create a replacement pane. Check `pane.list` returns the original pane id;
retain its stored session id. Capture the newly owned app PID and AX tree, then
inspect that terminal's order:

1. Exact saved nonce lines in their original order.
2. Visible `--- restored after restart ---` marker.
3. `Restored after restart` notice with the folder-fallback reason when applicable.
4. Fresh login shell in the selected folder.

Send a new distinct input through the same pane, await/read its correlated title
and capture new visible output. That establishes usable fresh-shell behavior.
SR5 requires a visible reason if the shell cannot start; no silent empty pane or
retry loop. `no saved output` is legitimate in the separate unusable-snapshot
case, but does not pass this saved-scrollback case. A warm reattach, row count or
successful IPC acknowledgment proves none of the restart order.

Report saved output, app retirement, exact-session absence, same pane identity,
replay/marker/notice order and fresh input separately. If text is offscreen,
request a scoped scroll/output-read route; `zmx history` is not granted.
J1 retires only the relaunched app. Do not
retire the pane or delete its snapshot to clean up persistence evidence.

## O2 recovery matrix on a declared agent-control build

Adopt `docs/specs/2026-11-28-agent-control-and-recovery/specification.html`,
R9–R12 and C3, and `verification.html`, O2 and U6–U8. Keep three individually
identified terminal fixtures in one disposable J1 workspace:

| Fixture | Required prior evidence | Deciding result after launch/restart |
| --- | --- | --- |
| Live zmx 0.8.1 | Exact stored pane/session mapping and independently verified legacy daemon version and PID/start in the isolated namespace | Incompatible state is readable before restart. Approval discloses live-daemon stop before the action. Original daemon retires, nonce replays, then a fresh shell or the approved fixture tool accepts input. |
| Stale socket | Exact stored pane/session mapping, saved nonce and independently observed absent daemon. For an ordinary cold run use the J3 single-session fault above. Record a stale socket as a distinct fixture when the harness can establish it. | Same pane automatically cold-restores with the saved nonce lines, restart marker, restore notice and working input in that order. |
| Live zmx v1.0.0 | Stored pane/session mapping and surviving v1 daemon instance | Existing J13 warm reattach retains the daemon PID/start and previous output while showing no cold marker; input still works. |

Use J14 for the approved CLI restore, with explicit panes and the live-stop
confirmation required by C3. Preserve the discovery and per-pane receipts
including `scrollbackReplayed` and `resumedTool`; compare them to the native
terminal, not just to the request. For the tool case use a disposable fixture
whose executable identity and inert arguments match one allowed tool. Record its
first and post-restore invocations independently with a distinct nonce, plus the
terminal replay and live input. A fixture marker from the pre-restart process
cannot establish a new invocation.

For failed-capture preservation, seed a verified nonempty snapshot on the
selected disposable pane. With a separate digest-read grant use the existing
`select` command, then:

```bash
VERIFY_RESTORE_RUN_AUTHORIZED=1 VERIFY_RESTORE_SNAPSHOT_READ_AUTHORIZED=1 \
  /bin/bash .agents/skills/verify-agentstudio/scripts/cold-restore.sh \
  snapshot-fingerprint "$DECLARED_BUILD_COMMIT" "$RUN" before
```

Drive the separately granted capture fault once. Retain the correlated capture
result for that pane proving empty/failure and record whether the attempt
occurred in pre-stop or quit. Run the same fingerprint command with `after`
before a relaunch or later successful capture can rewrite the result. The driver
compares both digests. Also observe the exact saved nonce replay after recovery.
Equal digests without observed failure do not decide R10.

The legacy 0.8.1 daemon fixture, exact stale socket, independently observable
live failed-capture injection and allowlisted tool setup are draft prerequisites.
The existing `kill` command applies only to the original retired-app J3 flow and
does not create the legacy live daemon or inject a capture failure. Use only a
separately supplied owned fixture and confirm its version/session/root before
driving. Keep any missing fixture's observation UNKNOWN.
