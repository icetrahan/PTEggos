#!/bin/bash
# test_carryforward.sh - an operator's own pak keys outlive a clean game exit, which deletes Engine.ini (#3409).
# Egg 40's test_carryforward.ps1 on this wrapper. Runs the REAL lines lifted from the wrapper, never a copy.
#   bash isles/evrima-linux/test_carryforward.sh [wrapper]
set -u
W="${1:-$(dirname "$0")/start-evrima.sh}"; N=0; F=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
sed -n '/^    PAK_MANAGED=" apitoken/,/^    # Idempotent: strip any existing copy/p' "$W" > "$T/block.sh"
[ "$(wc -l < "$T/block.sh")" -gt 20 ] || { echo "test_carryforward: NOT RUN - the block was not found in $W"; exit 2; }
SEC='[/Game/TheIsle/Core/Session/BP_TIGameSession.BP_TIGameSession_C]'
CONFIG_DIR="$T/cfg"; PRIM="$T/_primal"; LIVE="$CONFIG_DIR/Engine.ini"; COPY="$PRIM/engine-carry.ini"
PAK_EXTRA_ORDER=(BodySweepOn AIMaxCount)
warn() { WARNED="$*"; }

volume() { rm -rf "$CONFIG_DIR" "$PRIM"; mkdir -p "$CONFIG_DIR" "$PRIM"; }
live() { printf '%s\n' "$@" > "$LIVE"; }
boot() { # one boot of the block; what the game would read, and what the console says
    SESS_BLOCK=""; CARRY_NOTE=""; CARRIED=""; WARNED=""
    # shellcheck disable=SC1091
    . "$T/block.sh"
    KEYS="${SESS_BLOCK%$'\n'}"; KEYS="${KEYS//$'\n'/ }"
}
ok() { # $1 label, $2 got, $3 want
    N=$((N+1)); if [ "$2" = "$3" ]; then echo "  [PASS] $1"; else F=$((F+1)); echo "  [FAIL] $1 (got: $2, want: $3)"; fi
}
said() { # $1 label, $2 the words the console must hold
    case "$CARRY_NOTE" in *"$2"*) ok "$1" said said ;; *) ok "$1" "$CARRY_NOTE" "...$2..." ;; esac
}
copied() { local c=""; [ -f "$COPY" ] && c=$(<"$COPY"); echo "${c//$'\n'/ }"; }

volume; live '[SystemSettings]' 'PlayersRate=3' '' "$SEC" 'ApiToken=made-up' 'PollURL=https://old.invalid/v1/commands/text' \
    'aimaxcount=7' 'SpeciesCapList=Stegosaurus:1' 'CmdBudget = 25 ' 'WireVersion=2' 'WireVersion=9' '; Note=1' '' '[Core.Log]' 'PrimalModLogging=Verbose'
boot
ok "the operator's keys are kept, the first copy of each, and none of ours, of another section or the old PollURL" "$KEYS" "CmdBudget=25 WireVersion=2"
said "the console names the keys, not their values" "carried forward 2 hand-set pak key(s): CmdBudget, WireVersion"
ok "the second copy holds exactly those (never the server's key)" "$(copied)" "$SEC CmdBudget=25 WireVersion=2"

rm -f "$LIVE"; boot
ok "after a clean exit deleted the file: both keys are back" "$KEYS" "CmdBudget=25 WireVersion=2"
said "...and the console says where from" "is MISSING at boot (a clean game exit deletes it) - carried forward 2 hand-set pak key(s) from _primal/engine-carry.ini: CmdBudget, WireVersion"
boot
ok "...and after a second clean exit in a row" "$KEYS" "CmdBudget=25 WireVersion=2"

live '[Core.Log]' 'LogInit=off'; boot
ok "a file without our section (a boot with the mod off): both keys come from the copy" "$KEYS" "CmdBudget=25 WireVersion=2"
said "...and it is said" "has no pak section - carried forward 2"

live "$SEC" 'ApiToken=made-up'; boot
ok "keys the operator cleared in the live file do not come back" "$KEYS" ""
said "...and it is said" "carry-forward ran, no hand-set pak keys present"
ok "...and the copy is emptied" "$(copied)" "$SEC"
rm -f "$LIVE"; boot
said "an emptied copy reads as none hand-set, not as no copy" "carried forward 0 hand-set pak key(s) from _primal/engine-carry.ini: none"

volume; boot
ok "a first boot has nothing to carry" "$KEYS" ""
said "...and says so" "and there is no _primal/engine-carry.ini - no hand-set pak key could be carried"

volume; printf '%s\r\nCmdBudget=25\r\n' "$SEC" > "$LIVE"; boot
ok "a file with Windows line ends: no stray character in the value" "$KEYS" "CmdBudget=25"

echo "test_carryforward: $((N-F)) passed, $F failed"; [ "$N" -ge 15 ] && [ "$F" = 0 ]
