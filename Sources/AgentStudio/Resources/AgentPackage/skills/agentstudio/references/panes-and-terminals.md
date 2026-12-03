# Pane and terminal operations

This reference owns permitted pane/terminal inspection, exact terminal input and adding drawer children. Start with the caller identity, intended target/effect and any returned sequence/command ID. Return observed runtime state, input receipt or bounded wait result. Stop before an unauthorized mutation or a completion claim that lacks the relevant observation.

## Inspect the actual target

```sh
"$AS_CLI" pane.list --json '{}'
"$AS_CLI" pane.current --json '{}'
"$AS_CLI" pane.snapshot --json '{"handle":"self"}'
"$AS_CLI" terminal.status --json '{"handle":"self"}'
"$AS_CLI" terminal.snapshot --json '{"handle":"self"}'
```

Use inventory/current reads to answer selection questions; use `self` for the caller. A canonical pane UUID or workspace-local `pane:N` ordinal is a supported selector where the method allows it, but possession of a selector does not widen own-pane eligibility.

`terminal.status` reports lifecycle/readiness/backend/capabilities. `terminal.snapshot` reports runtime metadata such as last sequence, timestamp, renderer health, read-only and secure-input state. It contains **no terminal output**. There is no listed terminal capture/output verb. A healthy renderer, title or cwd is not proof that a shell command succeeded.

Good: report runtime readiness and the absence of output evidence. Bad: claim tests passed from `terminal.snapshot`, or invent a capture method to obtain missing text.

## Send exact input only when authorized

```sh
"$AS_CLI" terminal.send --json '{"handle":"self","input":"pwd\n"}'
# Targeting another pane prompts the user in the top-toolbar Approvals popover:
"$AS_CLI" terminal.send --handle "$TARGET_PANE_UUID" --input $'echo hello\n'
```

The input is exact text; a trailing newline can execute a shell command. Choose the text for the actual requested task and inspect the target first. Targeting `self` sends directly within own-pane scope; targeting another pane UUID blocks waiting for human approval in the top-toolbar **Approvals** (`⚑`) popover (unless covered by an active 5-minute grant). The CLI supplies a required correlation ID if omitted; retain the returned pane, command and correlation IDs and `disposition` (`accepted` or `queued`, with any queue position).

Acceptance describes terminal input submission, not shell completion or successful file changes. If delivery is uncertain, inspect relevant state before any new intent; a fresh ID does not make a duplicate input safe. Avoid sending a command merely to discover whether a previous uncertain input ran.

## Start, split, or restore panes (approval-gated)

Use `pane.start`, `pane.restore`, or `actions.run` whenever you need to launch a new tab, split an existing pane, add a terminal drawer child under approval, or recover stopped panes. All three prompt the user in the top-toolbar **Approvals** (`⚑`) popover and wait for an explicit decision (or reuse an active 5-minute grant). When the caller has a session identity (`CODEX_THREAD_ID`, `CLAUDE_CODE_SESSION_ID`, `CURSOR_CONVERSATION_ID`, `ANTIGRAVITY_CONVERSATION_ID`, `AGENTSTUDIO_AGENT_SESSION_ID`, or `--session-id <id>`), a 5-minute grant is cached automatically for follow-up calls in that session; custom callers without a session ID can set `AGENTSTUDIO_AGENT_SESSION_ID` / `--session-id` or pass `grantedSessionToken` via `--token-stdin`.

```sh
# 1. Start a new tab running an agent preset (claude | codex | agy | cursor)
"$AS_CLI" pane.start --json '{
  "cwd": "/abs/path/to/repo",
  "placement": {"kind": "newTab", "workspaceId": "WORKSPACE_UUID"},
  "launch": {"kind": "preset", "agent": "codex", "extraArgs": []}
}'

# 2. Split an existing pane (direction: left | right) with an explicit command
#    Use "args" (NOT "argv") for kind="command".
"$AS_CLI" pane.start --json '{
  "cwd": "/abs/path/to/repo",
  "placement": {"kind": "split", "targetPaneId": "TARGET_PANE_UUID", "direction": "right"},
  "launch": {"kind": "command", "executable": "/bin/zsh", "args": ["-l"]}
}'

# 3. Start a terminal inside a pane's drawer
"$AS_CLI" pane.start --json '{
  "cwd": "/abs/path/to/repo",
  "placement": {"kind": "drawer", "parentPaneId": "PARENT_PANE_UUID"},
  "launch": {"kind": "preset", "agent": "claude", "extraArgs": []}
}'

# 4. Restore stopped terminal panes (set allowLiveDaemonStop=true only if explicitly authorized)
"$AS_CLI" pane.restore --json '{
  "paneIds": ["PANE_UUID"],
  "allowLiveDaemonStop": false
}'
```

Exact schema keys for `pane.start` (all required unless noted):
- `cwd`: absolute working directory path.
- `placement`: one of `{"kind":"newTab","workspaceId":"<UUID>"}`, `{"kind":"split","targetPaneId":"<UUID>","direction":"left"|"right"}`, or `{"kind":"drawer","parentPaneId":"<UUID>"}`.
- `launch`: one of `{"kind":"preset","agent":"claude"|"codex"|"agy"|"cursor","extraArgs":[...]}` or `{"kind":"command","executable":"<path-or-name>","args":[...]}` (note: the field name is `args`, not `argv`).
- `label` (optional): human-readable pane label.
- `correlationId` (optional): UUIDv7 generated automatically when omitted.

To request a single approval for multiple ordered steps, wrap base64-encoded JSON parameters in `actions.run` (run `"$AS_CLI" actions.run --help` for the exact envelope). Raw `pane.split` remains agent-notYetAllowed; use `pane.start` with `placement.kind = "split"` when you need a split pane.

## Observe a bounded condition

```sh
"$AS_CLI" terminal.wait --json '{"handle":"self","condition":"commandFinished","timeoutSeconds":1}'
```

Supported conditions are `attachReady`, `commandFinished`, `rendererHealthy`, `titleChanged`, `cwdChanged` and `progressChanged`. `timeoutSeconds` must be finite and nonnegative; the server can clamp it and returns the effective timeout and `wasClamped`. The CLI's ordinary five-second total budget remains in force, so a requested sixty-second raw wait is not a guaranteed sixty-second observation.

Use `afterSequence` from an actual prior terminal snapshot/event when you need events after that point. The condition/result can include `commandId`, `correlationId`, `exitCode`, duration or health when relevant. Match returned identity to the operation you are claiming. A `commandFinished` event for another command or a title change cannot establish the requested command's exit status.

`timeout` means the condition was not observed within the bounded wait, not that the shell failed. `replayGap` means events after the supplied sequence are no longer retained: read a fresh snapshot and report the missing interval before selecting a new observation. Do not silently claim continuity or invent a generic command-status poll.

## Show a page in your drawer browser

```sh
"$AS_CLI" drawer browse https://example.com/report --target-env
"$AS_CLI" drawer browse out/report.html --target-env
```

Use this to show the person a web page or a local HTML file you produced. The page opens as a tab in the target pane's drawer browser: a tab already showing it is reused and loaded again, otherwise a tab is added, and the browser is created if that drawer has none. The drawer is not expanded and focus does not move; the person gets one notice in that pane that opens the browser, which replaces its previous browser notice. `--target <pane id>` may name any main pane in the app; `--target-env` reads `AGENTSTUDIO_PANE_ID`. If you run in a server (codex-router, a Claude daemon, ACP), use `--target` with the pane the person is looking at: your `AGENTSTUDIO_PANE_ID` is the pane that started your server. A relative path is resolved against the working directory. Only http/https URLs and existing `.html`/`.htm` files are accepted.

It prints one line. Exit 0: `opened in a new drawer browser`, `opened in a new browser tab` or `reused the open browser tab`, followed by `; notice posted` or `; notice failed` (the page is open either way). Exit 1: `not supported: only HTML files and URLs`, `not found: <path>`, `pane not found: <id>`, `not a main pane: <id>`, `Agent Studio has no open window` or `Agent Studio is not reachable`. Exit 2: `choose one of --target or --target-env` or `AGENTSTUDIO_PANE_ID is not set; use --target`. "Opened" means the browser accepted the page, not that it finished rendering; report it that way.

## Add a drawer child or close a pane

```sh
"$AS_CLI" drawer.addPane --json '{"parentPaneHandle":"self","content":{"kind":"browser","url":"https://example.com"}}'
"$AS_CLI" drawer.addPane --json '{"parentPaneHandle":"self"}'
```

The first opens the explicitly requested page in the drawer's browser (a drawer holds one browser: a later browser request adds a tab to it and returns the same child); omitting content creates a terminal child. To show a page to the person, prefer `drawer browse` above, which also posts the notice. Replace the example URL with the authorized target. Adding a child neither expands the drawer nor moves focus. Retain returned identities; creation does not grant control over every child pane.

To close an explicitly authorized own pane, use `"$AS_CLI" pane.close --handle self` (or its JSON form). This closes the pane and can affect running work; confirm the actual task permits that effect. A shared worktree diagnostic may print `pane.close <pane-id>`, but the raw method's supported syntax is `--handle`/JSON, and own-pane scope still applies.

`pane.focus`, `pane.split` and `drawer.toggle` are listed but agent-notYetAllowed in the compiled help. Return that boundary rather than using `command.execute` as a bypass. Complete with the actual result/effects and remaining unknowns, not an inferred UI focus or process outcome.
