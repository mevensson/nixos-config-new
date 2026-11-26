#!/bin/sh
# Run with sh; uses real jq and replaces external mutations with fixtures.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
mkdir "$tmp/bin"
export TEST_STATE="$tmp" TEST_REPO="$tmp"
cp "$here/stub.sh" "$tmp/stub"
chmod +x "$tmp/stub"
for tool in git herdr date sleep; do
  ln -s "$tmp/stub" "$tmp/bin/$tool"
done
export PATH="$tmp/bin:$PATH"
failed=0
for scenario in delayed timeout blocked disappeared api-error stalled rejected transient-get transient-read absent-startup; do
  set +e
  (
  set -e
  export TEST_SCENARIO="$scenario"
  printf '0\n' >"$tmp/clock"
  printf '0\n' >"$tmp/gets"
  printf '0\n' >"$tmp/reads"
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
    delayed|transient-get|transient-read|stalled|rejected) [ "$(wc -l <"$tmp/prompts")" -eq 1 ] ;;
    *) [ ! -s "$tmp/prompts" ]; grep -F 'prompt was not submitted' "$tmp/output" ;;
  esac
  case "$scenario" in
    stalled) grep -F 'inspect agent get/read before resending' "$tmp/output" ;;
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
  esac
  for field in branch=worktree/test-delivery path= workspace=wTest pane=wTest:p1; do
    grep -F "$field" "$tmp/output" >/dev/null
  done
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
