#!/bin/bash
# Behaviour test for the server speed line start-evrima.sh renders from mod_settings.serverFps (the plane's pick):
#   Engine.ini [ConsoleVariables] t.MaxFPS=60, no line at 30, and nothing touched while the owner's switch is off.
# Runs the REAL lines lifted from the shipping wrapper, never a copy of them.
#   bash isles/evrima-linux/test_serverfps.sh [wrapper]
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
WRAPPER="${1:-$HERE/start-evrima.sh}"
PASS=0; FAIL=0
ok()  { if eval "$2"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "  FAIL $1"; fi; }
BLOCK=$(awk 'index($0,"# Server speed: mod_settings.serverFps")==1{on=1} on{print} on && $0=="fi"{exit}' "$WRAPPER")
[ -n "$BLOCK" ] || { echo "FAIL anchor not found: the server speed block"; exit 1; }
log()  { echo "[primal] $*"; }
warn() { echo "[primal] WARN: $*"; }
# Stand-ins for the wrapper's canonical-config readers: MS_FPS holds this case's value, MS_HAS whether it is served.
c_has() { [ "$1" = "mod_settings" ] && [ "$2" = "serverFps" ] && [ "${MS_HAS:-0}" = "1" ]; }
c_str() { printf '%s' "${MS_FPS:-}"; }
T=$(tr -d '\r' < "$HERE/Engine.ini.tmpl")
HAND=${T/"wp.Runtime.EnableServerStreamingOut=1"/"wp.Runtime.EnableServerStreamingOut=1"$'\n'"T.maxfps = 60"}
count() { grep -ciE '^[[:space:]]*t\.maxfps[[:space:]]*=' <<<"$1"; }
cvars() { awk '/^\[ConsoleVariables\]/{on=1; next} /^\[/{on=0} on' <<<"$1"; }
run() { # $1 served, $2 value, [$3 template], [$4 block]
    MS_HAS="$1"; MS_FPS="$2"; ENG="${3:-$T}"
    OUT=$(eval "${4:-$BLOCK}" 2>&1; printf '\x1e%s' "$ENG")
    ENG_OUT="${OUT#*$'\x1e'}"; LOG_OUT="${OUT%%$'\x1e'*}"
}
ok "the template itself has no speed line and one section" '[ "$(count "$T")" = 0 ] && [ "$(grep -c "^\[ConsoleVariables\]" <<<"$T")" = 1 ] && [ "$(count "$HAND")" = 1 ]'
run 1 60
ok "60: the line is in [ConsoleVariables], once" '[ "$(cvars "$ENG_OUT" | grep -cx "t.MaxFPS=60")" = 1 ] && [ "$(count "$ENG_OUT")" = 1 ]'
ok "60: nothing else changed" '[ "$(grep -vx "t.MaxFPS=60" <<<"$ENG_OUT")" = "$T" ]'
ok "60: the boot says it" 'grep -q "server speed 60" <<<"$LOG_OUT"'
run 1 60 "$HAND"
ok "60 over a hand-set line: one line" '[ "$(count "$ENG_OUT")" = 1 ] && grep -qx "t.MaxFPS=60" <<<"$ENG_OUT"'
run 1 30
ok "30: untouched, and said" '[ "$ENG_OUT" = "$T" ] && grep -q "server speed 30" <<<"$LOG_OUT"'
run 1 30 "$HAND"
ok "30 over a hand-set 60: the line goes, nothing else" '[ "$ENG_OUT" = "$T" ]'
run 0 "" "$HAND"
ok "switch off (field not served): a hand-set line stays, nothing is said" '[ "$ENG_OUT" = "$HAND" ] && [ -z "$LOG_OUT" ]'
for v in 45 0 abc "" 600 "60 x"; do
    run 1 "$v" "$HAND"
    ok "'$v' is refused: untouched, and said" '[ "$ENG_OUT" = "$HAND" ] && grep -q "SKIPPED server speed" <<<"$LOG_OUT"'
done
run 1 60 "${T/\[ConsoleVariables\]/[SomethingElse]}"
ok "no [ConsoleVariables]: said, and nothing added" '[ "$(count "$ENG_OUT")" = 0 ] && grep -qF "no [ConsoleVariables] section - server speed stays 30" <<<"$LOG_OUT"'
L_BLOCK=$(grep -n '^# Server speed: mod_settings.serverFps' "$WRAPPER" | cut -d: -f1); L_MOD=$(grep -n 'no Primal session block (mod disabled' "$WRAPPER" | cut -d: -f1); L_W=$(grep -n '> "$CONFIG_DIR/Engine.ini"' "$WRAPPER" | head -1 | cut -d: -f1)
ok "it comes after the mod branch and before Engine.ini is written" '[ "$L_BLOCK" -gt "$L_MOD" ] && [ "$L_W" -gt "$L_BLOCK" ]'
# Planted faults: the same checks on a broken block must see it.
BAD=${BLOCK/'"t.MaxFPS=60"}'/'"t.MaxFPS=30"}'}
run 1 60 "$T" "$BAD"; ok "PLANTED the wrong number is seen" '[ "$BAD" != "$BLOCK" ] && ! grep -qx "t.MaxFPS=60" <<<"$ENG_OUT"'
BAD=${BLOCK/'if c_has mod_settings serverFps; then'/'if true; then MS_FPS=30'}
run 0 "" "$HAND" "$BAD"; ok "PLANTED a switched-off server whose line is touched is seen" '[ "$BAD" != "$BLOCK" ] && [ "$ENG_OUT" != "$HAND" ]'
[ "$FAIL" = 0 ] && echo "PASS $PASS passed, 0 failed" || { echo "FAIL $PASS passed, $FAIL failed"; exit 1; }
