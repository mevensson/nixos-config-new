#!/bin/sh
# Run with sh; uses real jq and replaces external mutations with fixtures.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
mkdir "$tmp/bin"
export TEST_STATE="$tmp" TEST_REPO="$tmp"
export TEST_REAL_SLEEP
TEST_REAL_SLEEP=$(command -v sleep)
cp "$here/stub.sh" "$tmp/stub"
chmod +x "$tmp/stub"
for tool in git herdr date sleep; do
  ln -s "$tmp/stub" "$tmp/bin/$tool"
done
export PATH="$tmp/bin:$PATH"
failed=0
for scenario in delayed timeout blocked disappeared api-error stalled rejected transient-get transient-read absent-startup \
  list-api-error malformed-list empty-list missing-workspace missing-pane pane-api-error pane-wrong-workspace \
  replaced-terminal wrong-workspace wrong-kind changed-session malformed-get malformed-error read-api-error \
  controls-timeout controls-partial shared-deadline submission-timeout request-timeout; do
  set +e
  (
  set -e
  export TEST_SCENARIO="$scenario"
  printf '0\n' >"$tmp/clock"
  printf '0\n' >"$tmp/gets"
  printf '0\n' >"$tmp/reads"
  printf '0\n' >"$tmp/lists"
  : >"$tmp/calls"
  : >"$tmp/prompts"
  result=0
  printf 'A multiline prompt\nwith a second line.\n' |
    sh "$here/../scripts/new-wt.sh" --slug test-delivery --cwd "$tmp" >"$tmp/output" 2>&1 || result=$?
  case "$scenario" in
    delayed|transient-get|transient-read) [ "$result" -eq 0 ] ;;
    *) [ "$result" -ne 0 ] ;;
  esac
  case "$scenario" in
    delayed|transient-get|transient-read|stalled|rejected|submission-timeout) [ "$(wc -l <"$tmp/prompts")" -eq 1 ] ;;
    *) [ ! -s "$tmp/prompts" ]; grep -F 'prompt was not submitted' "$tmp/output" ;;
  esac
  case "$scenario" in
    stalled|submission-timeout) grep -F 'inspect agent get/read before resending' "$tmp/output" ;;
    rejected) grep -F 'agent rejected prompt before submission' "$tmp/output" ;;
    transient-get)
      [ "$(cat "$tmp/gets")" -ge 42 ]
      [ "$(cat "$tmp/clock")" -gt 30 ]
      grep -F 'pane get wTest:p1' "$tmp/calls" >/dev/null
      ;;
    transient-read)
      [ "$(cat "$tmp/reads")" -eq 2 ]
      [ "$(cat "$tmp/gets")" -ge 2 ]
      grep -F 'pane get wTest:p1' "$tmp/calls" >/dev/null
      ;;
    absent-startup)
      grep -F 'timed out' "$tmp/output" >/dev/null
      [ "$(cat "$tmp/gets")" -gt 1 ]
      grep -F 'pane get wTest:p1' "$tmp/calls" >/dev/null
      ;;
    empty-list|shared-deadline|controls-timeout|controls-partial|timeout)
      grep -F 'timed out' "$tmp/output" >/dev/null
      [ "$(cat "$tmp/clock")" -eq 120 ]
      if [ "$scenario" = shared-deadline ]; then
        [ "$(cat "$tmp/gets")" -eq 40 ]
      fi
      ;;
    list-api-error) grep -F 'could not discover startup agent' "$tmp/output" >/dev/null ;;
    malformed-list) grep -F 'malformed startup agent list' "$tmp/output" >/dev/null ;;
    missing-workspace) grep -F 'could not inspect startup workspace' "$tmp/output" >/dev/null ;;
    missing-pane|pane-api-error) grep -F 'could not inspect startup pane' "$tmp/output" >/dev/null ;;
    pane-wrong-workspace|replaced-terminal|wrong-workspace|wrong-kind) grep -F 'changed identity' "$tmp/output" >/dev/null ;;
    changed-session) grep -F 'changed session identity' "$tmp/output" >/dev/null ;;
    malformed-error) grep -F 'could not inspect startup agent' "$tmp/output" >/dev/null ;;
    read-api-error) grep -F 'could not inspect startup input controls' "$tmp/output" >/dev/null ;;
    request-timeout) grep -F 'timed out during startup inspection' "$tmp/output" >/dev/null ;;
  esac
  for field in branch=worktree/test-delivery path= workspace=wTest pane=; do
    grep -F "$field" "$tmp/output" >/dev/null
  done
  case "$scenario" in
    list-api-error|malformed-list|empty-list|missing-workspace) : ;;
    *) grep -F 'pane=wTest:p1' "$tmp/output" >/dev/null ;;
  esac
  )
  scenario_result=$?
  set -e
  if [ "$scenario_result" -eq 0 ]; then
    printf 'PASS %s\n' "$scenario"
  else
    printf 'FAIL %s\n' "$scenario" >&2
    cat "$tmp/output" >&2
    failed=1
  fi
done
exit "$failed"
