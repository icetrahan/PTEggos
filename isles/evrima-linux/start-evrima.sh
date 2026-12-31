#!/bin/bash
# Primal - The Isle: Evrima startup wrapper (LINUX / node 1, standard Wings).
#
# The Linux sibling of egg 40's start-evrima.ps1 (isles/evrima-windows-feathers).
# Each boot: self-update -> jq -> CANONICAL CONFIG from the data plane ->
# SteamCMD -> PATCH THE STOCK BINARY (binary lane as fallback) -> RENDER
# Game.ini/Engine.ini FROM THE PLANE -> pak from R2 -> launch. Game.ini and the
# pak's Engine.ini section are DERIVED artifacts regenerated every boot; the
# customer edits the PANEL, never the file and no longer the egg variables.
#
# HARD DIFFERENCES FROM THE WINDOWS EGG, each deliberate:
#
#   * BINARY: the stock binary SteamCMD installs is patched in place every boot
#     by our pattern patcher (`patch_worker.py` + `patches_linux.json`, the
#     Linux voice tool on R2), so a game update needs no new binary from us.
#     When that cannot run, the fallback is the modded binary from the
#     product's lane at binaries.primalhosted.com (the same bytes, made
#     upstream by the same patcher), never the game community's backend
#     (#2337). The vanilla binary is NEVER launched - Ice's rule.
#   * NO SIGBYPASS LANE. On Windows the mod pak needs dsound.dll +
#     UniversalSigBypasser.asi or the engine refuses unsigned paks. On Linux the
#     two patched sites ARE the signature bypass, which is the other half of why
#     vanilla is forbidden. Vanilla + our pak is untested and stays that way.
#   * QUERY PORT == GAME PORT, BAKED. There is no QUERY_PORT variable on this
#     egg on purpose (Ice, 2026-08-04, from the warphosting listing work). Both
#     working Linux references run -QueryPort == Port; the one clone that split
#     them dropped off the community list until corrected.
#   * PORTS ARE EGG VARIABLES, not feathers SERVER_PORT_1/_2 injections -
#     standard Linux Wings only injects SERVER_PORT. QUEUE_PORT/RCON_PORT
#     default to game+1 / game+2.
#
# Settings, since 2026-09-05 (`egg42-parity-0905`) - and this is the whole point
# of that change:
#   1. DEFAULTS (below)              FIRST-BOOT FALLBACK ONLY, byte-matched to
#                                    egg 40's and to the plane's CONFIG_DEFAULTS
#   2. THE DATA PLANE                >> THE SINGLE SOURCE OF TRUTH.
#                                    `GET /v1/boot-config`, keyed by PHSK_KEY,
#                                    cached to _primal/boot-config.cache.json so
#                                    a plane outage cannot stop a boot
#   3. EGG VARIABLES ($ENV)          BOOTSTRAP ONLY (PHSK_KEY, ports,
#                                    AUTO_UPDATE, ENABLE_PRIMAL_MOD, ...). The
#                                    customer settings among them are NO LONGER
#                                    READ and the wrapper says so if one is set.
#   4. server-config.json overlay    NOT SUPPORTED here - see the render section.
#
#   THIRD HARD DIFFERENCE FROM EGG 40 (below) USED TO BE "config comes from egg
#   variables". It does not any more: this egg was the ONLY Evrima or Legacy egg
#   that never called /v1/boot-config, so all 42 of the panel's canonical fields
#   saved green and changed nothing here (#1101/#1799 shape, platform dimension).

# PRIMAL_ROOT exists for OFF-BOX TESTS ONLY (render-only smoke); production
# is always /home/container.
ROOT="${PRIMAL_ROOT:-/home/container}"
cd "$ROOT" || exit 1
export TZ=${TZ:-UTC}

log()  { echo "[primal] $*"; }
warn() { echo "[primal] WARN: $*" >&2; }
# ⛔ An exit that leaves the server down goes through `refuse` (below), which
# tells the data plane. `die` tells nobody.
die()  { echo "[primal] FATAL: $*" >&2; exit 1; }

# Normalize 0/1/true/false/yes/on -> True|False (egg 40 renders capitalized).
to_bool() { # $1 = raw, $2 = fallback (already True/False)
    local v; v=$(echo "${1:-}" | tr '[:upper:]' '[:lower:]')
    case "$v" in
        1|true|yes|on)  echo "True"  ;;
        0|false|no|off) echo "False" ;;
        *)              echo "$2"    ;;
    esac
}
env_or() { # $1 = value, $2 = fallback
    if [ -n "${1:-}" ]; then echo "$1"; else echo "$2"; fi
}
md5_of() { [ -f "$1" ] && md5sum "$1" | awk '{print $1}' || echo ""; }
sha256_of() { [ -f "$1" ] && sha256sum "$1" | awk '{print $1}' || echo ""; }

# Manifest field extraction (no jq/python in the image; same grep pattern the
# proven entrypoints use). Arrays stay index-aligned because grep -o preserves
# document order.
m_field()  { grep -o "\"$2\" *: *\"[^\"]*\"" <<<"$1" | head -1 | sed 's/.*: *"//; s/"$//'; }
m_fields() { grep -o "\"$2\" *: *\"[^\"]*\"" <<<"$1" | sed 's/.*: *"//; s/"$//'; }

PRIM="$ROOT/_primal"
GAME_BINARY="$ROOT/TheIsle/Binaries/Linux/TheIsleServer-Linux-Shipping"
CONFIG_DIR="$ROOT/TheIsle/Saved/Config/LinuxServer"
PAKS_DIR="$ROOT/TheIsle/Content/Paks"
R2_BASE="https://pub-fb6fdcc2ce914775ba41c9813f80dc10.r2.dev"
mkdir -p "$PRIM" "$CONFIG_DIR"

# ---------------------------------------------------------------------------
# THE SERVER KEY, TRIMMED ONCE, USED EVERYWHERE (egg 40 lineage, #436/#411).
# Extract by shape (phsk_ + 48 hex); whatever surrounds it is discarded. Falls
# back to the trimmed raw value so a future key-format change degrades to
# today's behaviour instead of silently blanking the token. Never log the
# value - lengths only.
# ---------------------------------------------------------------------------
PHSK_RAW="${PHSK_KEY:-}"
PHSK=$(echo -n "$PHSK_RAW" | grep -oE 'phsk_[0-9a-fA-F]{48}' | head -1)
[ -z "$PHSK" ] && PHSK=$(echo -n "$PHSK_RAW" | tr -d '[:space:]')
log "phsk key: rawLen=${#PHSK_RAW} finalLen=${#PHSK}"

# ===========================================================================
# SELF-UPDATE: the wrapper (and the two .tmpl files) pull themselves from R2.
# Port of the live Windows wrapper's lane (primal-wrapper-evrima v1); Linux
# reads its own key. The egg's INSTALL script materialises these files exactly
# once, so without this lane every wrapper change is a fleet walk.
#
# BLAST RADIUS: a broken wrapper is a server that does not start, fleet-wide,
# because they all read one manifest. Hence: sha256 verified before anything is
# placed, every .sh is parse-checked (bash -n) before it may replace a live
# file, the outgoing wrapper is kept as start-evrima.sh.prev, and ANY failure
# logs and continues booting on the current version. PRIMAL_WRAPPER_PIN holds
# one server on one version; PRIMAL_WRAPPER_AUTOUPDATE=0 turns the lane off.
# RE-EXEC: if this file itself changed we exec the new copy, marked with
# PRIMAL_WRAPPER_REEXEC=1 so it runs at most once per boot and cannot loop.
# ===========================================================================
WRAP_SELF="$PRIM/start-evrima.sh"
WRAP_VER_FILE="$PRIM/primal-wrapper.version"
if [ "${PRIMAL_WRAPPER_REEXEC:-}" = "1" ]; then
    log "wrapper: running the freshly-pulled copy (re-exec); update lane skipped"
elif [ "${PRIMAL_WRAPPER_AUTOUPDATE:-1}" = "0" ]; then
    log "wrapper: self-update DISABLED for this server (PRIMAL_WRAPPER_AUTOUPDATE=0)"
else
    WRAP_MANIFEST_URL=$(env_or "${PRIMAL_WRAPPER_MANIFEST:-}" "$R2_BASE/primal-wrapper-evrima-linux/latest.json")
    WM=$(curl -fsS --max-time 20 "$WRAP_MANIFEST_URL" 2>/dev/null)
    if [ -z "$WM" ]; then
        log "wrapper: manifest unreachable ($WRAP_MANIFEST_URL) - continuing on the current version"
    else
        WM_VER=$(m_field "$WM" version)
        PIN=$(echo -n "${PRIMAL_WRAPPER_PIN:-}" | tr -d '[:space:]')
        if [ -n "$PIN" ] && [ "$PIN" != "$WM_VER" ]; then
            log "wrapper: PINNED to '$PIN', manifest offers '$WM_VER' - not updating"
        else
            mapfile -t W_NAMES < <(m_fields "$WM" name)
            mapfile -t W_URLS  < <(m_fields "$WM" url)
            mapfile -t W_SHAS  < <(m_fields "$WM" sha256)
            NEED_IDX=()
            for i in "${!W_NAMES[@]}"; do
                DST="$PRIM/${W_NAMES[$i]}"
                if [ ! -f "$DST" ] || [ "$(sha256_of "$DST")" != "$(echo "${W_SHAS[$i]}" | tr 'A-F' 'a-f')" ]; then
                    NEED_IDX+=("$i")
                fi
            done
            if [ "${#NEED_IDX[@]}" -eq 0 ]; then
                log "wrapper: up to date (v$WM_VER, ${#W_NAMES[@]} file(s) sha-verified in place)"
            else
                log "wrapper: updating ${#NEED_IDX[@]}/${#W_NAMES[@]} file(s) -> v$WM_VER ..."
                STAGE="$PRIM/wrapper-stage"
                rm -rf "$STAGE"; mkdir -p "$STAGE"
                OK=1
                for i in "${NEED_IDX[@]}"; do
                    TMPF="$STAGE/${W_NAMES[$i]}"
                    curl -fsS --max-time 120 -o "$TMPF" "${W_URLS[$i]}" 2>/dev/null
                    SHA=$(sha256_of "$TMPF")
                    if [ "$SHA" != "$(echo "${W_SHAS[$i]}" | tr 'A-F' 'a-f')" ]; then
                        log "wrapper: sha256 MISMATCH on ${W_NAMES[$i]} (got ${SHA:0:16}) - discarding this update"
                        OK=0; break
                    fi
                    # The check the other lanes do not need: a shell file that does
                    # not parse would brick this server, and every other one.
                    case "${W_NAMES[$i]}" in *.sh)
                        if ! bash -n "$TMPF" 2>/dev/null; then
                            log "wrapper: ${W_NAMES[$i]} FAILED bash -n parse - discarding this update"
                            OK=0; break
                        fi ;;
                    esac
                done
                if [ "$OK" != "1" ]; then
                    log "wrapper: update REJECTED - continuing on the current version"
                else
                    SELF_CHANGED=0
                    for i in "${NEED_IDX[@]}"; do
                        DST="$PRIM/${W_NAMES[$i]}"
                        if [ "${W_NAMES[$i]}" = "start-evrima.sh" ] && [ -f "$DST" ]; then
                            cp -f "$DST" "$DST.prev" 2>/dev/null
                            SELF_CHANGED=1
                        fi
                        mv -f "$STAGE/${W_NAMES[$i]}" "$DST"
                        log "wrapper: placed ${W_NAMES[$i]}"
                    done
                    echo "$WM_VER" > "$WRAP_VER_FILE"
                    if [ "$SELF_CHANGED" = "1" ]; then
                        log "wrapper: this script was replaced - restarting into v$WM_VER"
                        export PRIMAL_WRAPPER_REEXEC=1
                        exec bash "$WRAP_SELF"
                    fi
                fi
                rm -rf "$STAGE"
            fi
        fi
    fi
fi

# ===========================================================================
# THE JSON PARSER. `_primal/jq`, pinned by sha256, fetched from OUR R2.
#
# WHY A BINARY AND NOT A grep IDIOM. `m_field` above is fine for a flat
# manifest of quoted strings. `/v1/boot-config` is not that: it is a NESTED
# document whose values are numbers, booleans and ARRAYS OF STRINGS, and one of
# those arrays is `adminSteamIds`. A half-parser that silently misreads it is
# the #1101 shape with the safety off - and this wrapper already refuses to
# hand-parse `server-config.json` for exactly that reason, a refusal that would
# be a lie if the canonical config were hand-parsed two hundred lines later.
#
# NOT GitHub at boot. The release is verified ONCE, by hand, against jqlang's
# own sha256sum.txt, and the artifact is then mirrored into the SAME R2 bucket
# the wrapper, the pak and the mod binary already come from. A boot must not
# gain a new third-party dependency.
#
# x86_64 only - the static build is arch-specific and every node is amd64. On
# anything else we do not guess: HAVE_JQ stays 0 and the ladder below says so.
# ===========================================================================
JQ="$PRIM/jq"
JQ_VERSION="1.7.1"
JQ_SHA256="5942c9b0934e510ee61eb3e30273f1b3fe2590df93933a93d7c58b81d19c8ff5"
JQ_URL="$R2_BASE/primal-wrapper-evrima-linux/jq/$JQ_VERSION/jq-linux-amd64"
HAVE_JQ=0
if [ "$(uname -m)" != "x86_64" ]; then
    warn "jq: architecture $(uname -m) is not x86_64 - the pinned static build does not apply here."
elif [ -f "$JQ" ] && [ "$(sha256_of "$JQ")" = "$JQ_SHA256" ]; then
    chmod +x "$JQ" 2>/dev/null
else
    log "jq: fetching v$JQ_VERSION (pinned sha256 ${JQ_SHA256:0:16}...) ..."
    JQ_TMP="$PRIM/.jq.download"
    rm -f "$JQ_TMP"
    curl -fsS --max-time 120 -o "$JQ_TMP" "$JQ_URL" 2>/dev/null
    JQ_GOT=$(sha256_of "$JQ_TMP")
    if [ "$JQ_GOT" = "$JQ_SHA256" ]; then
        chmod +x "$JQ_TMP"; mv -f "$JQ_TMP" "$JQ"
        log "jq: installed v$JQ_VERSION"
    else
        rm -f "$JQ_TMP"
        warn "jq: sha256 MISMATCH or download failed (got '${JQ_GOT:0:16}') - NOT installed."
    fi
fi
# Rule 13: the download's own success is not evidence the parser WORKS. Ask the
# binary itself, and only then claim we have one.
if [ -x "$JQ" ] && "$JQ" --version >/dev/null 2>&1; then
    HAVE_JQ=1
    log "jq: ready ($("$JQ" --version 2>/dev/null))"
else
    warn "jq: NOT AVAILABLE - canonical config cannot be parsed on this boot."
fi

# ===========================================================================
# CANONICAL CONFIG - fetched from the data plane (Ice's ruling, 2026-08-10).
#
# THIS IS THE SINGLE SOURCE OF TRUTH. It supersedes DECISIONS #24/#356, under
# which egg VARIABLES were canonical - which is what this wrapper did until
# 2026-09-05.
#
# WHAT WAS ACTUALLY BROKEN (measured 2026-09-05, `egg42-parity-0905`). The panel
# stopped writing Ptero egg variables on 2026-08-10: it renders `CANON_FIELDS`
# and writes the DATA PLANE (`primal_billing` `lib/canonical-config.ts`,
# `app/api/panel/servers/[id]/config/route.ts`). `CanonEdition` is
# "evrima"|"legacy" with NO platform dimension, so a LINUX Evrima server is
# served all 42 fields. This wrapper read none of them: every one of those 42
# controls returned a green 200 and changed nothing on the server - the
# #1101/#1799 shape, one dimension over. Egg 40 (Windows) and egg 41 (Legacy)
# both call this endpoint; egg 42 was the only one that never did.
#
# THE FAIL-SAFE LADDER, AND ALL THREE RUNGS MUST STAY DISTINGUISHABLE.
# A server MUST boot when the plane is unreachable, but it must NEVER quietly
# render something other than what the owner saved. Hard rule 13: a skip is not
# a success, and an unconfigured boot with a clean log is a server with NO
# ADMINS. Each rung prints its own sentence and none of them says "ok".
#   1. FETCHED  -> render it, and cache it as last-known-good
#   2. CACHED   -> plane unreachable; render the cache and SAY how old it is
#   3. DEFAULTS -> no plane, no cache (first boot only); render defaults and SHOUT
# ===========================================================================
BOOT_CACHE="$PRIM/boot-config.cache.json"
CFG_SOURCE="defaults"
CANON=""
DATA_BASE=$(env_or "${PRIMAL_DATA_BASE:-}" "https://data.primalhosted.com")
DATA_BASE="${DATA_BASE%/}"

if [ "$HAVE_JQ" != "1" ]; then
    warn "config: no JSON parser - cannot fetch canonical config."
elif [ -z "$PHSK" ]; then
    log "config: no PHSK_KEY - cannot fetch canonical config"
else
    CANON_RAW=$(curl -fsS --max-time 20 -H "Authorization: Bearer $PHSK" \
        "$DATA_BASE/v1/boot-config" 2>/dev/null)
    # A 200 whose body is not the document we asked for is not a success
    # (rule 13). Require it to PARSE and to carry `config` before believing it.
    if [ -n "$CANON_RAW" ] && printf '%s' "$CANON_RAW" | "$JQ" -e 'has("config")' >/dev/null 2>&1; then
        CANON="$CANON_RAW"
        CFG_SOURCE="fetched"
        # Cache only a FETCH. Writing the cache on any other path would let a
        # degraded boot overwrite the last known-good with something worse.
        if ! printf '%s' "$CANON" > "$BOOT_CACHE" 2>/dev/null; then
            warn "config: could not write the boot-config cache"
        fi
    elif [ -f "$BOOT_CACHE" ] && "$JQ" -e 'has("config")' < "$BOOT_CACHE" >/dev/null 2>&1; then
        CANON=$(cat "$BOOT_CACHE")
        CFG_SOURCE="cache"
        CACHE_AGE_MIN=$(( ( $(date -u +%s) - $(stat -c %Y "$BOOT_CACHE" 2>/dev/null || echo 0) ) / 60 ))
        echo ""
        log "*** DATA PLANE UNREACHABLE - RENDERING FROM CACHE ***"
        log "    cache written ${CACHE_AGE_MIN} min ago (updatedAt=$(printf '%s' "$CANON" | "$JQ" -r '.updatedAt // "null"'))"
        log "    ANY PANEL CHANGE SINCE THEN IS NOT APPLIED ON THIS BOOT."
        echo ""
    elif [ -f "$BOOT_CACHE" ]; then
        warn "config: *** CACHE PRESENT BUT UNREADABLE - falling through to defaults ***"
    else
        log "config: plane unreachable and no cache"
    fi
fi

if [ -z "$CANON" ]; then
    echo ""
    log "*** NO CANONICAL CONFIG AND NO CACHE - THIS SERVER IS UNCONFIGURED ***"
    log "    Booting on built-in defaults: NO ADMINS, NO VIPs, default dino roster."
    log "    Expected only on a server's FIRST boot. Otherwise the plane or the key is wrong."
    echo ""
fi
log "config: canonical config source=$CFG_SOURCE"

# Read the canonical document. Every reader prints NOTHING when the field is
# absent, so each call site can use the same "apply only when the block carries
# it" test - a plane that ships a NEW field before this wrapper knows about it
# can never blank an old one.
cj()     { printf '%s' "$CANON" | "$JQ" -r "$1" 2>/dev/null; }
c_has()  { [ -n "$CANON" ] && printf '%s' "$CANON" | "$JQ" -e --arg f "$2" ".config.$1 | type == \"object\" and has(\$f)" >/dev/null 2>&1; }
c_str()  { cj ".config.$1.$2 // empty"; }
c_bool() { cj "if .config.$1.$2 then \"True\" else \"False\" end"; }
c_list() { cj ".config.$1.$2 // [] | .[]? | tostring"; }
c_count(){ cj ".config.$1.$2 // [] | length"; }

# #1097 - the seat cap. The plane REFUSES an over-cap write, but it can only
# CLAMP on read (a server must boot), so it reports what it clamped. Never let
# that pass silently: a player count the owner did not choose is exactly the
# "saved, but not what you asked for" class this whole lane exists to kill.
if [ -n "$CANON" ]; then
    while IFS= read -r CL; do
        [ -z "$CL" ] && continue
        log "config: *** CLAMPED BY ENTITLEMENT: $CL (your plan's limit)"
    done < <(cj '.clamped // [] | .[] | "\(.key).\(.field) stored=\(.stored) -> applied=\(.applied)"')
    # The roster filter is something the plane CHANGED on the way out. Rule 13 -
    # report it here too, not only in the plane's own log.
    RF=$(cj '.rosterFiltered.dropped // [] | join(",")')
    [ -n "$RF" ] && log "config: *** BROKEN SPECIES REMOVED BY THE PLANE: $RF (they cannot be enabled)"
fi

# ---------------------------------------------------------------------------
# THE BINARY LANE'S BASE URL: the product's own lane (repo primal_binaries).
# No other host is a fallback (#2337). The log says every boot which host is
# used and whether it came from an egg variable or this default.
# ---------------------------------------------------------------------------
if [ -n "${PRIMAL_BINARY_BASE:-}" ]; then BINARY_BASE_SOURCE="egg variable"; else BINARY_BASE_SOURCE="built-in default"; fi
PRIMAL_BINARY_BASE=$(env_or "${PRIMAL_BINARY_BASE:-}" "https://binaries.primalhosted.com")
PRIMAL_BINARY_BASE="${PRIMAL_BINARY_BASE%/}"

# ---------------------------------------------------------------------------
# NO "MAY THIS SERVER START" GATE AND NO STARTUP REPORT TO ANOTHER BACKEND
# (#2337, #2342). A customer's boot depends only on the product's own services,
# and no other service's key sits on a customer volume. A product gate, if one
# is ever needed, belongs on the product's registry, keyed by the server's
# own phsk_ key.
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# A REFUSED START IS REPORTED. Every exit below that leaves this server down
# goes through `refuse`: it prints the FATAL line, then tells the data plane
# with the server's OWN key (POST /v1/boot-report, stage "start"), and the
# plane pages from that row. The plane's internal key never sits on a customer
# volume (#1064).
#
# Bounded and best effort: an unreachable plane must not turn a refusal into a
# hang. The log says which of "RECORDED" / "NOT reported" happened, and a 200
# is believed only when its body says recorded (rule 13).
#
# The marker lets the next boot that DOES launch say so, which clears the
# page. A server that never refused sends nothing.
# ---------------------------------------------------------------------------
REFUSED_MARK="$PRIM/boot-refused.pending"
START_REPORT=""

report_start() { # $1 = true|false, $2 = code, $3 = reason, $4 = attempts; 0 only when the plane recorded it
    local ok="$1" code="$2" tries="${4:-1}" reason body resp http n=0
    if [ -z "$PHSK" ]; then START_REPORT="no PHSK_KEY"; return 1; fi
    # The reason is prose built from paths and egg variables: keep printable
    # ASCII and drop the two characters that would end a JSON string.
    reason=$(printf '%s' "${3:-}" | tr -d '"\\' | tr -c '\40-\176' ' ' | cut -c1-480)
    if [ "$ok" = "true" ]; then
        body='{"stage":"start","game":"evrima","platform":"linux","ok":true}'
    else
        body="{\"stage\":\"start\",\"game\":\"evrima\",\"platform\":\"linux\",\"ok\":false,\"code\":\"${code}\",\"reason\":\"${reason}\"}"
    fi
    while [ "$n" -lt "$tries" ]; do
        n=$((n + 1))
        resp=$(curl -sS --max-time 10 -w '\n%{http_code}' -X POST \
            -H "Authorization: Bearer $PHSK" -H "Content-Type: application/json" \
            -d "$body" "$DATA_BASE/v1/boot-report" 2>/dev/null)
        http=$(printf '%s' "$resp" | tail -n1)
        if [ "$http" = "200" ] && printf '%s' "$resp" | grep -Eq '"recorded"[[:space:]]*:[[:space:]]*true'; then
            START_REPORT="recorded"; return 0
        fi
        case "$http" in
            ""|000) START_REPORT="no answer from $DATA_BASE" ;;
            200)    START_REPORT="HTTP 200 without recorded:true" ;;
            *)      START_REPORT="HTTP $http" ;;
        esac
        [ "$n" -lt "$tries" ] && sleep 3
    done
    return 1
}

refuse() { # $1 = code (the plane's vocabulary: [a-z0-9_]), rest = the FATAL line
    local code="$1"; shift
    echo "[primal] FATAL: $*" >&2
    if [ "${PRIMAL_RENDER_ONLY:-0}" = "1" ]; then
        warn "start: (render-only) an off-box run reports no refused start"
        exit 1
    fi
    printf '%s %s\n' "$code" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$REFUSED_MARK" 2>/dev/null
    if report_start false "$code" "$*" 2; then
        log "start: this refused start is RECORDED by the data plane ($code) - its alert names this server"
    else
        warn "start: this refused start was NOT reported to the data plane ($START_REPORT) - NOBODY HAS BEEN TOLD. Send support the FATAL line above."
    fi
    exit 1
}

# ---------------------------------------------------------------------------
# STEAMCMD UPDATE (game content + the vanilla binary the mod build is keyed on)
# ---------------------------------------------------------------------------
# A new Isle build is applied by a CLEAN pull (Binaries set aside, steamapps deleted): an in-place
# update can keep booting the old code while `validate` says "up to date", because the appmanifest
# it trusts is stale. So the build last pulled clean is kept in our own file and compared with
# Steam's current evrima build every boot. FORCE_CLEAN_UPDATE=1 forces one with no new build.
branch_buildid() {  # stdin: app_info_print output
    awk -v want="\"$1\"" '
        /"branches"/ { inb = 1 }
        inb && $1 == want { inbr = 1; next }
        inbr && $1 == "\"buildid\"" { gsub(/"/, "", $2); print $2; exit }
        inbr && $1 == "}" { inbr = 0 }'
}
manifest_buildid() { grep -o '"buildid"[[:space:]]*"[0-9]*"' "$1" 2>/dev/null | head -n1 | grep -o '[0-9][0-9]*'; }
# force | new-build = clean pull · current = plain validate · adopt = first boot with this code on
# an install that already matches Steam (no fleet-wide re-download) · unknown = Steam unreadable.
update_plan() {  # force latest clean_bid installed_bid exe_there
    if [ "$1" = "1" ]; then echo force
    elif [ -z "$2" ]; then echo unknown
    elif [ "$3" = "$2" ]; then echo current
    elif [ -z "$3" ] && [ "$4" = "$2" ] && [ "$5" = "1" ]; then echo adopt
    else echo new-build; fi
}
copy_placed_files() {  # files a fresh pull does not bring back are carried over
    [ -d "$1" ] || return 0
    mkdir -p "$2"
    for f in "$1"/*; do
        [ -f "$f" ] || continue
        b=$(basename "$f")
        [ -e "$2/$b" ] || { cp -p "$f" "$2/$b" && printf '%s ' "$b"; }
    done
}

if [ "${AUTO_UPDATE:-1}" != "0" ] && [ -f ./steamcmd/steamcmd.sh ]; then
    BIN_DIR="$ROOT/TheIsle/Binaries"
    BIN_PREV="$ROOT/TheIsle/Binaries.preupdate"
    APPS="$ROOT/steamapps"
    MANIFEST="$APPS/appmanifest_412680.acf"
    CLEAN_MARK="$PRIM/primal-clean-build.txt"
    LATEST=$(./steamcmd/steamcmd.sh +login anonymous +app_info_update 1 +app_info_print 412680 +quit 2>/dev/null | branch_buildid evrima)
    CLEAN_BID=$(head -n1 "$CLEAN_MARK" 2>/dev/null | tr -d '[:space:]')
    EXE_THERE=0; [ -f "$GAME_BINARY" ] && EXE_THERE=1
    PLAN=$(update_plan "${FORCE_CLEAN_UPDATE:-0}" "$LATEST" "$CLEAN_BID" "$(manifest_buildid "$MANIFEST")" "$EXE_THERE")
    log "update: Steam evrima build = ${LATEST:-UNKNOWN} | last clean pull = ${CLEAN_BID:-none} -> $PLAN"
    if [ "$PLAN" = unknown ]; then
        warn "update: Steam's current build could not be read - plain validate only; a new build is NOT force-applied this boot"
    fi
    CLEAN=0; RESTORED=0
    if [ "$PLAN" = force ] || [ "$PLAN" = new-build ]; then
        rm -rf "$BIN_PREV"
        if [ ! -d "$BIN_DIR" ] || mv "$BIN_DIR" "$BIN_PREV"; then
            rm -rf "$APPS"; CLEAN=1
            log "update: clean pull: TheIsle/Binaries set aside, steamapps deleted"
        else
            warn "update: clean pull NOT done - Binaries could not be set aside; plain validate instead"
        fi
    fi
    log "update: validating The Isle: Evrima (412680, evrima)..."
    ./steamcmd/steamcmd.sh +force_install_dir "$ROOT" +login anonymous \
        +app_update 412680 -beta evrima validate +quit
    # SELF-HEAL: corrupt appmanifest / half-written 'downloading' wedges the
    # update so the binary never lands. Only worth a clean re-fetch if Steam is
    # actually reachable (#346: on a dead link the partial is fine).
    if [ ! -f "$GAME_BINARY" ]; then
        if curl -fsS --max-time 10 -o /dev/null "https://steamcdn-a.akamaihd.net" 2>/dev/null; then
            log "update: (self-heal) binary missing after update - deleting TheIsle/Binaries + steamapps and retrying once..."
            rm -rf "$ROOT/TheIsle/Binaries" "$ROOT/steamapps"
            ./steamcmd/steamcmd.sh +force_install_dir "$ROOT" +login anonymous \
                +app_update 412680 -beta evrima validate +quit
        else
            log "update: (self-heal) SKIPPED - Steam unreachable, partial is not corrupt."
        fi
    fi
    INSTALLED=$(manifest_buildid "$MANIFEST")
    if [ "$CLEAN" = 1 ]; then
        if [ -f "$GAME_BINARY" ]; then
            KEPT=$(copy_placed_files "$BIN_PREV/Linux" "$BIN_DIR/Linux")
            log "update: kept across the clean pull: ${KEPT:-nothing}"
            rm -rf "$BIN_PREV"
        elif [ -d "$BIN_PREV" ]; then
            rm -rf "$BIN_DIR"; mv "$BIN_PREV" "$BIN_DIR"; RESTORED=1
            warn "update: FAILED: the clean pull left no server binary - booting the PREVIOUS build; the next restart tries again"
        fi
    elif [ -d "$BIN_PREV" ] && [ -f "$GAME_BINARY" ]; then
        rm -rf "$BIN_PREV"   # left by a boot stopped mid-pull
    fi
    if [ "$PLAN" = adopt ] || { [ "$CLEAN" = 1 ] && [ "$RESTORED" = 0 ] && [ -n "$LATEST" ] && [ "$INSTALLED" = "$LATEST" ] && [ -f "$GAME_BINARY" ]; }; then
        printf '%s\n' "$LATEST" > "$CLEAN_MARK"
    elif [ "$CLEAN" = 1 ] && [ "$RESTORED" = 0 ] && [ -n "$LATEST" ]; then
        warn "update: installed build ${INSTALLED:-none} is not Steam's $LATEST after a clean pull - the next restart pulls clean again"
    fi
    [ -n "$INSTALLED" ] && log "update: installed buildid = $INSTALLED"
else
    log "update: skipped (AUTO_UPDATE=0 or steamcmd missing)"
fi

# The gate is the binary this wrapper launches (#346: check the consumer's own
# path; nothing infers success from the absence of an error).
[ -f "$GAME_BINARY" ] || refuse binary_missing "NO-BOOTABLE-BINARY: $GAME_BINARY missing after update. Reinstall, or read the steamcmd output above."
VSIZE=$(stat -c%s "$GAME_BINARY")
[ "$VSIZE" -gt 157286400 ] || refuse binary_truncated "TRUNCATED-BINARY: $GAME_BINARY is $VSIZE bytes (<150MB) - the pull is incomplete."
VANILLA_HASH=$(md5_of "$GAME_BINARY")
log "binary hash after SteamCMD: ${VANILLA_HASH:0:16}... ($VSIZE bytes)"

# ---------------------------------------------------------------------------
# LOCAL PATCH, FIRST: the stock binary is patched in place by our pattern
# patcher. The patterns find the two signature-gate sites in any game build,
# so a game update needs nothing new from us. The patcher and its spec come
# from the Linux voice tool's manifest on R2, each sha256-checked against it,
# and are kept in _primal/patcher/ with that manifest, so a boot without R2
# still patches. Any failure is named and falls through to the binary lane
# below, which still refuses to boot vanilla.
# ---------------------------------------------------------------------------
PATCHER_DIR="$PRIM/patcher"
PATCH_REPORT="$PATCHER_DIR/last-report.json"
TOOL_MANIFEST_URL=$(env_or "${PRIMAL_PATCHER_MANIFEST:-}" "$R2_BASE/primal-voice-linux-tool/latest.json")
TOOL_VER=""; LOCAL_WHY=""; LOCAL_DONE=""; MODDED_HASH=""

tool_entry() { # $1 = manifest, $2 = file name -> "<sha256> <url>"; 1 when absent, malformed, or the arrays do not line up
    local -a n u s; local i sha
    mapfile -t n < <(m_fields "$1" name)
    mapfile -t u < <(m_fields "$1" url)
    mapfile -t s < <(m_fields "$1" sha256)
    [ "${#n[@]}" -gt 0 ] && [ "${#n[@]}" = "${#u[@]}" ] && [ "${#n[@]}" = "${#s[@]}" ] || return 1
    for i in "${!n[@]}"; do
        [ "${n[$i]}" = "$2" ] || continue
        # An empty sha would equal sha256_of a missing file.
        sha=$(echo "${s[$i]}" | tr 'A-F' 'a-f')
        [[ "$sha" =~ ^[0-9a-f]{64}$ ]] && [ -n "${u[$i]}" ] || return 1
        printf '%s %s\n' "$sha" "${u[$i]}"; return 0
    done
    return 1
}

# The kept copy stands in only when R2 cannot be read, and only while it still
# matches the manifest it came with.
get_patcher() {
    local tm src=r2 f ent stage="$PATCHER_DIR/stage"
    mkdir -p "$PATCHER_DIR" || { LOCAL_WHY="cannot create $PATCHER_DIR"; return 1; }
    tm=$(curl -fsS --max-time 20 "$TOOL_MANIFEST_URL" 2>/dev/null)
    if [ -z "$tm" ]; then
        tm=$(cat "$PATCHER_DIR/manifest.json" 2>/dev/null)
        [ -n "$tm" ] || { LOCAL_WHY="the tool manifest is unreachable and no copy is kept ($TOOL_MANIFEST_URL)"; return 1; }
        src=kept
    fi
    TOOL_VER=$(m_field "$tm" version)
    for f in patch_worker.py patches_linux.json; do
        tool_entry "$tm" "$f" >/dev/null || { LOCAL_WHY="the tool manifest has no valid entry for $f"; return 1; }
    done
    rm -rf "$stage"; mkdir -p "$stage"
    for f in patch_worker.py patches_linux.json; do
        ent=$(tool_entry "$tm" "$f")
        [ "$(sha256_of "$PATCHER_DIR/$f")" = "${ent%% *}" ] && continue
        [ "$src" = kept ] && { LOCAL_WHY="the kept $f does not match its manifest"; rm -rf "$stage"; return 1; }
        curl -fsS --max-time 60 -o "$stage/$f" "${ent#* }" 2>/dev/null
        [ "$(sha256_of "$stage/$f")" = "${ent%% *}" ] || { LOCAL_WHY="$f failed its sha256 check"; rm -rf "$stage"; return 1; }
    done
    for f in "$stage"/*; do [ -f "$f" ] && mv -f "$f" "$PATCHER_DIR/"; done
    rm -rf "$stage"
    for f in patch_worker.py patches_linux.json; do
        ent=$(tool_entry "$tm" "$f")
        [ "$(sha256_of "$PATCHER_DIR/$f")" = "${ent%% *}" ] || { LOCAL_WHY="$f could not be placed"; return 1; }
    done
    if [ "$src" = r2 ]; then
        printf '%s\n' "$tm" > "$PATCHER_DIR/manifest.json"
    else
        log "binary: tool manifest unreachable - patching with the copy kept from an earlier boot (tool v${TOOL_VER:-?})"
    fi
    return 0
}

patch_summary() { # one line naming each rule's outcome, or the patcher's own named refusal
    if [ ! -s "$PATCH_REPORT" ]; then
        printf 'no report: %s' "$(tail -n1 "$PATCHER_DIR/last-stderr.txt" 2>/dev/null | cut -c1-120)"
    elif [ "$HAVE_JQ" = "1" ]; then
        "$JQ" -r 'if .code then "\(.code): \(.reason // "")" else [.patches[]? | "\(.name)=\(.status)\(if .patch_offset then "@" + .patch_offset else "" end)"] | join(" ") end' "$PATCH_REPORT" 2>/dev/null
    elif grep -q '^  "code": "' "$PATCH_REPORT"; then
        printf '%s: %s' "$(sed -n 's/^  "code": "\([^"]*\)".*/\1/p' "$PATCH_REPORT")" "$(sed -n 's/^  "reason": "\([^"]*\)".*/\1/p' "$PATCH_REPORT")"
    else
        printf 'see %s' "$PATCH_REPORT"
    fi
}

local_patch() {
    command -v python3 >/dev/null 2>&1 || { LOCAL_WHY="python3 is not in this server's image"; return 1; }
    get_patcher || return 1
    local out="$ROOT/.primal_patch_out" rc omd5
    rm -f "$out" "$PATCH_REPORT"
    python3 "$PATCHER_DIR/patch_worker.py" "$GAME_BINARY" "$out" \
        --spec "$PATCHER_DIR/patches_linux.json" --report "$PATCH_REPORT" >/dev/null 2>"$PATCHER_DIR/last-stderr.txt"
    rc=$?
    # Exit 0 is not the verdict: the report must say success and the output must exist (rule 13).
    if [ "$rc" != 0 ] || [ ! -f "$out" ] || ! grep -Eq '"success"[[:space:]]*:[[:space:]]*true' "$PATCH_REPORT" 2>/dev/null; then
        LOCAL_WHY="the patcher (tool v${TOOL_VER:-?}) did not patch this build: exit $rc, $(patch_summary)"
        # Exit 2 with a report saying false = the patterns do not fit this game build.
        [ "$rc" = 2 ] && grep -Eq '"success"[[:space:]]*:[[:space:]]*false' "$PATCH_REPORT" 2>/dev/null && LOCAL_SIG=1
        rm -f "$out"; return 1
    fi
    [ "$(stat -c%s "$out" 2>/dev/null)" = "$VSIZE" ] || { LOCAL_WHY="the patcher's output is not the binary's size"; rm -f "$out"; return 1; }
    omd5=$(md5_of "$out")
    if [ "$omd5" = "$VANILLA_HASH" ]; then
        rm -f "$out"; MODDED_HASH=$omd5; LOCAL_DONE=already; return 0
    fi
    chmod --reference="$GAME_BINARY" "$out" 2>/dev/null || chmod +x "$out"
    mv -f "$out" "$GAME_BINARY" || { LOCAL_WHY="the patched binary could not be moved into place"; rm -f "$out"; return 1; }
    [ "$(md5_of "$GAME_BINARY")" = "$omd5" ] || { LOCAL_WHY="the installed binary does not read back as the patcher's output"; rm -f "$out"; return 1; }
    MODDED_HASH=$omd5; LOCAL_DONE=patched; return 0
}

MOD_READY=0
LOCAL_SIG=0
LANE_ANSWERED=0
LANE_WHY=""
if local_patch; then
    MOD_READY=1
    if [ "$LOCAL_DONE" = "already" ]; then
        log "binary: already patched (${MODDED_HASH:0:16}): every site is in its patched form, nothing written ($(patch_summary))"
    else
        log "binary: PATCHED LOCALLY (tool v${TOOL_VER:-?}): ${VANILLA_HASH:0:16} -> ${MODDED_HASH:0:16} ($(patch_summary))"
        # Log-only: the lane's own build for this vanilla is the cross-check that
        # the two paths agree. Nothing here can stop the boot.
        XCHECK=$(curl -fsS --max-time 15 -X POST -H "Content-Type: application/json" \
            -d "{\"platform\":\"linux\",\"vanilla_hash\":\"${VANILLA_HASH}\",\"current_modded_hash\":\"${MODDED_HASH}\"}" \
            "${PRIMAL_BINARY_BASE}/commands/binary/check" 2>/dev/null)
        XSTATUS=$(m_field "$XCHECK" status)
        case "$XSTATUS" in
            up_to_date)       log "binary: the lane's build for this vanilla is the same bytes" ;;
            update_available) warn "binary: the lane's build for this vanilla is $(m_field "$XCHECK" expected_modded_hash | cut -c1-16), NOT ${MODDED_HASH:0:16} - booting the local patch; the two paths disagree" ;;
            "")               log "binary: the lane did not answer the cross-check (not needed to boot)" ;;
            *)                log "binary: the lane holds no build for this vanilla ($XSTATUS) - the local patch does not need one" ;;
        esac
    fi
else
    warn "=============================================================="
    warn "binary: LOCAL PATCH NOT APPLIED - $LOCAL_WHY"
    warn "  Falling back to the binary lane (${PRIMAL_BINARY_BASE}): the same"
    warn "  bytes, but only for game builds the lane already holds."
    warn "=============================================================="
fi

# ---------------------------------------------------------------------------
# THE BINARY LANE: the fallback when the local patch did not run.
#
# There is NO vanilla fallback on this egg - Ice's rule, twice over: the sig
# bypass our pak needs on Linux lives inside this binary, and running vanilla
# would silently ship a server without the mod's whole surface.
#
# THREE RUNGS, and the line between 2 and 3 is the whole design:
#
#   1. PAIRED  -> the lane ANSWERED. Obey it, and keep the verified modded
#                 binary on the volume as last-known-good.
#   2. CACHED  -> the lane was UNREACHABLE and we hold a binary this lane
#                 already verified FOR THIS VANILLA. Install it, and say so by
#                 name in the console.
#   3. DIE     -> the lane gave a VERDICT we cannot satisfy, or there is no
#                 usable cache. MOD-BINARY-UNAVAILABLE, exactly as before.
#
# ⛔ A NETWORK failure is fail-open; an ANSWER is obeyed. If the game updated
# and no pairing exists yet, the lane SAYS so and this boot still fails - the
# cache is never a licence to run a mod built for a different game build. That
# distinction is the entire reason rung 2 is safe.
#
# ⛔ THE CACHE HOLDS BYTES, NOT A RECORD (#2341). SteamCMD `validate` restages
# the whole ~207 MB executable on EVERY boot - measured from a live volume's own
# appmanifest_412680.acf, where "BytesStaged" equals the binary's exact size -
# so by the time control reaches here the on-disk binary is VANILLA again. A
# cache that only remembered the pairing would compare the on-disk hash against
# a modded hash that can never match, so the rung could never fire; and "boot
# what you already have" would boot VANILLA, the one thing this egg forbids.
# Hence a real copy of the file, ~207 MB of the volume, pruned to exactly one.
#
# ⛔ SIZE CANNOT TELL VANILLA FROM MODDED - the patch is applied in place, so
# both are the same byte count. Every check below is a HASH.
#
# Two hashes, on purpose: `modded_hash` is md5 because that is the lane's own
# contract, and `sha256` is OURS, computed when we cached the file, so a
# corrupted or swapped cache entry is caught by something the network never
# supplied.
# ---------------------------------------------------------------------------
BIN_CACHE="$PRIM/binary-cache"
BIN_PAIRING="$PRIM/binary-pairing.json"
mkdir -p "$BIN_CACHE"

CACHED_VANILLA=""; CACHED_MODDED=""; CACHED_SHA=""; CACHED_SIZE=""; CACHED_AT=""
if [ -f "$BIN_PAIRING" ]; then
    PAIR_RAW=$(cat "$BIN_PAIRING" 2>/dev/null)
    CACHED_VANILLA=$(m_field "$PAIR_RAW" vanilla_hash)
    CACHED_MODDED=$(m_field "$PAIR_RAW" modded_hash)
    CACHED_SHA=$(m_field "$PAIR_RAW" sha256)
    CACHED_AT=$(m_field "$PAIR_RAW" cached_at)
    CACHED_SIZE=$(grep -o '"size" *: *[0-9]*' <<<"$PAIR_RAW" | head -1 | grep -o '[0-9]*$')
fi
CACHED_BLOB="$BIN_CACHE/linux-${CACHED_MODDED}"

# Do we hold a verified modded binary for THIS vanilla? Every clause is a
# separate reason to say no, and none of them trusts the network.
cache_ok() {
    [ -n "$CACHED_VANILLA" ] && [ "$CACHED_VANILLA" = "$VANILLA_HASH" ] || return 1
    [ -n "$CACHED_MODDED" ] && [ -f "$CACHED_BLOB" ] || return 1
    [ -n "$CACHED_SHA" ] && [ -n "$CACHED_SIZE" ] || return 1
    [ "$(stat -c%s "$CACHED_BLOB" 2>/dev/null || echo 0)" = "$CACHED_SIZE" ] || return 1
    [ "$(sha256_of "$CACHED_BLOB")" = "$CACHED_SHA" ] || return 1
    return 0
}

# Install the cached blob and re-read the INSTALLED file - never infer success
# from cp's exit code (rule 13: verify from the consumer's own path).
install_from_cache() {
    cp -f "$CACHED_BLOB" "$GAME_BINARY" 2>/dev/null || return 1
    chmod +x "$GAME_BINARY" 2>/dev/null || return 1
    [ "$(md5_of "$GAME_BINARY")" = "$CACHED_MODDED" ] || return 1
    return 0
}

# Cache the binary we just installed, then write the record LAST - so a reader
# can never see a record pointing at a file that is not there yet (the ordering
# publish_pak.py and publish_wrapper.py already use).
remember_pairing() {
    local mh=$1
    local dst="$BIN_CACHE/linux-${mh}"
    if [ ! -f "$dst" ] || [ "$(md5_of "$dst")" != "$mh" ]; then
        if ! { cp -f "$GAME_BINARY" "$dst.tmp" 2>/dev/null && mv -f "$dst.tmp" "$dst" 2>/dev/null; }; then
            rm -f "$dst.tmp" 2>/dev/null
            warn "binary: could NOT cache the modded binary - a degraded boot will not be possible on this server"
            return 1
        fi
    fi
    local dsha dsize
    dsha=$(sha256_of "$dst"); dsize=$(stat -c%s "$dst" 2>/dev/null || echo 0)
    if ! printf '{"platform":"linux","vanilla_hash":"%s","modded_hash":"%s","sha256":"%s","size":%s,"cached_at":"%s"}\n' \
        "$VANILLA_HASH" "$mh" "$dsha" "$dsize" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$BIN_PAIRING" 2>/dev/null; then
        warn "binary: could NOT write the pairing record - a degraded boot will not be possible on this server"
        return 1
    fi
    # Exactly one cached binary. The volume is the customer's, not ours.
    find "$BIN_CACHE" -maxdepth 1 -type f -name 'linux-*' ! -name "linux-${mh}" -delete 2>/dev/null
    log "binary: last-known-good cached (${mh:0:16}, ${dsize} bytes) - this server can now boot through a lane outage"
}

if [ "$MOD_READY" != "1" ]; then
    log "binary: pairing lane = ${PRIMAL_BINARY_BASE} (${BINARY_BASE_SOURCE})"
    if cache_ok; then
        log "binary: on-volume cache HOLDS ${CACHED_MODDED:0:16} for this vanilla (recorded ${CACHED_AT:-unknown})"
    else
        log "binary: on-volume cache holds nothing usable for vanilla ${VANILLA_HASH:0:16} (first boot, a new game build, or never cached)"
    fi

    for ATTEMPT in 1 2 3 4 5; do
        CURRENT_HASH=$(md5_of "$GAME_BINARY")
        CHECK=$(curl -fsS --max-time 60 -X POST -H "Content-Type: application/json" \
            -d "{\"platform\":\"linux\",\"vanilla_hash\":\"${VANILLA_HASH}\",\"current_modded_hash\":\"${CURRENT_HASH}\"}" \
            "${PRIMAL_BINARY_BASE}/commands/binary/check" 2>/dev/null)
        if [ -z "$CHECK" ]; then
            warn "binary check unreachable, attempt ${ATTEMPT}/5"
            sleep 10; continue
        fi
        LANE_ANSWERED=1
        STATUS=$(m_field "$CHECK" status)
        DOWNLOAD_URL=$(m_field "$CHECK" download_url)
        EXPECTED_MODDED=$(m_field "$CHECK" expected_modded_hash)
        log "binary distribution status: ${STATUS}"
        case "$STATUS" in
            up_to_date)
                MOD_READY=1; remember_pairing "$CURRENT_HASH"; break ;;
            update_available)
                # ⭐ THE CACHE IS TRIED FIRST, and this is the STEADY STATE rather
                # than an update: SteamCMD put vanilla back a few lines ago, so the
                # lane offers us the same binary we already installed last boot. If
                # we hold exactly that file, this is 207 MB we do not pull (#2341).
                if [ -n "$EXPECTED_MODDED" ] && [ "$CACHED_MODDED" = "$EXPECTED_MODDED" ] && cache_ok; then
                    if install_from_cache; then
                        log "binary: installed ${EXPECTED_MODDED:0:16} FROM THE ON-VOLUME CACHE (0 bytes fetched)."
                        MOD_READY=1; break
                    fi
                    warn "binary: the cached copy failed its own check - falling back to the download"
                fi
                log "downloading modded binary from ${PRIMAL_BINARY_BASE} ..."
                TMP_BIN="$ROOT/.primal_mod_download"
                curl -fsS --max-time 900 -o "$TMP_BIN" "${PRIMAL_BINARY_BASE}${DOWNLOAD_URL}" 2>/dev/null
                DL_SIZE=$(stat -c%s "$TMP_BIN" 2>/dev/null || echo 0)
                DL_HASH=$(md5_of "$TMP_BIN")
                if [ "$DL_SIZE" -gt 157286400 ] && { [ -z "$EXPECTED_MODDED" ] || [ "$DL_HASH" = "$EXPECTED_MODDED" ]; }; then
                    # Installed = the binary's own path reads back as the download (#3875).
                    if mv -f "$TMP_BIN" "$GAME_BINARY" 2>/dev/null && chmod +x "$GAME_BINARY" 2>/dev/null \
                        && [ "$(md5_of "$GAME_BINARY")" = "$DL_HASH" ]; then
                        log "modded binary installed (${DL_SIZE} bytes, hash ${DL_HASH:0:16}..., read back from the binary's path)."
                        MOD_READY=1; remember_pairing "$DL_HASH"; break
                    fi
                    GOT=$(md5_of "$GAME_BINARY"); GOT=${GOT:0:16}
                    LANE_WHY="the download ${DL_HASH:0:16} did not land: the binary reads back as ${GOT:-nothing}"
                    warn "binary: ${LANE_WHY} - retrying"
                else
                    LANE_WHY=""
                    warn "download invalid (size ${DL_SIZE}, hash ${DL_HASH:0:16}) - retrying"
                fi
                rm -f "$TMP_BIN"
                sleep 10 ;;
            no_mod_available)
                LANE_WHY=""
                warn "the lane has no modded binary for vanilla ${VANILLA_HASH:0:16} yet."
                break ;;
            vanilla_unknown)
                # Two very different states share this answer: (a) the game just
                # updated and no pairing exists yet, or (b) the binary on disk is
                # ALREADY the modded one (SteamCMD left it in place, so the "vanilla"
                # hash we sent is really a modded hash the pairing table does not key
                # on). Disambiguate against the lane's own latest record.
                LATEST=$(curl -fsS --max-time 30 "${PRIMAL_BINARY_BASE}/api/binary/latest/linux" 2>/dev/null)
                LATEST_MODDED=$(m_field "$LATEST" modded_hash)
                if [ -n "$LATEST_MODDED" ] && [ "$CURRENT_HASH" = "$LATEST_MODDED" ]; then
                    log "on-disk binary IS the current modded binary (${CURRENT_HASH:0:16}) - up to date."
                    MOD_READY=1
                    # Cache it against the vanilla the LANE keys it on, not the
                    # modded hash we mistakenly sent as "vanilla" this pass.
                    LATEST_VANILLA=$(m_field "$LATEST" vanilla_hash)
                    [ -n "$LATEST_VANILLA" ] && VANILLA_HASH="$LATEST_VANILLA"
                    remember_pairing "$CURRENT_HASH"
                else
                    LANE_WHY=""
                    warn "the lane does not recognize vanilla ${VANILLA_HASH:0:16} and the on-disk binary is not the current modded build."
                fi
                break ;;
            *)
                warn "unexpected status '${STATUS}' - retrying"
                sleep 10 ;;
        esac
    done
fi

if [ "$MOD_READY" != "1" ]; then
    if [ "$LANE_ANSWERED" != "1" ] && cache_ok && install_from_cache; then
        MOD_READY=1
        warn "=============================================================="
        warn "primal-binary: R2 unreachable, booting last-known-good ${CACHED_MODDED}"
        warn "  ${PRIMAL_BINARY_BASE} did not answer in 5 attempts."
        warn "  This binary was verified against that lane on a previous boot"
        warn "  (recorded ${CACHED_AT:-unknown}) and re-checked by sha256 just now."
        warn "  THE SERVER IS NOT RUNNING VANILLA. The mod is fully present."
        warn "  What is degraded is the lane, not this server - if a NEW game"
        warn "  build has shipped since, this boot would have failed instead."
        warn "=============================================================="
    elif [ "${PRIMAL_ALLOW_VANILLA:-0}" = "1" ]; then
        warn "=============================================================="
        warn "PRIMAL_ALLOW_VANILLA=1: LAUNCHING THE VANILLA BINARY."
        warn "The mod pak will NOT mount and no Primal feature will work."
        warn "This is a diagnostics-only state - unset the variable after."
        warn "=============================================================="
    elif [ "$LANE_ANSWERED" = "1" ] && [ -n "$LANE_WHY" ]; then
        refuse mod_binary_unavailable "MOD-BINARY-UNAVAILABLE: the lane ANSWERED, but its modded binary for vanilla ${VANILLA_HASH:0:16} could not be installed on this volume (${LANE_WHY}), and the local patch did not run ($LOCAL_WHY). This is the volume, not the mod build: check its free space and permissions. Vanilla is forbidden on this egg. The panel will retry."
    elif [ "$LOCAL_SIG" = "1" ]; then
        refuse binary_signature_unrecognised "BINARY-SIGNATURE-UNRECOGNISED: the signature patch (tool v${TOOL_VER:-?}) does not recognise this game build (vanilla ${VANILLA_HASH:0:16}): $(patch_summary). The game updated under the patch; its spec needs this build. No other source holds a modded binary for it. Vanilla is forbidden on this egg. The panel will retry."
    elif [ "$LANE_ANSWERED" = "1" ]; then
        refuse mod_binary_unavailable "MOD-BINARY-UNAVAILABLE: the lane ANSWERED and has no verified modded binary for vanilla ${VANILLA_HASH:0:16}, and the local patch did not run ($LOCAL_WHY). The mod build lags a game update; the on-volume cache is not used, because it was built for a different game build. Vanilla is forbidden on this egg. The panel will retry; check ${PRIMAL_BINARY_BASE}/api/binary/status."
    else
        refuse mod_binary_lane_unreachable "MOD-BINARY-UNAVAILABLE: ${PRIMAL_BINARY_BASE} did not answer in 5 attempts AND this volume holds no verified modded binary for vanilla ${VANILLA_HASH:0:16} to fall back on (first boot, or the game updated while the lane was down), and the local patch did not run ($LOCAL_WHY). Vanilla is forbidden on this egg. The panel will retry."
    fi
fi

# ---------------------------------------------------------------------------
# RENDER Game.ini  (defaults byte-matched to egg 40's; THE DATA PLANE overrides)
# ---------------------------------------------------------------------------
DEFAULT_CLASSES="Dryosaurus,Hypsilophodon,Maiasaura,Pachycephalosaurus,Stegosaurus,Tenontosaurus,Carnotaurus,Ceratosaurus,Deinosuchus,Dilophosaurus,Herrerasaurus,Omniraptor,Pteranodon,Troodon,Beipiaosaurus,Gallimimus,Diabloceratops,Triceratops,Allosaurus,Tyrannosaurus,Kentrosaurus,Austroraptor,Oviraptor,Baryonyx"

# THESE ARE FIRST-BOOT FALLBACKS, NOT THE SOURCE OF TRUTH. They are byte-matched
# to egg 40's `$cfg` table AND to the plane's own
# `CONFIG_DEFAULTS.server_settings` - move all three or none; verify.py gate 10
# fails when one drifts (#3331). A server renders them only when the canonical
# fetch AND the cache both failed, which the ladder above has already shouted
# about.
CFG_ServerName="Primal Heaven Evrima"
CFG_MaxPlayers="150"
CFG_ServerPassword=""
CFG_ServerPasswordEnabled="False"
CFG_RconEnabled="False"
CFG_RconPassword="CHANGEME"
CFG_Discord="https://discord.gg/primalheaven"
# platform default RULED 1 (Ice 2026-08-25, #1574) - was the vendor's hostile 0.02.
CFG_CorpseDecay="1"
CFG_EnableHumans="True"
CFG_DayLength="45"
CFG_NightLength="20"
CFG_GrowthMultiplier="1"
CFG_EnableGlobalChat="True"
CFG_EnableAI="True"
CFG_AIDensity="0.25"
CFG_SpawnFish="True"
CFG_EnableMutations="True"
CFG_EnableDiets="True"
CFG_FallDamage="True"
CFG_AllowReplay="True"
CFG_DynamicWeather="False"
CFG_WhitelistEnabled="False"
CFG_SpawnPlants="True"
CFG_PlantMultiplier="1"
CFG_EnableMigration="True"
CFG_EnableMassMigration="True"
CFG_EnablePatrolZones="True"
CFG_UseRegionSpawning="False"
CFG_UseRegionSpawnCooldown="False"
CFG_RegionSpawnCooldownSeconds="150"
CFG_MapName="Gateway"
BROWSER_MAP_LABEL=""
CFG_QueueEnabled="True"
CFG_AISpawnInterval=""
CFG_AdminIds=""
CFG_VipIds=""
CFG_Classes=""

# --- THE CANONICAL BLOCK OVERRIDES, FIELD BY FIELD --------------------------
# Every field is applied ONLY when the block actually carries it (`c_has`), so a
# plane that ships a NEW field before this wrapper knows about it cannot blank an
# old one, and a wrapper newer than the plane keeps its own default.
if [ -n "$CANON" ]; then
    c_has server_settings serverName            && CFG_ServerName=$(c_str  server_settings serverName)
    c_has server_settings maxPlayers            && CFG_MaxPlayers=$(c_str  server_settings maxPlayers)
    c_has server_settings serverPassword        && CFG_ServerPassword=$(c_str server_settings serverPassword)
    c_has server_settings serverPasswordEnabled && CFG_ServerPasswordEnabled=$(c_bool server_settings serverPasswordEnabled)
    c_has server_settings rconEnabled           && CFG_RconEnabled=$(c_bool server_settings rconEnabled)
    c_has server_settings rconPassword          && CFG_RconPassword=$(c_str  server_settings rconPassword)
    c_has server_settings discordUrl            && CFG_Discord=$(c_str      server_settings discordUrl)
    c_has server_settings corpseDecay           && CFG_CorpseDecay=$(c_str  server_settings corpseDecay)
    c_has server_settings enableHumans          && CFG_EnableHumans=$(c_bool server_settings enableHumans)
    c_has server_settings dayLengthMin          && CFG_DayLength=$(c_str    server_settings dayLengthMin)
    c_has server_settings nightLengthMin        && CFG_NightLength=$(c_str  server_settings nightLengthMin)
    c_has server_settings growthMultiplier      && CFG_GrowthMultiplier=$(c_str server_settings growthMultiplier)
    c_has server_settings enableGlobalChat      && CFG_EnableGlobalChat=$(c_bool server_settings enableGlobalChat)
    c_has server_settings enableAi              && CFG_EnableAI=$(c_bool    server_settings enableAi)
    c_has server_settings aiDensity             && CFG_AIDensity=$(c_str    server_settings aiDensity)
    c_has server_settings spawnFish             && CFG_SpawnFish=$(c_bool   server_settings spawnFish)
    c_has server_settings enableMutations       && CFG_EnableMutations=$(c_bool server_settings enableMutations)
    c_has server_settings enableDiets           && CFG_EnableDiets=$(c_bool server_settings enableDiets)
    c_has server_settings fallDamage            && CFG_FallDamage=$(c_bool  server_settings fallDamage)
    c_has server_settings allowReplay           && CFG_AllowReplay=$(c_bool server_settings allowReplay)
    c_has server_settings dynamicWeather        && CFG_DynamicWeather=$(c_bool server_settings dynamicWeather)
    c_has server_settings whitelistEnabled      && CFG_WhitelistEnabled=$(c_bool server_settings whitelistEnabled)
    c_has server_settings spawnPlants           && CFG_SpawnPlants=$(c_bool server_settings spawnPlants)
    c_has server_settings plantMultiplier       && CFG_PlantMultiplier=$(c_str server_settings plantMultiplier)
    c_has server_settings enableMigration       && CFG_EnableMigration=$(c_bool server_settings enableMigration)
    c_has server_settings enableMassMigration   && CFG_EnableMassMigration=$(c_bool server_settings enableMassMigration)
    c_has server_settings enablePatrolZones     && CFG_EnablePatrolZones=$(c_bool server_settings enablePatrolZones)
    c_has server_settings useRegionSpawning     && CFG_UseRegionSpawning=$(c_bool server_settings useRegionSpawning)
    c_has server_settings useRegionSpawnCooldown && CFG_UseRegionSpawnCooldown=$(c_bool server_settings useRegionSpawnCooldown)
    c_has server_settings regionSpawnCooldownSeconds && CFG_RegionSpawnCooldownSeconds=$(c_str server_settings regionSpawnCooldownSeconds)
    c_has server_settings mapName               && CFG_MapName=$(c_str      server_settings mapName)
    # A value that is not text becomes "?", which the check below refuses out loud.
    BROWSER_MAP_LABEL=$(cj '.config.server_settings.browserMapLabel | if type == "string" then . elif . == null then empty else "?" end')
    c_has server_settings queueEnabled          && CFG_QueueEnabled=$(c_bool server_settings queueEnabled)
    # Empty is NOT zero: it omits the Game.ini line so the game's own default stands.
    c_has server_settings aiSpawnInterval       && CFG_AISpawnInterval=$(c_str server_settings aiSpawnInterval)
    # Lists. An EMPTY array is a legitimate value meaning "none" (admins/vips);
    # for allowedClasses it means "use the built-in roster", which is why only a
    # NON-empty list replaces DEFAULT_CLASSES below.
    c_has server_settings adminSteamIds  && CFG_AdminIds=$(c_list  server_settings adminSteamIds)
    c_has server_settings vipSteamIds    && CFG_VipIds=$(c_list    server_settings vipSteamIds)
    c_has server_settings allowedClasses && CFG_Classes=$(c_list   server_settings allowedClasses)
    log "config: canonical $(echo "$CFG_SOURCE" | tr '[:lower:]' '[:upper:]') (admins=$(c_count server_settings adminSteamIds) vips=$(c_count server_settings vipSteamIds) classes=$(c_count server_settings allowedClasses) players=$CFG_MaxPlayers scope=$(cj '.scope.server_settings // "?"') updatedAt=$(cj '.updatedAt // "null"'))"
fi

# --- #2024: on the DEFAULTS rung ONLY, identity comes from the egg env --------
# The built-in defaults above are Primal HEAVEN's (they are byte-matched to egg 40
# and to the plane's CONFIG_DEFAULTS - move all three or none). On a Primal HOSTED
# node a first/keyless boot that renders them announces itself as "Primal Heaven
# Evrima" / 150 slots / RconPassword=CHANGEME in the EOS browser (#2024, measured on
# eu1 2026-09-05). The egg env is exactly what the provisioner pinned for THIS
# server, so on this rung the three identity fields come from it. Every other field
# stays on the built-in default so #2023's property (the panel owns config) holds -
# and on the fetched/cache rungs the env is NOT consulted at all (see DEAD_SET below).
if [ -z "$CANON" ]; then
    ID_SEEDED=""
    if [ -n "${SERVER_NAME:-}" ];   then CFG_ServerName="$SERVER_NAME";     ID_SEEDED="$ID_SEEDED ServerName"; fi
    if [ -n "${MAX_PLAYERS:-}" ];   then CFG_MaxPlayers="$MAX_PLAYERS";     ID_SEEDED="$ID_SEEDED MaxPlayerCount"; fi
    if [ -n "${RCON_PASSWORD:-}" ]; then CFG_RconPassword="$RCON_PASSWORD"; ID_SEEDED="$ID_SEEDED RconPassword"; fi
    if [ -n "$ID_SEEDED" ]; then
        log "config: defaults rung - identity seeded from the egg env:$ID_SEEDED"
    else
        log "config: defaults rung - egg env carries no identity; rendering the built-in name/slots"
    fi
fi

# --- LEGACY EGG VARIABLES: no longer read, and deliberately not silently -----
# Until 2026-09-05 this wrapper rendered Game.ini from these. It does not any
# more (the panel stopped writing them on 2026-08-10). If one is still set,
# say so ONCE and loudly rather than letting someone edit a dead field for a
# week - hard rule 13. Only when we actually have canon: on the defaults rung
# the ladder has already shouted, and adding a second scary block there would
# bury it.
if [ -n "$CANON" ]; then
    DEAD_SET=""
    for DV in SERVER_NAME MAX_PLAYERS ADMIN_STEAM_IDS VIP_STEAM_IDS ALLOWED_CLASSES \
              SERVER_PASSWORD SERVER_PASSWORD_ENABLED RCON_ENABLED RCON_PASSWORD DISCORD_URL \
              CORPSE_DECAY ENABLE_HUMANS SERVER_DAY_LENGTH SERVER_NIGHT_LENGTH GROWTH_MULTIPLIER \
              ENABLE_GLOBAL_CHAT ENABLE_AI AI_DENSITY SPAWN_FISH ENABLE_MUTATIONS ENABLE_DIETS \
              FALL_DAMAGE ALLOW_REPLAY DYNAMIC_WEATHER WHITELIST_ENABLED SPAWN_PLANTS \
              PLANT_MULTIPLIER ENABLE_MIGRATION ENABLE_MASS_MIGRATION ENABLE_PATROL_ZONES \
              MAP_NAME QUEUE_ENABLED AI_SPAWN_INTERVAL PRIMAL_MOD_INI PRIMAL_FORCE_DINO; do
        [ -n "$(echo -n "${!DV:-}" | tr -d '[:space:]')" ] && DEAD_SET="$DEAD_SET $DV"
    done
    if [ -n "$DEAD_SET" ]; then
        log "config: NOTE these legacy egg variable(s) are still set and are NO LONGER READ (config comes from the panel):"
        log "config:     $(echo "$DEAD_SET" | sed 's/^ //')"
    fi
fi

# Ports: game/query = SERVER_PORT (query==game BAKED, no variable). Queue and
# rcon are egg variables because standard Wings injects no extra allocations.
GAME_PORT="${SERVER_PORT:?SERVER_PORT not set}"
CFG_QueuePort=$(env_or "${QUEUE_PORT:-}" "$((GAME_PORT + 1))")
CFG_RconPort=$(env_or "${RCON_PORT:-}" "$((GAME_PORT + 2))")

# The server-config.json OVERLAY IS NOT SUPPORTED ON THIS EGG, and never will be.
# It is the file from #1101: nothing on the platform can write it, and on Dino
# Vibes it silently OUTRANKED the customer's panel. The data plane is the single
# source of truth now (fetched above). If the file exists, say so LOUDLY and
# apply NOTHING from it.
if [ -f "$PRIM/server-config.json" ]; then
    warn "=============================================================="
    warn "_primal/server-config.json EXISTS but the overlay lane is NOT"
    warn "supported on the Linux egg. NOTHING in it was applied."
    warn "Move its values into the egg variables (the source of truth)."
    warn "=============================================================="
fi

render_id_lines() { # $1 = ini key, $2 = raw csv/newline list, $3 = emptyline
    local key="$1" raw="$2" out="" id n=0
    while IFS= read -r id; do
        id=$(echo -n "$id" | tr -d '[:space:]')
        [ -z "$id" ] && continue
        out+="${key}=${id}"$'\n'; n=$((n+1))
    done < <(echo "$raw" | tr ',;' '\n')
    if [ "$n" -eq 0 ] && [ -n "$3" ]; then out="${key}=${3}"$'\n'; fi
    printf '%s' "$out"
}

# Joined with explicit newlines: $(...) strips the trailing newline, so a
# plain += would weld the next block onto the previous line (caught by the
# render smoke - "VIPs=0" landed inside an AdminsSteamIDs line).
GSB_A=$(render_id_lines "AdminsSteamIDs" "$CFG_AdminIds" "0")
GSB_V=$(render_id_lines "VIPs" "$CFG_VipIds" "0")
# An EMPTY roster is not "no dinos" - it means use the built-in one. Matches
# egg 40, and matters because the plane's broken-species filter CAN empty a
# roster that listed only broken species.
CLASSES_RAW=$(env_or "$CFG_Classes" "$DEFAULT_CLASSES")
GSB_C=$(render_id_lines "AllowedClasses" "$CLASSES_RAW" "")
GSB="$GSB_A"$'\n'"$GSB_V"$'\n'"$GSB_C"
N_CLASSES=$(grep -c '^AllowedClasses=' <<<"$GSB" || true)

# browserMapLabel: the Map text the game's server list shows. The game publishes Game.ini MapName as it is.
# With no map on the launch line it also LOADS MapName, so a label without MAP_ARG boots the title map and the
# server never lists (0.22.164, lab, 2026-12-16). The two are only ever set together; unset = nothing changes.
# Used only on Gateway. Never put it in mapName: the plane reads that as the real map.
BROWSER_MAP="$CFG_MapName"
MAP_ARG=()
map_label_ok() { local LC_ALL=C; [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9\ \(\)._-]{0,31}$ ]]; }
if [ -n "$BROWSER_MAP_LABEL" ]; then
    if [ "$CFG_MapName" != "Gateway" ]; then
        warn "browserMapLabel IGNORED: the map is $CFG_MapName, not Gateway"
    elif ! map_label_ok "$BROWSER_MAP_LABEL"; then
        warn "browserMapLabel REFUSED: 1-32 letters, digits, spaces or ()._- only. The list shows $CFG_MapName"
    else
        BROWSER_MAP="$BROWSER_MAP_LABEL"
        MAP_ARG=("/Game/TheIsle/Maps/Game/Gateway/Gateway")
        log "server list Map text: '$BROWSER_MAP' (the launch line names Gateway)"
    fi
fi

GI=$(cat "$PRIM/Game.ini.tmpl") || refuse template_missing "Game.ini.tmpl missing from _primal/ (reinstall the egg)"
GI=${GI//'{{ServerName}}'/$CFG_ServerName}
GI=${GI//'{{MaxPlayers}}'/$CFG_MaxPlayers}
GI=${GI//'{{ServerPasswordEnabled}}'/$CFG_ServerPasswordEnabled}
GI=${GI//'{{ServerPassword}}'/$CFG_ServerPassword}
GI=${GI//'{{RconEnabled}}'/$CFG_RconEnabled}
GI=${GI//'{{RconPassword}}'/$CFG_RconPassword}
GI=${GI//'{{Discord}}'/$CFG_Discord}
GI=${GI//'{{CorpseDecay}}'/$CFG_CorpseDecay}
GI=${GI//'{{EnableHumans}}'/$CFG_EnableHumans}
GI=${GI//'{{DayLength}}'/$CFG_DayLength}
GI=${GI//'{{NightLength}}'/$CFG_NightLength}
GI=${GI//'{{GrowthMultiplier}}'/$CFG_GrowthMultiplier}
GI=${GI//'{{EnableGlobalChat}}'/$CFG_EnableGlobalChat}
GI=${GI//'{{EnableAI}}'/$CFG_EnableAI}
GI=${GI//'{{AIDensity}}'/$CFG_AIDensity}
GI=${GI//'{{SpawnFish}}'/$CFG_SpawnFish}
GI=${GI//'{{EnableMutations}}'/$CFG_EnableMutations}
GI=${GI//'{{EnableDiets}}'/$CFG_EnableDiets}
GI=${GI//'{{FallDamage}}'/$CFG_FallDamage}
GI=${GI//'{{AllowReplay}}'/$CFG_AllowReplay}
GI=${GI//'{{DynamicWeather}}'/$CFG_DynamicWeather}
GI=${GI//'{{WhitelistEnabled}}'/$CFG_WhitelistEnabled}
GI=${GI//'{{SpawnPlants}}'/$CFG_SpawnPlants}
GI=${GI//'{{PlantMultiplier}}'/$CFG_PlantMultiplier}
GI=${GI//'{{EnableMigration}}'/$CFG_EnableMigration}
GI=${GI//'{{EnableMassMigration}}'/$CFG_EnableMassMigration}
GI=${GI//'{{EnablePatrolZones}}'/$CFG_EnablePatrolZones}
GI=${GI//'{{UseRegionSpawning}}'/$CFG_UseRegionSpawning}
GI=${GI//'{{UseRegionSpawnCooldown}}'/$CFG_UseRegionSpawnCooldown}
GI=${GI//'{{RegionSpawnCooldownSeconds}}'/$CFG_RegionSpawnCooldownSeconds}
GI=${GI//'{{MapName}}'/$BROWSER_MAP}
GI=${GI//'{{QueueEnabled}}'/$CFG_QueueEnabled}
GI=${GI//'{{AISpawnInterval}}'/$CFG_AISpawnInterval}
GI=${GI//'{{GamePort}}'/$GAME_PORT}
GI=${GI//'{{QueuePort}}'/$CFG_QueuePort}
GI=${GI//'{{RconPort}}'/$CFG_RconPort}
GI=${GI//'{{GAMESTATEBASE}}'/$GSB}

# AISpawnInterval is OPT-IN: an unset variable removes the line entirely rather
# than pinning a guessed engine default (same idiom as egg 40). Stripped by
# name, never "drop all empty values" - ServerPassword= legitimately renders
# empty.
if [ -z "$(echo -n "$CFG_AISpawnInterval" | tr -d '[:space:]')" ]; then
    GI=$(sed '/^[[:space:]]*AISpawnInterval[[:space:]]*=[[:space:]]*$/d' <<<"$GI")
fi

# GlobalAISpawnLimit, the game's own AI cap, follows the panel's "Most AI alive at once" (mod_settings.aiMaxCount).
# The pak writes the same limit every minute as max(AIMaxCount - AI the spawner does not track, 1), so this line
# holds it from boot and both carry one number. Never 0: the game reads 0 as no cap, the pak as almost no AI.
# Only with our mod on: a server without it keeps the game's own default.
AI_CAP=""
AI_CAP_WHY="our mod is off, so the game keeps its own default (no cap)"
if [ "${ENABLE_PRIMAL_MOD:-0}" = "1" ] && [ -n "$PHSK" ]; then
    if ! c_has mod_settings aiMaxCount; then
        AI_CAP_WHY="no plane config this boot; the pak sets it a minute after boot"
    else
        AI_CAP_RAW=$(c_str mod_settings aiMaxCount)
        AI_CAP=$(LC_ALL=C awk -v v="$AI_CAP_RAW" 'BEGIN { if (v ~ /^-?[0-9]+(\.[0-9]+)?$/) { n = int(v); if (n < 1) n = 1; print n } }')
        [ -z "$AI_CAP" ] && AI_CAP_WHY="aiMaxCount '${AI_CAP_RAW:0:24}' is not a number; the pak sets it a minute after boot"
    fi
fi
if [ -n "$AI_CAP" ]; then
    GI=$(sed '/^[[:space:]]*[Gg][Ll][Oo][Bb][Aa][Ll][Aa][Ii][Ss][Pp][Aa][Ww][Nn][Ll][Ii][Mm][Ii][Tt][[:space:]]*=/d' <<<"$GI")
    if grep -qF '[/script/theisle.tigamesession]' <<<"$GI"; then
        GI=${GI/"[/script/theisle.tigamesession]"/"[/script/theisle.tigamesession]"$'\n'"GlobalAISpawnLimit=$AI_CAP"}
        log "Game.ini: GlobalAISpawnLimit=$AI_CAP (Most AI alive at once)"
    else
        warn "Game.ini: no [/script/theisle.tigamesession] section - GlobalAISpawnLimit NOT set"
    fi
else
    log "Game.ini: GlobalAISpawnLimit not set - $AI_CAP_WHY"
fi

MASS_HDR='[/script/theisle.tigamesession]'

# Fleet constants, the same on every egg and never an owner's field: a mass
# migration lasts 45 min, and a predator is handed a patrol zone every 5 min (#3631).
for FLEET_KV in MassMigrationDisableTime=2700 IndividualPatrolTime=300; do
    GI=$(sed "/^[[:space:]]*${FLEET_KV%%=*}[[:space:]]*=/d" <<<"$GI")
    GI=${GI/"$MASS_HDR"/"$MASS_HDR"$'\n'"$FLEET_KV"}
done

# PRIMAL_MASS_MIGRATION_TIME: seconds of uptime before each of the game's own mass
# checks. The egg default 172800 is above every restart gap, so no mass runs: on
# 0.22.157 a mass shuts every other zone, sanctuaries included, until the restart.
# A shorter value must keep each mass clear of the restart (#3600). Empty keeps the game's 12 h (#3604).
MASS_ASKED=$(echo -n "${PRIMAL_MASS_MIGRATION_TIME:-}" | tr -d '[:space:]')
MASS_T=""
if [[ "$MASS_ASKED" =~ ^[1-9][0-9]{3,7}$ ]] && [ "$MASS_ASKED" -ge 3600 ] && [ "$MASS_ASKED" -le 31536000 ]; then
    MASS_T="$MASS_ASKED"
    MASS_LINE="$MASS_HDR"$'\n'"MassMigrationTime=$MASS_T"
    GI=$(sed '/^[[:space:]]*MassMigrationTime[[:space:]]*=/d' <<<"$GI")
    GI=${GI/"$MASS_HDR"/"$MASS_LINE"}
fi

printf '%s\n' "$GI" | tr -d '\r' > "$CONFIG_DIR/Game.ini"
log "rendered Game.ini (players=$CFG_MaxPlayers, classes=$N_CLASSES, port=$GAME_PORT query=$GAME_PORT queue=$CFG_QueuePort rcon=$CFG_RconPort)"
# Said from the file the game reads, never from the variable.
if [ -n "$MASS_T" ] && [ "$(grep -cE '^[[:space:]]*MassMigrationTime[[:space:]]*=' "$CONFIG_DIR/Game.ini")" = "1" ] \
        && grep -qx "MassMigrationTime=$MASS_T" "$CONFIG_DIR/Game.ini"; then
    log "Game.ini: MassMigrationTime=$MASS_T (PRIMAL_MASS_MIGRATION_TIME) - the game's own mass-migration check is $MASS_T s after boot"
elif [ -n "$MASS_T" ]; then
    warn "Game.ini: MassMigrationTime=$MASS_T NOT WRITTEN (no $MASS_HDR section) - the game's own 12 h mass-migration check stands"
elif [ -n "$MASS_ASKED" ]; then
    warn "PRIMAL_MASS_MIGRATION_TIME='${MASS_ASKED:0:24}' REFUSED (want a whole number of seconds, 3600 to 31536000) - the game's own 12 h mass-migration check stands"
else
    log "Game.ini: MassMigrationTime left to the game (12 h) - PRIMAL_MASS_MIGRATION_TIME is empty"
fi
if [ "$(grep -cxE 'MassMigrationDisableTime=2700|IndividualPatrolTime=300' "$CONFIG_DIR/Game.ini")" = "2" ] \
        && [ "$(grep -cE '^[[:space:]]*(MassMigrationDisableTime|IndividualPatrolTime)[[:space:]]*=' "$CONFIG_DIR/Game.ini")" = "2" ]; then
    log "Game.ini: MassMigrationDisableTime=2700 IndividualPatrolTime=300"
else
    warn "Game.ini: MassMigrationDisableTime / IndividualPatrolTime NOT WRITTEN (no $MASS_HDR section) - the game's own 2 h mass and 20 min patrol hand-out stand"
fi

# ---------------------------------------------------------------------------
# RENDER Engine.ini: static template + the Primal mod's config section.
#
# The pak reads its per-server key as a UE Config property on the game session
# BP class - Engine.ini under that class's section is the SOLE token source
# (-PrimalToken stays off, #436; GetCommandLine() returns nothing in a cooked
# server, #501; config ARRAYS do not load, #572 - every value is one csv
# string). Written with LF endings: a CR lands inside the token -> 401.
# ---------------------------------------------------------------------------
ENG=$(cat "$PRIM/Engine.ini.tmpl") || refuse template_missing "Engine.ini.tmpl missing from _primal/ (reinstall the egg)"

# ---------------------------------------------------------------------------
# THE PAK'S CONFIG SECTION - per-server, from the plane's `mod_settings` block.
#
# Until 2026-09-05 the three keys below were FLEET-WIDE LITERALS here and the
# escape hatch was `PRIMAL_MOD_INI`, a generic "Key=Value;..." setter. Both are
# gone, for the reasons egg 40 already recorded:
#   * the literals mean changing one key for one customer costs a public-repo
#     commit, a CI rebuild of 4 ghcr images and an egg import;
#   * a GENERIC key setter can write ANY key under a name no allowlist checks -
#     including keys the panel gates - so it is the panel's authority with the
#     safety off. #1094 removed it on Windows. (It was DECLARED in this egg, so
#     unlike egg 40's it could actually fire.) The replacement for "a pak key
#     with no field" is to add it to the plane's `mod_settings` block.
#
# Key names + value forms are the PAK'S: True/False (not 1/0), csv (not array)
# - config ARRAYS silently do not load on a BP class (#572).
# ---------------------------------------------------------------------------

# Format a number the way egg 40's ModNum does, so the two eggs render the same
# bytes: BodyHoldSec 10 -> "10.0", AIMaxCount 40 -> "40". LC_ALL=C because a
# comma decimal separator in Engine.ini is a key the pak cannot read.
mod_num() { # $1 = raw, $2 = decimals, $3 = fallback
    local out
    out=$(LC_ALL=C printf "%.$2f" "$1" 2>/dev/null)
    if [ -n "$out" ]; then printf '%s' "$out"; else printf '%s' "$3"; fi
}

# #1593 DEFENSIVE SKIP - the LAST line of defence, and deliberately the weakest.
#
# On 2026-08-26 a paying customer's server was down 1h40m because
# `speciesCapList` held a single entry `5`. Entries are `Species:N`; with no
# colon the pak's species half parses EMPTY, the cap tick builds a package name
# with a double slash, and UE aborts - fatal one `SpeciesCapEvery` tick after
# map load, and RE-ARMED by every restart.
#
# THE REAL FIX IS AT THE PLANE (`config.ts` ENTRY_SHAPES), which refuses a
# malformed entry BY NAME so the owner is told. This is NOT that and must never
# be mistaken for it: by the time we are here the customer is not present, the
# boot is - so the only correct behaviour left is skip-and-SAY-SO. A fully
# skipped list renders EMPTY, which OMITS the line, so the pak's own default
# stands: the safe outcome, and not a silent one.
mod_csv_shaped() { # $1 = newline list, $2 = label, $3 = 1 when <Species>:<N> is required
    local kept="" idx=0 e bad
    while IFS= read -r e; do
        e=$(printf '%s' "$e" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        [ -z "$e" ] && continue
        idx=$((idx + 1))
        bad=""
        if [ "$3" = "1" ]; then
            [[ "$e" =~ ^[A-Za-z0-9_]{1,64}:[0-9]{1,9}$ ]] || bad="not <Species>:<N>"
        else
            [[ "$e" =~ ^[A-Za-z0-9_]{1,64}$ ]] || bad="not a plain species name"
        fi
        if [ -n "$bad" ]; then
            # >&2 IS LOAD-BEARING. This function's stdout IS its return
            # value (it is called inside a command substitution), so a
            # message printed on stdout is APPENDED TO THE INI VALUE:
            # SpeciesCapList= gets the log line, then a newline, then the
            # list. That is the Engine.ini line injection this guard exists
            # to prevent, caused by the guard itself. The render test caught
            # it on 2026-09-05; it is why that test exists.
            log "config: SKIPPED malformed $2 entry $idx ('$e') - $bad. The line is rendered without it. Fix it in the panel." >&2
            continue
        fi
        [ -n "$kept" ] && kept="$kept,"
        kept="$kept$e"
    done <<< "$1"
    printf '%s' "$kept"
}

declare -A PAK_EXTRA=()
# Order is egg 40's `$modDefaults` order - the cutover proof is a byte-diff and
# a reordering diff is noise that hides a real one.
PAK_EXTRA_ORDER=("BodySweepOn" "BodySweepList" "BodyHoldSec" "BodySweepLiftZ" "TreeKnockdownOn" "AIMaxCount" "SpeciesCapEvery" "AnimMaxAnimated" "AnimWriteHz")
PAK_EXTRA[BodySweepOn]="False"
PAK_EXTRA[BodySweepList]="Triceratops"
PAK_EXTRA[BodyHoldSec]="10.0"
PAK_EXTRA[BodySweepLiftZ]="150000"
PAK_EXTRA[TreeKnockdownOn]="True"
PAK_EXTRA[AIMaxCount]="40"
PAK_EXTRA[SpeciesCapEvery]="30"
# A168 (Ice 2026-09-21: "idk why we're even putting a cap in the first place") -
# the animated-skins pak knobs (BUILD 149), same defaults as egg 40: NO cap (999 is
# a number no server reaches), bandwidth held by the RATE (10 Hz = half the pak's
# own 20). Read at CDO construction, so a change lands on the next boot.
PAK_EXTRA[AnimMaxAnimated]="999"
PAK_EXTRA[AnimWriteHz]="10"

if [ -n "$CANON" ]; then
    c_has mod_settings bodySweepOn     && PAK_EXTRA[BodySweepOn]=$(c_bool mod_settings bodySweepOn)
    c_has mod_settings treeKnockdownOn && PAK_EXTRA[TreeKnockdownOn]=$(c_bool mod_settings treeKnockdownOn)
    c_has mod_settings bodySweepList   && PAK_EXTRA[BodySweepList]=$(mod_csv_shaped "$(c_list mod_settings bodySweepList)" "BodySweepList" 0)
    c_has mod_settings bodyHoldSec     && PAK_EXTRA[BodyHoldSec]=$(mod_num "$(c_str mod_settings bodyHoldSec)" 1 "10.0")
    c_has mod_settings bodySweepLiftZ  && PAK_EXTRA[BodySweepLiftZ]=$(mod_num "$(c_str mod_settings bodySweepLiftZ)" 0 "150000")
    c_has mod_settings aiMaxCount      && PAK_EXTRA[AIMaxCount]=$(mod_num "$(c_str mod_settings aiMaxCount)" 0 "40")
    c_has mod_settings speciesCapEvery && PAK_EXTRA[SpeciesCapEvery]=$(mod_num "$(c_str mod_settings speciesCapEvery)" 0 "30")
    c_has mod_settings animMaxAnimated && PAK_EXTRA[AnimMaxAnimated]=$(mod_num "$(c_str mod_settings animMaxAnimated)" 0 "999")
    c_has mod_settings animWriteHz     && PAK_EXTRA[AnimWriteHz]=$(mod_num "$(c_str mod_settings animWriteHz)" 0 "10")
fi
# A168 - the pak turns AnimWriteHz <1 or >20 into 20 (its MOST expensive rate) and
# AnimMaxAnimated <1 into 10, silently. The plane refuses both on write and clamps on
# read; this only catches a value that reached us anyway - and SAYS so.
case " 20 10 5 4 2 1 " in *" ${PAK_EXTRA[AnimWriteHz]} "*) ;; *)
    log "config: SKIPPED AnimWriteHz '${PAK_EXTRA[AnimWriteHz]}' - not one of 20/10/5/4/2/1; rendering the default 10."
    PAK_EXTRA[AnimWriteHz]="10" ;;
esac
if ! [[ "${PAK_EXTRA[AnimMaxAnimated]}" =~ ^[0-9]{1,3}$ ]] || [ "${PAK_EXTRA[AnimMaxAnimated]}" -lt 1 ]; then
    log "config: SKIPPED AnimMaxAnimated '${PAK_EXTRA[AnimMaxAnimated]}' - not a whole number 1..999; rendering the default 999."
    PAK_EXTRA[AnimMaxAnimated]="999"
fi

# #1071 WIRE SENTINELS, DERIVED - never a panel field, never authored.
# The pak reads a numeric key as UNSET (keeping its baked default) unless the
# paired `*Set=True` is present too. Emitting the number without its sentinel
# ships a setting that SILENTLY does nothing - which is what this egg did until
# 2026-09-05 for BodyHoldSec. Inserted immediately AFTER their numeric so the
# rendered byte order matches egg 40's.
PAK_ORDER_NEW=()
for K in "${PAK_EXTRA_ORDER[@]}"; do
    PAK_ORDER_NEW+=("$K")
    if [ "$K" = "BodyHoldSec" ];    then PAK_ORDER_NEW+=("BodyHoldSet"); PAK_EXTRA[BodyHoldSet]="True"; fi
    if [ "$K" = "BodySweepLiftZ" ]; then PAK_ORDER_NEW+=("BSLiftSet");   PAK_EXTRA[BSLiftSet]="True";   fi
done
PAK_EXTRA_ORDER=("${PAK_ORDER_NEW[@]}")

# EMPTY IS NOT ZERO: these two OMIT their line so the pak's own default holds.
PAK_SPECIES_CAP=""
if [ -n "$CANON" ] && c_has mod_settings speciesCapList; then
    PAK_SPECIES_CAP=$(mod_csv_shaped "$(c_list mod_settings speciesCapList)" "SpeciesCapList" 1)
fi
[ -n "$PAK_SPECIES_CAP" ] && { PAK_EXTRA_ORDER+=("SpeciesCapList"); PAK_EXTRA[SpeciesCapList]="$PAK_SPECIES_CAP"; }

# ForceDinoList: same omit-when-empty idiom. The value lands on the game's
# LAUNCH LINE, where Compsognathus/Pterodactylus are an instant client crash and
# a bricked character (#378), so the panel validates it against an allow-list
# before it ever reaches the plane. This script renders what that gated writer
# stored - it does NOT re-derive the list, and there is deliberately NO
# hardcoded fallback (one silently force-RE-ADDED Baryonyx/Oviraptor after they
# were stripped from the roster).
PAK_FORCE_DINO=""
if [ -n "$CANON" ] && c_has mod_settings forceDinoList; then
    PAK_FORCE_DINO=$(mod_csv_shaped "$(c_list mod_settings forceDinoList)" "ForceDinoList" 0)
fi

# AnimalRoster (A431): the plane sends one csv, already limited to the animals it offers, only while
# animals are picked. Rendered byte for byte or not at all, so the pick and the key cannot drift.
# The shape check refuses a line break (an Engine.ini line injection). It runs inside jq because a
# command substitution would drop a trailing line break or a NUL before bash could see it; \z, never
# $, catches the trailing one.
PAK_ANIMAL_ROSTER=""
ANIMAL_ROSTER_NOTE="not rendered - this boot's config carries no animal pick, so the game's own roster stands"
if [ -n "$CANON" ] && c_has mod_settings animalRoster; then
    AR_READ=$(cj '.config.mod_settings.animalRoster
        | if . == null or . == "" then "none"
          elif type == "string" and test("\\A[A-Za-z0-9_]{1,64}(,[A-Za-z0-9_]{1,64}){0,31}\\z") then "pick:" + .
          else "bad:" + (tostring | length | tostring) end')
    case "$AR_READ" in
        none) ;;
        pick:*)
            PAK_ANIMAL_ROSTER="${AR_READ#pick:}"
            ANIMAL_ROSTER_NOTE="$PAK_ANIMAL_ROSTER (the panel's pick)" ;;
        *)
            ANIMAL_ROSTER_NOTE="SKIPPED - the plane's value (length ${AR_READ#bad:}) is not a plain comma-separated list of names, so the line is NOT rendered and the game's own roster stands. Re-save the pick in the panel" ;;
    esac
fi

if [ "${ENABLE_PRIMAL_MOD:-0}" = "1" ] && [ -n "$PHSK" ]; then
    SESS_BLOCK="[/Game/TheIsle/Core/Session/BP_TIGameSession.BP_TIGameSession_C]"$'\n'
    SESS_BLOCK+="ApiToken=$PHSK"$'\n'
    [ -n "$PAK_FORCE_DINO" ] && SESS_BLOCK+="ForceDinoList=$PAK_FORCE_DINO"$'\n'
    for K in "${PAK_EXTRA_ORDER[@]}"; do
        SESS_BLOCK+="$K=${PAK_EXTRA[$K]}"$'\n'
    done
    [ -n "$PAK_ANIMAL_ROSTER" ] && SESS_BLOCK+="AnimalRoster=$PAK_ANIMAL_ROSTER"$'\n'

    # --- CARRY FORWARD every hand-set pak key this script does not own (#1137, #3409) ---
    # The emit REPLACES the whole section, so any key not re-emitted is destroyed on every boot.
    #
    # The set below is "keys this script OWNS", NOT "keys it emitted this boot": ForceDinoList, SpeciesCapList and
    # AnimalRoster are deliberately OMITTED when empty, so judging by what was emitted would carry their OLD value
    # forward for ever. PollURL is owned though never written: an older file still holds it.
    #
    # A carried key is operator-writable through the file manager, so the pak must never read a key whose VALUE is
    # a console command.
    PAK_MANAGED=" apitoken pollurl forcedinolist speciescaplist animalroster "
    for K in "${PAK_EXTRA_ORDER[@]}"; do
        PAK_MANAGED="$PAK_MANAGED$(echo "$K" | tr '[:upper:]' '[:lower:]') "
    done
    # The live file cannot be the only source: a clean game exit DELETES it. This copy is written at every render and
    # read only when the live file or its pak section is missing. It never holds an owned key (no ApiToken).
    # ⚠️ The game replaces this script (exec), so an edit made while the server runs is lost if that run ends cleanly.
    CARRY_FILE="$PRIM/engine-carry.ini"

    # The hand-set keys of one ini, "Key=Value" a line; the first copy of a key counts, as in the game. Fails when
    # there is no file or no pak section in it. No keys and success = somebody cleared them, which is an answer.
    hand_set_pak_keys() {
        [ -f "$1" ] || return 1
        tr -d '\r' < "$1" | awk -v managed="$PAK_MANAGED" '
            /^[[:space:]]*\[/ { on = ($0 ~ /^[[:space:]]*\[\/Game\/TheIsle\/Core\/Session\/BP_TIGameSession\.BP_TIGameSession_C\]/); if (on) found = 1; next }
            !on || /^[[:space:]]*[;#]/ || !/=/ { next }
            {
                k = $0; sub(/=.*/, "", k); gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
                v = substr($0, index($0, "=") + 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
                if (k == "" || index(managed, " " tolower(k) " ") || seen[tolower(k)]++) next
                print k "=" v
            }
            END { exit !found }'
    }
    # KEY NAMES ONLY: a carried value could be a secret, and this goes to the console.
    carried_note() { [ -n "$1" ] && echo "$(grep -c . <<<"$1") hand-set pak key(s)$2: $(sed 's/=.*//' <<<"$1" | paste -sd, - | sed 's/,/, /g')" || echo "0 hand-set pak key(s)$2: none"; }

    if CARRIED=$(hand_set_pak_keys "$CONFIG_DIR/Engine.ini"); then
        if [ -n "$CARRIED" ]; then CARRY_NOTE="carried forward $(carried_note "$CARRIED" "")"
        else CARRY_NOTE="carry-forward ran, no hand-set pak keys present"; fi
    else
        if [ -f "$CONFIG_DIR/Engine.ini" ]; then CARRY_NOTE="has no pak section"
        else CARRY_NOTE="is MISSING at boot (a clean game exit deletes it)"; fi
        if CARRIED=$(hand_set_pak_keys "$CARRY_FILE"); then
            CARRY_NOTE="$CARRY_NOTE - carried forward $(carried_note "$CARRIED" " from _primal/engine-carry.ini")"
        else
            CARRIED=""
            CARRY_NOTE="$CARRY_NOTE and there is no _primal/engine-carry.ini - no hand-set pak key could be carried"
        fi
    fi
    [ -n "$CARRIED" ] && SESS_BLOCK+="$CARRIED"$'\n'
    # Header-only when nothing is hand-set, so "cleared" never reads back as "no copy".
    if ! { printf '[%s]\n' "/Game/TheIsle/Core/Session/BP_TIGameSession.BP_TIGameSession_C"; [ -z "$CARRIED" ] || printf '%s\n' "$CARRIED"; } > "$CARRY_FILE.tmp" \
        || ! mv -f "$CARRY_FILE.tmp" "$CARRY_FILE"; then
        warn "(config) could not write _primal/engine-carry.ini - a clean exit before the next boot would lose the hand-set pak keys"
    fi

    # Idempotent: strip any existing copy of the section from the template
    # first (UE takes the first copy, so a duplicate would silently win with
    # the wrong value), then append ours.
    ENG=$(awk 'BEGIN{skip=0}
        /^\[\/Game\/TheIsle\/Core\/Session\/BP_TIGameSession\.BP_TIGameSession_C\]/{skip=1; next}
        /^\[/{skip=0}
        !skip' <<<"$ENG")
    ENG="$(printf '%s' "$ENG" | sed -e 's/[[:space:]]*$//')"$'\n\n'"$SESS_BLOCK"
    log "Engine.ini: Primal session block set (tokenlen=${#PHSK})"
    PAK_KV=""
    for K in "${PAK_EXTRA_ORDER[@]}"; do PAK_KV+="$K=${PAK_EXTRA[$K]} "; done
    log "Engine.ini: pak keys (source=$CFG_SOURCE) ForceDinoList=$PAK_FORCE_DINO $PAK_KV"
    # Rule 13: one line every boot, so no pick, the pick and a refused value never share a silence.
    log "(config) Engine.ini: AnimalRoster $ANIMAL_ROSTER_NOTE. The panel owns this key"
    # One line every boot, so "nothing was hand-set" and "the file was gone" never share a silence.
    log "(config) Engine.ini: $CARRY_NOTE"

    # Tree knockdown: the switch the pak reads (TreeKnockdownOn) also sets the game's own master cvar, which covers
    # bumps, ability hits and destruction. Off renders ti.TreeDestruction.Enabled=0; on omits it (the game's default 1).
    ENG=$(sed '/^[[:space:]]*[Tt][Ii]\.[Tt][Rr][Ee][Ee][Dd][Ee][Ss][Tt][Rr][Uu][Cc][Tt][Ii][Oo][Nn]\.[Ee][Nn][Aa][Bb][Ll][Ee][Dd][[:space:]]*=/d' <<<"$ENG")
    if [ "${PAK_EXTRA[TreeKnockdownOn]}" = "False" ]; then
        if grep -qx '\[ConsoleVariables\][[:space:]]*' <<<"$ENG"; then
            ENG=${ENG/"[ConsoleVariables]"/"[ConsoleVariables]"$'\n'"ti.TreeDestruction.Enabled=0"}
            log "Engine.ini: ti.TreeDestruction.Enabled=0 (Tree knockdown off: no tree falls or breaks)"
        else
            warn "Engine.ini: no [ConsoleVariables] section - tree knockdown NOT turned off"
        fi
    else
        log "Engine.ini: tree knockdown on (the game's own default)"
    fi
else
    log "Engine.ini: no Primal session block (mod disabled or no PHSK_KEY)"
fi

printf '%s\n' "$ENG" | tr -d '\r' > "$CONFIG_DIR/Engine.ini"
log "wrote Engine.ini (LF endings; a CR would land inside the token - 401)"

# ---------------------------------------------------------------------------
# PRIMAL PAK MOD (pakchunk50-Windows_P.{pak,ucas,utoc} - the Windows-named
# triplet mounts fine on the Linux build, proven 2026-08-04). Same lane as egg
# 40: fetch manifest, and if the version changed OR any placed file's sha
# differs, re-download ALL files to a stage, sha-verify EACH, and only when
# EVERY file verifies move the set into Content/Paks. A partial triplet is
# NEVER placed. sha is the authority, version only the fast path (#410).
# Fail-soft: a customer server must still start if the manifest is unreachable
# - it boots with whatever pak is already on disk (possibly none).
# ---------------------------------------------------------------------------
PAK_VER_FILE="$PRIM/primal-pak.version"

# ---------------------------------------------------------------------------
# PAK GATE: the pak mounts only on a game build it is proven on. The manifest's
# `gameBuilds` lists the Steam buildids it is proven on; ["*"] marks a lab
# manifest that mounts on any build. A build not listed, no list, or an install
# whose build cannot be read: the pak triplet moves to _primal/pak-held, the log
# says why and the plane is told (`skipped` = the gate's code). The binary stays
# patched (the vanilla binary is never launched); only our pak is off. A manifest
# that lists this build mounts the pak again on the next boot.
# ⛔ ENABLE_PRIMAL_MOD=0 takes the pak off the same way: a pak left on disk mounts on the patched binary.
# ---------------------------------------------------------------------------
PAK_HELD_DIR="$PRIM/pak-held"
PAK_PROOF_FILE="$PRIM/primal-pak.gamebuilds"
PAK_GATE_MARK="$PRIM/primal-pakgate.pending"
GAME_BID=$(manifest_buildid "$ROOT/steamapps/appmanifest_412680.acf")

# stdin: a manifest. Prints one listed build per line; exit 1 when there is no gameBuilds list.
game_builds() {
    local arr
    arr=$(tr -d '\r\n' | grep -o '"gameBuilds"[[:space:]]*:[[:space:]]*\[[^]]*\]') || return 1
    printf '%s' "${arr#*[}" | grep -o '"[^"]*"' | tr -d '"' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -v '^$'
    return 0
}
# $1 = installed build, $2 = "listed" or "none", stdin = the listed builds. Prints "open|closed code why".
pak_gate() {
    local bid="$1" have="$2" list
    list=$(cat | tr '\n' ' ' | sed 's/ *$//')
    if [ "$have" != "listed" ]; then echo "closed pak_proof_missing the pak manifest lists no gameBuilds, so this pak is proven on no game build"; return; fi
    if printf ' %s ' "$list" | grep -q ' \* '; then echo "open any_build lab manifest: gameBuilds [\"*\"] mounts on any game build"; return; fi
    if [ -z "$bid" ]; then echo "closed game_build_unknown the installed game build could not be read from steamapps/appmanifest_412680.acf (pak proven on: ${list:-none})"; return; fi
    if printf ' %s ' "$list" | grep -q " $bid "; then echo "open proven proven on game build $bid"; return; fi
    echo "closed pak_game_build_unproven game build $bid is not one this pak is proven on (${list:-none})"
}
hold_pak() { # moves the triplet aside; prints what it took off, exit 1 if any of it is still in Paks
    local f off=""
    for f in "$PAKS_DIR"/pakchunk50-Windows_P.*; do
        [ -f "$f" ] || continue
        mkdir -p "$PAK_HELD_DIR" && mv -f "$f" "$PAK_HELD_DIR/" && off="$off $(basename "$f")"
    done
    rm -f "$PAK_VER_FILE"
    printf '%s' "${off# }"
    ! ls "$PAKS_DIR"/pakchunk50-Windows_P.* >/dev/null 2>&1
}
report_pakgate() { # $1 = true|false, $2 = code, $3 = reason, $4 = mark to clear once recorded; retried in the background
    [ -n "$PHSK" ] || { warn "pak-gate: NOT reported off-box: no PHSK_KEY on this server"; return 0; }
    local reason body
    reason=$(printf '%s' "$3" | tr -d '"\\' | tr -c '\40-\176' ' ' | cut -c1-480)
    if [ "$1" = "true" ]; then
        body="{\"stage\":\"inject\",\"game\":\"evrima\",\"ok\":true,\"attempts\":0,\"reason\":\"${reason}\",\"dll\":\"pakchunk50\",\"volume\":\"$ROOT\",\"gameBuild\":\"${GAME_BID}\",\"pakVersion\":\"${PM_VER:-}\"}"
    else
        body="{\"stage\":\"inject\",\"game\":\"evrima\",\"ok\":false,\"attempts\":0,\"skipped\":\"$2\",\"reason\":\"${reason}\",\"dll\":\"pakchunk50\",\"volume\":\"$ROOT\",\"gameBuild\":\"${GAME_BID}\",\"pakVersion\":\"${PM_VER:-}\"}"
    fi
    ( n=0; while [ "$n" -lt 30 ]; do
        n=$((n + 1))
        resp=$(curl -sS --max-time 10 -w '\n%{http_code}' -X POST -H "Authorization: Bearer $PHSK" \
            -H "Content-Type: application/json" -d "$body" "$DATA_BASE/v1/boot-report" 2>/dev/null)
        if [ "$(printf '%s' "$resp" | tail -n1)" = "200" ] && printf '%s' "$resp" | grep -Eq '"recorded"[[:space:]]*:[[:space:]]*true'; then
            [ -n "$4" ] && rm -f "$4"; exit 0
        fi
        sleep 60
      done ) >/dev/null 2>&1 &
}

# The kept list describes the pak ON DISK, so it is written only once that pak is the manifest's.
save_pak_proof() { [ "$PM_LIST" = listed ] && printf '%s\n%s\n%s\n' "$1" "$PM_LIST" "$PM_BUILDS" > "$PAK_PROOF_FILE" 2>/dev/null; return 0; }
# Prints "listed" + the kept builds for pak $1, or "none" when none was kept for that version.
read_pak_proof() {
    if [ -n "$1" ] && [ "$(head -n1 "$PAK_PROOF_FILE" 2>/dev/null)" = "$1" ] && [ "$(sed -n 2p "$PAK_PROOF_FILE" 2>/dev/null)" = "listed" ]; then
        echo listed; tail -n +3 "$PAK_PROOF_FILE"
    else echo none; fi
}

PM=""; PM_VER=""; PM_LIST=none; PM_BUILDS=""
PAK_GATE="closed mod_off ENABLE_PRIMAL_MOD != 1"
if [ "${ENABLE_PRIMAL_MOD:-0}" = "1" ]; then
    PAK_MANIFEST_URL=$(env_or "${PRIMAL_MOD_MANIFEST:-}" "$R2_BASE/primal-mod-evrima-pak/latest.json")
    PM=$(curl -fsS --max-time 20 "$PAK_MANIFEST_URL" 2>/dev/null)
    PROOF_FROM="the manifest"
    if [ -n "$PM" ]; then
        PM_VER=$(m_field "$PM" version)
        if BUILDS=$(printf '%s' "$PM" | game_builds); then HAVE_LIST=listed; else HAVE_LIST=none; BUILDS=""; fi
        PM_LIST=$HAVE_LIST; PM_BUILDS=$BUILDS
    else
        # Unreachable manifest: the list kept with the pak on disk still decides, never a guess.
        HAVE_LIST=none; BUILDS=""; PROOF_FROM="no manifest and no kept list"
        HAVE_VER=$(cat "$PAK_VER_FILE" 2>/dev/null | tr -d '[:space:]')
        if [ -n "$HAVE_VER" ] && [ "$(head -n1 "$PAK_PROOF_FILE" 2>/dev/null)" = "$HAVE_VER" ] && [ "$(sed -n 2p "$PAK_PROOF_FILE" 2>/dev/null)" = "listed" ]; then
            HAVE_LIST=listed; BUILDS=$(tail -n +3 "$PAK_PROOF_FILE"); PROOF_FROM="the list kept with pak $HAVE_VER (manifest unreachable)"
        fi
    fi
    PAK_GATE=$(printf '%s\n' "$BUILDS" | pak_gate "$GAME_BID" "$HAVE_LIST")
    GATE_CODE=$(echo "$PAK_GATE" | cut -d' ' -f2); GATE_WHY=$(echo "$PAK_GATE" | cut -d' ' -f3-)
    log "pak-gate: game build ${GAME_BID:-UNKNOWN}, pak ${PM_VER:-?} from $PROOF_FROM -> $( [ "${PAK_GATE%% *}" = open ] && echo MOUNT || echo VANILLA) ($GATE_CODE): $GATE_WHY"
fi
GATE_CODE=$(echo "$PAK_GATE" | cut -d' ' -f2); GATE_WHY=$(echo "$PAK_GATE" | cut -d' ' -f3-)
if [ "${PAK_GATE%% *}" != "open" ]; then
    HELD_ERR=""
    HELD_OFF=$(hold_pak) || HELD_ERR="still in Paks after the hold: $(ls "$PAKS_DIR"/pakchunk50-Windows_P.* 2>/dev/null | xargs -r -n1 basename | tr '\n' ' ')"
    [ -n "$HELD_ERR" ] && warn "pak-gate: *** HOLD FAILED: $HELD_ERR - the pak may still mount on a game build it is not proven on"
    [ -n "$HELD_OFF" ] && log "pak-gate: took off: $HELD_OFF (kept in _primal/pak-held)"
    [ "$GATE_CODE" != "mod_off" ] && warn "pak-gate: *** BOOTING WITHOUT THE PRIMAL PAK ($GATE_CODE): no telemetry, admin or storage this boot."
    # mod_off is reported too: the plane must know the pak is off on purpose, or it restarts the server to bring it back.
    echo "$GATE_CODE" > "$PAK_GATE_MARK" 2>/dev/null
    report_pakgate false "$GATE_CODE" "$GATE_WHY${HELD_ERR:+; HOLD FAILED: $HELD_ERR}" ""
elif [ -f "$PAK_GATE_MARK" ]; then
    report_pakgate true "" "pak ${PM_VER:-?} $GATE_WHY" "$PAK_GATE_MARK"
fi
# Once the gate opens, a held triplet that is not the manifest's pak (by sha256) goes: the download fetches the manifest's own.
if [ "${PAK_GATE%% *}" = "open" ] && [ -n "$PM" ] && [ -d "$PAK_HELD_DIR" ]; then
    HELD_SAME=1
    mapfile -t H_NAMES < <(m_fields "$PM" name)
    mapfile -t H_SHAS < <(m_fields "$PM" sha256)
    for i in "${!H_NAMES[@]}"; do
        [ "$(sha256_of "$PAK_HELD_DIR/${H_NAMES[$i]}")" = "${H_SHAS[$i]}" ] || { HELD_SAME=0; break; }
    done
    if [ "$HELD_SAME" = 0 ]; then
        if rm -rf "$PAK_HELD_DIR"; then log "pak-gate: cleared _primal/pak-held: it held another pak than ${PM_VER:-?}"; else warn "pak-gate: could not clear _primal/pak-held"; fi
    fi
fi

if [ "${PAK_GATE%% *}" = "open" ]; then
    if [ -z "$PM" ]; then
        log "primal-pak: manifest unreachable ($PAK_MANIFEST_URL) - booting with existing pak (if any)"
    else
        PM_VER=$(m_field "$PM" version)
        PM_BUILD=$(m_field "$PM" build)
        mapfile -t P_NAMES < <(m_fields "$PM" name)
        mapfile -t P_URLS  < <(m_fields "$PM" url)
        mapfile -t P_SHAS  < <(m_fields "$PM" sha256)
        HAVE_VER=$(cat "$PAK_VER_FILE" 2>/dev/null | tr -d '[:space:]')
        NEEDS=0
        [ "$PM_VER" != "$HAVE_VER" ] && NEEDS=1
        if [ "$NEEDS" = "0" ]; then
            for i in "${!P_NAMES[@]}"; do
                DST="$PAKS_DIR/${P_NAMES[$i]}"
                if [ ! -f "$DST" ] || [ "$(sha256_of "$DST")" != "$(echo "${P_SHAS[$i]}" | tr 'A-F' 'a-f')" ]; then
                    NEEDS=1; break
                fi
            done
        fi
        if [ "$NEEDS" = "1" ]; then
            log "primal-pak: updating '$HAVE_VER' -> '$PM_VER' (${#P_NAMES[@]} files)..."
            mkdir -p "$PAKS_DIR"
            STAGE="$PRIM/pak-stage"
            rm -rf "$STAGE"; mkdir -p "$STAGE"
            ALL_OK=1
            for i in "${!P_NAMES[@]}"; do
                TMPF="$STAGE/${P_NAMES[$i]}"
                curl -fsS --max-time 600 -o "$TMPF" "${P_URLS[$i]}" 2>/dev/null
                SHA=$(sha256_of "$TMPF")
                if [ "$SHA" != "$(echo "${P_SHAS[$i]}" | tr 'A-F' 'a-f')" ]; then
                    log "primal-pak: sha256 MISMATCH on ${P_NAMES[$i]} (got ${SHA:0:16}) - discarding this update"
                    ALL_OK=0; break
                fi
            done
            if [ "$ALL_OK" = "1" ]; then
                for i in "${!P_NAMES[@]}"; do
                    mv -f "$STAGE/${P_NAMES[$i]}" "$PAKS_DIR/${P_NAMES[$i]}"
                done
                echo "$PM_VER" > "$PAK_VER_FILE"
                save_pak_proof "$PM_VER"
                log "primal-pak: pak $PM_VER ready ($PM_BUILD) -> $PAKS_DIR"
            elif [ -n "$HAVE_VER" ] && [ "$HAVE_VER" != "$PM_VER" ]; then
                # The gate proved the manifest's pak; the older one still on disk mounts only on its own kept list.
                OWN=$(read_pak_proof "$HAVE_VER")
                OWN_GATE=$(printf '%s\n' "$OWN" | tail -n +2 | pak_gate "$GAME_BID" "$(printf '%s\n' "$OWN" | head -n1)")
                OWN_CODE=$(echo "$OWN_GATE" | cut -d' ' -f2); OWN_WHY=$(echo "$OWN_GATE" | cut -d' ' -f3-)
                if [ "${OWN_GATE%% *}" = "open" ]; then
                    log "primal-pak: update discarded on verify failure - pak $HAVE_VER stays in use: its kept list says $OWN_WHY"
                else
                    HELD_ERR=""
                    HELD_OFF=$(hold_pak) || HELD_ERR="still in Paks after the hold"
                    if [ -z "$HELD_ERR" ]; then
                        log "primal-pak: update discarded on verify failure - pak $HAVE_VER on disk is not proven on this game build ($OWN_CODE): took off $HELD_OFF, no Primal pak this boot"
                    else
                        warn "primal-pak: update discarded AND the hold of pak $HAVE_VER FAILED - it may mount on a game build it is not proven on"
                    fi
                    echo "$OWN_CODE" > "$PAK_GATE_MARK" 2>/dev/null
                    report_pakgate false "$OWN_CODE" "update to pak $PM_VER failed; pak $HAVE_VER: $OWN_WHY${HELD_ERR:+; HOLD FAILED: $HELD_ERR}" ""
                fi
            else
                log "primal-pak: update discarded on verify failure - keeping the existing pak (if any)"
            fi
            rm -rf "$STAGE"
        else
            save_pak_proof "$HAVE_VER"
            log "primal-pak: up to date ($HAVE_VER)"
        fi
    fi
    [ -z "$PHSK" ] && log "primal-pak: WARNING: no PHSK_KEY set - the pak will load but cannot authenticate to the data plane"
    # NO SIGBYPASS LANE ON LINUX - deliberate, not an omission. The Windows egg
    # places dsound.dll + UniversalSigBypasser.asi; here the signature bypass is
    # inside the modded binary fetched above (which is why vanilla is forbidden).
    log "sigbypass: not needed on Linux (built into the modded binary; see README)"
elif [ "${ENABLE_PRIMAL_MOD:-0}" = "1" ]; then
    log "primal-pak: held by the pak gate ($GATE_CODE) - no Primal pak this boot"
else
    log "primal-pak: disabled (ENABLE_PRIMAL_MOD != 1)"
fi

# ---------------------------------------------------------------------------
# No startup report here: the product learns this server is up from its own
# boot-config fetch and its vitals (#2337).
# ---------------------------------------------------------------------------


# Dry-run hook: render the configs and stop (local tests + config preview).
if [ "${PRIMAL_RENDER_ONLY:-0}" = "1" ]; then log "(render-only) done"; exit 0; fi

# ---------------------------------------------------------------------------
# LAUNCH. exec, foreground - the Linux Shipping binary does not detach, so
# Wings tracks the real server process (no supervision loop needed, unlike the
# Windows wrapper).
#
# Arg shape matches the PROVEN Linux launch (testing:deathmatch / the clone):
#   -QueryPort=$PORT -Port=$PORT -ini:Engine:[EpicOnlineServices]:...
# QUERY PORT == GAME PORT, always - baked, no variable, Ice's rule.
# ---------------------------------------------------------------------------
EOS_ID=$(env_or "${EOS_CLIENT_ID:-}" "xyza7891gk5PRo3J7G9puCJGFJjmEguW")
EOS_SECRET=$(env_or "${EOS_CLIENT_SECRET:-}" "pKWl6t5i9NJK8gTpVlAxzENZ65P8hYzodV8Dqe5Rlc8")

EXTRA_ARGS=()
# ---------------------------------------------------------------------------
# 🔴 MULTIHOME IS OPT-IN HERE, AND MUST NOT DEFAULT TO $SERVER_IP.
#
# Egg 40 defaults it to the allocation IP that feathers injects as SERVER_IP,
# and that is correct THERE: on the native-Windows node the public IP really is
# on the box's own interface. In a Docker container it is NOT - the container
# sees only its bridge address, so `-MULTIHOME=<public ip>` makes UE try to bind
# an address it does not have:
#
#   LogNet: Warning: Could not create socket for bind address 172.93.100.254,
#           got error BSD IPv4/6: binding to port 25053 failed (21)
#   LogNet: Error: LoadMap: failed to Listen(...Gateway?Name=Player?listen)
#
# The server then never listens, never creates an EOS session, and therefore can
# NEVER be ingested into the in-game community list - which is the entire reason
# this egg exists (#652). Measured on the proving server 2026-08-04; carrying the
# egg-40 line over unchanged is what produced it.
#
# The proven-working Linux references (egg 17 / the listing-test clone) pass no
# -MULTIHOME at all and are listed, so all-interfaces is the right default here.
# MULTIHOME_IP survives as an ADMIN escape hatch for a future multi-IP node, and
# only takes effect when someone sets it deliberately.
# ---------------------------------------------------------------------------
MULTIHOME=$(echo -n "${MULTIHOME_IP:-}" | tr -d '[:space:]')
if [ -n "$MULTIHOME" ] && [ "$MULTIHOME" != "0.0.0.0" ] && [[ "$MULTIHOME" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
    # Refuse an address this container cannot actually bind, rather than letting
    # UE fail to listen and look like a mysterious "server won't start".
    if ip -4 addr show 2>/dev/null | grep -q "inet ${MULTIHOME}/"; then
        EXTRA_ARGS+=("-MULTIHOME=$MULTIHOME")
        export EOS_OVERRIDE_HOST_IP="$MULTIHOME"
        log "start: MULTIHOME=$MULTIHOME + EOS_OVERRIDE_HOST_IP (advertise this IP to the server browser)"
    else
        warn "MULTIHOME_IP=$MULTIHOME is NOT on any interface in this container - IGNORING it."
        warn "Binding it would fail (BSD error 21) and the server would never listen or"
        warn "create an EOS session. Binding all interfaces instead."
    fi
elif [ -n "${SERVER_IP:-}" ]; then
    log "start: multihome not set - binding all interfaces (SERVER_IP=${SERVER_IP} is deliberately NOT used; a container cannot bind it)"
fi
# -PrimalForceDino is INERT in a cooked server (#501) - the Engine.ini
# ForceDinoList key above is what the pak loads. Passed anyway for parity with
# egg 40's launch line. Per #387 treat it as single-species.
if [ -n "$PAK_FORCE_DINO" ]; then
    EXTRA_ARGS+=("-PrimalForceDino=$PAK_FORCE_DINO")
    log "start: PrimalForceDino=$PAK_FORCE_DINO (force-enabled species; ini key is the live path)"
fi
# -PrimalToken is DISABLED BY DEFAULT (#436): with the flag AND Engine.ini both
# set, the token read 54 bytes for a 53-byte key. Engine.ini is the single
# token source. PRIMAL_TOKEN_ARG=1 puts the flag back for diagnostics.
if [ "${PRIMAL_TOKEN_ARG:-0}" = "1" ] && [ "${ENABLE_PRIMAL_MOD:-0}" = "1" ] && [ -n "$PHSK" ]; then
    EXTRA_ARGS+=("-PrimalToken=$PHSK")
    log "start: PrimalToken set (len=${#PHSK}) - launch-flag token path ENABLED"
elif [ "${ENABLE_PRIMAL_MOD:-0}" = "1" ] && [ -n "$PHSK" ]; then
    log "start: PrimalToken flag omitted - Engine.ini is the single token source (len=${#PHSK})"
fi

# The launch after a refused start is the report that clears its page.
if [ -f "$REFUSED_MARK" ]; then
    if [ -z "$PHSK" ]; then
        rm -f "$REFUSED_MARK"
    elif report_start true "" "" 1; then
        rm -f "$REFUSED_MARK"
        log "start: told the data plane this server is launching again after a refused start"
    else
        warn "start: could NOT tell the data plane this server is launching again ($START_REPORT) - kept for the next boot. The refused-start alert otherwise clears itself after 24 h."
    fi
fi

log "start: launching on port $GAME_PORT (query $GAME_PORT, queue $CFG_QueuePort, rcon $CFG_RconPort)..."
exec "$GAME_BINARY" ${MAP_ARG[@]+"${MAP_ARG[@]}"} \
    -QueryPort="$GAME_PORT" -Port="$GAME_PORT" \
    "${EXTRA_ARGS[@]}" \
    "-ini:Engine:[EpicOnlineServices]:DedicatedServerClientId=${EOS_ID}" \
    "-ini:Engine:[EpicOnlineServices]:DedicatedServerClientSecret=${EOS_SECRET}"
