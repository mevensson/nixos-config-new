#!/bin/sh
set -eu

here=$(CDPATH='' cd -- "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
export HERDR_PLUGIN_EVENT=workspace.created HERDR_WORKSPACE_ID=wTest
export HERDR_PLUGIN_CONTEXT_JSON='{"workspace_cwd":"/test","tab_id":"t1","focused_pane_id":"wTest:p1"}'
export HERDR_BIN_PATH="$tmp/herdr" CALLS="$tmp/calls" CLOCK="$tmp/clock"
cat >"$tmp/date" <<'STUB'
#!/bin/sh
cat "$CLOCK"
STUB
cat >"$tmp/sleep" <<'STUB'
#!/bin/sh
printf '%s\n' "$(( $(cat "$CLOCK") + $1 ))" >"$CLOCK"
STUB

cat >"$HERDR_BIN_PATH" <<'STUB'
#!/bin/sh
set -eu
printf '%s\n' "$*" >>"$CALLS"

api_error() {
  printf '{"id":"stub","error":{"code":"%s","message":"%s"}}\n' "$1" "$2" >&2
  exit 1
}

starts=$(grep -c '^agent start ' "$CALLS") || :
case "$1 $2" in
  'tab rename'|'tab create') exit 0 ;;
  'agent start')
    case "$SCENARIO" in
      success) exit 0 ;;
      busy-then-success) [ "$starts" -eq 1 ] || exit 0 ;;
      timeout|late) api_error timeout 'agent startup timed out' ;;
      blocked) api_error agent_not_ready 'agent blocked during startup' ;;
      transport) printf 'transport failure (agent_pane_busy)\n' >&2; exit 1 ;;
      malformed) printf '{"error":{"code":"agent_pane_busy"}}\n' >&2; exit 1 ;;
      request-timeout)
        printf '{"error":{"code":"agent_pane_busy","message":"pane is busy"}}\n' >&2
        exit 124 ;;
    esac
    # Herdr 0.9.5 typically spends two seconds retrying an initializing shell.
    printf '%s\n' "$(( $(cat "$CLOCK") + 2 ))" >"$CLOCK"
    api_error agent_pane_busy 'pane is busy' ;;
  'agent get'|'pane get')
    state='"agent":null'
    terminal=term_test
    if [ "$starts" -ne 0 ]; then
      case "$SCENARIO:$1" in
        timeout:agent|busy-pending:agent) state='"launch_pending":true' ;;
        late:*|busy-active:agent) state='"agent":"opencode"' ;;
        blocked:*|busy-blocked:pane) state='"agent_status":"blocked"' ;;
        busy-replaced:pane) terminal=term_replaced ;;
        transport:*|busy-inspection-error:agent) exit 1 ;;
        malformed:*) printf 'null\n'; exit 0 ;;
        *:agent) api_error agent_not_found 'agent target wTest:p1 not found' ;;
      esac
    fi
    printf '{"result":{"%s":{"workspace_id":"wTest","pane_id":"wTest:p1","terminal_id":"%s",%s}}}\n' "$1" "$terminal" "$state" ;;
  *) exit 99 ;;
esac
STUB
chmod +x "$HERDR_BIN_PATH" "$tmp/date" "$tmp/sleep"
export PATH="$tmp:$PATH"

export SCENARIO
for SCENARIO in success busy-then-success busy timeout late blocked transport malformed request-timeout \
  busy-pending busy-active busy-blocked busy-replaced busy-inspection-error; do
  : >"$CALLS"
  printf '0\n' >"$CLOCK"
  status=0
  sh "$here/../plugin/auto-tabs.sh" 2>"$tmp/errors" || status=$?
  starts=$(grep -c '^agent start ' "$CALLS")
  grep -Fxq 'agent start agent-wtest --kind opencode --pane wTest:p1 --timeout 90000' "$CALLS"
  case "$SCENARIO" in
    success)
      [ "$starts" -eq 1 ]
      [ "$(wc -l <"$CALLS")" -eq 4 ] ;;
    busy-then-success)
      [ "$starts" -eq 2 ]
      grep -Fxq 'agent get wTest:p1' "$CALLS"
      grep -Fxq 'agent start agent-wtest --kind opencode --pane wTest:p1 --timeout 87000' "$CALLS" ;;
    busy)
      [ "$starts" -eq 29 ]
      [ "$(cat "$CLOCK")" -eq 87 ]
      grep -Fxq 'agent start agent-wtest --kind opencode --pane wTest:p1 --timeout 6000' "$CALLS"
      expected='startup budget exhausted' ;;
    timeout) expected='launch pending' ;;
    late) expected='OpenCode detected' ;;
    blocked) expected='agent: blocked' ;;
    transport) expected='inspection failed' ;;
    malformed) expected='unexpected inspection response' ;;
    request-timeout) expected='startup request timed out' ;;
    busy-pending) expected='agent: launch pending' ;;
    busy-active) expected='agent: OpenCode detected' ;;
    busy-blocked) expected='pane: blocked' ;;
    busy-replaced) expected='could not confirm the original agent shell' ;;
    busy-inspection-error) expected='could not confirm agent absence' ;;
  esac
  case "$SCENARIO" in
    success|busy-then-success)
      [ "$status" -eq 0 ]
      [ ! -s "$tmp/errors" ] ;;
    *)
      [ "$status" -eq 1 ]
      [ "$SCENARIO" = busy ] || [ "$starts" -eq 1 ]
      grep -Fxq 'agent get wTest:p1' "$CALLS"
      [ "$(grep -c '^pane get wTest:p1$' "$CALLS")" -ge 2 ]
      grep -Fq 'agent start failed for agent-wtest in wTest:p1:' "$tmp/errors"
      grep -Fq "$expected" "$tmp/errors" ;;
  esac
  printf 'PASS %s\n' "$SCENARIO"
done
