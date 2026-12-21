#!/bin/sh
set -eu

here=$(CDPATH='' cd -- "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
export HERDR_PLUGIN_EVENT=workspace.created HERDR_WORKSPACE_ID=wTest
export HERDR_PLUGIN_CONTEXT_JSON='{"workspace_cwd":"/test","tab_id":"t1","focused_pane_id":"wTest:p1"}'
export HERDR_BIN_PATH="$tmp/herdr" CALLS="$tmp/calls"
cat >"$HERDR_BIN_PATH" <<'STUB'
#!/bin/sh
set -eu
printf '%s\n' "$*" >>"$CALLS"
case "$1 $2" in
  'tab rename'|'tab create') exit 0 ;;
  'agent start')
    [ "$SCENARIO" != success ] || exit 0
    printf '%s\n' "$SCENARIO" >&2
    exit 1 ;;
  'agent get'|'pane get')
    case "$SCENARIO" in
      timeout) state='"launch_pending":true' ;;
      late) state='"agent":"opencode"' ;;
      blocked) state='"agent_status":"blocked"' ;;
      busy) state='"agent":null' ;;
      transport) exit 1 ;;
      malformed) printf 'null\n'; exit 0 ;;
    esac
    printf '{"result":{"%s":{"workspace_id":"wTest","pane_id":"wTest:p1",%s}}}\n' "$1" "$state" ;;
  *) exit 99 ;;
esac
STUB
chmod +x "$HERDR_BIN_PATH"

export SCENARIO
for SCENARIO in success timeout late blocked busy transport malformed; do
  : >"$CALLS"
  sh "$here/../plugin/auto-tabs.sh" 2>"$tmp/errors"
  [ "$(grep -c '^agent start ' "$CALLS")" -eq 1 ]
  grep -Fxq 'agent start agent-wtest --kind opencode --pane wTest:p1 --timeout 90000' "$CALLS"
  case "$SCENARIO" in
    success)
      [ ! -s "$tmp/errors" ]
      [ "$(wc -l <"$CALLS")" -eq 3 ]
      printf 'PASS success\n'
      continue ;;
    timeout) expected='launch pending' ;;
    late) expected='OpenCode detected' ;;
    blocked) expected='agent: blocked' ;;
    busy) expected='launch unconfirmed' ;;
    transport) expected='inspection failed' ;;
    malformed) expected='unexpected inspection response' ;;
  esac
  grep -Fxq 'agent get wTest:p1' "$CALLS"
  grep -Fxq 'pane get wTest:p1' "$CALLS"
  grep -Fq "agent start failed for agent-wtest in wTest:p1: $SCENARIO" "$tmp/errors"
  grep -Fq "$expected" "$tmp/errors"
  printf 'PASS %s\n' "$SCENARIO"
done
