#!/bin/sh
# Agent Studio hook for cursor, integration version 3. Installed by `agentstudio package install`.
printf '{}\n'
[ -x "${AGENTSTUDIO_CLI:-}" ] || exit 0
{ "$AGENTSTUDIO_CLI" hook cursor "${1:-}" >/dev/null 2>&1; } 2>/dev/null
exit 0
