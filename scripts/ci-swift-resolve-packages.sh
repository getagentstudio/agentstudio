#!/usr/bin/env bash
set -euo pipefail

# Bounded retry around `swift package resolve` for CI so transient GitHub/CDN
# download errors (such as HTTP 618 on binary xcframework assets) do not abort
# a cold build before compilation begins.
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_ROOT"

source "${CI_SWIFT_SANDBOX_POLICY_PATH:-$PROJECT_ROOT/scripts/swift-package-sandbox.sh}"

BUILD_PATH="${SWIFT_BUILD_DIR:-.build-ci}"
MAX_ATTEMPTS="${CI_SWIFT_RESOLVE_MAX_ATTEMPTS:-4}"
BACKOFF_SECONDS="${CI_SWIFT_RESOLVE_BACKOFF_SECONDS:-5 15 30}"
SWIFT_BIN="${CI_SWIFT_RESOLVE_SWIFT_BIN:-swift}"

read -r -a backoff_schedule <<< "$BACKOFF_SECONDS"
resolve_cmd=("$SWIFT_BIN" package resolve)
sandbox_raw="$(swift_package_sandbox_arguments)"
if [ -n "$sandbox_raw" ]; then
  read -r -a sandbox_args <<< "$sandbox_raw"
  resolve_cmd+=("${sandbox_args[@]}")
fi
resolve_cmd+=(--build-path "$BUILD_PATH")

attempt=1
while true; do
  set +e
  "${resolve_cmd[@]}"
  status=$?
  set -e
  if [ "$status" -eq 0 ]; then
    exit 0
  fi
  if (( attempt >= MAX_ATTEMPTS )); then
    echo "ci-swift-resolve-packages: failed after ${attempt} attempts (exit ${status})" >&2
    exit "$status"
  fi
  delay_index=$(( attempt - 1 ))
  if (( ${#backoff_schedule[@]} == 0 )); then
    delay=0
  elif (( delay_index >= ${#backoff_schedule[@]} )); then
    delay="${backoff_schedule[${#backoff_schedule[@]}-1]}"
  else
    delay="${backoff_schedule[$delay_index]}"
  fi
  echo "ci-swift-resolve-packages: attempt ${attempt}/${MAX_ATTEMPTS} failed (exit ${status}); retrying in ${delay}s" >&2
  if (( delay > 0 )); then
    sleep "$delay"
  fi
  attempt=$(( attempt + 1 ))
done
