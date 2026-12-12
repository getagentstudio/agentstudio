#!/bin/sh
# Agent Studio hook for claude, integration version 2. Installed by `agentstudio package install`.
exec 2>/dev/null
AGENTSTUDIO_NATIVE_HOOKS=1
export AGENTSTUDIO_NATIVE_HOOKS
cli="${AGENTSTUDIO_CLI:-/Applications/AgentStudio.app/Contents/Helpers/agentstudio}"
[ -x "$cli" ] || exit 0
case "${1:-}" in
    PermissionRequest) "$cli" hook claude "$1" ;;
    *) "$cli" hook claude "${1:-}" >/dev/null ;;
esac
exit 0
