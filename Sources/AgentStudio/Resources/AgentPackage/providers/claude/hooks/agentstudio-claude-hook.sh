#!/bin/sh
# Agent Studio hook for claude, integration version 2. Installed by `agentstudio package install`.
exec 2>/dev/null
AGENTSTUDIO_NATIVE_HOOKS=1
export AGENTSTUDIO_NATIVE_HOOKS
cli="${AGENTSTUDIO_CLI:-/Applications/AgentStudio.app/Contents/Helpers/agentstudio}"
[ -x "$cli" ] || exit 0
case "${1:-}" in
    PermissionRequest)
        if permission_reply=$("$cli" hook claude "$1"); then
            [ -z "$permission_reply" ] || printf '%s\n' "$permission_reply"
        fi
        ;;
    *) "$cli" hook claude "${1:-}" >/dev/null ;;
esac
exit 0
