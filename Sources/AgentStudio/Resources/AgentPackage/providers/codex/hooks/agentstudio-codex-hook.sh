#!/bin/sh
# Agent Studio hook for codex, integration version 3. Installed by `agentstudio package install`.
exec >/dev/null 2>&1
AGENTSTUDIO_NATIVE_HOOKS=1
export AGENTSTUDIO_NATIVE_HOOKS
cli="${AGENTSTUDIO_CLI:-/Applications/AgentStudio.app/Contents/Helpers/agentstudio}"
[ -x "$cli" ] || exit 0
"$cli" hook codex "${1:-}"
exit 0
