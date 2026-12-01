# Governing Workstream Plan — Agent Control, Restore & Sidebar Status

> **Workflow:** `sunstack-workflow-v2` (`role-lead`, `practices-manage-agents`, `role-implementer`, `role-checker`).
> **Planned-at base:** `main` @ `d77e97bb320e1788b475f72aaf1ee042a0b61f14`
> **Target branch & host:** `feat/agent-control-and-recovery` on `sunclaw` (`/Users/shravansunder/code/projects/agentstudio.feat-agent-control-and-recovery`)
> **Delivery target:** `pr-ready-unmerged`, `one-pr` (single PR unless owner requests a split), zero forks or patches to `vendor/ghostty` or `vendor/zmx`.

---

## 1. Governing Sources (Authoritative)

Every role resolves expected outcomes, types, boundaries, and proof requirements directly from these originals — never from summaries or existing buggy behavior:

1. **Requirements:** `docs/specs/2026-11-28-agent-control-and-recovery/requirements.html` (`U1`–`U10`, settled owner decisions `D1`–`D9`, explicit non-goals)
2. **Specification:** `docs/specs/2026-11-28-agent-control-and-recovery/specification.html` (Entities `E1`–`E8`, Obligations `R1`–`R16`, Contracts `C1`–`C5`, Proof Obligations `V1`–`V16`)
3. **Program Design:** `docs/specs/2026-11-28-agent-control-and-recovery/program-design.html` (Swift 6 wire/domain shapes, target ownership, `AuthorizationDecision` split, bounded 2-hop `PaneResumeDetector`, single-shot off-main `Clock` grant expiry wake, publication-only `AgentApprovalPresentationAtom`, `PaneStatusReconciliationProjector` → `PaneContextPresentationAtom`, failure model, requirement traceability)
4. **Verification Design:** `docs/specs/2026-11-28-agent-control-and-recovery/verification.html` (Shared observations `O1`, `O2`, `O3`, coverage rows for `U1`–`U10` & `D1`, `Needed Lasting Journeys Summary`)
5. **Performance & MainActor Review Notes:** `tmp/2026-11-28-agent-control-and-recovery/reviewer-notes-performance-mainactor.md` (mandatory audit checklist for Verifier and Reviewer)
6. **Repo Operating Rules:** `AGENTS.md`, `.codex/skills/agentstudio-mainactor-atom-boundaries/SKILL.md`, `.codex/skills/agentstudio-writing-tests/SKILL.md`, `.agents/skills/verify-agentstudio/SKILL.md`
7. **Design Review Basis:** Round-2 four-document design review (`84c24347-2b37-4c62-b03a-abef02da1548`, verdict `ready`, `F1`–`F9` closed, `demistify-cli` + `@sunstack/cli@0.11.0` + `@sunstack/cli@0.20.1` all `0 errors, 0 warnings`; same-lineage Gemini coverage noted).

---

## 2. Non-Negotiable Constraints

- **Upstream-only vendors (`D1` / `R16`):** Zero commits, patches, or local edits inside `vendor/ghostty` or `vendor/zmx`.
- **Zero continuous polling & zero MainActor heavy work (`D2` / `R13`):**
  - Zero new periodic `Task.sleep` / `Timer` / `DispatchSourceTimer` polling loops.
  - Zero `proc_listallpids` / `ps` global process scans.
  - Zero syscalls, SQLite I/O, IPC auth/ledger mutation, or `zmx` subprocess spawns on `@MainActor`.
  - Zero 1-second MainActor atom countdown timers — use SwiftUI `Text(grant.expiresAt, style: .timer)` paired with `GrantLedger`'s single-shot off-main `Clock` expiry wake (cancelled on `Revoke`/shutdown; zero idle wakeups).
  - `AgentApprovalPresentationAtom` (approved in `D9`) is strictly publication-only (`apply(_ snapshot:)` with equal-write suppression).
  - `PaneActivityStatusAtom` remains `lastOutputLine`-only and untouched.
- **UUIDv7:** Use `UUIDv7.generate()` / owning type's `generateUUIDv7()` for all new application/test identifiers.
- **Swift 6 Testing only:** `@Suite`, `@Test`, `#expect` (no XCTest). Follow `GEMINI.md` / `AGENTS.md` test lane isolation (`@MainActor` + `@Suite(..., .serialized)` for process-global suites).
- **Clean git staging:** Never stage pre-existing untracked `.codex/hooks.json` or `.codex/hooks/` present in the `sunclaw` worktree.
- **Environment on `sunclaw`:** Always run `mise` via `eval "$(/opt/homebrew/bin/mise env -s bash)"` (without `~/.local/share/mise/shims` on `PATH`) so the stale `node@24` `corepack` shim does not interfere with `bridge-web-install`.

---

## 3. Workstream Sequence & Dependency Graph

```text
[Phase V0: Verifier]  verify-agentstudio upkeep (4 lasting journeys) + baseline d77e97bb3 O3 idle capture
        ||  (parallel with WS1 & WS2)
[WS1: Implementer]    Session Auth, 3-Tier Classification, AppIPCOwnPaneAssertion Split & GrantLedger
        |  requires WS1 -> WS2
[WS2: Implementer]    CLI pane.start, pane.restore, Batch Target-Drift & Dependency-Skip + Adapters
        || (WS3 independent of WS1/WS2 core; joins at Batch Boundary 1)
[WS3: Implementer]    Non-Destructive Scrollback, Live 0.8.1 Restore, 2-Hop Built-in Resume & SQLite Store
        |
=== BATCH BOUNDARY 1 (Verifier delivery-observation: O2 + CLI O1 + focused test check) ===
        |  requires WS1, WS2, WS3 -> WS4
[WS4: Implementer]    AgentApprovalPresentationAtom, HumanApprovalPort, Sidebar Popover/Chip, Pane Status
        |
=== BATCH BOUNDARY 2 (Full mise run test + Verifier delivery-observation: O1 + O2 + O3 + UI frames) ===
        |
[Lead Acceptance]     Five-condition acceptance + UI acceptance (accepting-work.md + ui-acceptance.md)
        |
[Independent Review]  Fresh-context Checker (review duty, review-investigation access, zero authoring history)
```

### WS1 — Session Identity, 3-Tier Action Classification & Timed Grant Ledger
- **Obligations:** `R1`, `R2`, `R3`, `R5`, `R6`, `R7`, `R13` (grant/timer portion)
- **Key Design Anchors:** `specification.html#E1`, `#E3`, `#E4`, `#E5`, `#R1`–`#R7`, `#C1`, `#C4`; `program-design.html#bindings`, `#interfaces`, `#call-paths` (Path A), `#sidebar-ui`, `#trace` (`R1`–`R7`)
- **Settled Session-Identity & Credential Handoff Contract (Lead resolution of Batch 1 design stops):**
  - `IPCSessionKey` is strictly `.approvedSession(grantId: UUID)` (NO `paneBound(paneId:)` grant key) and is reserved strictly for issued timed grants (`IPCTimedSessionGrant`). Pending prompts (`IPCApprovalPromptModel`) are addressed by `requestId: UUID` and carry caller context separately (`requesterClaim: IPCSessionClaim?`, `originPaneId: UUID?`) with NO grant key until `.allowForWindow` mints one. `AGENTSTUDIO_PANE_TOKEN` attests optional `originPaneId` on `IPCPrincipalKind` for `directOwnPane` own-pane ops and Approval card display only — it NEVER keys or confers a 5-minute timed grant.
  - When the owner clicks `Allow for 5 minutes`, Agent Studio mints a high-entropy opaque `sessionGrantToken` (stored server-side as SHA-256 verifier mapped to `grantId`) and returns it in the approval response JSON.
  - Follow-up CLI invocations present that token via explicit `AGENTSTUDIO_SESSION_TOKEN` / `--token-stdin` (no tokens in argv) OR, when a non-empty caller session ID is present (`CODEX_THREAD_ID`, `CLAUDE_CODE_SESSION_ID`, `CURSOR_CONVERSATION_ID`, `AGY_CONVERSATION_ID`, `AGENTSTUDIO_AGENT_SESSION_ID`, or `--session-id`), via an automatic owner-only `0600` CLI runtime cache file keyed by `sha256(socketPath + "\0" + provider + "\0" + sessionId)` under a `0700` user temp/runtime directory. Anonymous shells with no session ID NEVER write or read a shared wildcard cache file (they use explicit `AGENTSTUDIO_SESSION_TOKEN` / `--token-stdin` only).
  - **Trust boundary:** OS enforcement is same-UID (`AgentStudioIPCPeerCredentialGate`); per-session separation is cooperative isolation between concurrent honest local sessions under the same UID (explicitly documented in `C1` and `program-design.html#sidebar-ui`).
- **Write Surfaces:**
  - `Sources/AgentStudioAppIPC/` (`AgentStudioIPCAuthentication.swift`, `AgentStudioIPCRegistryAuthorization.swift`, `AppIPCOwnPaneScope.swift`, `AppIPCPaneAgentAuthorization.swift`, `AgentStudioIPCPermissionBroker.swift`, `AgentStudioAppIPCServer.swift`, `AppIPCBuiltIn*Registrations.swift`, new `ActionApprovalBroker` / `GrantLedger` / `IPCSessionClaim` types)
  - `Sources/AgentStudioIPCClientCore/` (`AgentStudioIPCClientArguments.swift`, `AgentStudioIPCClientConfiguration.swift`, `AgentStudioIPCClientCore.swift`, `0600` per-claim session token cache + `AGENTSTUDIO_SESSION_TOKEN` / `--token-stdin` handoff, `auth.claimLocalSession`)
  - `Sources/AgentStudioProgrammaticControl/` (closed Swift 6 wire shapes & `IPCActionFailureReason`)
  - `Tests/AgentStudioAppIPCTests/`, `Tests/AgentStudioIPCClientTests/`, `Tests/AgentStudioProgrammaticControlTests/`
- **Focused Proof (must fail on pre-change behavior):**
  - Same-UID pane-less caller runs read-only discovery with zero pane token; different-UID rejected.
  - Sibling isolation (`V1`): BOTH (a) two pane-less sessions on one host AND (b) two sibling sessions inheriting the exact same `AGENTSTUDIO_PANE_TOKEN` with distinct session IDs receive isolated `grantId`s (approving Session A authorizes Session A's follow-up while Session B still prompts); anonymous callers without a session ID never share a wildcard cache entry.
  - Three-tier classification matrix across `direct`, `approval-required` (including cross-pane `terminal.send` and cross-pane `terminal.status`/`terminal.snapshot`/`terminal.wait` for both pane-bound and pane-less callers), and `refused` (debug-only / `window.render` / self-close blocked even under active whole-app `E5`).
  - `AuthorizationDecision` split: approved cross-pane call from `.spawnedPaneAgent` delivers `.approvedExplicitTarget` (`ownPaneAssertion: nil`) while self-close stays refused.
  - Injected-`Clock` tests for 300s workspace-scoped and whole-app grants surviving socket disconnect across new CLI processes, immediate expiry via single-shot off-main wake (zero idle wakeups when no grant is active), early `Revoke` cancelling wake, and in-flight completion.
  - Existing tests overlapping `AppIPCPaneAgentAuthorizationTests.swift`: repair assertions that expected old `.notYetAllowed` bypass for explicit-target approved calls; keep all self-close and debug-refusal assertions.

### WS2 — Explicit-Target `pane.start`, `pane.restore`, Batch Recheck & Adapters
- **Obligations:** `R4`, `R8`, `R12`
- **Key Design Anchors:** `specification.html#R4`, `#R8`, `#R12`, `#E2`, `#E7`; `program-design.html#interfaces` (`IPCPaneStartParams`, `IPCPaneRestoreParams`, `IPCActionBatchStep`, `IPCActionBatchReceipt`), `#call-paths`, `#failure-model`
- **Write Surfaces:**
  - `Sources/AgentStudioAppIPC/` (wire registration for `pane.start`, `pane.restore`, `actions.run`, `actions.status`, batch runner)
  - `Sources/AgentStudioIPCClientCore/` (CLI verbs for `pane start`, `pane restore`, batch submission, inline wait UX: flush one immediate waiting-for-approval status line to `stderr` carrying `requestId`, workspace label, and timeout as soon as the server pushes the pending `E4` progress notification, keeping `stdout` a single valid JSON object)
  - `Sources/AgentStudio/App/IPCComposition/` (`AgentStudioIPCLayoutAdapter.swift`, `AgentStudioIPCRuntimeAdapter.swift`, `AgentStudioIPCQueryAdapter.swift`, new `AgentStudioIPCRecoveryAdapter.swift`)
  - `Sources/AgentStudio/App/Coordination/` & `Sources/AgentStudio/App/Commands/` (only narrow hooks where `WorkspaceSurfaceCoordinator` / `WorkspaceActionExecutor` need explicit-target start/restore dispatch; keep single command execution path)
  - `Sources/AgentStudio/Core/State/MainActor/Coordination/WorkspaceTerminalCreationComposition.swift` (Lead resolution for `R4` explicit drawer `cwd`/title: add optional `explicitLaunchDirectory: URL? = nil` and `explicitTitle: String? = nil` on `WorkspaceTerminalPlacement.DrawerInsertion`, preserving exact parent-inherited default behavior for all native UI callers)
  - `Sources/AgentStudio/Core/RuntimeEventSystem/Runtime/ZmxIncompatibleSessionStop.swift` (Lead resolution for `R8`/`R12` legacy `0.8.1` live-stop incarnation safety: capture the reviewed `expectedDaemon: ZmxProcessIncarnation` — and bounded session leader already verified in `selectDaemon` — at approval preview via `verifiedDaemon(path:)`, pass `expectedDaemon` into an additive `stop(sessionID:directory:expectedIdentity:expectedDaemon:)` overload so pre-dispatch mismatch throws `identityMismatch` → `skippedStale` while keeping the existing race-free `kqueue` `NOTE_EXIT` + re-check before `SIGTERM`; invoked only on explicit restore preview/dispatch, never on periodic timers)
  - `Tests/AgentStudioAppIPCTests/`, `Tests/AgentStudioIPCClientTests/`, `Tests/AgentStudioTests/App/`
- **Focused Proof:**
  - `pane.start` mounts pane in addressed workspace/tab with requested `cwd` and command/agent, returns durable pane ID; invalid `cwd` or missing workspace refuses with zero orphan panes.
  - `pane.restore` discloses live-daemon stop on incompatible daemon, recovers stale & incompatible panes, returns accurate `scrollbackReplayed` and `resumedTool`.
  - 4-step batch where step 2 mutates before Approve and step 3 has `dependsOnStep: 2` while step 4 is independent → step 1 `applied`, step 2 `skippedStale`, step 3 `dependencySkipped`, step 4 `applied`, matching both CLI JSON receipt and completion Notice data.

### WS3 — Consistent `zmx` Restore, Non-Destructive Scrollback & Bounded 2-Hop Resume
- **Obligations:** `R9`, `R10`, `R11`, `R13` (snapshot/detection/SQLite portion), `R16`
- **Key Design Anchors:** `specification.html#E6`, `#R9`, `#R10`, `#R11`, `#R13`, `#R16`, `#C3`; `program-design.html#bindings` (E6), `#interfaces` (`ResumeInvocation`, `PaneResumeRecord`), `#call-paths` (Path B), `#trace` (`R9`–`R13`, `R16`)
- **Write Surfaces:**
  - `Sources/AgentStudio/Features/Terminal/Restore/` (`ScrollbackStore.swift`, `ScrollbackStoreFileAccess.swift`, `ScrollbackSnapshotter.swift`, `TerminalColdRestorePlanBuilder.swift`, `TerminalRestoreRuntime.swift`, new `PaneResumeDetector.swift` + `PaneResumeCandidateStore.swift`)
  - `Sources/AgentStudio/Features/Terminal/Routing/` (`TerminalActivityProjector+RestorePhase.swift`, `TerminalActivityRouter+ResumedStart.swift` as needed)
  - `Sources/AgentStudio/Core/Models/Restore/` (`ResumeInvocation.swift` closed enum extension)
  - `Sources/AgentStudio/Core/State/SQLite/` (`WorkspaceSQLiteDatastoreActor+PaneResumeCandidates.swift` mirroring `WorkspaceSQLiteDatastoreActor+Scrollback.swift`)
  - `Sources/AgentStudio/Core/State/MainActor/Persistence/` (`WorkspaceCoreMigrations.swift` / additive `WorkspaceCoreMigrations+PaneResumeCandidates.swift` and `WorkspaceCoreRepository+PaneResumeCandidates.swift` following existing schema versioning)
  - `Sources/AgentStudio/App/Boot/AppDelegate+Scrollback.swift`, `Sources/AgentStudio/App/Boot/AppDelegate+ColdResume.swift`, `Sources/AgentStudio/App/Boot/AppDelegate+WorkspaceBoot.swift`, `Sources/AgentStudio/App/Boot/AppDelegate+IPC.swift`, `Sources/AgentStudio/App/Boot/AppDelegate.swift` (narrow dependency/wiring injection only — e.g. passing datastore/capture closures into `ScrollbackSnapshotter`, hook-first/detected fallback resolver into cold resume, and IPC broker/port wiring)
  - `Sources/AgentStudio/Features/Terminal/Backends/` (only if narrow Swift wrapper adjustment is needed for `R9`/`R10`/`R11`; NEVER edit `vendor/zmx` or `vendor/ghostty`)
  - `Sources/AgentStudioPrimitives/` & `Sources/AgentStudio/Infrastructure/AppDataPaths.swift` (Lead Ruling 1 for `C1` default metadata path: place one shared pure default data-root / `ipc/runtime.json` path leaf in `AgentStudioPrimitives` — already imported by both `AgentStudioInfrastructure` and `AgentStudioIPCClientCore` — and have `AppDataPaths` delegate to it so zero path duplication exists)
  - `Sources/AgentStudio/Core/RuntimeEventSystem/Runtime/ZmxBackend.swift` (Lead Ruling 3 for `C3`/`R12` truthful replay/resume observation: add an optional `outcomeMarkerFile: URL? = nil` witness to `TerminalColdRestorePlan`; inside `ZmxBackend.coldRestoreScript(for:)`, atomically write `replayed=$_agentstudio_restore_replayed` and `resumed=<label|none>` immediately before `exec <loginShell>` so `pane.restore` observes genuine replay/resume completion and returns `executionUncertain` only if the witness never settles before deadline; clean up the temp marker after reading. Zero `vendor/zmx` edits.)
  - **Lead Ruling 2 (`E6`/`R11` CLI launch lifecycle vs. clean exit):** `pane.start` records `.cliLaunch` in `PaneResumeCandidateStore` ONLY for allowlisted built-in tools (`claude`, `codex`, `agy`, `cursor`, `ssh`; arbitrary non-allowlisted `--command` panes record UI `cliLaunchLabel` only and never auto-relaunch on cold restore). On every `ScrollbackSnapshotter` 300s / `captureForQuit` / pre-`pane.restore` pass, 2-hop `PaneResumeDetector` observing 0 direct shell children clears the pane's candidate (`clear(paneId:)`) proving clean exit; if a pane hard-crashes before a 0-child observation, an allowlisted `.cliLaunch` preset remains eligible for cold restore.
  - `Tests/AgentStudioTests/Integration/` (`Scrollback*Tests.swift`, `TerminalRestoreZmxIntegrationTests.swift`, `ZmxE2ETests+Resume*.swift`), `Tests/AgentStudioTests/App/Boot/`
- **Focused Proof:**
  - Failed/empty `zmx` capture preserves existing non-empty `ScrollbackStore` snapshot via atomic non-destructive swap (`R10`).
  - Rule table tests for `PaneResumeDetector`: bounded 2-hop `wrapperPid → shellPid → direct child` via `proc_listchildpids` reusing `DarwinProcessChainExecutableReader` + `providerName(at:)`; covers all 5 allowlisted tools (`claude`, `codex`, `agy`, `cursor` including `node`-wrapped `cursor-agent`, `ssh`); rejects `nvim`, `rm`, unsafe args, cleanly exited tools, and ambiguous `>1` direct children (`R11`).
  - Off-main `PaneResumeCandidateStore` SQLite persistence & `ScrollbackSnapshotter` piggyback with `ScrollbackPerformanceRecording` timing `< 2 ms/pane` p95 off-main, `0 ms` MainActor, within `captureForQuit` budget (`R13`).
  - Live `zmx v1.0.0` integration proof covering warm `v1` reattach, stale socket cold restore (exact nonce + marker + live input), and live incompatible daemon restart preserving scrollback and relaunching fixture tool (`R9`, `R10`, `R11`).

### WS4 — Sidebar Approvals, Native Popover, Grant Chip & Pane Status Integration
- **Obligations:** `R13` (MainActor/UI publication portion), `R14`, `R15`
- **Key Design Anchors:** `specification.html#E7`, `#E8`, `#R14`, `#R15`, `#C5`; `program-design.html#bindings` (E7, E8), `#sidebar-ui`, `#interfaces` (`SidebarApprovalAttentionSnapshot`, `IPCApprovalPromptModel`), `#trace` (`R14`, `R15`); `requirements.html#D9`
- **Write Surfaces:**
  - `Sources/AgentStudio/Core/State/MainActor/Atoms/AgentApprovalPresentationAtom.swift` (new, D9-approved, publication-only `apply(_ snapshot:)`) + `CoreAtoms.swift` / `AtomRegistry` registration
  - `Sources/AgentStudio/App/IPCComposition/AgentStudioIPCHumanApprovalPort.swift` (replace 8-line stub with real async approval & notice bridge)
  - `Sources/AgentStudio/App/PaneContext/` (new off-main `PaneStatusReconciliationProjector` → `PaneContextPresentationAtom.apply(...)`, sidebar workspace attention row, native Approval popover with `Approve once` / `Allow for 5 minutes` + workspace/whole-app toggle / `Deny`, active countdown chip using `Text(grant.expiresAt, style: .timer)` + `Revoke`, completion Notices)
  - `Sources/AgentStudio/SharedComponents/` (only if extracting a stateless shared view primitive per `GEMINI.md`)
  - `Tests/AgentStudioTests/App/PaneContext/`, `Tests/AgentStudioTests/SharedComponents/`
  - **Protected:** `Sources/AgentStudio/Core/State/MainActor/Atoms/PaneActivityStatusAtom.swift` MUST remain untouched.
- **Focused Proof:**
  - Architecture lint (`mise run lint`) passes with zero atom-method or MainActor boundary violations.
  - Native popover/sidebar tests prove pane-less pending approval renders workspace attention row, opens Approval popover with requester/scope/targets/buttons, shows countdown chip on 5-min grant, removes chip cleanly on both `Revoke` and natural `expiresAt` expiry (never counting up past `0:00`), and blocks follow-up guarded calls.
  - Sidebar Panes row and `⌘R` card reflect CLI-started agent identity immediately (reconciling cleanly on hook arrival) and incompatible/restoring/failed → healthy transitions.

---

## 4. Verification Design Row Mapping & `verify-agentstudio` Upkeep

| Verification Row | Observation | Earned At | Command / Journey |
| --- | --- | --- | --- |
| `U1` (`R1`, `R2`) | O1 | Batch 1 (CLI) + Batch 2 (full) | `agent-session-control` (`verify-agentstudio`, lasting) + `AgentStudioAppIPCTests` |
| `U2` (`R4`) | O1 | Batch 1 + Batch 2 | `agent-session-control` + `AgentStudioAppIPCTests` |
| `U3` (`R2`, `R3`) | O1 spot + matrix | Batch 1 | `mise run test:swift -- --filter "Authorization"` + `agent-session-control` |
| `U4` (`R5`, `R6`, `R7`) | O1 + clock suite | Batch 1 + Batch 2 | `AgentStudioAppIPCTests` (injected `Clock`) + `agent-session-control` |
| `U5` (`R8`, `R12`) | O1 4-step batch | Batch 1 + Batch 2 | `AgentStudioAppIPCTests` + `agent-session-control` + `sidebar-agent-approvals` |
| `U6` (`R9`, `R10`) | O2 | Batch 1 + Batch 2 | `extend J3` (`cold-restore.md` + `scripts/cold-restore.sh`) + `J13` + `Scrollback*Tests` |
| `U7` (`R11`, `R13`) | O2 + O3 | Batch 1 (rule/O2) + Batch 2 (O3) | `PaneResumeDetector` rule suite + `extend J3` + `resource-and-mainactor-proof` (vs `d77e97bb3` baseline) |
| `U8` (`R12`) | O1 + O2 | Batch 1 + Batch 2 | `agent-session-control` + `extend J3` |
| `U9` (`R14`) | O1 UI + clock | Batch 2 | `sidebar-agent-approvals` (`window-frame.sh` + `pane-chrome.sh` native captures) |
| `U10` (`R15`) | O1 + O2 UI | Batch 2 | `J5` (`pane-card.md`) + `J8` (`sidebar-context.md`) |
| `D1` (`R16`) | Structural + gate | Batch 2 | `git submodule status` + `git -C vendor/ghostty diff` + `git -C vendor/zmx diff` + full `mise run test` |

---

## 5. Role Assignments, Grants, Stop Conditions & Work Log

### Work Log
- **Kind:** `noRecord` (Lead runs in Antigravity CLI with no registered `agent-router` endpoint; Lead cannot post under `--actor self` without forging identity).
- **Local durable trace:** `tmp/2026-11-28-agent-control-and-recovery/work-log.md` in the `sunclaw` worktree (append-only decisions, checkpoints, evidence pointers, and handback receipts).

### Session Addresses (Active Team on `sunclaw`)
- **🐒 Implementer Sidekick (`role-implementer`):**
  - Title: `🐒 Implementer Sidekick · agent-control-and-recovery`
  - Model / Effort / Access: `gpt-6.2-sol` / `high` / `workspace-write` (`codex-local` on `sunclaw`)
  - `SessionAddress`: `{"serviceId":"8b61218b-d5f3-4ae9-a2db-d2fb4075dbc2","endpointId":"codex-local","sessionId":"01a22400-935f-7523-bd71-5d5ef82ce204"}`
- **🔬 Verifier Sidekick (`role-checker`, verification duty):**
  - Title: `🔬 Verifier Sidekick · agent-control-and-recovery`
  - Model / Effort / Access: `gpt-6.2-sol` / `high` / `workspace-write` (`codex-local` on `sunclaw`)
  - `SessionAddress`: `{"serviceId":"8b61218b-d5f3-4ae9-a2db-d2fb4075dbc2","endpointId":"codex-local","sessionId":"01a22400-9420-7b43-aece-d75806a08405"}`
- **🔎 Independent Reviewer (`role-checker`, `duty: review`, fresh cross-lineage):**
  - Title: `🔎 Independent Reviewer · agent-control-and-recovery`
  - Model / Effort / Access: `claude-local` `opus` (`claude-opus-5-5`) / `high` / `write-restricted` (`review-investigation` — zero authoring history on this branch)
  - `SessionAddress`: `{"serviceId":"8b61218b-d5f3-4ae9-a2db-d2fb4075dbc2","endpointId":"claude-local","sessionId":"7817c506-98de-4aa9-bb29-34822592c7a4"}`

### Active Commission Directive (Current Stage)
- **For 🐒 Implementer (`role-implementer`) — ACTIVE NOW: Final Narrow 2-Item Polish (`H2` Full `terminal.send` Preview + `M2` Claimed Label) from Claude Opus 5.5 Correction Review (`7817c506`):**
  - Claude Opus 5.5 closed `H1`, `H3`, `L2`, `L3`, `L4`, `L5` as verified and flagged 2 tiny remaining code items before final clean-tree `mise run test` (`M3`):
  1. **`H2` (`Sources/AgentStudioProgrammaticControl/IPCApprovalPreviewText.swift` + `Tests/AgentStudioProgrammaticControlTests/IPCApprovalPreviewTextTests.swift` + `SidebarApprovalAttentionTests.swift`):**
     - Do NOT truncate `IPCApprovalPreviewText.terminalInput` at 140 characters (truncation could hide trailing commands past character 140 in an unexpandable Approval card!). Render the **complete** escaped `terminal.send` text inside the Approval card's existing scrollable viewport (the exact same scrollable treatment as `pane.start`, optionally noting byte/char length alongside `Ends with Enter`). Update `IPCApprovalPreviewTextTests` to assert that a >200-character `terminal.send` payload retains its full escaped tail (`; rm -rf ~` etc.) with zero truncation, and confirm `SidebarApprovalAttentionTests` still verifies bounded scroll area and reachable decision buttons.
  2. **`M2` (`Sources/AgentStudioAppIPC/AppIPCConnectionContext.swift`):**
     - Label caller-supplied env-var provider strings explicitly as claimed when paired with OS-verified peer PID (e.g., `Claimed codex · pid 12345` rather than bare `codex · pid 12345`, keeping `Local caller · pid 12345` when no claim is present) so the card never implies OS verification of an env-var claim. Update any exact label assertions in tests cleanly.
  3. **Verify, commit, and hand back:**
     - Run `mise run lint` (`0` errors), run focused Swift tests covering `IPCApprovalPreviewTextTests`, `SidebarApprovalAttentionTests`, `AppIPCTerminalApprovalCLITests`, and `ActionApprovalBrokerTests`, commit ONLY these scoped files cleanly on `feat/agent-control-and-recovery`, run `mise run build` to update `l4mr`, append a short checkpoint to `work-log.md`, and STOP immediately so 🦁 Lead can commit `.agents/skills/verify-agentstudio/` + `docs/specs/2026-11-28-agent-control-and-recovery/`, run the final full clean-tree `mise run test` (`M3`), get Claude Opus 5.5's final `ready` verdict, and open the PR.
- **For 🔬 Verifier (`role-checker`, `duty: verification`) & 🔎 Independent Reviewer (`7817c506`) — STANDBY:**
  - Waiting for 🐒 Implementer's tiny `H2`/`M2` commit, final clean-tree `mise run test` (`M3`), and updated `lead-acceptance.md`.

### 🐒 Implementer Commission Context (`ImplementerPacket`)
- **Plan Slice:** `docs/specs/2026-11-28-agent-control-and-recovery/plans/2026-11-28-agent-control-and-recovery-workstreams.md` — Batch 1 (`WS1`, `WS2`, `WS3`); Batch 2 (`WS4`) follows Batch Boundary 1.
- **Paired Checker:** `{"serviceId":"8b61218b-d5f3-4ae9-a2db-d2fb4075dbc2","endpointId":"codex-local","sessionId":"01a22400-9420-7b43-aece-d75806a08405"}`
- **Outcome:** Deliver WS1 → WS2 → WS3 (Batch 1), pause at Batch Boundary 1 for paired Verifier observation, then deliver WS4 and full `mise run test` green (Batch 2), satisfying `R1`–`R16` and `D1`–`D9`.
- **Required Reads:** `charter: role-implementer`; `practices: []`; `principles: [principle-read-ground-truth-first, principle-hold-the-scope, principle-write-tests-that-can-fail, principle-prove-it-works]`, plus `AGENTS.md`, `.codex/skills/agentstudio-mainactor-atom-boundaries/SKILL.md`, `.codex/skills/agentstudio-writing-tests/SKILL.md`, and all 4 design documents + `reviewer-notes-performance-mainactor.md`.
- **Limits (`write-and-execute`):**
  - `writePaths`: `Sources/AgentStudioPrimitives/`, `Sources/AgentStudioAppIPC/`, `Sources/AgentStudioIPCClientCore/`, `Sources/AgentStudioProgrammaticControl/`, `Sources/AgentStudio/Infrastructure/AppDataPaths.swift`, `Sources/AgentStudio/Infrastructure/Diagnostics/AgentStudioOTLPMeasurementList.swift` (comment-only line-number anchor corrections for existing emitters only), `Sources/AgentStudio/App/Boot/AppDelegate.swift`, `Sources/AgentStudio/App/Boot/AppDelegate+IPC.swift`, `Sources/AgentStudio/App/Boot/AppDelegate+MainWindowCreation.swift`, `Sources/AgentStudio/App/Boot/AppDelegate+Scrollback.swift`, `Sources/AgentStudio/App/Boot/AppDelegate+ColdResume.swift`, `Sources/AgentStudio/App/Boot/AppDelegate+WorkspaceBoot.swift`, `Sources/AgentStudio/App/IPCComposition/`, `Sources/AgentStudio/App/Coordination/`, `Sources/AgentStudio/App/Commands/`, `Sources/AgentStudio/App/PaneContext/`, `Sources/AgentStudio/App/Panes/Hosting/PaneManagementIdentityCapture.swift`, `Sources/AgentStudio/App/Sidebar/`, `Sources/AgentStudio/App/Windows/`, `Sources/AgentStudio/App/State/`, `Sources/AgentStudio/Core/Models/Restore/`, `Sources/AgentStudio/Core/PaneContext/`, `Sources/AgentStudio/Core/RuntimeEventSystem/Runtime/TerminalColdRestorePlan.swift`, `Sources/AgentStudio/Core/RuntimeEventSystem/Runtime/ZmxBackend.swift`, `Sources/AgentStudio/Core/RuntimeEventSystem/Runtime/ZmxIncompatibleSessionStop.swift`, `Sources/AgentStudio/Core/State/MainActor/Atoms/`, `Sources/AgentStudio/Core/State/MainActor/Coordination/WorkspaceTerminalCreationComposition.swift`, `Sources/AgentStudio/Core/State/MainActor/Persistence/`, `Sources/AgentStudio/Core/State/SQLite/`, `Sources/AgentStudio/Features/RepoExplorer/Models/`, `Sources/AgentStudio/Features/RepoExplorer/Views/`, `Sources/AgentStudio/Features/Sessions/Runtime/SessionStatusPublicationMailbox.swift`, `Sources/AgentStudio/Features/Sessions/Runtime/SessionsIngestion.swift`, `Sources/AgentStudio/Features/Sessions/State/SQLite/SessionsRepository+StatusReads.swift` (read-only bulk active-binding ID selector only), `Sources/AgentStudio/Features/Terminal/Backends/`, `Sources/AgentStudio/Features/Terminal/Restore/`, `Sources/AgentStudio/Features/Terminal/Routing/`, `Sources/AgentStudio/SharedComponents/`, `Tests/`, `tmp/2026-11-28-agent-control-and-recovery/implementer-batch1-handback.md`, `tmp/2026-11-28-agent-control-and-recovery/implementer-batch2-handback.md`, `tmp/2026-11-28-agent-control-and-recovery/work-log.md`. (NEVER edit `vendor/ghostty/`, `vendor/zmx/`, `.agents/skills/verify-agentstudio/`, `PaneActivityStatusAtom.swift`, or `.codex/hooks*`.)
  - `allowedCommands`: `mise run build`, `mise run lint`, `mise run format`, `mise run test`, `mise run test:*`, `git status`, `git diff`, `git log`, `git submodule status`, `git add` (explicit paths only), `git commit` (scoped commits inside worktree). No `git push`, no PR creation, no destructive git ops.
- **Stop Conditions:**
  - Stop and return to 🦁 Lead with source evidence if any design assumption breaks, a new atom/store beyond `AgentApprovalPresentationAtom` appears needed, a vendor change appears needed, or an existing contract contradicts `specification.html` / `program-design.html`.
  - Stop and declare pinned target commit/build to paired 🔬 Verifier at Batch Boundary 1 (after WS1–WS3 green) and Batch Boundary 2 (after WS4 + full `mise run test` green).
- **Return Contract:** `owned-result` (`role-implementer` handback with commit SHA, changed paths, command receipts with pass/fail counts & exit codes, and explicit unverified list).

### 🔬 Verifier Commission Context (`CheckerVerificationPacket`, `duty: verification`)
- **Paired Implementer:** `{"serviceId":"8b61218b-d5f3-4ae9-a2db-d2fb4075dbc2","endpointId":"codex-local","sessionId":"01a22400-935f-7523-bd71-5d5ef82ce204"}`
- **Adopted Reference:** `docs/specs/2026-11-28-agent-control-and-recovery/specification.html` (`R1`–`R16`, `V1`–`V16`) and `requirements.html` (`U1`–`U10`, `D1`–`D9`).
- **Verification Design:** `docs/specs/2026-11-28-agent-control-and-recovery/verification.html` (all rows `U1`–`U10`, `D1`, observations `O1`–`O3`).
- **Required Reads:** `charter: role-checker`; `practices: [practices-verification, practices-verification-maintenance]`; `principles: [principle-read-ground-truth-first, principle-prove-it-works, principle-verify-before-accepting]`, plus `.agents/skills/verify-agentstudio/SKILL.md` and `tmp/2026-11-28-agent-control-and-recovery/reviewer-notes-performance-mainactor.md`.
- **Stage 1 Work (`mode: verification-skill`, `change: upkeep`, `app: agentstudio`) — COMPLETED:**
  - `journeysInScope`: `["agent-session-control", "extend J3 (live incompatible 0.8.1 daemon restart, failed-capture snapshot preservation, allowlisted tool cold relaunch)", "sidebar-agent-approvals", "resource-and-mainactor-proof"]`
  - All 14 driver self-tests passed (165 checks, exit 0) and `d77e97bb3` O3 baseline (`bhwk`) captured (`0.0393%` CPU, `0` package-idle wakeups, `1150` interrupt wakeups).
- **Stage 2 Work (`mode: delivery-observation`, Batch Boundary 1 — COMPLETED):**
  - Observed `43807b2c1` (`l4mr`); J3 oracle aligned (`R9` / `ZmxBackend.swift:286-308`); all 5 test-check coverage findings routed to Implementer and closed in Batch 2.
- **Stage 3 Work (`mode: delivery-observation`, Batch Boundary 2 + Remediation Re-Check — ACTIVE NOW):**
  - `target.locator`: `feat/agent-control-and-recovery` @ `5b421db2b82bc41c3e454cc681413c282a190591` (app `.build-agent-1/debug/AgentStudio` SHA-256 `d3897b84f0c4c2ef04f3d7aa31c47a1ce5892bc56f98dbc735c24d7e35cf0b34`, CLI `.build-agent-1/debug/agentstudio-cli` SHA-256 `99c0bb064a4de0aa0d15c140cd65bf45e71a0a990d01d9d9cb0cc37a9d2f92f8`, debug identity `l4mr` / `com.agentstudio.app.debug.dl4mr`).
  - `observationProcedure`: `.agents/skills/verify-agentstudio/SKILL.md` (`J1`, `J14`, `J15`, `J5`, `J8`, `J13`, extended `J3`, `J16` vs `o3-baseline-d77e97bb3.json`) + real macOS computer control (`peekaboo` / native UI clicks & captures) on the real running `l4mr` debug app + independent test check on `f5ba4ab78`.
  - `limits.writePaths`: `tmp/2026-11-28-agent-control-and-recovery/verifier-batch2-handback.md`, `tmp/2026-11-28-agent-control-and-recovery/runs/`, `tmp/2026-11-28-agent-control-and-recovery/work-log.md`, `/Users/shravansunder/.agentstudio-db/l4mr/`, `/Users/shravansunder/code/projects/agentstudio.feat-agent-control-and-recovery/tmp/debug-observability/` (and `.agents/skills/verify-agentstudio/` ONLY if a verification apparatus bug blocks observation; NEVER touch product `Sources/` or `Tests/`).
  - `allowedCommands`: `peekaboo` (inspect/click/capture/permissions on `l4mr` only), native macOS UI computer control on `l4mr` only, driver `--self-test` commands, `bash .agents/skills/verify-agentstudio/scripts/*`, `bash scripts/run-debug-observability.sh`, `.build-agent-1/debug/agentstudio-cli`, `uv run --offline --with pillow --with numpy python -I ...`, `mise run --skip-deps test:swift -- --filter ...` (read-only test check if needed), `git status`, `git diff`, `git log`, `shasum`, `otool -l`.
- **Stop Conditions:**
  - Refuse to observe if pinned commit/binary changes mid-run; report immediately.
  - Never fix product code or product tests; route defects with exact reproductions to paired Implementer and escalate disputed oracles to 🦁 Lead.
- **Return Contract:** `owned-result` (`role-checker` verification report: PASS/FAIL/UNKNOWN per observation, pinned commit/build provenance, test-check findings, native PNG frame verdicts, and named live gaps).
