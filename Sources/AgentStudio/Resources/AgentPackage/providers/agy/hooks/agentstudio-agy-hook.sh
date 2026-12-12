#!/bin/sh
# Agent Studio hook for agy, integration version 3. Installed by `agentstudio package install`.
case "${1:-}" in
    Stop) printf '{"decision":""}\n' ;;
    PreToolUse) printf '{"decision":"allow"}\n' ;;
    *) printf '{}\n' ;;
esac
AGENTSTUDIO_NATIVE_HOOKS=1
export AGENTSTUDIO_NATIVE_HOOKS
cli="${AGENTSTUDIO_CLI:-/Applications/AgentStudio.app/Contents/Helpers/agentstudio}"
[ -x "$cli" ] || exit 0
{ "$cli" hook agy "${1:-}" >/dev/null 2>&1; } 2>/dev/null
exit 0
