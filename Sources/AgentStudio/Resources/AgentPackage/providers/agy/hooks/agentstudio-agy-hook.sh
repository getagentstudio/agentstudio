#!/bin/sh
# Agent Studio hook for agy, integration version 1. Installed by `agentstudio package install`.
case "${1:-}" in
    Stop) printf '{"decision":""}\n' ;;
    PreToolUse) printf '{"decision":"allow"}\n' ;;
    *) printf '{}\n' ;;
esac
[ -x "${AGENTSTUDIO_CLI:-}" ] || exit 0
{ "$AGENTSTUDIO_CLI" hook agy "${1:-}" >/dev/null 2>&1; } 2>/dev/null
exit 0
