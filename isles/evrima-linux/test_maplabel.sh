#!/bin/bash
# test_maplabel.sh - browserMapLabel: the list text and the launch line change together, or not at all.
# Runs the REAL lines lifted from the wrapper (the plane read, the label block, the exec line), never a copy.
#   bash isles/evrima-linux/test_maplabel.sh [wrapper]      needs jq (JQ_BIN, default jq)
set -u
W="${1:-$(dirname "$0")/start-evrima.sh}"; export JQ="${JQ_BIN:-jq}"; N=0; F=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
lift() { sed -n "$1" "$W"; }
{
    echo 'log() { echo "LOG $*"; }; warn() { echo "WARN $*"; }'
    lift '/^cj() /p;/^c_has() /p;/^c_str() /p'
    echo 'CFG_MapName="Gateway"; BROWSER_MAP_LABEL=""'
    lift '/c_has server_settings mapName /p;/^    BROWSER_MAP_LABEL=/p'
    lift '/^BROWSER_MAP=/,/^fi$/p'
    echo "GI='MapName={{MapName}}'"
    lift "/^GI=.*{{MapName}}/p"
    echo 'echo "INI $GI"; GAME_PORT=7777; EXTRA_ARGS=(); EOS_ID=i; EOS_SECRET=s'
    lift '/^exec "\$GAME_BINARY"/,$p'
} > "$T/run.sh"
printf '#!/bin/bash\nfor a in "$@"; do echo "ARG $a"; done\n' > "$T/game"; chmod +x "$T/game"
boot() { CANON="{\"config\":{\"server_settings\":$1}}" GAME_BINARY="$T/game" bash "$T/run.sh" 2>&1; }
ok() { N=$((N+1)); if [ "$2" = "$3" ]; then echo "  [PASS] $1"; else F=$((F+1)); echo "  [FAIL] $1 (got: $2, want: $3)"; fi; }
MAP=/Game/TheIsle/Maps/Game/Gateway/Gateway
case_() { # label, settings, ini text, first game argument, words the log must hold
    local O; O=$(boot "$2"); ok "$1: list text" "$(sed -n 's/^INI MapName=//p' <<<"$O")" "$3"
    ok "$1: first launch argument" "$(sed -n 's/^ARG //p' <<<"$O" | head -1)" "$4"
    [ -z "$5" ] || ok "$1: said" "$(grep -c "$5" <<<"$O")" 1
}
case_ "off"            '{"mapName":"Gateway"}'                                   Gateway        -QueryPort=7777 ""
case_ "empty"          '{"mapName":"Gateway","browserMapLabel":""}'              Gateway        -QueryPort=7777 ""
case_ "null"           '{"mapName":"Gateway","browserMapLabel":null}'            Gateway        -QueryPort=7777 ""
case_ "on"             '{"mapName":"Gateway","browserMapLabel":"PrimalHosted"}'  PrimalHosted   "$MAP"          "server list Map text"
case_ "on, brackets"   '{"mapName":"Gateway","browserMapLabel":"Gateway (PH)"}'  "Gateway (PH)" "$MAP"          "server list Map text"
case_ "two lines"      '{"mapName":"Gateway","browserMapLabel":"a\nb=1"}'        Gateway        -QueryPort=7777 REFUSED
case_ "33 characters"  "{\"browserMapLabel\":\"$(printf 'A%.0s' $(seq 33))\"}"   Gateway        -QueryPort=7777 REFUSED
case_ "a pipe"         '{"browserMapLabel":"Gate|way"}'                          Gateway        -QueryPort=7777 REFUSED
case_ "a number"       '{"browserMapLabel":5}'                                   Gateway        -QueryPort=7777 REFUSED
case_ "another map"    '{"mapName":"Isla_Spiro","browserMapLabel":"PrimalHosted"}' Isla_Spiro   -QueryPort=7777 IGNORED
echo "$((N-F)) passed, $F failed"; [ "$N" -ge 26 ] && [ "$F" = 0 ]
