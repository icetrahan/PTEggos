# Primal — The Isle: Evrima startup wrapper (feathers / native-Windows node).
#
# Each boot: SteamCMD update -> RENDER Game.ini/Engine.ini from data -> launch.
# Game.ini is a DERIVED artifact, regenerated every boot from the settings below.
# The customer never edits Game.ini directly (The Isle corrupts it) - they edit
# DATA, and we render fresh each boot. Corruption becomes a non-issue.
#
# Settings come from ONE place (Ice's ruling, 2026-08-10 - supersedes #24/#356):
#   1. DEFAULTS (below)   baseline, used ONLY when the plane has never been reached
#   2. THE DATA PLANE     >> THE SINGLE SOURCE OF TRUTH. `GET /v1/boot-config`,
#      authenticated with this server's own phsk key. The customer's Primal Hosted
#      panel writes it; this script fetches and renders. Last-known-good is cached
#      to _primal/boot-config.cache.json so a plane outage cannot stop a boot.
#
# ⛔ THE server-config.json OVERLAY IS GONE. It was a file nothing on the platform
#    could write, and it silently outranked the customer's panel - it froze Dino
#    Vibes' admin list in BOTH directions (an add and a removal both discarded,
#    both sides reading 17, so every count check passed). #1101/#450/#20.
#    ⛔ Do not reintroduce it, and do not add a customer setting as an egg
#    variable: egg variables are BOOTSTRAP ONLY now (see section 2).
#
# Ports come from Panel ALLOCATIONS (not variables, so not customer-editable):
#   game/query = SERVER_PORT | queue = SERVER_PORT_1 | rcon = SERVER_PORT_2

$ErrorActionPreference = 'Stop'
$root  = (Get-Location).Path
$game  = Join-Path $root 'server'
$steam = Join-Path $root 'steamcmd\steamcmd.exe'
$tmpl  = Join-Path $root '_primal'

# DEBUG instrumentation: record wrapper lifecycle so we can see exactly how far
# it gets and whether it throws / the launch returns early. (Temporary.)
$script:dbg = Join-Path $tmpl 'wrapper-debug.log'
function Dbg($m) { "$(Get-Date -Format 'HH:mm:ss.fff') pid=$PID  $m" | Out-File -FilePath $script:dbg -Append -Encoding ascii }
"===== wrapper start $(Get-Date -Format o) =====" | Out-File -FilePath $script:dbg -Encoding ascii
Dbg "begin"

function To-Bool([string]$v, [string]$fallback) {
    if ([string]::IsNullOrWhiteSpace($v)) { return $fallback }
    if ($v -match '^(1|true|yes|on)$') { return 'True' } else { return 'False' }
}
function Split-Csv([string]$v) {
    if ([string]::IsNullOrWhiteSpace($v)) { return @() }
    return @($v -split '[,\r\n]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
}
function EnvOr([string]$v, [string]$fb) { if ([string]::IsNullOrWhiteSpace($v)) { return $fb } else { return $v } }

# ---------------------------------------------------------------------------
# 🔴 THE SERVER KEY, TRIMMED ONCE, USED EVERYWHERE.
#
# The panel's API reports this variable as 53 chars, but the value injected into
# the container carried a trailing character - the mod booted `tokenlen=54` for a
# 53-char phsk_ key and every data-plane / rt call 401'd. Auth is a SHA-256 hash
# lookup, so one stray byte doesn't degrade it, it misses the row entirely.
# Trim here, at the single point of entry, so the launch flag and Engine.ini can
# never disagree or carry whitespace again. Never log the value - length only.
# ---------------------------------------------------------------------------
# ⚠️ DEFENCE-IN-DEPTH ONLY - this is NOT the fix for the tokenlen=54 bug.
#
# Settled by measurement 2026-07-29, do not re-derive:
#   * This block has NEVER stripped a byte in production. Every boot logs
#     `rawLen=53 finalLen=53 strippedBytes=0`.
#   * The panel TRIMS trailing whitespace on write, so a dirty value cannot even
#     be stored in the egg variable. Tested: wrote key+space (54 B), panel stored
#     53 B, sha256 unchanged. Via the panel path this code is UNREACHABLE.
#   * What actually fixed tokenlen=54 was removing the SECOND token source
#     (-PrimalToken, see the launch section) - BUGS #436. 05:29 boot and 05:33
#     boot differed ONLY by that flag: 54 -> 53, with this block present and
#     inert in both.
#
# It stays because it is free and it covers a write path the panel doesn't police
# (a direct panel-DB edit, a future provisioning script). ⛔ But do NOT treat it
# as the thing keeping auth alive, and do NOT "simplify" the launch flag back on
# because this looks like it would catch the result - it would not. The two
# load-bearing pieces are: -PrimalToken OFF, and Engine.ini written with LF.
#
# Extract the key by its own shape: phsk_ + 48 hex chars. Whatever surrounds it -
# quote, semicolon, NUL, BOM, newline - is discarded. Falls back to the trimmed
# raw value if the pattern doesn't match, so a future key-format change degrades
# to today's behaviour instead of silently blanking the token.
$phskRaw = '' + $env:PHSK_KEY
$phsk    = $phskRaw.Trim()
$phskM   = [regex]::Match($phskRaw, 'phsk_[0-9a-fA-F]{48}')
if ($phskM.Success) { $phsk = $phskM.Value }
Dbg ("phsk key: rawLen={0} finalLen={1} patternMatched={2} strippedBytes={3}" -f `
     $phskRaw.Length, $phsk.Length, $phskM.Success, ($phskRaw.Length - $phsk.Length))
if ($phskRaw.Length -ne $phsk.Length) {
    # Byte codes of everything we removed - names the culprit exactly once, no secret.
    $extra = ($phskRaw.ToCharArray() | Where-Object { $phsk.IndexOf($_) -lt 0 } | ForEach-Object { [int]$_ }) -join ','
    Dbg ("phsk key: stripped char codes=[{0}]" -f $extra)
}

# ---------------------------------------------------------------------------
# 1) DEFAULTS
# ---------------------------------------------------------------------------
$defaultClasses = @(
    'Dryosaurus','Hypsilophodon','Maiasaura','Pachycephalosaurus','Stegosaurus',
    'Tenontosaurus','Carnotaurus','Ceratosaurus','Deinosuchus','Dilophosaurus',
    'Herrerasaurus','Omniraptor','Pteranodon','Troodon','Beipiaosaurus','Gallimimus',
    'Diabloceratops','Triceratops','Allosaurus','Tyrannosaurus','Kentrosaurus',
    'Austroraptor','Oviraptor','Baryonyx'
)
$cfg = @{
    ServerName            = 'Primal Heaven Evrima'
    MaxPlayers            = '150'
    ServerPasswordEnabled = 'False'
    ServerPassword        = ''
    RconEnabled           = 'False'
    RconPassword          = 'CHANGEME'
    Discord               = 'https://discord.gg/primalheaven'
    CorpseDecay           = '1'      # platform default RULED 1 (Ice 2026-08-25, BUGS #1574);
                                     # must stay == plane CONFIG_DEFAULTS.server_settings.corpseDecay
    AdminSteamIds         = @()
    VipSteamIds           = @()
    AllowedClasses        = $defaultClasses
    # ---- gameplay knobs (customer-configurable; canonical values come from
    #      the data plane's `server_settings` block - these are the FIRST-BOOT
    #      fallback only, and must stay equal to that block's declared defaults) ----
    EnableHumans          = 'True'
    DayLength             = '45'
    NightLength           = '20'
    GrowthMultiplier      = '1'
    EnableGlobalChat      = 'True'
    # ⛔ Every value from here to QueueEnabled equals the plane's
    #    CONFIG_DEFAULTS.server_settings. `isles/evrima-linux/verify.py` gate 10 fails
    #    when this table or the Linux wrapper's drifts from it (#3326).
    EnableAI              = 'True'
    AIDensity             = '0.25'
    SpawnFish             = 'True'
    EnableMutations       = 'True'
    EnableDiets           = 'True'
    FallDamage            = 'True'
    AllowReplay           = 'True'
    DynamicWeather        = 'False'
    WhitelistEnabled      = 'False'
    SpawnPlants           = 'True'
    PlantMultiplier       = '1'
    EnableMigration       = 'True'
    EnableMassMigration   = 'True'
    EnablePatrolZones     = 'True'
    UseRegionSpawning     = 'False'
    UseRegionSpawnCooldown = 'False'
    RegionSpawnCooldownSeconds = '150'
    MapName               = 'Gateway'
    QueueEnabled          = 'True'
    # Empty = the AISpawnInterval line is OMITTED from Game.ini entirely (the game
    # then uses its own internal default). Same idiom as -PrimalForceDino: we do not
    # know the engine default, so we refuse to guess one and pin it on every server.
    AISpawnInterval       = ''
}
# ⛔ `Extra` IS GONE (Ice, 2026-08-10). It was the overlay's generic
# `[tigamesession]` key setter - it could write ANY key under a name no allowlist
# checked, so it could set MaxPlayerCount or RCON behind the panel's back. The
# replacement for "a Game.ini key with no field" is to add it to the data plane's
# `server_settings` block, which is a plane deploy - cheaper than an egg import,
# and visible in the panel. ⛔ Do not reintroduce a generic key setter here.

# ---------------------------------------------------------------------------
# 2) CANONICAL CONFIG — fetched from the data plane (Ice's ruling, 2026-08-10)
# ---------------------------------------------------------------------------
# ⭐ THIS IS THE SINGLE SOURCE OF TRUTH. It supersedes DECISIONS #24/#356, under
# which egg VARIABLES were canonical and this script layered
# defaults -> egg vars -> the server-config.json overlay.
#
# WHY IT CHANGED. Config lived in FIVE places that disagreed, and the overlay —
# a file NOTHING on the platform could write — silently outranked the customer's
# panel. Measured on Dino Vibes: the panel listed 17 admins INCLUDING Ice, the
# overlay listed 17 EXCLUDING him, and Game.ini rendered the overlay's. Worse,
# the freeze ran BOTH ways: an admin the owner had REMOVED was still live. One
# add and one removal cancelled out, so both lists read 17 and every count-based
# check ever run on that server passed (BUGS #1101, #450, #20).
#
# NOW: the panel writes the data plane; this script FETCHES and renders. Egg
# variables are BOOTSTRAP ONLY (PHSK_KEY, ports, AUTO_UPDATE, ENABLE_PRIMAL_MOD,
# FORCE_CLEAN_UPDATE, MULTIHOME_IP, PRIMAL_MOD_MANIFEST). ⛔ Do NOT re-add a
# customer setting as an egg variable — that is how we get back to two stores.
#
# 🔴 THE FAIL-SAFE LADDER, AND ALL THREE RUNGS MUST STAY DISTINGUISHABLE.
# A server MUST boot when the plane is unreachable, but it must NEVER quietly
# render something other than what the owner saved. Hard rule 13: a skip is not
# a success, and an unconfigured boot with a clean log is a server with NO
# ADMINS. Each rung below prints its own sentence and none of them says "ok".
#   1. FETCHED  -> render it, and cache it as last-known-good
#   2. CACHED   -> plane unreachable; render the cache and SAY how old it is
#   3. DEFAULTS -> no plane, no cache (first boot only); render defaults and SHOUT
# ---------------------------------------------------------------------------
$bootCache = Join-Path $tmpl 'boot-config.cache.json'
$cfgSource = 'defaults'
$canon     = $null

if ($phsk) {
    $dataBaseCfg = (EnvOr $env:PRIMAL_DATA_BASE 'https://data.primalhosted.com').TrimEnd('/')
    try {
        $ProgressPreference = 'SilentlyContinue'
        $canon = Invoke-RestMethod -Uri "$dataBaseCfg/v1/boot-config" -Headers @{ Authorization = "Bearer $phsk"; 'X-Primal-Day-Night' = '1' } -TimeoutSec 20
        $cfgSource = 'fetched'
        # Cache only a FETCH. Writing the cache on any other path would let a
        # degraded boot overwrite the last known-good with something worse.
        try { ($canon | ConvertTo-Json -Depth 12) | Out-File -FilePath $bootCache -Encoding utf8 -Force } catch {
            Write-Host "(config) WARNING could not write boot-config cache: $($_.Exception.Message)"
        }
    } catch {
        $why = $_.Exception.Message
        if (Test-Path $bootCache) {
            try {
                $canon = Get-Content $bootCache -Raw | ConvertFrom-Json
                $cfgSource = 'cache'
                $age = (New-TimeSpan -Start (Get-Item $bootCache).LastWriteTimeUtc -End (Get-Date).ToUniversalTime())
                Write-Host ""
                Write-Host "(config) *** DATA PLANE UNREACHABLE - RENDERING FROM CACHE ***"
                Write-Host "(config)     reason: $why"
                Write-Host ("(config)     cache written {0:N0} min ago (updatedAt={1})" -f $age.TotalMinutes, $canon.updatedAt)
                Write-Host "(config)     WARNING: ANY PANEL CHANGE SINCE THEN IS NOT APPLIED ON THIS BOOT."
                Write-Host ""
            } catch {
                Write-Host "(config) *** CACHE PRESENT BUT UNREADABLE ($($_.Exception.Message)) - falling through to defaults ***"
                $canon = $null
            }
        } else {
            Write-Host "(config) plane unreachable and no cache: $why"
        }
    }
} else {
    Write-Host "(config) no PHSK_KEY - cannot fetch canonical config"
}

if (-not $canon) {
    Write-Host ""
    Write-Host "(config) *** NO CANONICAL CONFIG AND NO CACHE - THIS SERVER IS UNCONFIGURED ***"
    Write-Host "(config)     Booting on built-in defaults: NO ADMINS, NO VIPs, default dino roster."
    Write-Host "(config)     Expected only on a server's FIRST boot. Otherwise the plane or the key is wrong."
    Write-Host ""
}
Dbg "canonical config source=$cfgSource"

# --- map the canonical block onto $cfg -------------------------------------
# Every field is applied ONLY when the block actually carries it, so a plane
# that ships a NEW field before this wrapper knows it cannot blank an old one.
$ss = $null; $ms = $null
if ($canon -and $canon.config) { $ss = $canon.config.server_settings; $ms = $canon.config.mod_settings }

function Has($o, [string]$n) { return ($null -ne $o) -and ($null -ne $o.PSObject.Properties[$n]) }
function PsBool($v) { if ($v) { return 'True' } else { return 'False' } }

$mapLabel = $null
if ($ss) {
    if (Has $ss 'serverName')            { $cfg.ServerName            = [string]$ss.serverName }
    if (Has $ss 'maxPlayers')            { $cfg.MaxPlayers            = [string]$ss.maxPlayers }
    if (Has $ss 'serverPassword')        { $cfg.ServerPassword        = [string]$ss.serverPassword }
    if (Has $ss 'rconPassword')          { $cfg.RconPassword          = [string]$ss.rconPassword }
    if (Has $ss 'discordUrl')            { $cfg.Discord               = [string]$ss.discordUrl }
    if (Has $ss 'corpseDecay')           { $cfg.CorpseDecay           = [string]$ss.corpseDecay }
    if (Has $ss 'serverPasswordEnabled') { $cfg.ServerPasswordEnabled = PsBool $ss.serverPasswordEnabled }
    if (Has $ss 'rconEnabled')           { $cfg.RconEnabled           = PsBool $ss.rconEnabled }
    # Lists: an EMPTY array is a legitimate value meaning "none" (admins/vips) or
    # "use the default roster" (classes) — @() below, never a skip.
    if (Has $ss 'adminSteamIds')  { $cfg.AdminSteamIds  = @($ss.adminSteamIds) }
    if (Has $ss 'vipSteamIds')    { $cfg.VipSteamIds    = @($ss.vipSteamIds) }
    if (Has $ss 'allowedClasses') { $cl = @($ss.allowedClasses); if ($cl.Count) { $cfg.AllowedClasses = $cl } }
    if (Has $ss 'dayLengthMin')       { $cfg.DayLength        = [string]$ss.dayLengthMin }
    if (Has $ss 'nightLengthMin')     { $cfg.NightLength      = [string]$ss.nightLengthMin }
    if (Has $ss 'growthMultiplier')   { $cfg.GrowthMultiplier = [string]$ss.growthMultiplier }
    if (Has $ss 'aiDensity')          { $cfg.AIDensity        = [string]$ss.aiDensity }
    if (Has $ss 'plantMultiplier')    { $cfg.PlantMultiplier  = [string]$ss.plantMultiplier }
    if (Has $ss 'enableHumans')       { $cfg.EnableHumans        = PsBool $ss.enableHumans }
    if (Has $ss 'enableGlobalChat')   { $cfg.EnableGlobalChat    = PsBool $ss.enableGlobalChat }
    if (Has $ss 'enableAi')           { $cfg.EnableAI            = PsBool $ss.enableAi }
    if (Has $ss 'spawnFish')          { $cfg.SpawnFish           = PsBool $ss.spawnFish }
    if (Has $ss 'enableMutations')    { $cfg.EnableMutations     = PsBool $ss.enableMutations }
    if (Has $ss 'enableDiets')        { $cfg.EnableDiets         = PsBool $ss.enableDiets }
    if (Has $ss 'fallDamage')         { $cfg.FallDamage          = PsBool $ss.fallDamage }
    if (Has $ss 'allowReplay')        { $cfg.AllowReplay         = PsBool $ss.allowReplay }
    if (Has $ss 'dynamicWeather')     { $cfg.DynamicWeather      = PsBool $ss.dynamicWeather }
    if (Has $ss 'whitelistEnabled')   { $cfg.WhitelistEnabled    = PsBool $ss.whitelistEnabled }
    if (Has $ss 'spawnPlants')        { $cfg.SpawnPlants         = PsBool $ss.spawnPlants }
    if (Has $ss 'enableMigration')    { $cfg.EnableMigration     = PsBool $ss.enableMigration }
    if (Has $ss 'enableMassMigration'){ $cfg.EnableMassMigration = PsBool $ss.enableMassMigration }
    if (Has $ss 'enablePatrolZones')  { $cfg.EnablePatrolZones   = PsBool $ss.enablePatrolZones }
    if (Has $ss 'useRegionSpawning')  { $cfg.UseRegionSpawning   = PsBool $ss.useRegionSpawning }
    if (Has $ss 'useRegionSpawnCooldown') { $cfg.UseRegionSpawnCooldown = PsBool $ss.useRegionSpawnCooldown }
    if (Has $ss 'regionSpawnCooldownSeconds') { $cfg.RegionSpawnCooldownSeconds = [string]$ss.regionSpawnCooldownSeconds }
    if (Has $ss 'mapName')            { $cfg.MapName             = [string]$ss.mapName }
    if (Has $ss 'browserMapLabel')    { $mapLabel            = $ss.browserMapLabel }
    if (Has $ss 'queueEnabled')       { $cfg.QueueEnabled        = PsBool $ss.queueEnabled }
    # Empty is NOT zero: it omits the Game.ini line so the game's own default stands.
    if (Has $ss 'aiSpawnInterval')    { $cfg.AISpawnInterval     = [string]$ss.aiSpawnInterval }

    Write-Host ("(config) canonical config {0} (admins={1} vips={2} classes={3} players={4} scope={5} updatedAt={6})" -f `
        $cfgSource.ToUpper(), $cfg.AdminSteamIds.Count, $cfg.VipSteamIds.Count, $cfg.AllowedClasses.Count, `
        $cfg.MaxPlayers, $canon.scope.server_settings, $canon.updatedAt)
}

# 🔴 #1097 — the seat cap. The plane REFUSES an over-cap write, but it can only
# CLAMP on read (a server must boot), so it reports what it clamped. Never let
# that pass silently: a player count the owner did not choose is exactly the
# "saved, but not what you asked for" class this whole change exists to kill.
if ($canon -and $canon.clamped) {
    foreach ($cl in @($canon.clamped)) {
        Write-Host "(config) *** CLAMPED BY ENTITLEMENT: $($cl.key).$($cl.field) stored=$($cl.stored) -> applied=$($cl.applied) (your plan's limit)"
        Dbg "entitlement clamp $($cl.key).$($cl.field) $($cl.stored)->$($cl.applied)"
    }
}

# --- LEGACY EGG VARIABLES: gone, and deliberately not silently ---------------
# If a customer setting is still set as an egg variable, it is NO LONGER READ.
# Say so once, loudly, rather than letting someone edit a dead field for a week.
$deadVars = @('SERVER_NAME','MAX_PLAYERS','ADMIN_STEAM_IDS','VIP_STEAM_IDS','ALLOWED_CLASSES',
              'SERVER_PASSWORD','SERVER_PASSWORD_ENABLED','RCON_ENABLED','RCON_PASSWORD','DISCORD_URL',
              'CORPSE_DECAY','ENABLE_HUMANS','SERVER_DAY_LENGTH','SERVER_NIGHT_LENGTH','GROWTH_MULTIPLIER',
              'ENABLE_GLOBAL_CHAT','ENABLE_AI','AI_DENSITY','SPAWN_FISH','ENABLE_MUTATIONS','ENABLE_DIETS',
              'FALL_DAMAGE','ALLOW_REPLAY','DYNAMIC_WEATHER','WHITELIST_ENABLED','SPAWN_PLANTS',
              'PLANT_MULTIPLIER','ENABLE_MIGRATION','ENABLE_MASS_MIGRATION','ENABLE_PATROL_ZONES',
              'MAP_NAME','QUEUE_ENABLED','AI_SPAWN_INTERVAL','AI_MAX_COUNT','SPECIES_CAP_LIST',
              'SPECIES_CAP_EVERY','PRIMAL_FORCE_DINO')
$stillSet = @($deadVars | Where-Object { -not [string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable($_)) })
if ($stillSet.Count -and $cfgSource -ne 'defaults') {
    Write-Host "(config) NOTE $($stillSet.Count) legacy egg variable(s) are still set and are NO LONGER READ (config now comes from the panel):"
    Write-Host "(config)      $($stillSet -join ', ')"
}


# ---------------------------------------------------------------------------
# 1b) Update (skippable via AUTO_UPDATE=0)
# ---------------------------------------------------------------------------
# A new Isle build is applied by a CLEAN pull (Binaries set aside, steamapps deleted): an in-place
# SteamCMD update can keep booting the old code while `validate` says "up to date", because the
# appmanifest it trusts is stale. So the build last pulled clean is kept in our own file and compared
# with Steam's current evrima build every boot. Content stays on disk; only Binaries re-download.
# FORCE_CLEAN_UPDATE=1 forces one with no new build.
function Read-BranchBuildId([string]$text, [string]$branch) {
    $m = [regex]::Match($text, '(?s)"branches"\s*\{.*?"' + [regex]::Escape($branch) + '"\s*\{[^{}]*?"buildid"\s+"(\d+)"')
    if ($m.Success) { return $m.Groups[1].Value } else { return '' }
}
function Read-ManifestBuildId([string]$path) {
    if (-not (Test-Path $path)) { return '' }
    $m = Select-String -Path $path -Pattern '"buildid"\s+"(\d+)"' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($m) { return $m.Matches.Groups[1].Value } else { return '' }
}
# force | new-build = clean pull · current = plain validate · adopt = first boot with this code, the
# install already matches Steam (no fleet-wide re-download) · unknown = Steam's build unreadable.
function Get-UpdatePlan([string]$force, [string]$latest, [string]$cleanBid, [string]$installedBid, [bool]$exeThere) {
    if ($force -eq '1') { return 'force' }
    if (-not $latest) { return 'unknown' }
    if ($cleanBid -eq $latest) { return 'current' }
    if (-not $cleanBid -and $installedBid -eq $latest -and $exeThere) { return 'adopt' }
    return 'new-build'
}
# Files beside the exe that a fresh pull does not bring back: dsound.dll, the files the mod blocks
# below place, their logs. Carried over so a boot with R2 unreachable still has its loader.
function Copy-PlacedFiles([string]$fromWin64, [string]$toWin64) {
    $kept = @()
    if (-not (Test-Path $fromWin64)) { return $kept }
    New-Item -ItemType Directory -Force -Path $toWin64 | Out-Null
    foreach ($f in @(Get-ChildItem -LiteralPath $fromWin64 -File -ErrorAction SilentlyContinue)) {
        $dst = Join-Path $toWin64 $f.Name
        if (-not (Test-Path -LiteralPath $dst)) { Copy-Item -LiteralPath $f.FullName -Destination $dst -Force; $kept += $f.Name }
    }
    return $kept
}

if ($env:AUTO_UPDATE -ne '0' -and (Test-Path $steam)) {
    $binDir    = Join-Path $game 'TheIsle\Binaries'
    $binPrev   = Join-Path $game 'TheIsle\Binaries.preupdate'
    $steamApps = Join-Path $game 'steamapps'
    $manifest  = Join-Path $steamApps 'appmanifest_412680.acf'
    $exeChk    = Join-Path $game 'TheIsle\Binaries\Win64\TheIsleServer-Win64-Shipping.exe'
    $cleanMark = Join-Path $tmpl 'primal-clean-build.txt'

    $info = ''
    try { $info = & $steam +login anonymous +app_info_update 1 +app_info_print 412680 +quit | Out-String } catch { $info = '' }
    $latestBid = Read-BranchBuildId $info 'evrima'
    $cleanBid = ''
    if (Test-Path $cleanMark) { $cleanBid = ("" + (Get-Content $cleanMark -TotalCount 1)).Trim() }
    $plan = Get-UpdatePlan $env:FORCE_CLEAN_UPDATE $latestBid $cleanBid (Read-ManifestBuildId $manifest) (Test-Path $exeChk)
    Write-Host "(update) Steam evrima build = $(EnvOr $latestBid 'UNKNOWN') | last clean pull = $(EnvOr $cleanBid 'none') -> $plan"
    if ($plan -eq 'unknown') {
        Write-Host "(update) WARNING Steam's current build could not be read - plain validate only; a new build is NOT force-applied this boot"
    }

    $clean = $false; $restored = $false
    if ($plan -eq 'force' -or $plan -eq 'new-build') {
        try {
            if (Test-Path $binPrev) { Remove-Item -Recurse -Force $binPrev }
            if (Test-Path $binDir)  { Move-Item -Force $binDir $binPrev }
            if (Test-Path $steamApps) { Remove-Item -Recurse -Force $steamApps -ErrorAction SilentlyContinue }
            $clean = $true
            Write-Host "(update) clean pull: TheIsle\Binaries set aside, steamapps deleted"
        } catch {
            Write-Host "(update) WARNING clean pull NOT done - Binaries could not be set aside ($($_.Exception.Message)); plain validate instead"
        }
    }

    Write-Host "(update) $(Get-Date -Format HH:mm:ss) validating The Isle: Evrima (412680, evrima)..."
    & $steam +force_install_dir $game +login anonymous +app_update 412680 -beta evrima validate +quit

    # A corrupt appmanifest or half-written download can leave no binary: one clean re-fetch.
    if (-not (Test-Path $exeChk)) {
        Write-Host "(update) (self-heal) binary missing after update - deleting /TheIsle/Binaries + /steamapps and retrying once..."
        if (Test-Path $binDir)    { Remove-Item -Recurse -Force $binDir    -ErrorAction SilentlyContinue }
        if (Test-Path $steamApps) { Remove-Item -Recurse -Force $steamApps -ErrorAction SilentlyContinue }
        & $steam +force_install_dir $game +login anonymous +app_update 412680 -beta evrima validate +quit
    }
    $installedBid = Read-ManifestBuildId $manifest

    if ($clean) {
        if (Test-Path $exeChk) {
            $kept = @(Copy-PlacedFiles (Join-Path $binPrev 'Win64') (Join-Path $binDir 'Win64'))
            Write-Host "(update) kept across the clean pull: $(EnvOr ($kept -join ', ') 'nothing')"
            Remove-Item -Recurse -Force $binPrev -ErrorAction SilentlyContinue
        } elseif (Test-Path $binPrev) {
            if (Test-Path $binDir) { Remove-Item -Recurse -Force $binDir -ErrorAction SilentlyContinue }
            Move-Item -Force $binPrev $binDir
            $restored = $true
            Write-Host "(update) FAILED: the clean pull left no server exe - booting the PREVIOUS build; the next restart tries again"
        }
    } elseif ((Test-Path $binPrev) -and (Test-Path $exeChk)) {
        Remove-Item -Recurse -Force $binPrev -ErrorAction SilentlyContinue   # left by a boot stopped mid-pull
    }

    $pulledLatest = $clean -and -not $restored -and $latestBid -and $installedBid -eq $latestBid -and (Test-Path $exeChk)
    if ($plan -eq 'adopt' -or $pulledLatest) {
        Set-Content -Path $cleanMark -Value $latestBid -Encoding ascii
    } elseif ($clean -and -not $restored -and $latestBid) {
        Write-Host "(update) WARNING installed build $(EnvOr $installedBid 'none') is not Steam's $latestBid after a clean pull - the next restart pulls clean again"
    }
    if ($installedBid) { Write-Host "(update) installed buildid = $installedBid" }
} else {
    Write-Host "(update) skipped (AUTO_UPDATE=0 or steamcmd missing)"
}
Dbg "update phase done"

# ---------------------------------------------------------------------------
# RENDER Game.ini + Engine.ini  (AFTER update, BEFORE launch)
# ---------------------------------------------------------------------------
$cfgDir = Join-Path $game 'TheIsle\Saved\Config\WindowsServer'
New-Item -ItemType Directory -Force -Path $cfgDir | Out-Null

# --- Game.ini: build the repeated-line [tigamestatebase] block from lists ---
$block = New-Object System.Collections.Generic.List[string]
if ($cfg.AdminSteamIds.Count) { foreach ($id in $cfg.AdminSteamIds) { $block.Add("AdminsSteamIDs=$id") } } else { $block.Add('AdminsSteamIDs=0') }
if ($cfg.VipSteamIds.Count)   { foreach ($id in $cfg.VipSteamIds)   { $block.Add("VIPs=$id") } }           else { $block.Add('VIPs=0') }
$classes = if ($cfg.AllowedClasses.Count) { $cfg.AllowedClasses } else { $defaultClasses }
foreach ($c in $classes) { $block.Add("AllowedClasses=$c") }

# The panel stop saves the world and exits the game over RCON (#5100), so RCON is always on. An owner who
# left it off, blank or on the placeholder gets a per-boot random password that nobody else holds.
if ($cfg.RconEnabled -ne 'True' -or [string]::IsNullOrWhiteSpace($cfg.RconPassword) -or $cfg.RconPassword -eq 'CHANGEME') {
    $rb = New-Object byte[] 24
    (New-Object Security.Cryptography.RNGCryptoServiceProvider).GetBytes($rb)
    $cfg.RconPassword = ([BitConverter]::ToString($rb) -replace '-', '').ToLower()
    $cfg.RconEnabled = 'True'
    Write-Host "(stop) RCON was off or unset: on with a per-boot password, so a panel stop can save before the game exits"
}

# browserMapLabel: the Map text the game's server list shows. The game publishes Game.ini MapName as it is and
# loads the map named on the launch line, so the text can differ from the map. Unset = MapName as before. Used
# only on Gateway; a value that is not plain short text is refused and said. Never put it in mapName: the plane
# reads that as the real map.
$browserMap = $cfg.MapName
if ($null -ne $mapLabel -and "$mapLabel" -ne '') {
    if ($cfg.MapName -cne 'Gateway') {
        Write-Host "(config) browserMapLabel IGNORED: the map is $($cfg.MapName), not Gateway"
    } elseif ($mapLabel -isnot [string] -or $mapLabel -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9 ()._-]{0,31}\z') {
        Write-Host "(config) browserMapLabel REFUSED: 1-32 letters, digits, spaces or ()._- only. The list shows $($cfg.MapName)"
    } else {
        $browserMap = $mapLabel
        Write-Host "(config) server list Map text: '$browserMap' (the loaded map is still Gateway)"
    }
}

$scalars = @{
    '{{ServerName}}'            = $cfg.ServerName
    '{{MaxPlayers}}'            = $cfg.MaxPlayers
    '{{ServerPasswordEnabled}}' = $cfg.ServerPasswordEnabled
    '{{ServerPassword}}'        = $cfg.ServerPassword
    '{{RconEnabled}}'           = $cfg.RconEnabled
    '{{RconPassword}}'          = $cfg.RconPassword
    '{{Discord}}'               = $cfg.Discord
    '{{CorpseDecay}}'           = $cfg.CorpseDecay
    '{{EnableHumans}}'          = $cfg.EnableHumans
    '{{DayLength}}'             = $cfg.DayLength
    '{{NightLength}}'           = $cfg.NightLength
    '{{GrowthMultiplier}}'      = $cfg.GrowthMultiplier
    '{{EnableGlobalChat}}'      = $cfg.EnableGlobalChat
    '{{EnableAI}}'              = $cfg.EnableAI
    '{{AIDensity}}'             = $cfg.AIDensity
    '{{SpawnFish}}'             = $cfg.SpawnFish
    '{{EnableMutations}}'       = $cfg.EnableMutations
    '{{EnableDiets}}'           = $cfg.EnableDiets
    '{{FallDamage}}'            = $cfg.FallDamage
    '{{AllowReplay}}'           = $cfg.AllowReplay
    '{{DynamicWeather}}'        = $cfg.DynamicWeather
    '{{WhitelistEnabled}}'      = $cfg.WhitelistEnabled
    '{{SpawnPlants}}'           = $cfg.SpawnPlants
    '{{PlantMultiplier}}'       = $cfg.PlantMultiplier
    '{{EnableMigration}}'       = $cfg.EnableMigration
    '{{EnableMassMigration}}'   = $cfg.EnableMassMigration
    '{{EnablePatrolZones}}'     = $cfg.EnablePatrolZones
    '{{UseRegionSpawning}}'     = $cfg.UseRegionSpawning
    '{{UseRegionSpawnCooldown}}' = $cfg.UseRegionSpawnCooldown
    '{{RegionSpawnCooldownSeconds}}' = $cfg.RegionSpawnCooldownSeconds
    '{{MapName}}'               = $browserMap
    '{{QueueEnabled}}'          = $cfg.QueueEnabled
    '{{AISpawnInterval}}'       = $cfg.AISpawnInterval
    '{{GamePort}}'              = "$env:SERVER_PORT"    # game + query
    '{{QueuePort}}'             = "$env:SERVER_PORT_1"
    '{{RconPort}}'              = "$env:SERVER_PORT_2"
    '{{GAMESTATEBASE}}'         = ($block -join "`r`n")
}
$gi = Get-Content (Join-Path $tmpl 'Game.ini.tmpl') -Raw
foreach ($k in $scalars.Keys) { $gi = $gi.Replace($k, [string]$scalars[$k]) }

# AISpawnInterval is OPT-IN: an unset variable removes the line entirely rather than
# pinning a guessed engine default on every server. Stripped by name (never "drop all
# empty values") because ServerPassword= legitimately renders empty.
if ([string]::IsNullOrWhiteSpace($cfg.AISpawnInterval)) {
    $gi = $gi -replace "(?m)^\s*AISpawnInterval\s*=\s*\r?\n", ''
}

# GlobalAISpawnLimit, the game's own AI cap, follows the panel's "Most AI alive at once" (mod_settings.aiMaxCount).
# The pak writes the same limit every minute as max(AIMaxCount - AI the spawner does not track, 1), so this line
# holds it from boot and both carry one number. Never 0: the game reads 0 as no cap, the pak as almost no AI.
# Only with our mod on: a server without it keeps the game's own default.
$aiCap = $null; $aiCapWhy = 'our mod is off, so the game keeps its own default (no cap)'
if ($phsk -and $env:ENABLE_PRIMAL_MOD -eq '1') {
    $aiCapD = 0.0
    if (-not (Has $ms 'aiMaxCount')) {
        $aiCapWhy = 'no plane config this boot; the pak sets it a minute after boot'
    } elseif (-not [double]::TryParse([string]$ms.aiMaxCount, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$aiCapD)) {
        $aiCapWhy = "aiMaxCount '$($ms.aiMaxCount)' is not a number; the pak sets it a minute after boot"
    } else {
        $aiCap = [string][Math]::Max(1, [int][Math]::Floor($aiCapD))
    }
}
if ($null -ne $aiCap) {
    $gi = [regex]::Replace($gi, "(?mi)^[ \t]*GlobalAISpawnLimit[ \t]*=.*\r?\n", '')
    $aiCapRe = New-Object System.Text.RegularExpressions.Regex('(?mi)^\[/script/theisle\.tigamesession\][ \t]*\r?\n')
    if ($aiCapRe.IsMatch($gi)) {
        $gi = $aiCapRe.Replace($gi, ('$0' + "GlobalAISpawnLimit=$aiCap`r`n"), 1)
        Write-Host "(config) Game.ini: GlobalAISpawnLimit=$aiCap (Most AI alive at once)"
    } else {
        Write-Host "(config) Game.ini: WARNING no [/script/theisle.tigamesession] section - GlobalAISpawnLimit NOT set"
    }
} else {
    Write-Host "(config) Game.ini: GlobalAISpawnLimit not set - $aiCapWhy"
}

# --- AI LEARNING (#1099) -----------------------------------------------------
# The Isle ships this subsystem with every gate TRUE and the upload endpoint
# baked at a third party (#877). Our servers point it at our own capture worker.
#
# ⭐ WHY IT IS HERE AND NOT HAND-EDITED INTO A VOLUME'S Game.ini.tmpl. It WAS
# hand-edited into 9ef0f72e's template on 2026-08-07 - correctly, since Game.ini
# is regenerated every boot (#878). But that made the template a SIXTH config
# store: per-volume, hand-edited, with no writer, reader, validation or panel
# surface, and an egg REINSTALL silently deletes it under a clean "Install
# complete." (#1099, the #1080 shape). Ice ruled 2026-08-10: fold it into the egg
# properly. So it renders from here, and survives every future reinstall.
#
# 🔴 FAIL-CLOSED, AND THE TOKEN NEVER LIVES IN THIS REPO. The URLs carry a live
# capture token in their PATH and PTEggos is PUBLIC (#1064 - we have been caught
# by exactly this once). They are egg VARIABLES with EMPTY defaults, set per
# server in the panel. No URLs (or the master switch off) => the whole section is
# OMITTED and the subsystem keeps the game's own behaviour. We never render a
# half-configured block: a gate set true with a blank endpoint is the shape that
# uploads somewhere we did not choose.
#
# ⚠️ Declared in the egg JSON on purpose (#1091): EggUpdateImporterService DELETES
# any variable the imported JSON does not declare, silently and with no
# activity_logs entry. A hand-added variable here would not survive the next import.
$aiOn       = ('' + $env:AI_LEARNING_ENABLED).Trim()
$aiUpload   = ('' + $env:AI_LEARNING_UPLOAD_URL).Trim()
$aiManifest = ('' + $env:AI_LEARNING_MANIFEST_URL).Trim()
if ($aiOn -match '^(1|true|yes|on)$' -and $aiUpload -and $aiManifest) {
    # URLs MUST stay quoted - unquoted they truncate at the // (#878).
    # MaxTrainingFilesPerUpload=7 (engine default 16) is the sentinel that proves
    # the file bound; keep it or the "did it load" check loses its control.
    # The old hand-edited template carried a comment header here. It is NOT
    # reproduced verbatim: it said "Added to the TEMPLATE, not to Game.ini",
    # which stopped being true the moment this block moved into the wrapper.
    # Shipping a stale explanation onto every server is how a doc becomes a lie.
    $aiLines = @(
        '',
        '; ---------------------------------------------------------------------------',
        '; AI learning -- rendered by start-evrima.ps1 from the server settings.',
        '; Sentinel MaxTrainingFilesPerUpload=7 (engine default 16) proves it bound.',
        '; URLs stay quoted: unquoted they truncate at the //.',
        '; ---------------------------------------------------------------------------',
        '[/Script/TheIsle.TIAILearningWorldSubsystem]',
        'bEnableLearningDataUploads=True',
        'bEnablePlayerDemonstrationLearning=True',
        'bEnableSharedSpeciesLearning=True',
        'bEnableProfileDeploymentSync=True',
        ('LearningUploadEndpoint="{0}"' -f $aiUpload),
        ('LearningProfileManifestEndpoint="{0}"' -f $aiManifest),
        'LearningUploadIntervalSeconds=20',
        'LearningProfileSyncIntervalSeconds=30',
        'MaxTrainingFilesPerUpload=7'
    )
    # Idempotent, same reason as the Engine.ini session block: UE takes the FIRST
    # section, so appending a second copy would silently win with the wrong value.
    if ($gi -match "(?m)^\s*\[/Script/TheIsle\.TIAILearningWorldSubsystem\]") {
        $gi = [regex]::Replace($gi,
            "(?ms)^\s*\[/Script/TheIsle\.TIAILearningWorldSubsystem\].*?(?=^\s*\[|\z)",
            (($aiLines[1..($aiLines.Count-1)] -join "`r`n") + "`r`n`r`n"), 1)
    } else {
        $gi = $gi.TrimEnd() + "`r`n" + ($aiLines -join "`r`n") + "`r`n"
    }
    Write-Host "(config) Game.ini: AI-learning section rendered (endpoints from egg variables)"
} else {
    $why = if (-not ($aiOn -match '^(1|true|yes|on)$')) { 'AI_LEARNING_ENABLED is off' } else { 'endpoint variable(s) empty' }
    Write-Host "(config) Game.ini: AI-learning section OMITTED ($why) - the game's own defaults apply"
}

# Mass migration + patrol timing, fleet constants (Ice's ruling; BUGS #3328, #3362).
# MassMigrationTime is set after the commban block, whose manifest decides whether it is parked.
function Set-SessionKey([string]$ini, [string]$key, [string]$value) {
    $ini = [regex]::Replace($ini, "(?mi)^[ \t]*$([regex]::Escape($key))[ \t]*=.*\r?\n", '')
    $re = New-Object System.Text.RegularExpressions.Regex('(?mi)^\[/script/theisle\.tigamesession\][ \t]*\r?\n')
    return $re.Replace($ini, ('$0' + $key + '=' + $value + "`r`n"), 1)
}
$gi = Set-SessionKey $gi 'MassMigrationDisableTime' '2700'
$gi = Set-SessionKey $gi 'IndividualPatrolTime' '300'
if ($gi -match '(?mi)^MassMigrationDisableTime=2700\r?$' -and $gi -match '(?mi)^IndividualPatrolTime=300\r?$') {
    Write-Host "(config) Game.ini: MassMigrationDisableTime=2700 IndividualPatrolTime=300"
} else {
    Write-Host "(config) Game.ini: WARNING no [/script/theisle.tigamesession] section - migration timing NOT set, the game's defaults apply"
}

Set-Content -Path (Join-Path $cfgDir 'Game.ini') -Value $gi -Encoding ascii
Write-Host ("(config) rendered Game.ini from {0} config (players={1}, classes={2}, admins={3}, vips={4})" -f `
            $cfgSource, $cfg.MaxPlayers, $classes.Count, $cfg.AdminSteamIds.Count, $cfg.VipSteamIds.Count)

# --- Engine.ini: static template (EOS creds etc.) + the Primal mod's config section ---
#
# ⭐ The pak mod reads its per-server key as a UE *Config* property on the game
# session BP class, i.e. from Engine.ini under that class's section - NOT only
# from the -PrimalToken launch flag. The proven-live reference server carries:
#
#   [/Game/TheIsle/Core/Session/BP_TIGameSession.BP_TIGameSession_C]
#   ApiToken=<phsk key>
#   PollURL=<data base>/v1/commands/text
#
# Without this section the pak loads but has no token and no poll URL, so it
# never authenticates - which is exactly why a stock-provisioned server showed
# "no token in engine.ini". We render it from $env:PHSK_KEY every boot (the key
# is NEVER stored in the template - the template stays secret-free, rule 10).
# -PrimalToken is still passed on the launch line as the override path.
$eng = Get-Content (Join-Path $tmpl 'Engine.ini.tmpl') -Raw

# --- pak config keys that are NOT the token ---------------------------------
# #501: GetCommandLine() returns nothing in a cooked server build, so the pak
# reads these from Engine.ini. -PrimalForceDino is still passed on the launch
# line below, but it is INERT - the ini key is what the pak actually loads.
# #572: config ARRAYS do not load. Every value here is ONE csv STRING.
# ⭐ THESE WERE FLEET-WIDE LITERALS UNTIL 2026-08-10. Ice ruled them PER-SERVER
# (*"yes, with defaults: treeknockdownon = false and well... the rest whatever we
# has set now is defaults"*), so they now come from the data plane's
# `mod_settings` block. The values below are the FIRST-BOOT fallback, used only
# by a server that has never reached the plane; body sweep is off there.
#
# ⛔⛔ `BodyHoldSet` / `BSLiftSet` ARE NOT SETTINGS AND ARE NOT IN THE BLOCK.
# They are #1071 WIRE SENTINELS: the pak reads a numeric key as UNSET (keeping
# its baked default) unless the paired `*Set=True` is present too. Exposing one
# as a panel field would ship a checkbox that, left off, makes `BodyHoldSec`
# SILENTLY do nothing - #1071 re-created, customer-facing. They are DERIVED
# below: emit the number => emit its sentinel, always, together, never apart.
$modDefaults = [ordered]@{
    BodySweepOn     = 'False'
    BodySweepList   = 'Triceratops'
    BodyHoldSec     = '10.0'
    BodySweepLiftZ  = '150000'
    TreeKnockdownOn = 'True'
    AIMaxCount      = '40'
    SpeciesCapEvery = '30'
    # A168 (Ice 2026-09-21: "idk why we're even putting a cap in the first place") -
    # the animated-skins pak knobs (BUILD 149). NO cap by default (999 is a number
    # no server reaches); bandwidth is held by the RATE instead - 10 Hz is half the
    # pak's own 20, so 20 armed pawns cost what 10 did. The pak reads both at CDO
    # construction, so a change lands on the next boot. Owned here => no longer a
    # hand edit, and no longer carried forward (#1137) - the plane's value wins.
    AnimMaxAnimated = '999'
    AnimWriteHz     = '10'
}
# Format a number the way this script always has, so the byte-identical render
# test is not tripped by PowerShell's own stringification (10 -> "10", not "10.0").
function ModNum($v, [string]$fallback, [int]$dp) {
    if ($null -eq $v) { return $fallback }
    try { return ([double]$v).ToString("F$dp", [Globalization.CultureInfo]::InvariantCulture) } catch { return $fallback }
}
function ModBool($v, [string]$fallback) {
    if ($null -eq $v) { return $fallback }
    if ($v -is [bool]) { if ($v) { return 'True' } else { return 'False' } }
    return (To-Bool ([string]$v) $fallback)
}
# csv on the wire, ALWAYS (#572: config ARRAYS do not load in the pak).
function ModCsv($v) {
    if ($null -eq $v) { return '' }
    return ((@($v) | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ -ne '' }) -join ',')
}

# --- #1593 DEFENSIVE SKIP: the LAST line of defence, and deliberately the weakest.
#
# WHY THIS IS HERE. On 2026-08-26 a paying customer's server was down 1h40m
# because `speciesCapList` held a single entry `5`. Entries are `Species:N`; with
# no colon the pak's species half parses EMPTY, the cap tick builds
# `/Game/TheIsle/Core/Characters/Dinosaurs//BP_`, and UE aborts - "Attempted to
# create a package with name containing double slashes." Fatal at exactly one
# `SpeciesCapEvery` tick (30.0 s) after map load. The value re-renders from the
# data plane on EVERY boot, so every restart RE-ARMED it and Wings gave up -
# bouncing the server made things worse, not better.
#
# THE REAL FIX IS AT THE PLANE (`primal_hosted_data` config.ts `ENTRY_SHAPES`),
# which REFUSES a malformed entry by name so the owner is actually told. This is
# NOT that, and must never be mistaken for it: by the time we are here there is
# no caller left to refuse to - the customer is not present, the boot is. So the
# only correct behaviour left is skip-and-SAY-SO. This exists to stop the class
# taking a server down, not to make it invisible.
#
# The plane's gate only inspects the fields a save actually SENDS (a PUT is a
# merge), so a value stored before that gate shipped can still arrive here. That
# is exactly the case this covers.
#
# A fully-skipped list renders EMPTY, which OMITS the line entirely (see below),
# so the pak's own default stands. That is the safe outcome and it is what saves
# the boot - and it is NOT silence: every skipped entry is logged with the entry
# text and the reason.
#
# ASCII ONLY in the Write-Host below, on purpose: this file has no BOM, so
# Windows PowerShell reads it as ANSI and any non-ASCII in a PRINTED string
# reaches the console as mojibake.
function ModCsvShaped($v, $label, $wantCap) {
    if ($null -eq $v) { return '' }
    $kept = New-Object System.Collections.Generic.List[string]
    $idx = 0
    foreach ($raw in @($v)) {
        $idx++
        $e = ([string]$raw).Trim()
        if ($e -eq '') { continue }
        $bad = $null
        # \A / \z, never ^ / $: in .NET `$` ALSO matches just before a trailing
        # newline, so '^...$' would happily pass an entry ending in a line break
        # - which is the Engine.ini line-injection shape. The class excludes ','
        # too, because entries are joined into ONE csv line: a comma inside an
        # entry silently becomes two entries.
        if ($wantCap) {
            $parts = $e.Split(':')
            if ($parts.Count -ne 2)                                       { $bad = 'not <Species>:<N>' }
            elseif ($parts[0].Trim() -notmatch '\A[A-Za-z0-9_]{1,64}\z') { $bad = 'the species half is empty or not a plain species name' }
            elseif ($parts[1].Trim() -notmatch '\A[0-9]{1,9}\z')         { $bad = 'the cap is not a whole number' }
        } else {
            if ($e -notmatch '\A[A-Za-z0-9_]{1,64}\z')                   { $bad = 'not a plain species name' }
        }
        if ($bad) {
            Write-Host "(config) SKIPPED malformed $label entry $idx ('$e') - $bad. The line is rendered without it. Fix it in the panel."
            continue
        }
        [void]$kept.Add($e)
    }
    return ($kept -join ',')
}

$pakExtra = [ordered]@{}
foreach ($k in $modDefaults.Keys) { $pakExtra[$k] = $modDefaults[$k] }

if ($ms) {
    if (Has $ms 'bodySweepOn')     { $pakExtra['BodySweepOn']     = ModBool $ms.bodySweepOn     $modDefaults.BodySweepOn }
    if (Has $ms 'treeKnockdownOn') { $pakExtra['TreeKnockdownOn'] = ModBool $ms.treeKnockdownOn $modDefaults.TreeKnockdownOn }
    if (Has $ms 'bodySweepList')   { $pakExtra['BodySweepList']   = ModCsvShaped $ms.bodySweepList 'BodySweepList' $false }
    if (Has $ms 'bodyHoldSec')     { $pakExtra['BodyHoldSec']     = ModNum  $ms.bodyHoldSec     $modDefaults.BodyHoldSec 1 }
    if (Has $ms 'bodySweepLiftZ')  { $pakExtra['BodySweepLiftZ']  = ModNum  $ms.bodySweepLiftZ  $modDefaults.BodySweepLiftZ 0 }
    if (Has $ms 'aiMaxCount')      { $pakExtra['AIMaxCount']      = ModNum  $ms.aiMaxCount      $modDefaults.AIMaxCount 0 }
    if (Has $ms 'speciesCapEvery') { $pakExtra['SpeciesCapEvery'] = ModNum  $ms.speciesCapEvery $modDefaults.SpeciesCapEvery 0 }
    if (Has $ms 'animMaxAnimated') { $pakExtra['AnimMaxAnimated'] = ModNum  $ms.animMaxAnimated $modDefaults.AnimMaxAnimated 0 }
    if (Has $ms 'animWriteHz')     { $pakExtra['AnimWriteHz']     = ModNum  $ms.animWriteHz     $modDefaults.AnimWriteHz 0 }
}

# A168 - the pak turns AnimWriteHz <1 or >20 into 20 (its MOST expensive rate) and
# AnimMaxAnimated <1 into 10, silently. The plane refuses both on write and clamps on
# read; this only catches a value that reached us anyway - and SAYS so.
if (@('20','10','5','4','2','1') -notcontains $pakExtra['AnimWriteHz']) {
    Write-Host "(config) SKIPPED AnimWriteHz '$($pakExtra['AnimWriteHz'])' - not one of 20/10/5/4/2/1; rendering the default $($modDefaults.AnimWriteHz)."
    $pakExtra['AnimWriteHz'] = $modDefaults.AnimWriteHz
}
$capN = 0
if (-not [int]::TryParse([string]$pakExtra['AnimMaxAnimated'], [ref]$capN) -or $capN -lt 1 -or $capN -gt 999) {
    Write-Host "(config) SKIPPED AnimMaxAnimated '$($pakExtra['AnimMaxAnimated'])' - not a whole number 1..999; rendering the default $($modDefaults.AnimMaxAnimated)."
    $pakExtra['AnimMaxAnimated'] = $modDefaults.AnimMaxAnimated
}

# --- #1071 SENTINELS, DERIVED. Never authored, never a panel field. ------------
# Paired with their numeric by construction, so the two can no longer drift.
# ⚠️ Inserted IMMEDIATELY AFTER their numeric, not appended, so the rendered
# Engine.ini keeps the byte order it has always had. UE does not care about key
# order inside a section, but the cutover's proof is a byte-diff against the live
# file, and a reordering diff is noise that hides a real one.
$pakOrdered = [ordered]@{}
foreach ($k in $pakExtra.Keys) {
    $pakOrdered[$k] = $pakExtra[$k]
    if ($k -eq 'BodyHoldSec')    { $pakOrdered['BodyHoldSet'] = 'True' }
    if ($k -eq 'BodySweepLiftZ') { $pakOrdered['BSLiftSet']   = 'True' }
}
$pakExtra = $pakOrdered

# --- EMPTY IS NOT ZERO: these two OMIT their line so the pak's own default holds.
$speciesCapList = ''
if ($ms -and (Has $ms 'speciesCapList')) { $speciesCapList = ModCsvShaped $ms.speciesCapList 'SpeciesCapList' $true }
if ($speciesCapList) { $pakExtra['SpeciesCapList'] = $speciesCapList }

# ForceDinoList: same omit-when-empty idiom. 🔴 The value lands on the game's
# LAUNCH LINE, where Compsognathus/Pterodactylus are an instant client crash and
# a bricked character (#378), so the panel validates it against an ALLOW-LIST
# before it ever reaches the plane. This script does not re-derive that list -
# it renders what the gated writer stored.
# 2026-08-03: the old hardcoded fallback was REMOVED (Isle update 24542870) -
# it silently force-RE-ADDED Baryonyx/Oviraptor after they were stripped from
# the roster, because Config_Scan hits on AllowedClasses OR ForceAllowSet.
$pakForceDino = ''
if ($ms -and (Has $ms 'forceDinoList')) { $pakForceDino = ModCsvShaped $ms.forceDinoList 'ForceDinoList' $false }

# AnimalRoster (A431): the plane sends one csv, already limited to the animals it offers, only while
# animals are picked. Rendered byte for byte or not at all, so the pick and the key cannot drift.
# The shape check refuses a line break (an Engine.ini line injection); \z, never $, catches a trailing one.
$pakAnimalRoster = ''
$animalRosterNote = 'not rendered - this boot''s config carries no animal pick, so the game''s own roster stands'
if ($ms -and (Has $ms 'animalRoster')) {
    $arRaw = [string]$ms.animalRoster
    if ($arRaw -match '\A[A-Za-z0-9_]{1,64}(,[A-Za-z0-9_]{1,64}){0,31}\z') {
        $pakAnimalRoster = $arRaw
        $animalRosterNote = "$arRaw (the panel's pick)"
    } elseif ($arRaw -ne '') {
        $animalRosterNote = "SKIPPED - the plane's value (length $($arRaw.Length)) is not a plain comma-separated list of names, so the line is NOT rendered and the game's own roster stands. Re-save the pick in the panel"
    }
}

# ⛔ PRIMAL_MOD_INI IS GONE (#1094). It was documented as the ops escape hatch
# ("overrides/extends the above with no script edit") and it was NEVER DECLARED
# IN THE EGG, so Ptero never injected it and the branch could not fire - a hatch
# that silently was not there. Per-server pak config is now a real panel surface
# (`mod_settings`), which is what that hatch was pretending to be.

# --- CARRY FORWARD every hand-set pak key this script does not own (#1137) -----
# The emit below REPLACES the whole section, so a key it does not re-emit is gone
# on the next boot unless it is carried. The set is "keys this script OWNS", not
# "keys it emitted this boot": ForceDinoList, SpeciesCapList and AnimalRoster are
# omitted when empty, and judging by what was emitted would make clearing them
# impossible.
#
# A carried key is operator-writable through the file manager, so the pak must
# never read a key whose VALUE is a console command - config selects from a closed
# set the pak owns. That rule lives with the pak; this is where the persistence it
# depends on lives.
#
# The live file cannot be the only source (#3363): a clean game exit DELETES
# Saved/Config/WindowsServer/Engine.ini. _primal/engine-carry.ini keeps the last
# known hand-set keys - written at every render, and by the supervise loop when
# the live file changes while the server runs - and is read only when the live
# file or its pak section is missing. It never holds an owned key (no ApiToken).
$pakManaged = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
foreach ($k in @('ApiToken', 'PollURL', 'ForceDinoList', 'SpeciesCapList', 'AnimalRoster')) { [void]$pakManaged.Add($k) }
foreach ($k in $pakExtra.Keys) { [void]$pakManaged.Add($k) }

$pakSectionName = '/Game/TheIsle/Core/Session/BP_TIGameSession.BP_TIGameSession_C'
$liveEnginePath = Join-Path $cfgDir 'Engine.ini'
$carryPath      = Join-Path $tmpl 'engine-carry.ini'

# $null = no file, or no pak section in it: nothing to judge. An empty map = a pak
# section with no hand-set key, which IS an answer (an operator cleared them).
# Scoped to the pak's own section, so a same-named key in [Core.Log] is never promoted.
function Read-HandSetPakKeys([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $txt = Get-Content -LiteralPath $path -Raw
    if ($null -eq $txt) { $txt = '' }
    $m = [regex]::Match($txt, '(?ms)^\s*\[' + [regex]::Escape($pakSectionName) + '\][^\r\n]*\r?\n(.*?)(?=^\s*\[|\z)')
    if (-not $m.Success) { return $null }
    $keys = [ordered]@{}
    foreach ($line in ($m.Groups[1].Value -split "`r?`n")) {
        if ($line -match '^\s*[;#]') { continue }
        if ($line -notmatch '^\s*([A-Za-z0-9_]+)\s*=\s*(.*?)\s*$') { continue }
        $ck = $Matches[1]; $cv = $Matches[2]
        if ($pakManaged.Contains($ck)) { continue }
        if ($keys.Contains($ck)) { continue }   # UE takes the FIRST copy; so do we
        $keys[$ck] = $cv
    }
    return $keys
}

function Format-PakKeys($keys) {
    if ($keys.Count) { return (@($keys.Keys) -join ', ') } else { return 'none' }
}

# Header-only when nothing is hand-set, so "cleared" reads back as an empty map and
# never as "no copy".
function Save-PakCarry($keys) {
    $lines = @("[$pakSectionName]") + @($keys.Keys | ForEach-Object { "$_=$($keys[$_])" })
    $tmpCarry = "$carryPath.tmp"
    [System.IO.File]::WriteAllText($tmpCarry, (($lines -join "`n") + "`n"), [System.Text.Encoding]::ASCII)
    Move-Item -LiteralPath $tmpCarry -Destination $carryPath -Force
}

# Called from the supervise loop. Saves an operator's mid-run edit for the next boot
# the moment the file changes, because the clean exit that follows deletes it.
function Sync-PakCarry {
    if (-not $script:carryArmed) { return }
    try {
        if (-not (Test-Path -LiteralPath $liveEnginePath)) { return }
        $stamp = (Get-Item -LiteralPath $liveEnginePath).LastWriteTimeUtc
        if ($stamp -eq $script:engStamp) { return }
        $script:engStamp = $stamp
        $now = Read-HandSetPakKeys $liveEnginePath
        if ($null -eq $now) { return }
        $was = Read-HandSetPakKeys $carryPath
        $nowText = (@($now.Keys | ForEach-Object { "$_=$($now[$_])" }) -join "`n")
        if ($null -ne $was -and $nowText -eq (@($was.Keys | ForEach-Object { "$_=$($was[$_])" }) -join "`n")) { return }
        Save-PakCarry $now
        Write-Host "(config) Engine.ini changed while running - saved $($now.Count) hand-set pak key(s) for the next boot: $(Format-PakKeys $now)"
    } catch {
        Write-Host "(config) WARNING could not save the hand-set pak keys of the live Engine.ini ($($_.Exception.Message)) - a clean exit would lose an edit made since boot"
    }
}

# Rule 13: the note names its source on every boot, so "nothing was hand-set", "the
# live file was gone" and "there was nothing to carry from" never share a silence.
# KEY NAMES ONLY - a carried value could be a secret, and this goes to the console.
$carried = Read-HandSetPakKeys $liveEnginePath
if ($null -ne $carried) {
    if ($carried.Count) {
        $carryNote = "(config) Engine.ini: carried forward $($carried.Count) hand-set pak key(s): $(Format-PakKeys $carried)"
    } else {
        $carryNote = "(config) Engine.ini: carry-forward ran, no hand-set pak keys present"
    }
} else {
    if (Test-Path -LiteralPath $liveEnginePath) { $liveState = 'has no pak section' }
    else { $liveState = 'is MISSING at boot (a clean game exit deletes it)' }
    $carried = Read-HandSetPakKeys $carryPath
    if ($null -ne $carried) {
        $carryNote = "(config) Engine.ini $liveState - carried forward $($carried.Count) hand-set pak key(s) from _primal/engine-carry.ini: $(Format-PakKeys $carried)"
    } else {
        $carried = [ordered]@{}
        $carryNote = "(config) Engine.ini $liveState and there is no _primal/engine-carry.ini - no hand-set pak key could be carried"
    }
}

if ($env:ENABLE_PRIMAL_MOD -eq '1' -and $phsk) {
    $dataBase   = (EnvOr $env:PRIMAL_DATA_BASE 'https://data.primalhosted.com').TrimEnd('/')
    $sessHeader = '[/Game/TheIsle/Core/Session/BP_TIGameSession.BP_TIGameSession_C]'
    $sessLines  = New-Object System.Collections.Generic.List[string]
    $sessLines.Add($sessHeader)
    $sessLines.Add("ApiToken=$phsk")
    $sessLines.Add("PollURL=$dataBase/v1/commands/text")
    if ($pakForceDino) { $sessLines.Add("ForceDinoList=$pakForceDino") }
    foreach ($pk in $pakExtra.Keys) { $sessLines.Add("$pk=$($pakExtra[$pk])") }
    if ($pakAnimalRoster) { $sessLines.Add("AnimalRoster=$pakAnimalRoster") }
    foreach ($ck in $carried.Keys) { $sessLines.Add("$ck=$($carried[$ck])") }
    Write-Host $carryNote
    try { Save-PakCarry $carried } catch {
        Write-Host "(config) WARNING could not write _primal/engine-carry.ini ($($_.Exception.Message)) - a clean exit before the next boot would lose the hand-set pak keys"
    }
    $script:carryArmed = $true
    $sessBlock = ($sessLines -join "`r`n")
    # Idempotent: if the template ever grows this section, REPLACE it rather than
    # appending a second copy (UE takes the first, so a duplicate would silently
    # win with the wrong value).
    if ($eng -match "(?m)^\s*\[/Game/TheIsle/Core/Session/BP_TIGameSession\.BP_TIGameSession_C\]") {
        $eng = [regex]::Replace(
            $eng,
            "(?ms)^\s*\[/Game/TheIsle/Core/Session/BP_TIGameSession\.BP_TIGameSession_C\].*?(?=^\s*\[|\z)",
            ($sessBlock + "`r`n`r`n"), 1)
    } else {
        $eng = $eng.TrimEnd() + "`r`n`r`n" + $sessBlock + "`r`n"
    }
    Write-Host "(config) Engine.ini: Primal session block set (tokenlen=$($phsk.Length), poll=$dataBase/v1/commands/text)"
    Write-Host "(config) Engine.ini: pak keys ForceDinoList=$pakForceDino $(($pakExtra.Keys | ForEach-Object { "$_=$($pakExtra[$_])" }) -join ' ')"
    # Rule 13: one line every boot, so no pick, the pick and a refused value never share a silence.
    Write-Host "(config) Engine.ini: AnimalRoster $animalRosterNote. The panel owns this key."

    # Tree knockdown: the switch the pak reads (TreeKnockdownOn) also sets the game's own master cvar, which covers
    # bumps, ability hits and destruction. Off renders ti.TreeDestruction.Enabled=0; on omits it (the game's default 1).
    $eng = [regex]::Replace($eng, "(?mi)^[ \t]*ti\.TreeDestruction\.Enabled[ \t]*=.*\r?\n", '')
    if ($pakExtra['TreeKnockdownOn'] -eq 'False') {
        $treeRe = New-Object System.Text.RegularExpressions.Regex('(?mi)^\[ConsoleVariables\][ \t]*\r?\n')
        if ($treeRe.IsMatch($eng)) {
            $eng = $treeRe.Replace($eng, ('$0' + "ti.TreeDestruction.Enabled=0`r`n"), 1)
            Write-Host "(config) Engine.ini: ti.TreeDestruction.Enabled=0 (Tree knockdown off: no tree falls or breaks)"
        } else {
            Write-Host "(config) Engine.ini: WARNING no [ConsoleVariables] section - tree knockdown NOT turned off"
        }
    } else {
        Write-Host "(config) Engine.ini: tree knockdown on (the game's own default)"
    }
} else {
    Write-Host "(config) Engine.ini: no Primal session block (mod disabled or no PHSK_KEY)"
}

# 🔴 LF LINE ENDINGS, DELIBERATELY - AND THIS ONE IS LOAD-BEARING.
#
# Engine.ini is now the SOLE token source (-PrimalToken is off, #436), so a CR
# here lands straight in the token. Measured: with CRLF the 04:55 boot read
# `ApiToken valueLen=54, last char code 13` and the mod booted tokenlen=54 ->
# 401 on telemetry, commands and voice alike. The proven-working reference server
# is Linux (LF-only Engine.ini) and boots 53. UE's own config parser copes with
# either - only the mod's read keeps the CR - so we write the format that is
# proven to authenticate. Use WriteAllText, NOT Set-Content: Set-Content appends
# a platform line terminator and would re-introduce a CR on the last line.
# ⛔ Do not "tidy" this back to Set-Content / CRLF. It is one of the two things
# holding auth up (the other is -PrimalToken staying off).
$eng = $eng -replace "`r", ""
[System.IO.File]::WriteAllText((Join-Path $cfgDir 'Engine.ini'), $eng, [System.Text.Encoding]::ASCII)
Write-Host "(config) wrote Engine.ini (LF endings; CR would land inside the token - 401)"

# Dry-run hook: render the configs and stop (used for local tests + Primal Hosted
# config preview/validation). Set PRIMAL_RENDER_ONLY=1 to skip update + launch.
if ($env:PRIMAL_RENDER_ONLY -eq '1') { Write-Host '(render-only) done'; exit 0 }

# ---------------------------------------------------------------------------
# PRIMAL PAK MOD (Evrima = BUILD 39+ pak: pakchunk50-Windows_P.{pak,ucas,utoc}).
#
#   SUPERSEDES the old IsleModRebuild.dll lane. The pak IS the finished Evrima
#   mod (telemetry + command poll + voice positions) and it authenticates via
#   -PrimalToken on the launch line (added below), NOT via isle_mod.ini. Running
#   the DLL alongside the pak would DOUBLE-write telemetry/presence (dup steamId
#   -> data-plane presence collision), so the pak REPLACES the DLL here. Legacy
#   keeps its own wrapper + DLL - that lane is untouched.
#
#   Each boot: fetch the pak manifest
#     { version, build, files:[ {name,url,sha256,size}, ... ] }
#   and if the version changed OR any already-placed pak file's sha no longer
#   matches the manifest, re-download ALL files to a temp stage, sha-verify EACH,
#   and only when EVERY file verifies, move the whole set into
#   TheIsle/Content/Paks. A partial triplet is NEVER placed - a half-updated pak
#   loads and misbehaves, which is worse than not updating. sha is the authority,
#   version is only the fast path (#410: build stamps have lied about the build).
#   Publish new versions with IsleModProject/scripts/publish_pak.ps1. Pak manifest
#   is a SEPARATE R2 key from the DLL's (primal-mod-evrima-pak/ vs primal-mod-evrima/).
# ---------------------------------------------------------------------------
$paksDir    = Join-Path $game 'TheIsle\Content\Paks'
$pakVerFile = Join-Path $tmpl 'primal-pak.version'
$pakUcas    = Join-Path $paksDir 'pakchunk50-Windows_P.ucas'

# Every file download in this wrapper goes through Save-Download, so one stuck request cannot
# hold the boot (#4275). It gives up when no byte arrives for PRIMAL_DL_STALL_S (default 30) or
# the file is not finished in PRIMAL_DL_MAX_S (default 120), throws a message starting
# "timed out", and leaves no partial $OutFile behind.
$script:dlStallMs = 1000 * [int](EnvOr $env:PRIMAL_DL_STALL_S '30')
$script:dlMaxMs   = 1000 * [int](EnvOr $env:PRIMAL_DL_MAX_S '120')
function Save-Download([string]$Uri, [string]$OutFile) {
    Add-Type -AssemblyName System.Net.Http
    $client = New-Object System.Net.Http.HttpClient
    $client.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan
    $resp = $null; $fs = $null; $ok = $false
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        $t = $client.GetAsync($Uri, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead)
        if (-not $t.Wait($script:dlStallMs)) { throw "timed out: no response in $($script:dlStallMs / 1000) s" }
        $resp = $t.Result
        if (-not $resp.IsSuccessStatusCode) { throw "HTTP $([int]$resp.StatusCode) $($resp.ReasonPhrase)" }
        $st = $resp.Content.ReadAsStreamAsync().Result
        $fs = [IO.File]::Create($OutFile)
        $buf = New-Object byte[] 1048576
        while ($true) {
            $left = $script:dlMaxMs - $sw.ElapsedMilliseconds
            if ($left -le 0) { throw "timed out: not finished in $($script:dlMaxMs / 1000) s" }
            $r = $st.ReadAsync($buf, 0, $buf.Length)
            if (-not $r.Wait([Math]::Min($script:dlStallMs, $left))) {
                if ($left -le $script:dlStallMs) { throw "timed out: not finished in $($script:dlMaxMs / 1000) s" }
                throw "timed out: no data for $($script:dlStallMs / 1000) s after $($fs.Length) bytes"
            }
            if ($r.Result -le 0) { break }
            $fs.Write($buf, 0, $r.Result)
        }
        $ok = $true
    } catch {
        $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }
        throw $e.Message
    } finally {
        # Disposing the client aborts a request still pending, so nothing keeps reading after we leave.
        if ($fs) { $fs.Dispose() }
        if ($resp) { $resp.Dispose() }
        $client.Dispose()
        if (-not $ok) { Remove-Item $OutFile -Force -ErrorAction SilentlyContinue }
    }
}

# ---------------------------------------------------------------------------
# SIGNATURE BYPASS (UniversalSigBypasser) - REQUIRED for the mod pak to mount.
#
# The Isle ships signed paks and refuses to mount an unsigned one, so our
# pakchunk50 would sit on disk and never load. The bypass is an ASI hook, NOT a
# binary patch: dsound.dll (ASI loader proxy) + UniversalSigBypasser.asi go in
# TheIsle\Binaries\Win64 beside the server exe, and hook the signature check at
# runtime. Nothing about the game binary is modified.
#
# ⚠️ THIS MUST RUN AFTER THE STEAMCMD UPDATE AND BEFORE LAUNCH. `app_update ...
# validate` restores/strips files under the install dir every boot, so placing
# these earlier (or once, by hand) does not survive. Re-verified by sha every
# boot for exactly that reason.
#
# Source: github.com/rm-NoobInCoding/UniversalSigBypasser (v1.2), mirrored to our
# R2 with pinned sha256s so a boot never pulls an unreviewed third-party binary.
# ---------------------------------------------------------------------------
# BOOT REPORTS for a boot that leaves the bypass out or stops before launch (#4288).
# POST /v1/boot-report with this server's own key, in the bodies the plane already
# reads: a skipped inject verdict for the bypass, a stage "start" refusal for the exe.
# A pending marker lets the next good boot send the verdict that clears the page.
# A 200 counts only when its body says recorded (rule 13).
$bootReportUrl = (EnvOr $env:PRIMAL_DATA_BASE 'https://data.primalhosted.com').TrimEnd('/') + '/v1/boot-report'
$sbMark      = Join-Path $tmpl 'primal-sigbypass-report.pending'
$refusedMark = Join-Path $tmpl 'boot-refused.pending'
$script:bootReports = @()

# Tries until the plane records it, refuses it (a 4xx no retry can change) or $tries run out.
function Send-BootReport([string]$url, [string]$key, [string]$json, [int]$tries, [int]$gapS) {
    $why = ''
    for ($n = 1; $n -le $tries; $n++) {
        try {
            $resp = Invoke-RestMethod -Method Post -Uri $url -Headers @{ Authorization = "Bearer $key" } -ContentType 'application/json' -Body $json -TimeoutSec 10
            if ($resp.recorded -eq $true) { return "recorded on try $n" }
            $why = 'HTTP 200 without recorded:true'
        } catch {
            $status = 0; try { $status = [int]$_.Exception.Response.StatusCode } catch { }
            if ($status -ge 400 -and $status -lt 500 -and $status -ne 408 -and $status -ne 429) { return "REFUSED by the plane (HTTP $status) on try $n - not retried" }
            if ($status) { $why = "HTTP $status" } else { $why = $_.Exception.Message }
        }
        if ($n -lt $tries) { Start-Sleep -Seconds $gapS }
    }
    return "NOT recorded after $tries tries: $why"
}

# In a job, so a slow plane never holds the launch; repeats while the server runs (rule 12).
# $clearMark is removed once the plane records the report.
function Start-BootReport([string]$label, [hashtable]$body, [string]$clearMark) {
    if (-not $phsk) {
        Write-Host "($label) *** NOT reported off-box: no PHSK_KEY on this server"
        return
    }
    $retryS = 60; try { if ($env:PRIMAL_INJECT_WATCH_S) { $retryS = [Math]::Max(1, [int]$env:PRIMAL_INJECT_WATCH_S) } } catch { }
    $json = $body | ConvertTo-Json -Compress
    $job = Start-Job -Name "primal-report-$label" -ArgumentList ${function:Send-BootReport}.ToString(), $bootReportUrl, $phsk, $json, $clearMark, $retryS -ScriptBlock {
        param($sendSrc, $url, $key, $json, $clearMark, $retryS)
        Set-Item -Path function:Send-BootReport -Value ([scriptblock]::Create($sendSrc))
        $r = Send-BootReport $url $key $json ([int]::MaxValue) $retryS
        if ($clearMark -and $r -like 'recorded*') { Remove-Item $clearMark -Force -ErrorAction SilentlyContinue }
        $r
    }
    $script:bootReports += @{ label = $label; job = $job }
}

# In line, before the stop: a server that never runs has no other witness. The marker
# lets the next boot whose process appears send the launch that clears the page.
function Send-StartRefusal([string]$code, [string]$reason) {
    try { Set-Content -Path $refusedMark -Value $code -Encoding ascii } catch { }
    if (-not $phsk) { Write-Host '(start) refused start NOT reported off-box: no PHSK_KEY on this server'; return }
    $json = @{ stage = 'start'; game = 'evrima'; platform = 'windows'; ok = $false; code = $code; reason = $reason } | ConvertTo-Json -Compress
    Write-Host "(start) refused start report: $(Send-BootReport $bootReportUrl $phsk $json 3 3)"
}

$binDirWin  = Join-Path $game 'TheIsle\Binaries\Win64'
$sbVerFile  = Join-Path $tmpl 'primal-sigbypass.version'
$sbDll      = 'UniversalSigBypasser.asi'
$sbSkip     = $null

# ---------------------------------------------------------------------------
# PAK GATE: the pak mounts only on a game build it is proven on.
# The pak manifest's `gameBuilds` lists the Steam buildids the pak is proven on; ["*"] marks a lab
# manifest that mounts on any build. A build not listed, a manifest with no list, or an install whose
# build cannot be read boots this server VANILLA: the pak triplet moves to _primal/pak-held, the
# bypass comes off, the log says why and the plane is told (`skipped` = the gate's code). A manifest
# that lists this build mounts the pak again on the next boot, with no hand revert.
# ⛔ ENABLE_PRIMAL_MOD=0 takes them off the same way: a pak left on disk mounts whenever the bypass is there.
# ---------------------------------------------------------------------------
$pakHeldDir   = Join-Path $tmpl 'pak-held'
$pakProofFile = Join-Path $tmpl 'primal-pak.gamebuilds'
$pakGateMark  = Join-Path $tmpl 'primal-pakgate.pending'
$gameBid      = Read-ManifestBuildId (Join-Path $game 'steamapps\appmanifest_412680.acf')

# $builds = $null when no list was read at all.
function Get-PakGate([string]$gameBid, $builds) {
    if ($null -eq $builds) { return @{ open = $false; code = 'pak_proof_missing'; why = 'the pak manifest lists no gameBuilds, so this pak is proven on no game build' } }
    $list = @(@($builds) | ForEach-Object { ("" + $_).Trim() } | Where-Object { $_ })
    if ($list -contains '*') { return @{ open = $true; code = 'any_build'; why = 'lab manifest: gameBuilds ["*"] mounts on any game build' } }
    if (-not $gameBid) { return @{ open = $false; code = 'game_build_unknown'; why = "the installed game build could not be read from steamapps/appmanifest_412680.acf (pak proven on: $(EnvOr ($list -join ', ') 'none'))" } }
    if ($list -contains $gameBid) { return @{ open = $true; code = 'proven'; why = "proven on game build $gameBid" } }
    return @{ open = $false; code = 'pak_game_build_unproven'; why = "game build $gameBid is not one this pak is proven on ($(EnvOr ($list -join ', ') 'none'))" }
}

# Moves the pak triplet aside and removes the bypass; returns what it took off.
function Hold-PrimalPak([string]$paksDir, [string]$binDirWin, [string]$heldDir, [string[]]$verFiles) {
    $off = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $paksDir -Filter 'pakchunk50-Windows_P.*' -File -ErrorAction SilentlyContinue)) {
        New-Item -ItemType Directory -Force -Path $heldDir | Out-Null
        Move-Item -LiteralPath $f.FullName -Destination (Join-Path $heldDir $f.Name) -Force
        $off += $f.Name
    }
    $asi = Join-Path $binDirWin 'UniversalSigBypasser.asi'
    if (Test-Path -LiteralPath $asi) { Remove-Item -LiteralPath $asi -Force; $off += 'UniversalSigBypasser.asi' }
    foreach ($v in $verFiles) { Remove-Item -LiteralPath $v -Force -ErrorAction SilentlyContinue }
    $left = @(Get-ChildItem -LiteralPath $paksDir -Filter 'pakchunk50-Windows_P.*' -File -ErrorAction SilentlyContinue) + @(Get-ChildItem -LiteralPath $binDirWin -Filter 'UniversalSigBypasser.asi' -File -ErrorAction SilentlyContinue)
    if ($left.Count) { throw "still on disk after the hold: $(($left | ForEach-Object { $_.Name }) -join ', ')" }
    return $off
}

# The kept list describes the pak ON DISK, so it is written only once that pak is the manifest's.
function Save-PakProof([string]$ver, $builds) {
    if ($null -eq $builds) { return }
    try { @{ version = $ver; gameBuilds = @($builds) } | ConvertTo-Json -Compress | Set-Content -Path $pakProofFile -Encoding ascii } catch { }
}
# The kept gameBuilds for pak $ver, or $null when none was kept for that version.
function Read-PakProof([string]$ver) {
    if (-not $ver) { return $null }
    try { $k = Get-Content $pakProofFile -Raw -ErrorAction Stop | ConvertFrom-Json } catch { return $null }
    if (("" + $k.version) -eq $ver -and $null -ne $k.gameBuilds) { return ,@($k.gameBuilds) }
    return $null
}

$pm = $null; $pmWhy = ''; $pmVer = ''; $pmBuilds = $null
$pakGate = @{ open = $false; code = 'mod_off'; why = 'ENABLE_PRIMAL_MOD != 1' }
if ($env:ENABLE_PRIMAL_MOD -eq '1') {
    $pakManifestUrl = EnvOr $env:PRIMAL_MOD_MANIFEST 'https://pub-fb6fdcc2ce914775ba41c9813f80dc10.r2.dev/primal-mod-evrima-pak/latest.json'
    try {
        $ProgressPreference = 'SilentlyContinue'
        $pm = Invoke-RestMethod -Uri $pakManifestUrl -TimeoutSec 20
    } catch { $pm = $null; $pmWhy = "$_" }
    $proofFrom = 'the manifest'
    $pmVer = if ($pm) { [string]$pm.version } else { '' }
    if ($pm) {
        $builds = if ($pm.PSObject.Properties.Name -contains 'gameBuilds') { @($pm.gameBuilds) } else { $null }
        $pmBuilds = $builds
    } else {
        # Unreachable manifest: the list kept with the pak on disk still decides, never a guess.
        $builds = $null; $proofFrom = 'no manifest and no kept list'
        $haveVer = if (Test-Path $pakVerFile) { (Get-Content $pakVerFile -Raw).Trim() } else { '' }
        try {
            $kept = Get-Content $pakProofFile -Raw -ErrorAction Stop | ConvertFrom-Json
            if ($haveVer -and ("" + $kept.version) -eq $haveVer -and $null -ne $kept.gameBuilds) { $builds = @($kept.gameBuilds); $proofFrom = "the list kept with pak $haveVer (manifest unreachable)" }
        } catch { }
    }
    $pakGate = Get-PakGate $gameBid $builds
    Write-Host "(pak-gate) game build $(EnvOr $gameBid 'UNKNOWN'), pak $(EnvOr $pmVer '?') from $proofFrom -> $(if ($pakGate.open) { 'MOUNT' } else { 'VANILLA' }) ($($pakGate.code)): $($pakGate.why)"
}
if (-not $pakGate.open) {
    $heldOff = @(); $holdErr = ''
    try { $heldOff = @(Hold-PrimalPak $paksDir $binDirWin $pakHeldDir @($pakVerFile, $sbVerFile)) } catch { $holdErr = "$_" }
    if ($holdErr) { Write-Host "(pak-gate) *** HOLD FAILED: $holdErr - the pak may still mount on a game build it is not proven on" }
    elseif ($heldOff.Count) { Write-Host "(pak-gate) took off: $($heldOff -join ', ') (pak triplet kept in _primal\pak-held)" }
    if ($pakGate.code -ne 'mod_off') {
        Write-Host '(pak-gate) ****************************************************************'
        Write-Host "(pak-gate) *** BOOTING VANILLA ($($pakGate.code)): no telemetry, admin or storage this boot."
        Write-Host '(pak-gate) ****************************************************************'
    }
    # mod_off is reported too: the plane must know the pak is off on purpose, or it restarts the server to bring it back.
    try { Set-Content -Path $pakGateMark -Value $pakGate.code -Encoding ascii } catch { }
    $gateReason = "$($pakGate.why)$(if ($holdErr) { "; HOLD FAILED: $holdErr" })"
    Start-BootReport 'pakgate' @{ stage = 'inject'; game = 'evrima'; ok = $false; attempts = 0; skipped = $pakGate.code; reason = $gateReason; pid = $null; exePath = ''; dll = 'pakchunk50'; volume = $root; gameBuild = $gameBid; pakVersion = $pmVer } ''
} elseif (Test-Path $pakGateMark) {
    Start-BootReport 'pakgate' @{ stage = 'inject'; game = 'evrima'; ok = $true; attempts = 0; reason = "pak $pmVer $($pakGate.why)"; pid = $null; exePath = ''; dll = 'pakchunk50'; volume = $root; gameBuild = $gameBid; pakVersion = $pmVer } $pakGateMark
}
# Once the gate opens, a held triplet that is not the manifest's pak (by sha256) goes: the pak lane fetches the manifest's own.
if ($pakGate.open -and $pm -and (Test-Path -LiteralPath $pakHeldDir)) {
    $heldSame = $true
    foreach ($fi in @($pm.files)) {
        $h = Join-Path $pakHeldDir $fi.name
        if (-not (Test-Path -LiteralPath $h) -or (Get-FileHash -LiteralPath $h -Algorithm SHA256).Hash.ToLower() -ne ("" + $fi.sha256).ToLower()) { $heldSame = $false; break }
    }
    if (-not $heldSame) {
        try { Remove-Item -LiteralPath $pakHeldDir -Recurse -Force -ErrorAction Stop; Write-Host "(pak-gate) cleared _primal\pak-held: it held another pak than $pmVer" }
        catch { Write-Host "(pak-gate) could not clear _primal\pak-held: $_" }
    }
}

if ($pakGate.open) {
    $sbManifestUrl = EnvOr $env:PRIMAL_SIGBYPASS_MANIFEST 'https://pub-fb6fdcc2ce914775ba41c9813f80dc10.r2.dev/primal-sigbypass/latest.json'
    try {
        $ProgressPreference = 'SilentlyContinue'
        $sm = Invoke-RestMethod -Uri $sbManifestUrl -TimeoutSec 20
        $sbFiles = @($sm.files)
        if (-not $sbFiles -or $sbFiles.Count -lt 1) { throw 'sigbypass manifest carries no files[]' }
        New-Item -ItemType Directory -Force -Path $binDirWin | Out-Null

        # Content is the authority: replace whenever a file is missing or its sha
        # differs (i.e. every time SteamCMD strips or reverts one).
        $sbNeed = @()
        foreach ($fi in $sbFiles) {
            $dst = Join-Path $binDirWin $fi.name
            if (-not (Test-Path $dst)) { $sbNeed += $fi; continue }
            $h = (Get-FileHash $dst -Algorithm SHA256).Hash.ToLower()
            if ($h -ne ("" + $fi.sha256).ToLower()) { $sbNeed += $fi }
        }

        if ($sbNeed.Count) {
            Write-Host "(sigbypass) placing $($sbNeed.Count)/$($sbFiles.Count) file(s) (v$($sm.version)) into TheIsle\Binaries\Win64 ..."
            $sbBad = @(); $sbDlFail = @(); $sbMissing = @()
            foreach ($fi in $sbNeed) {
                $dst = Join-Path $binDirWin $fi.name
                $tmpf = "$dst.download"
                try { Save-Download $fi.url $tmpf }
                catch {
                    $keep = if (Test-Path $dst) { 'the previous copy stays in use' } else { 'there is no previous copy, so the mod pak will NOT mount this boot' }
                    Dbg "sigbypass download of $($fi.name) failed ($($_.Exception.Message)) - $keep"
                    Write-Host "(sigbypass) download of $($fi.name) failed: $($_.Exception.Message) - $keep"
                    $sbDlFail += $fi.name
                    if (-not (Test-Path $dst)) { $sbMissing += "$($fi.name) ($($_.Exception.Message))" }
                    continue
                }
                $sha = (Get-FileHash $tmpf -Algorithm SHA256).Hash.ToLower()
                if ($sha -ne ("" + $fi.sha256).ToLower()) {
                    Write-Host "(sigbypass) sha256 MISMATCH on $($fi.name) (got $sha) - discarding"
                    Remove-Item $tmpf -Force -ErrorAction SilentlyContinue
                    $sbBad += $fi.name
                } else {
                    Move-Item -Force $tmpf $dst
                    Write-Host "(sigbypass) placed $($fi.name) ($($fi.size) bytes)"
                }
            }
            # A failed download with a previous copy in place keeps the bypass; one with none leaves it out.
            if ($sbBad.Count) {
                $sbSkip = @{ code = 'sha_mismatch'; reason = "sigbypass: $($sbBad.Count) of $($sbNeed.Count) downloaded file(s) failed sha256 against manifest v$($sm.version): $($sbBad -join ', ')" }
            } elseif ($sbMissing.Count) {
                $sbSkip = @{ code = 'prepare_failed'; reason = "sigbypass: download failed with no previous copy: $($sbMissing -join ', ')" }
            } elseif ($sbDlFail.Count) {
                Remove-Item $sbVerFile -Force -ErrorAction SilentlyContinue
            } else {
                Set-Content -Path $sbVerFile -Value $sm.version -Encoding ascii
            }
        } else {
            Write-Host "(sigbypass) up to date (v$($sm.version), all files sha-verified in place)"
        }
    } catch {
        $sbSkip = @{ code = 'prepare_failed'; reason = "sigbypass: the manifest read or a download failed: $_" }
    }
    # Fail-soft: the server still boots, unmodded, and says so off-box.
    if ($sbSkip) {
        Remove-Item $sbVerFile -Force -ErrorAction SilentlyContinue
        Write-Host '(sigbypass) ****************************************************************'
        Write-Host "(sigbypass) *** BYPASS NOT IN PLACE ($($sbSkip.code)): $($sbSkip.reason)"
        Write-Host '(sigbypass) *** THE MOD PAK WILL NOT MOUNT this boot: no telemetry, admin or storage.'
        Write-Host '(sigbypass) ****************************************************************'
        try { Set-Content -Path $sbMark -Value $sbSkip.code -Encoding ascii } catch { }
        Start-BootReport 'sigbypass' @{ stage = 'inject'; game = 'evrima'; ok = $false; attempts = 0; skipped = $sbSkip.code; reason = $sbSkip.reason; pid = $null; exePath = ''; dll = $sbDll; volume = $root } ''
    } elseif (Test-Path $sbMark) {
        Start-BootReport 'sigbypass' @{ stage = 'inject'; game = 'evrima'; ok = $true; attempts = 0; reason = "sigbypass v$($sm.version) in place, sha-verified"; pid = $null; exePath = ''; dll = $sbDll; volume = $root } $sbMark
    }
} elseif ($env:ENABLE_PRIMAL_MOD -eq '1') {
    Write-Host "(sigbypass) off: the pak gate holds the pak this boot ($($pakGate.code))"
} else {
    Write-Host "(sigbypass) disabled (ENABLE_PRIMAL_MOD != 1)"
}

if ($pakGate.open) {
    try {
        if (-not $pm) { throw "manifest unreachable ($pmWhy)" }
        $pakFiles = @($pm.files)
        if (-not $pakFiles -or $pakFiles.Count -lt 1) { throw 'manifest carries no files[]' }

        # Content is the authority: re-download when the version changed OR any
        # placed file's sha differs from the manifest (a mislabelled version can
        # not hide a changed pak - #410).
        $haveVer = if (Test-Path $pakVerFile) { (Get-Content $pakVerFile -Raw).Trim() } else { '' }
        $needs = ($pm.version -ne $haveVer)
        if (-not $needs) {
            foreach ($fi in $pakFiles) {
                $dst = Join-Path $paksDir $fi.name
                if (-not (Test-Path $dst)) { $needs = $true; break }
                $h = (Get-FileHash $dst -Algorithm SHA256).Hash.ToLower()
                if ($h -ne ("" + $fi.sha256).ToLower()) { $needs = $true; break }
            }
        }

        if ($needs) {
            Write-Host "(primal-pak) updating '$haveVer' -> '$($pm.version)' ($($pakFiles.Count) files)..."
            New-Item -ItemType Directory -Force -Path $paksDir | Out-Null
            $stage = Join-Path $tmpl 'pak-stage'
            if (Test-Path $stage) { Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue }
            New-Item -ItemType Directory -Force -Path $stage | Out-Null

            $allOk = $true
            foreach ($fi in $pakFiles) {
                $tmp = Join-Path $stage $fi.name
                try { Save-Download $fi.url $tmp }
                catch {
                    $keep = if ($haveVer -and (Test-Path $pakUcas)) { "previous pak $haveVer stays in use" } else { 'no previous pak on disk, so this boot runs without the mod pak' }
                    Dbg "pak download of $($fi.name) failed ($($_.Exception.Message)) - $keep"
                    Write-Host "(primal-pak) download of $($fi.name) failed: $($_.Exception.Message) - $keep"
                    $allOk = $false; break
                }
                $sha = (Get-FileHash $tmp -Algorithm SHA256).Hash.ToLower()
                if ($sha -ne ("" + $fi.sha256).ToLower()) {
                    Write-Host "(primal-pak) sha256 MISMATCH on $($fi.name) (got $sha) - discarding this update"
                    $allOk = $false; break
                }
            }

            if ($allOk) {
                # Placement only after EVERY file verified. Fixed filenames, so a
                # new build overwrites the old triplet in place - never layers.
                foreach ($fi in $pakFiles) {
                    Move-Item -Force (Join-Path $stage $fi.name) (Join-Path $paksDir $fi.name)
                }
                Set-Content -Path $pakVerFile -Value $pm.version -Encoding ascii
                Save-PakProof ([string]$pm.version) $pmBuilds
                Write-Host "(primal-pak) pak $($pm.version) ready ($($pm.build)) -> $paksDir"
            } elseif ($haveVer -and $haveVer -ne [string]$pm.version) {
                # The gate proved the manifest's pak; the older one still on disk mounts only on its own kept list.
                $own = Get-PakGate $gameBid (Read-PakProof $haveVer)
                if ($own.open) {
                    Write-Host "(primal-pak) update discarded (a download or sha check failed) - pak $haveVer stays in use: its kept list says $($own.why)"
                } else {
                    Write-Host "(primal-pak) update discarded (a download or sha check failed) - pak $haveVer on disk is not proven on this game build ($($own.code)): holding it, VANILLA this boot"
                    $holdErr = ''
                    try { $heldOff = @(Hold-PrimalPak $paksDir $binDirWin $pakHeldDir @($pakVerFile, $sbVerFile)); Write-Host "(pak-gate) took off: $($heldOff -join ', ')" } catch { $holdErr = "$_"; Write-Host "(pak-gate) *** HOLD FAILED: $holdErr" }
                    try { Set-Content -Path $pakGateMark -Value $own.code -Encoding ascii } catch { }
                    Start-BootReport 'pakgate' @{ stage = 'inject'; game = 'evrima'; ok = $false; attempts = 0; skipped = $own.code; reason = "update to pak $($pm.version) failed; pak ${haveVer}: $($own.why)$(if ($holdErr) { "; HOLD FAILED: $holdErr" })"; pid = $null; exePath = ''; dll = 'pakchunk50'; volume = $root; gameBuild = $gameBid; pakVersion = $haveVer } ''
                }
            } else {
                Write-Host "(primal-pak) update discarded (a download or sha check failed) - keeping the existing pak (if any)"
            }
            Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue
        } else {
            Save-PakProof $haveVer $pmBuilds
            Write-Host "(primal-pak) up to date ($haveVer)"
        }
    } catch {
        # A customer server MUST still start if the manifest is unreachable/bad.
        # Boot continues with whatever pak is already on disk (possibly none).
        Write-Host "(primal-pak) manifest/download failed: $_ - booting with existing pak (if any)"
    }

    if (-not $env:PHSK_KEY) {
        Write-Host "(primal-pak) WARNING: no PHSK_KEY set - the pak will load but cannot authenticate to the data plane"
    }
} elseif ($env:ENABLE_PRIMAL_MOD -eq '1') {
    Write-Host "(primal-pak) held by the pak gate ($($pakGate.code)) - VANILLA this boot"
} else {
    Write-Host "(primal-pak) disabled (ENABLE_PRIMAL_MOD != 1)"
}

# ---------------------------------------------------------------------------
# DAY AND NIGHT LENGTHS GO BY THE PAK THAT BOOTS (BUGS #1690). The plane sends two pairs beside the config: the owner's, and
# the game's own (45/20), which Game.ini must hold on a pak that puts the owner's lengths on the running sky itself
# (`dayNight.builds`). Any other pak, an unreadable one or none keeps the owner's pair, as always. The config was fetched before
# the pak lane ran, so only here is the pak final. The X-Primal-Day-Night header above tells the plane this block exists.
# A plane that sends no `dayNight` decides alone: Game.ini stays as rendered.
# ---------------------------------------------------------------------------
$dn = $null; if ($canon -and (Has $canon 'dayNight')) { $dn = $canon.dayNight }
if ($dn) {
    $dnVer = ''; if ($pakGate.open -and (Test-Path $pakUcas) -and (Test-Path $pakVerFile)) { $dnVer = ('' + (Get-Content $pakVerFile -Raw)).Trim() }
    $dnTakes = ($dnVer -match '^\d+$') -and (@($dn.builds | ForEach-Object { '' + $_ }) -contains $dnVer)
    $dnPair = if ($dnTakes) { $dn.game } else { $dn.owner }
    $dnDay = '' + $dnPair.day; $dnNight = '' + $dnPair.night
    $dnPath = Join-Path $cfgDir 'Game.ini'; $dnIni = Get-Content $dnPath -Raw; $dnNew = $dnIni
    $dnGood = ($dnDay -match '^\d+(\.\d+)?$') -and ($dnNight -match '^\d+(\.\d+)?$')
    if ($dnGood) {
        $dnNew = [regex]::Replace($dnNew, '(?m)^ServerDayLengthMinutes=[^\r\n]*', "ServerDayLengthMinutes=$dnDay")
        $dnNew = [regex]::Replace($dnNew, '(?m)^ServerNightLengthMinutes=[^\r\n]*', "ServerNightLengthMinutes=$dnNight")
        if ($dnNew -cne $dnIni) { Set-Content -Path $dnPath -Value $dnNew -Encoding ascii -NoNewline }
    }
    if ($dnGood -and $dnNew -match "(?m)^ServerDayLengthMinutes=$([regex]::Escape($dnDay))\r?$" -and $dnNew -match "(?m)^ServerNightLengthMinutes=$([regex]::Escape($dnNight))\r?$") {
        Write-Host "(config) Game.ini: day $dnDay, night $dnNight - $(if ($dnTakes) { "the game's own: pak $dnVer sets the owner's lengths itself" } else { "the owner's: pak $(EnvOr $dnVer 'none') does not set lengths" })"
    } else {
        Write-Host "(config) Game.ini: WARNING day and night lengths NOT settled for pak $(EnvOr $dnVer 'none') (day '$dnDay', night '$dnNight') - it keeps what the plane rendered"
    }
}

# ---------------------------------------------------------------------------
# PRIMAL COMM-BAN DLL (BACKLOG A38; DECISIONS 2026-09-17 R1-R6, Ice's words:
# "injector on a NEW egg variable, Evrima only, its own binary, default OFF").
#
# A small, isolated DLL (IsleModRebuild_send/commban_dll) that hooks ProcessEvent
# and swallows GetChatMessage frames from comm-banned players. It reads the list
# from the data plane (GET /v1/comms-bans, this server's own phsk key), heartbeats
# every 30 s, and posts every swallowed line off-box. Nothing else.
#
# GATE = PRIMAL_COMMBAN (ops-only egg variable, default EMPTY = off).
# [!] NEVER ENABLE_PRIMAL_MOD: that flag is the pak lane's, and tying this DLL to it
#    would arm an injector on every pak server the day it was set (rule from the
#    09-07 audit: "arming a customer needs a binary push", i.e. its own switch).
# [!] Placement is ops-only. The OWNER's switch is the panel's `comms_ban` card,
#    read by the DLL from the plane on every poll - with the DLL placed and the
#    panel OFF, it hooks nothing (design G7). With the panel ON and no DLL placed,
#    the plane pages ops (`commban_silent`), not the owner.
#
# Delivery mirrors sigbypass: R2 manifest primal-commban/latest.json
# {version, files:[{name:"commban.dll", url, sha256, size}]}, sha-pinned, re-checked
# EVERY boot (content is the authority; SteamCMD strips nothing here but a partial
# download must never be injected). Placed in TheIsle\Binaries\Win64 beside the
# game, because the DLL reads commban.ini from ITS OWN directory (module dir).
# Result of the injection -> _primal/primal-commban-inject.log; the DLL's own log
# -> TheIsle\Binaries\Win64\commban.log ([COMMBAN BOOT] line, refusals by gate).
#
# [!] An ARMED boot that will NOT inject sets $cbSkip (a code + the reason). It is posted
#    to the plane and appended to _primal/primal-commban-history.log, which is never
#    truncated at boot - the other logs here are. Codes:
#      prepare_failed (the manifest read, a download, a sha check or the ini write threw -
#                      the reason names the step)
#      sha_mismatch | dll_missing | no_key (not postable: there is no key to post with)
# ---------------------------------------------------------------------------
# One network read, tried 3 times (2 s, then 5 s apart). The last error is rethrown.
function Invoke-Retried([scriptblock]$op, [string]$what) {
    for ($try = 1; ; $try++) {
        try { return (& $op) }
        catch {
            if ($try -ge 3) { throw }
            Write-Host "(commban) $what failed (attempt $try of 3): $($_.Exception.Message) - retrying"
            Start-Sleep -Seconds $(if ($try -eq 1) { 2 } else { 5 })
        }
    }
}
$cbOn      = (('' + $env:PRIMAL_COMMBAN).Trim() -eq '1')
$cbDll     = Join-Path $binDirWin 'commban.dll'
$cbIni     = Join-Path $binDirWin 'commban.ini'
$cbVerFile = Join-Path $tmpl 'primal-commban.version'
$cbReady   = $false
$cbSkip    = $null
if ($cbOn) {
    $cbManifestUrl = EnvOr $env:PRIMAL_COMMBAN_MANIFEST 'https://pub-fb6fdcc2ce914775ba41c9813f80dc10.r2.dev/primal-commban/latest.json'
    $cbStep = 'the manifest read'
    try {
        $ProgressPreference = 'SilentlyContinue'
        $cm = Invoke-Retried { Invoke-RestMethod -Uri $cbManifestUrl -TimeoutSec 20 } 'manifest read'
        $cbFiles = @($cm.files)
        if (-not $cbFiles -or $cbFiles.Count -lt 1) { throw 'commban manifest carries no files[]' }
        $cbStep = 'the sha check of the files in place'
        New-Item -ItemType Directory -Force -Path $binDirWin | Out-Null
        $cbNeed = @()
        foreach ($fi in $cbFiles) {
            $dst = Join-Path $binDirWin $fi.name
            if (-not (Test-Path $dst)) { $cbNeed += $fi; continue }
            $h = (Get-FileHash $dst -Algorithm SHA256).Hash.ToLower()
            if ($h -ne ("" + $fi.sha256).ToLower()) { $cbNeed += $fi }
        }
        $cbFailed = 0
        if ($cbNeed.Count) {
            Write-Host "(commban) placing $($cbNeed.Count)/$($cbFiles.Count) file(s) (v$($cm.version)) into TheIsle\Binaries\Win64 ..."
            foreach ($fi in $cbNeed) {
                $dst = Join-Path $binDirWin $fi.name
                $tmpf = "$dst.download"
                $cbStep = "the download of $($fi.name)"
                Invoke-Retried { Save-Download $fi.url $tmpf } "download of $($fi.name)" | Out-Null
                $sha = (Get-FileHash $tmpf -Algorithm SHA256).Hash.ToLower()
                if ($sha -ne ("" + $fi.sha256).ToLower()) {
                    Write-Host "(commban) sha256 MISMATCH on $($fi.name) (got $sha) - discarding; NOT injecting this boot"
                    Remove-Item $tmpf -Force -ErrorAction SilentlyContinue
                    $cbFailed++
                } else {
                    Move-Item -Force $tmpf $dst
                    Write-Host "(commban) placed $($fi.name) ($($fi.size) bytes, v$($cm.version))"
                }
            }
            Set-Content -Path $cbVerFile -Value $cm.version -Encoding ascii
        } else {
            Write-Host "(commban) up to date (v$($cm.version), sha-verified in place)"
        }
        # The DLL's config, beside it, rewritten every boot (a rotated key lands on the
        # next restart). Keys match commban_dll/src/config.cpp. [!] selftest is a bench
        # knob and is deliberately never written here.
        $cbStep = 'the commban.ini write'
        if (-not $phsk) {
            $cbSkip = @{ code = 'no_key'; reason = 'PHSK_KEY is missing: the DLL has no plane to read the list from' }
            Write-Host "(commban) PHSK_KEY missing - the DLL has no plane to read the list from; NOT injecting"
        } elseif ($cbFailed -ne 0) {
            $cbSkip = @{ code = 'sha_mismatch'; reason = "$cbFailed of $($cbNeed.Count) downloaded file(s) failed sha256 against manifest v$($cm.version)" }
            Write-Host "(commban) DLL not in place (sha failures=$cbFailed) - NOT injecting this boot"
        } elseif (-not (Test-Path $cbDll)) {
            $cbSkip = @{ code = 'dll_missing'; reason = "commban.dll is not on disk after placing manifest v$($cm.version) ($($cbFiles.Count) file(s): $((@($cbFiles | ForEach-Object { $_.name }) -join ', ')))" }
            Write-Host "(commban) DLL not in place (sha failures=$cbFailed) - NOT injecting this boot"
        } else {
            $cbBase = (EnvOr $env:PRIMAL_DATA_BASE 'https://data.primalhosted.com').TrimEnd('/')
            $cbCfg = @(
                '# Primal Hosted - auto-generated each boot from the server phsk_ key. Do not edit.',
                '[commban]',
                "plane_base_url = $cbBase",
                "server_key = $phsk",
                "server_id = $($env:P_SERVER_UUID)",
                'list_poll_interval_ms = 30000',
                'heartbeat_interval_ms = 30000',
                'echo = on',
                'patrol_credit = 0',
                'patrol_keep = 0'
            ) -join "`n"
            Set-Content -Path $cbIni -Value $cbCfg -Encoding ascii
            $cbReady = $true
            Write-Host "(commban) wrote commban.ini (keylen=$($phsk.Length), plane=$cbBase); inject armed=$cbReady"
        }
    } catch {
        # Fail-soft: the server boots; comm-bans are not enforced this boot.
        $cbReady = $false
        $cbSkip = @{ code = 'prepare_failed'; reason = "$cbStep failed: $($_.Exception.Message)" }
        Write-Host "(commban) $cbStep failed: $_ - NOT injecting this boot"
    }
    if (-not $cbReady -and -not $cbSkip) { $cbSkip = @{ code = 'unknown'; reason = 'the wrapper did not arm the DLL and recorded no reason' } }
} else {
    # Off = inert. A stale ini beside the game would hold a key for nothing; drop it.
    if (Test-Path $cbIni) { Remove-Item $cbIni -Force -ErrorAction SilentlyContinue }
    Write-Host "(commban) off (PRIMAL_COMMBAN != 1)"
}

# MassMigrationTime = seconds of uptime before each of the game's own mass checks. 172800 (48 h) parks it:
# no fleet run lasts 48 h, so the game's own mass never starts. On 0.22.157 a mass shuts every other zone,
# sanctuaries included, and they stay shut after it ends.
# The plane may serve a per-server value (server_settings.massMigrationTime, whole seconds 3600-172800).
# 172800 (a 48 h park) only when THIS boot loads a commban.dll whose manifest declares a live mass rung
# (mass_rung: true): that DLL starts the run's mass itself.
$massT = '172800'; $massWhy = 'fleet default, parked 48 h'
if (Has $ss 'massMigrationTime') {
    $pv = ('' + $ss.massMigrationTime).Trim()
    if ($pv -match '^\d{4,6}$' -and [int]$pv -ge 3600 -and [int]$pv -le 172800) { $massT = $pv; $massWhy = 'the plane' }
    else { Write-Host "(config) Game.ini: WARNING the plane's massMigrationTime '$pv' is refused (whole seconds 3600-172800); the fleet default stands" }
}
if ($cbReady -and $cm -and (Has $cm 'mass_rung') -and ($cm.mass_rung -eq $true)) { $massT = '172800'; $massWhy = "commban v$($cm.version) starts this run's mass itself" }
$giPath = Join-Path $cfgDir 'Game.ini'
$gi = Set-SessionKey (Get-Content $giPath -Raw) 'MassMigrationTime' $massT
Set-Content -Path $giPath -Value $gi -Encoding ascii
if ($gi -match "(?m)^MassMigrationTime=$massT\r?$") { Write-Host "(config) Game.ini: MassMigrationTime=$massT - $massWhy" }
else { Write-Host "(config) Game.ini: WARNING MassMigrationTime NOT set (no [/script/theisle.tigamesession] section) - the game's own 12 h check applies" }

# ---------------------------------------------------------------------------
# primal-loader: THE GAME LOADS ITS OWN COMM-BAN DLL (A230, 2026-09-25).
# The injector job below finds the game's process from OUTSIDE and reaches into it; on Legacy
# that outside step failed two ways in two days (#2700 wrong pid, #2724 right pid refused) and
# servers ran for hours without their DLL. ROOT FIX: dsound.dll above (Ultimate ASI Loader,
# the sigbypass lane's) already loads every *.asi beside the exe at process start, so
# primal-loader.asi (PTEggos loader/primal-loader) runs INSIDE this server's own process on
# every start and LoadLibraryW's commban.dll itself once THIS boot's world is up (+10 s) - the
# same moment the injector was proven at. The injector job is now the VERIFIER + fallback.
# It MUST run after the SteamCMD update (validate strips unknown files) - it does: this block
# sits after sigbypass + commban. dsound.dll is left to sigbypass when it is already there.
# [!] Comm-ban OFF (no $cbReady, or PRIMAL_LOADER=0) REMOVES primal-loader.asi + .ini.
# ---------------------------------------------------------------------------
$ldrAsi  = Join-Path $binDirWin 'primal-loader.asi'
$ldrIni  = Join-Path $binDirWin 'primal-loader.ini'
$ldrLog  = Join-Path $tmpl 'primal-loader.log'
if ($cbReady -and ((EnvOr $env:PRIMAL_LOADER '1').Trim() -ne '0')) {
    $ldrManifestUrl = EnvOr $env:PRIMAL_LOADER_MANIFEST 'https://pub-fb6fdcc2ce914775ba41c9813f80dc10.r2.dev/primal-loader/latest.json'
    try {
        $ProgressPreference = 'SilentlyContinue'
        $lm = Invoke-RestMethod -Uri $ldrManifestUrl -TimeoutSec 20
        $lFiles = @($lm.files)
        if (-not $lFiles -or $lFiles.Count -lt 1) { throw 'loader manifest carries no files[]' }
        $lBad = 0
        foreach ($fi in $lFiles) {
            $dst = Join-Path $binDirWin $fi.name
            if ($fi.name -ieq 'dsound.dll' -and (Test-Path $dst)) { continue }   # sigbypass owns it on Evrima
            $h = if (Test-Path $dst) { (Get-FileHash $dst -Algorithm SHA256).Hash.ToLower() } else { '' }
            if ($h -eq ("" + $fi.sha256).ToLower()) { continue }
            $tmpf = "$dst.download"
            try { Save-Download $fi.url $tmpf }
            catch {
                Dbg "loader download of $($fi.name) failed ($($_.Exception.Message)) - the injector watchdog carries this boot"
                Write-Host "(primal-loader) download of $($fi.name) failed: $($_.Exception.Message)"
                $lBad++; continue
            }
            $sha = (Get-FileHash $tmpf -Algorithm SHA256).Hash.ToLower()
            if ($sha -ne ("" + $fi.sha256).ToLower()) {
                Write-Host "(primal-loader) sha256 MISMATCH on $($fi.name) (got $sha) - discarding"
                Remove-Item $tmpf -Force -ErrorAction SilentlyContinue; $lBad++
            } else { Move-Item -Force $tmpf $dst; Write-Host "(primal-loader) placed $($fi.name) ($($fi.size) bytes, v$($lm.version))" }
        }
        $ini = @(
            '; Primal Hosted - written by start-evrima.ps1 every boot. Do not edit.',
            "log=$ldrLog",
            "world_log=$(Join-Path $game 'TheIsle\Saved\Logs\TheIsle.log')",
            'world_match=LogWorld: Bringing World',
            'world_match=to LoadMap(',
            'world_timeout_s=600',
            'settle_s=10',
            'retry_s=30',
            'retries=20',
            "load=$cbDll"
        ) -join "`r`n"
        Set-Content -Path $ldrIni -Value $ini -Encoding ascii
        "===== boot $(Get-Date -Format o) (wrapper) - loader v$($lm.version), files sha-verified=$($lBad -eq 0) =====" | Out-File -FilePath $ldrLog -Encoding ascii
        if ($lBad -eq 0) { Write-Host "(primal-loader) v$($lm.version) in place (sha-verified): the game loads commban.dll ITSELF at world-up; log -> _primal/primal-loader.log" }
        else { Write-Host "(primal-loader) $lBad file(s) failed sha - the injector watchdog carries this boot" }
    } catch {
        Write-Host "(primal-loader) manifest/download failed: $_ - the injector watchdog carries this boot"
    }
} else {
    foreach ($f in @($ldrAsi, $ldrIni)) { if (Test-Path $f) { Remove-Item -Force $f -ErrorAction SilentlyContinue } }
    Write-Host "(primal-loader) off (commban ready=$cbReady PRIMAL_LOADER=$($env:PRIMAL_LOADER)) - primal-loader.asi/.ini removed, the game loads nothing by itself"
}

# ---------------------------------------------------------------------------
# LAUNCH (foreground; Ptero restarts on exit). -stdout so feathers captures console.
#
# Launch the REAL Shipping binary directly, NOT the 0.23MB root TheIsleServer.exe
# thin launcher: the launcher spawns the server then exits, so the wrapper would
# return and feathers would (wrongly) flag a crash. Running Shipping directly
# means the wrapper blocks on the actual server process for its whole lifetime.
#
# Args are DOUBLE-QUOTED so PowerShell expands the variables - `-Port=$env:X`
# (bareword) is passed literally by PS; `"-Port=$env:X"` expands correctly.
# ---------------------------------------------------------------------------
$exe = Join-Path $game 'TheIsle\Binaries\Win64\TheIsleServer-Win64-Shipping.exe'
if (-not (Test-Path $exe)) {
    $refuse = "server binary missing: $exe (did SteamCMD finish?)"
    Send-StartRefusal 'binary_missing' $refuse
    throw $refuse
}

# Multihome: bind/advertise ONE specific public IP so a box with several IPs gives
# each server its own address - the key to per-server DDoS isolation (one null-routed
# IP only downs its own server, not everyone on the box). MULTIHOME_IP (egg var) wins;
# otherwise the allocation IP feathers injects as SERVER_IP. If neither is a real IPv4
# (empty / 0.0.0.0), omit -MULTIHOME entirely so the server binds all interfaces -
# single-IP boxes keep working unchanged.
#
# * THE CRITICAL PART (solved 2026-07-14 after a long hunt): -MULTIHOME only BINDS
# the socket to the IP. The Isle's EOS integration still ADVERTISES the box's PRIMARY
# egress IP to the server browser, so clients connect to primary:queueport and never
# reach a server on a secondary IP. The undocumented Redpoint EOS env var
# `EOS_OVERRIDE_HOST_IP` (found in the shipping binary, feeds EOS_SessionModification_
# SetHostAddress) forces EOS to advertise THIS IP instead. Setting it == the multihome
# IP is what makes per-IP isolation actually work end-to-end. Proven: client log
# `Queue: connecting to queue socket <secondaryIP>:<port>`. See isle_evrima_egg/PER_IP_DDOS_ISOLATION.md.
#
# * THE THIRD LEG (solved 2026-08-12, #1281): the two legs above are still not
# enough for The Isle 0.21.78x. Multihome has THREE legs and we shipped two:
#   bind      -MULTIHOME=<ip>          🟢 binds the LISTEN sockets
#   advertise EOS_OVERRIDE_HOST_IP     🟢 fixes what EOS tells the browser
#   egress    -MULTIHOMEHTTP=<ip>      🔴 was MISSING -> outbound HTTP left as the primary
# 0.21.78x posts runtime telemetry to warphosting, which in COMMUNITY mode (every
# server we run - no RUNTIME_UPDATE_KEY) authenticates the reporter by matching the
# SOURCE IP of that POST against the IP the EOS session advertises. With only two
# legs the POST egressed from the box's primary, so warphosting answered
# `Runtime update failed (HTTP 403): Community runtime reporter is not trusted for
# this session` every 10s forever and the server was NEVER LISTED in the in-game
# browser. -MULTIHOMEHTTP is UE's own knob for that leg (parses into FCurlHttpManager
# CurlRequestOptions.LocalHostAddr = CURLOPT_INTERFACE), a SEPARATE parse from the
# socket subsystem's MULTIHOME= - which is why every earlier session concluded
# multihome "works": for joins, it does.
# [!] It is ADDED to the other two, never instead of them.
# 🟢 Safe on single-IP / primary-IP servers: binding HTTP to the address the OS would
# have chosen anyway is a no-op. Proven by the primary-IP regression arm (0 x 403).
# Evidence: A/B/A on one server + three non-default IPs across two /16s, all listed
# by `POST api.warphosting.com.au/v1/servers/community` with the IP we set, durable
# across the restart cycle. See docs/handoffs/2026-08-12_multihome-telemetry.md.
$multihome = EnvOr $env:MULTIHOME_IP $env:SERVER_IP
$mhArgs = @()
if ($multihome -and $multihome -ne '0.0.0.0' -and $multihome -match '^\d{1,3}(\.\d{1,3}){3}$') {
    $mhArgs = @("-MULTIHOME=$multihome", "-MULTIHOMEHTTP=$multihome")
    $env:EOS_OVERRIDE_HOST_IP = $multihome   # <-- makes EOS advertise the multihome IP (per-IP isolation)
    Write-Host "(start) EOS_OVERRIDE_HOST_IP=$multihome (advertise this IP to the server browser)"
    Write-Host "(start) -MULTIHOMEHTTP=$multihome (outbound HTTP egress)"
} else {
    $multihome = '(all interfaces)'
}
# Force-enable non-default playable species (egg var PRIMAL_FORCE_DINO, comma-
# separated species names, e.g. "Oviraptor,Baryonyx"). Empty = the flag is
# OMITTED entirely - a bare "-PrimalForceDino=" is never emitted, so every
# server that leaves the variable blank launches byte-identically to before.
# Ice 2026-07-29: per-server species force-enable is a first-class capability
# (#356/#378); needed the moment the mod's storage restores a forced species.
$forceDino = ('' + $env:PRIMAL_FORCE_DINO).Trim()
$fdArgs = @()
if ($forceDino) {
    $fdArgs = @("-PrimalForceDino=$forceDino")
    Write-Host "(start) PrimalForceDino=$forceDino (force-enabled species)"
}
# Primal data-plane auth for the pak mod: BUILD 39+ reads its per-server key from
# -PrimalToken on the launch line (the DLL lane used isle_mod.ini; the pak does
# not). Passed only when the mod is enabled, a key is set, AND a pak is actually
# present - a token with no pak is inert, and this keeps the console honest.
# 🔴 -PrimalToken is DISABLED BY DEFAULT (2026-07-29, #411).
#
# Engine.ini and this flag are two independent token sources, and with BOTH set
# the mod booted `tokenlen=54` for a provably clean 53-char key (wrapper debug:
# rawLen=53, strippedBytes=0; Engine.ini on disk: 0 CR, valueLen=53). The
# proven-working reference server sets ONLY Engine.ini and boots `tokenlen=53`.
# Same pak, same key length, different result => the flag is the odd one out, so
# we match the configuration that authenticates and keep exactly one source of
# truth. Set PRIMAL_TOKEN_ARG=1 to put it back (diagnostics / if the mod ever
# stops reading the ini).
$ptArgs = @()
if ($env:PRIMAL_TOKEN_ARG -eq '1' -and $env:ENABLE_PRIMAL_MOD -eq '1' -and $phsk -and (Test-Path $pakUcas)) {
    $ptArgs = @("-PrimalToken=$phsk")
    Write-Host "(start) PrimalToken set (len=$($phsk.Length)) - launch-flag token path ENABLED"
    Dbg ("launch token len={0}" -f $phsk.Length)
} elseif ($env:ENABLE_PRIMAL_MOD -eq '1' -and $phsk) {
    Write-Host "(start) PrimalToken flag omitted - Engine.ini is the single token source (len=$($phsk.Length))"
    Dbg 'launch token: flag omitted, engine.ini only'
}
Write-Host "(start) $(Get-Date -Format HH:mm:ss) launching on port $env:SERVER_PORT, multihome $multihome ..."
# CRITICAL: relax the error preference for the launch. Under 'Stop', the UE
# server writing ANYTHING to stderr raises a NativeCommandError that terminates
# this wrapper mid-run - the already-spawned server keeps running (orphaned),
# but feathers sees the wrapper exit and (wrongly) flags a crash + detaches the
# console. 'Continue' lets stderr flow to the console without killing us.
$ErrorActionPreference = 'Continue'
$isleLog = Join-Path $game 'TheIsle\Saved\Logs\TheIsle.log'
$before  = @(Get-Process TheIsleServer-Win64-Shipping -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id)
$launchedAt = Get-Date

# *** #2700 (2026-09-24) - WHICH PROCESS IS OURS. A Windows node runs MANY Isle servers
# (Legacy AND Evrima share one exe name) and they restart in the same second. "The first
# TheIsleServer-Win64-Shipping not running before launch" picked ANOTHER tenant's process
# on win1 at 01:01:05Z (the Legacy wrapper had the same line as the two below). IDENTITY
# now: the exe lives under THIS server's own volume, was not running before this launch,
# and started after it. Two matches = refuse by name, never guess. Used by the comm-ban
# injector job AND the supervisor at the bottom.
$volRoot = (Resolve-Path $root).ProviderPath.TrimEnd('\')
function Find-OwnServer([string]$vol, $beforeIds, [datetime]$since) {
    $prefix = $vol.TrimEnd('\') + '\'
    foreach ($p in @(Get-Process TheIsleServer-Win64-Shipping -ErrorAction SilentlyContinue)) {
        if ($beforeIds -contains $p.Id) { continue }
        # .Path is $null for a process we may not query (another pt_ user's) - excluded.
        $path = $null; try { $path = $p.Path } catch { }
        if (-not $path -or -not $path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $gone = $false; try { $gone = $p.HasExited } catch { }
        if ($gone) { continue }   # the launch shim exits within ms of re-spawning the real server
        $st = $null; try { $st = $p.StartTime } catch { }
        if ($st -and $st -lt $since.AddSeconds(-5)) { continue }
        $p
    }
}

# NOTE: the old DLL-injection job (LoadLibraryW via CreateRemoteThread) lived here.
# The pak needs no injection - it is a content pak the engine mounts from the Paks
# dir at startup - so that block was removed with the DLL lane. See git history of
# this file (PTEggos) for the injector if a DLL lane is ever revived for Evrima.
#
# * Revived 2026-09-18 for the COMM-BAN DLL ONLY (A38, R5) - gated on $cbReady above
# (PRIMAL_COMMBAN=1 + sha-verified DLL + a key), [!] never on ENABLE_PRIMAL_MOD.
# Timing is the bench's: the DLL's G1 root scan wants the world up, so the job waits
# for a world-up line written AFTER this launch (the log is recreated per boot), then
# 10 s, then injects. [!] #2551 (2026-09-19): a LIVE Heaven server's TheIsle.log never
# carries "Bringing World" (the bench's did) - its boot writes "LogLoad: Took N seconds
# to LoadMap(...)" - so the wait accepts EITHER; on the old pattern it aborted at 180 s
# and PRIMAL_COMMBAN=1 was a silent no-op. LoadLibraryW's return is the remote thread's exit
# code (0 = load FAILED); the module list is the independent confirmation. Both go
# to _primal/primal-commban-inject.log; the DLL's own verdict is in
# TheIsle\Binaries\Win64\commban.log and, off-box, in its first heartbeat.
$cbJob = $null
if ($cbReady) {
    $cbInjLog = Join-Path $tmpl 'primal-commban-inject.log'
    $cbTries = 4; try { $cbTries = [Math]::Max(1, [int](EnvOr $env:PRIMAL_INJECT_ATTEMPTS '4')) } catch { }
    $cbBaseR = (EnvOr $env:PRIMAL_DATA_BASE 'https://data.primalhosted.com').TrimEnd('/')
    # #2700: identity (Find-OwnServer), retry, a VERIFIED-or-FAILED verdict, and a report to
    # the plane (POST /v1/boot-report, this server's own phsk_ key); the supervisor below
    # prints the verdict loudly. The DLL's own off-box witness stays `commban_silent`.
    $cbJob = Start-Job -Name primal-commban-inject -ArgumentList $cbDll, $before, $cbInjLog, $isleLog, $launchedAt, $volRoot, ${function:Find-OwnServer}.ToString(), $cbTries, "$cbBaseR/v1/boot-report", $phsk, $ldrLog -ScriptBlock {
        param($dll, $beforeIds, $log, $isleLog, $launchedAt, $vol, $findSrc, $tries, $reportUrl, $key, $loaderLog)
        function W($m) { "$(Get-Date -Format 'HH:mm:ss') $m" | Out-File -FilePath $log -Append -Encoding ascii }
        Set-Item -Path function:Find-OwnServer -Value ([scriptblock]::Create($findSrc))
        Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class PInj {
  [DllImport("kernel32", SetLastError=true)] public static extern IntPtr OpenProcess(uint a, bool inh, uint pid);
  [DllImport("kernel32", SetLastError=true)] public static extern IntPtr VirtualAllocEx(IntPtr h, IntPtr addr, uint sz, uint typ, uint prot);
  [DllImport("kernel32", SetLastError=true)] public static extern bool WriteProcessMemory(IntPtr h, IntPtr addr, byte[] buf, uint sz, out UIntPtr wrote);
  [DllImport("kernel32", CharSet=CharSet.Ansi, SetLastError=true)] public static extern IntPtr GetModuleHandleA(string n);
  [DllImport("kernel32", CharSet=CharSet.Ansi, SetLastError=true)] public static extern IntPtr GetProcAddress(IntPtr h, string n);
  [DllImport("kernel32", SetLastError=true)] public static extern IntPtr CreateRemoteThread(IntPtr h, IntPtr sa, uint sz, IntPtr start, IntPtr arg, uint fl, IntPtr tid);
  [DllImport("kernel32", SetLastError=true)] public static extern uint WaitForSingleObject(IntPtr h, uint ms);
  [DllImport("kernel32", SetLastError=true)] public static extern bool GetExitCodeThread(IntPtr h, out uint code);
  [DllImport("kernel32", SetLastError=true)] public static extern bool CloseHandle(IntPtr h);
}
'@
        "===== primal-commban-inject $(Get-Date -Format o) =====" | Out-File -FilePath $log -Encoding ascii
        $name = [IO.Path]::GetFileName($dll)
        $modLike = [IO.Path]::GetFileNameWithoutExtension($dll) + '*' + [IO.Path]::GetExtension($dll)
        # Seconds the in-process loader gets after the world line (its own settle is 10) / between watchdog passes.
        $graceS = 30; try { if ($env:PRIMAL_INJECT_GRACE_S) { $graceS = [Math]::Max(0, [int]$env:PRIMAL_INJECT_GRACE_S) } } catch { }
        $watchS = 60; try { if ($env:PRIMAL_INJECT_WATCH_S) { $watchS = [Math]::Max(1, [int]$env:PRIMAL_INJECT_WATCH_S) } } catch { }
        W "identity: exe under $vol\, not running before launch, started >= $($launchedAt.ToString('HH:mm:ss')) - user $env:USERNAME; burst $tries, then every $watchS s while the server runs (A230)"
        function Has-Mod([int]$procId) {
            # $true = in the module list, $false = enumerated and absent, $null = could not enumerate
            try { return [bool](Get-Process -Id $procId -Module -ErrorAction Stop | Where-Object { $_.ModuleName -like $modLike }) } catch { return $null }
        }
        # Whose process may we inject? The wrapper's own user, OR the node's per-server user. Feathers runs
        # each game as pt_<first 8 chars of the volume uuid> while this wrapper can run as the machine
        # account (NS...$): 09-25 16:37Z the old one-user check refused the RIGHT pid on 9900080
        # ('pt_d0e7cefe' vs 'NS1006204$') and three Legacy servers ran without the mod (xstore hotfix).
        # An unread owner ($null) is not a refusal - Find-OwnServer's volume + start-time identity already holds.
        function Get-VolumeUser([string]$v) { return 'pt_' + ((Split-Path $v -Leaf).Split('-')[0]) }
        function Test-OurOwner([string]$o, [string]$v, [string]$me) {
            if (-not $o) { return $true }
            if ($o -ieq (Get-VolumeUser $v)) { return $true }
            if (-not $me) { return $true }
            return ($o -ieq $me)
        }
        function Owner-Of([int]$procId) {
            try {
                $w = Get-CimInstance Win32_Process -Filter "ProcessId=$procId" -ErrorAction Stop
                $o = Invoke-CimMethod -InputObject $w -MethodName GetOwner -ErrorAction Stop
                if ($o.ReturnValue -eq 0) { return "$($o.User)" }
            } catch { }
            return $null
        }
        # One attempt. Returns @{ ok; reason; pid; path }. Every exit names itself.
        function Try-Inject {
            $c = @(Find-OwnServer $vol $beforeIds $launchedAt)
            if ($c.Count -eq 0) { return @{ ok = $false; reason = "no process of THIS server (exe under $vol) is running"; pid = $null; path = $null } }
            if ($c.Count -gt 1) { return @{ ok = $false; reason = "AMBIGUOUS - $($c.Count) new processes under this volume (pids $(($c | ForEach-Object { $_.Id }) -join ', ')); refusing to guess"; pid = $null; path = $null } }
            $p = $c[0]; $ppath = $p.Path
            $owner = Owner-Of $p.Id
            if (-not (Test-OurOwner $owner $vol $env:USERNAME)) { return @{ ok = $false; reason = "pid $($p.Id) is owned by '$owner', not '$env:USERNAME' or '$(Get-VolumeUser $vol)' - refusing"; pid = $p.Id; path = $ppath } }
            if ((Has-Mod $p.Id) -eq $true) { return @{ ok = $true; reason = "already loaded"; pid = $p.Id; path = $ppath } }
            W "injecting into pid $($p.Id) (owner=$(if ($owner) { $owner } else { 'unread' }), exe=$ppath): $dll"
            $bytes = [System.Text.Encoding]::Unicode.GetBytes($dll + [char]0)
            $h = [PInj]::OpenProcess(0x1F0FFF, $false, [uint32]$p.Id)
            if ($h -eq [IntPtr]::Zero) { return @{ ok = $false; reason = "OpenProcess failed on pid $($p.Id) (Win32 error $([Runtime.InteropServices.Marshal]::GetLastWin32Error()))"; pid = $p.Id; path = $ppath } }
            try {
                $addr = [PInj]::VirtualAllocEx($h, [IntPtr]::Zero, [uint32]$bytes.Length, 0x3000, 0x04)
                if ($addr -eq [IntPtr]::Zero) { return @{ ok = $false; reason = "VirtualAllocEx failed on pid $($p.Id)"; pid = $p.Id; path = $ppath } }
                $wrote = [UIntPtr]::Zero
                [void][PInj]::WriteProcessMemory($h, $addr, $bytes, [uint32]$bytes.Length, [ref]$wrote)
                $ll = [PInj]::GetProcAddress([PInj]::GetModuleHandleA('kernel32.dll'), 'LoadLibraryW')
                $t = [PInj]::CreateRemoteThread($h, [IntPtr]::Zero, 0, $ll, $addr, 0, [IntPtr]::Zero)
                if ($t -eq [IntPtr]::Zero) { return @{ ok = $false; reason = "CreateRemoteThread failed on pid $($p.Id)"; pid = $p.Id; path = $ppath } }
                [void][PInj]::WaitForSingleObject($t, 15000)
                # LoadLibraryW's return is the remote thread's exit code (0 = load FAILED).
                $ec = 0; [void][PInj]::GetExitCodeThread($t, [ref]$ec)
                [void][PInj]::CloseHandle($t)
                W "inject call complete (LoadLibraryW exit=0x$("{0:x}" -f $ec); 0 = load FAILED)"
            } finally { [void][PInj]::CloseHandle($h) }
            Start-Sleep -Seconds 2
            # The module list is the verdict - not the exit code, not the absence of an error.
            $has = Has-Mod $p.Id
            if ($has -eq $true)  { return @{ ok = $true;  reason = "loaded"; pid = $p.Id; path = $ppath } }
            if ($has -eq $false) { return @{ ok = $false; reason = "$name NOT in pid $($p.Id)'s module list after inject (LoadLibraryW exit=0x$("{0:x}" -f $ec))"; pid = $p.Id; path = $ppath } }
            return @{ ok = $false; reason = "module list of pid $($p.Id) could not be read - UNVERIFIED"; pid = $p.Id; path = $ppath }
        }
        function Report($r, [int]$n) {
            if (-not $key) { W 'NOT REPORTED off-box: no PHSK_KEY on this server'; return 'unreported (no key)' }
            try {
                $body = @{ stage = 'inject'; game = 'evrima'; ok = [bool]$r.ok; attempts = $n; reason = "$($r.reason)"; pid = $r.pid; exePath = "$($r.path)"; dll = $name; volume = $vol } | ConvertTo-Json -Compress
                $resp = Invoke-RestMethod -Method Post -Uri $reportUrl -Headers @{ Authorization = "Bearer $key" } -ContentType 'application/json' -Body $body -TimeoutSec 15
                W "reported to the plane: $($resp | ConvertTo-Json -Compress)"
                return "reported (paged=$($resp.paged))"
            } catch {
                W "REPORT TO THE PLANE FAILED: $($_.Exception.Message) - commban_silent is the off-box backstop"
                return "report FAILED: $($_.Exception.Message)"
            }
        }
        # ---- A230: VERIFY, then KEEP it verified, for as long as THIS server's process lives ----
        # 1. wait for our process (<= 60 s) and THIS boot's world (<= 600 s, the loader's own budget);
        # 2. give the in-process primal-loader its settle (+10 s) and a grace (+20 s) to load the DLL itself;
        # 3. then every pass: Try-Inject (re-find -> identity/owner gate -> "already loaded" = healthy).
        #    Healthy -> VERIFIED (once per pid; says whether primal-loader or the injector put it there).
        #    Absent  -> inject; the first attempts back off 5/10/20 s, then one attempt every 60 s,
        #    FOREVER while the process lives (the old job gave up after 4 and the server ran mod-less for
        #    hours, #2724). The plane hears the first FAILED and the eventual VERIFIED (which resolves it).
        #    A module that DISAPPEARS from a verified pid is logged as WATCHDOG and re-injected.
        # AMBIGUOUS / wrong owner stay refusals on every pass - never a guess (#2700).
        for ($i = 0; $i -lt 120 -and @(Find-OwnServer $vol $beforeIds $launchedAt).Count -eq 0; $i++) { Start-Sleep -Milliseconds 500 }
        if (@(Find-OwnServer $vol $beforeIds $launchedAt).Count -eq 0) {
            $r = @{ ok = $false; reason = "no process of THIS server (exe under $vol) appeared within 60 s"; pid = $null; path = $null }
            W "FAILED: $($r.reason)"; $rep = Report $r 0
            return "FAILED: $($r.reason) ($rep)"
        }
        $up = $false
        for ($i = 0; $i -lt 600 -and -not $up; $i++) {
            if (@(Find-OwnServer $vol $beforeIds $launchedAt).Count -eq 0) { W 'server process ended before its world came up - nothing to verify (the next boot starts over)'; return 'ENDED before the world came up' }
            $up = (Test-Path $isleLog) -and ((Get-Item $isleLog).LastWriteTime -gt $launchedAt) -and (Select-String -Path $isleLog -Pattern 'LogWorld: Bringing World|LogLoad: Took .* to LoadMap' -Quiet)
            if (-not $up) { Start-Sleep -Seconds 1 }
        }
        W $(if ($up) { "world is up; waiting $graceS s for primal-loader (in-process) before the first check" } else { "world line not seen in 600 s - checking anyway" })
        Start-Sleep -Seconds $graceS
        $verifiedPid = $null; $failReported = $false; $n = 0
        # A verdict the plane did not acknowledge is re-sent on every pass until it is (rule 12 - never
        # ack-once: 09-25 19:46Z Noobz L1's VERIFIED POST timed out once and its page stayed raised).
        # Only the LATEST verdict is kept: a newer one replaces an older unsent one.
        $unsent = $null
        while ($true) {
            if ($unsent) {
                $rep = Report $unsent.r $unsent.n
                if ($rep -notlike 'report FAILED*') { W "the earlier $(if ($unsent.r.ok) { 'VERIFIED' } else { 'FAILED' }) verdict reached the plane on a retry ($rep)"; $unsent = $null }
            }
            $r = Try-Inject
            if ($r.ok) {
                # A pass that had to INJECT into the pid we had already verified = the DLL went missing
                # and this pass healed it (the watchdog case). Said and reported, never silent.
                if ($r.reason -ne 'already loaded' -and $verifiedPid -and $r.pid -eq $verifiedPid) {
                    W "WATCHDOG: $name was GONE from verified pid $($r.pid) - re-injected"
                    $verifiedPid = $null
                }
                if ($r.pid -ne $verifiedPid) {
                    $via = if ($r.reason -ne 'already loaded') { "the injector (attempt $([Math]::Max(1, $n)))" }
                           elseif ((Test-Path $loaderLog) -and (Select-String -Path $loaderLog -Pattern "pid $($r.pid) LOADED" -SimpleMatch -Quiet)) { 'primal-loader (in-process, no injection)' }
                           else { 'already present (hot-swap or a previous pass)' }
                    W "VERIFIED: $name is loaded in pid $($r.pid) ($($r.path)) - via $via"
                    $rep = Report $r ([Math]::Max(1, $n))
                    $unsent = if ($rep -like 'report FAILED*') { @{ r = $r; n = [Math]::Max(1, $n) } } else { $null }
                    "VERIFIED pid $($r.pid) via $via ($rep)"
                    $verifiedPid = $r.pid; $failReported = $false; $n = 0
                }
                Start-Sleep -Seconds $watchS
                continue
            }
            if (-not $r.pid -and $r.reason -like 'no process of THIS server*') {
                W "server process ended - the watchdog stops (a new boot starts a new one)"
                return 'ENDED (server process exited)'
            }
            if ($verifiedPid -and $r.pid -eq $verifiedPid) { W "WATCHDOG: $name was GONE from verified pid $($r.pid) - re-inject FAILED, retrying" }
            $verifiedPid = $null
            $n++
            W "attempt $n FAILED: $($r.reason)"
            if (-not $failReported -and $n -ge $tries) {
                W "FAILED: the mod is NOT loaded after $n attempt(s) - last: $($r.reason) - STILL RETRYING every $watchS s while this server runs"
                $rep = Report $r $n
                $unsent = if ($rep -like 'report FAILED*') { @{ r = $r; n = $n } } else { $null }
                "FAILED after $n attempt(s), still retrying: $($r.reason) ($rep)"
                $failReported = $true
            }
            if ($n -lt $tries) { Start-Sleep -Seconds ([Math]::Min(30, 5 * [Math]::Pow(2, $n - 1))) } else { Start-Sleep -Seconds $watchS }
        }
    }
    Write-Host "(commban) verify+heal armed (identity = exe under $volRoot; primal-loader first, then inject: burst $cbTries + every 60 s while the server runs; result -> _primal/primal-commban-inject.log; loader -> _primal/primal-loader.log; DLL log -> TheIsle\Binaries\Win64\commban.log)"
}

# One line per boot, kept across boots (the last 200): which way the comm-ban DLL went, and why.
$cbHist = Join-Path $tmpl 'primal-commban-history.log'
function Add-CommbanHistory([string]$m) {
    try {
        $keep = @(); if (Test-Path $cbHist) { $keep = @(Get-Content $cbHist -Tail 199) }
        Set-Content -Path $cbHist -Value ($keep + "$(Get-Date -Format o) $m") -Encoding ascii
    } catch { }
}
# An ARMED boot without the DLL says so off-box, by name. The post runs in a job, so a slow
# plane never holds the launch, and it repeats until the plane answers (rule 12): 2xx, or a
# 4xx that no retry can change. [!] No key = nothing to post with; the console and the history say so.
$cbSkipJob = $null
if (-not $cbOn) {
    Add-CommbanHistory 'off (PRIMAL_COMMBAN != 1)'
} elseif ($cbReady) {
    Add-CommbanHistory "armed v$($cm.version): verify+heal started"
} else {
    Add-CommbanHistory "NOT INJECTED ($($cbSkip.code)): $($cbSkip.reason)"
    Write-Host '(commban) ****************************************************************'
    Write-Host "(commban) *** COMM-BAN DLL NOT INJECTED THIS BOOT ($($cbSkip.code)): $($cbSkip.reason)"
    Write-Host '(commban) *** Comm-banned players can chat on this server until its next boot.'
    Write-Host '(commban) ****************************************************************'
    if ($phsk) {
        $cbBaseS = (EnvOr $env:PRIMAL_DATA_BASE 'https://data.primalhosted.com').TrimEnd('/')
        $cbSkipRetryS = 60; try { if ($env:PRIMAL_INJECT_WATCH_S) { $cbSkipRetryS = [Math]::Max(1, [int]$env:PRIMAL_INJECT_WATCH_S) } } catch { }
        $cbSkipJob = Start-Job -Name primal-commban-skip -ArgumentList "$cbBaseS/v1/boot-report", $phsk, $cbSkip.code, $cbSkip.reason, $volRoot, $cbSkipRetryS -ScriptBlock {
            param($reportUrl, $key, $code, $reason, $vol, $retryS)
            $body = @{ stage = 'inject'; game = 'evrima'; ok = $false; attempts = 0; skipped = "$code"; reason = "not injected ($code): $reason"; pid = $null; exePath = ''; dll = 'commban.dll'; volume = $vol } | ConvertTo-Json -Compress
            for ($n = 1; ; $n++) {
                try {
                    $resp = Invoke-RestMethod -Method Post -Uri $reportUrl -Headers @{ Authorization = "Bearer $key" } -ContentType 'application/json' -Body $body -TimeoutSec 15
                    return "reported to the plane on try $n (alert=$($resp.alert), paged=$($resp.paged))"
                } catch {
                    $err = $_
                    $status = 0; try { $status = [int]$err.Exception.Response.StatusCode } catch { }
                    if ($status -ge 400 -and $status -lt 500 -and $status -ne 408 -and $status -ne 429) { return "REPORT REFUSED by the plane (HTTP $status) on try $n - not retried" }
                    if ($n -eq 1) { "REPORT FAILED: $($err.Exception.Message) - retrying every $retryS s while the server runs" }
                    Start-Sleep -Seconds $retryS
                }
            }
        }
    } else {
        Add-CommbanHistory 'not reported off-box: no PHSK_KEY on this server'
        Write-Host '(commban) *** NOT REPORTED off-box: no PHSK_KEY on this server'
    }
}

Dbg "launching (server will detach; we supervise the real process)"
# Launch form matches Hex's proven dedicated command (map URL carries the port; no
# -QueryPort / -stdout). -MULTIHOME + -MULTIHOMEHTTP (dash flags) via @mhArgs +
# EOS_OVERRIDE_HOST_IP (env, set above) = the working per-IP combo (all THREE legs, #1281).
& $exe @mhArgs @fdArgs @ptArgs "/Game/TheIsle/Maps/Game/Gateway/Gateway?Port=$env:SERVER_PORT" -log `
    '-ini:Engine:[EpicOnlineServices]:DedicatedServerClientId=xyza7891gk5PRo3J7G9puCJGFJjmEguW' `
    '-ini:Engine:[EpicOnlineServices]:DedicatedServerClientSecret=pKWl6t5i9NJK8gTpVlAxzENZ65P8hYzodV8Dqe5Rlc8'

# The UE server re-spawns itself detached and the launched process exits in ~3ms,
# so we can't just block on `& $exe`. Find the REAL (new) server process, then:
#  - tail its log file into OUR stdout, so feathers captures the console + sees
#    the startup "done" string, and
#  - block until it exits, so feathers keeps tracking THIS wrapper as the live
#    server (no false crash; clean restart when the game actually dies).
# #2700: the SAME identity as the injector - "the first new process" could supervise
# ANOTHER server's life (and HasExited on another pt_ user's process cannot be read).
$own = @()
for ($i = 0; $i -lt 30 -and $own.Count -ne 1; $i++) {
    Start-Sleep -Milliseconds 500
    $own = @(Find-OwnServer $volRoot $before $launchedAt)
}
if ($own.Count -eq 0) {
    $refuse = "no server process under $volRoot appeared after launch ($exe)"
    Dbg "ERROR: $refuse"
    Send-StartRefusal 'no_server_process' $refuse
    exit 1
}
# A launch is a process that appeared, so only now does it clear a refused start.
if (Test-Path $refusedMark) {
    Start-BootReport 'start' @{ stage = 'start'; game = 'evrima'; platform = 'windows'; ok = $true } $refusedMark
}
# Both are OURS (same volume), so supervising the newest is safe - the injector, which
# must not guess, refuses instead. Said loudly: a second live copy of this server is a fault.
$proc = $own | Sort-Object { try { $_.StartTime } catch { [datetime]::MinValue } } | Select-Object -Last 1
if ($own.Count -gt 1) {
    Write-Host "(start) *** $($own.Count) new server processes under THIS volume (pids $(($own | ForEach-Object { $_.Id }) -join ', ')) - supervising the newest ($($proc.Id)); a second copy of this server is running - restart it ***"
    Dbg "WARNING: $($own.Count) processes under $volRoot - supervising newest $($proc.Id)"
}
Dbg "supervising server pid $($proc.Id) ($($proc.Path))"
# The verify+heal job's verdicts, LOUD, on the console the moment each one happens (#2700, A230).
# The job lives as long as the server, so its lines are drained incrementally, never waited for.
function Show-InjectVerdict {
    if (-not $script:cbJob) { return }
    foreach ($line in @(Receive-Job $script:cbJob -ErrorAction SilentlyContinue)) {
        $v = ('' + $line).Trim()
        if (-not $v) { continue }
        Add-CommbanHistory $v
        if ($v -like 'VERIFIED*') { Write-Host "(commban) inject $v" }
        elseif ($v -like 'ENDED*') { Write-Host "(commban) verify+heal $v" }
        else {
            Write-Host '(commban) ****************************************************************'
            Write-Host "(commban) *** COMM-BAN DLL NOT LOADED: $v"
            Write-Host '(commban) *** Comm-banned players can chat on this server. The wrapper keeps'
            Write-Host '(commban) *** retrying every 60 s; read _primal/primal-commban-inject.log.'
            Write-Host '(commban) ****************************************************************'
        }
    }
    if ($script:cbJob.State -ne 'Running' -and $script:cbJob.State -ne 'NotStarted') {
        if ($script:cbJob.State -ne 'Completed') { Write-Host "(commban) *** verify+heal job ended $($script:cbJob.State) - read _primal/primal-commban-inject.log" }
        Remove-Job $script:cbJob -Force -ErrorAction SilentlyContinue
        $script:cbJob = $null
    }
}
function Show-SkipReport {
    if (-not $script:cbSkipJob) { return }
    foreach ($line in @(Receive-Job $script:cbSkipJob -ErrorAction SilentlyContinue)) {
        $v = ('' + $line).Trim()
        if (-not $v) { continue }
        Add-CommbanHistory "skip report: $v"
        Write-Host "(commban) not-injected report: $v"
    }
    if ($script:cbSkipJob.State -ne 'Running' -and $script:cbSkipJob.State -ne 'NotStarted') {
        if ($script:cbSkipJob.State -ne 'Completed') {
            Add-CommbanHistory "skip report: the job ended $($script:cbSkipJob.State) - NOT reported"
            Write-Host "(commban) *** the not-injected report job ended $($script:cbSkipJob.State) - the plane was NOT told"
        }
        Remove-Job $script:cbSkipJob -Force -ErrorAction SilentlyContinue
        $script:cbSkipJob = $null
    }
}

function Show-BootReports {
    $left = @()
    foreach ($r in @($script:bootReports)) {
        foreach ($line in @(Receive-Job $r.job -ErrorAction SilentlyContinue)) {
            $v = ('' + $line).Trim()
            if ($v) { Write-Host "($($r.label)) boot report: $v" }
        }
        if ($r.job.State -eq 'Running' -or $r.job.State -eq 'NotStarted') { $left += $r; continue }
        if ($r.job.State -ne 'Completed') { Write-Host "($($r.label)) *** the boot report job ended $($r.job.State) - the plane was NOT told" }
        Remove-Job $r.job -Force -ErrorAction SilentlyContinue
    }
    $script:bootReports = $left
}

# ---------------------------------------------------------------------------
# PANEL STOP (#5100). feathers turns a signal stop (^C) into TerminateJobObject, a hard kill that can cut a
# player save in half ("SQL save record and backup record are invalid" on the next boot). Egg 40's stop is
# the COMMAND primal-stop: feathers writes it to this process's stdin, and the wrapper saves over RCON
# (op 0x50), asks the game to exit (op 0x70 `exit`), and waits. Every outcome prints one (stop) line; a
# path that falls back to the kill says so.
# ---------------------------------------------------------------------------
$stopVerb = 'primal-stop'
$stopSaveWaitSec = 30
$stopExitWaitSec = 90
function Read-RconReply($stream, [int]$waitMs) {
    $buf = New-Object byte[] 65535
    $sb = New-Object Text.StringBuilder
    $deadline = (Get-Date).AddMilliseconds($waitMs)
    while ((Get-Date) -lt $deadline) {
        if ($stream.DataAvailable) {
            $n = $stream.Read($buf, 0, $buf.Length)
            if ($n -le 0) { break }
            [void]$sb.Append([Text.Encoding]::UTF8.GetString($buf, 0, $n))
            Start-Sleep -Milliseconds 200
            if (-not $stream.DataAvailable) { break }
        } else { Start-Sleep -Milliseconds 100 }
    }
    return ($sb.ToString() -replace "`0", ' ').Trim()
}
function Open-Rcon([string]$rhost, [int]$port, [string]$password) {
    $c = New-Object Net.Sockets.TcpClient
    $ar = $c.BeginConnect($rhost, $port, $null, $null)
    if (-not $ar.AsyncWaitHandle.WaitOne(3000)) { $c.Close(); throw "connect timed out" }
    $c.EndConnect($ar)
    $st = $c.GetStream()
    $pkt = [byte[]](@(1) + [Text.Encoding]::UTF8.GetBytes($password) + @(0))
    $st.Write($pkt, 0, $pkt.Length)
    if ((Read-RconReply $st 5000) -notmatch 'Accepted') { $c.Close(); throw "login refused" }
    return $c
}
function Send-Rcon($client, [int]$op, [string]$payload, [int]$waitMs) {
    $st = $client.GetStream()
    $pkt = [byte[]](@(2, $op) + [Text.Encoding]::UTF8.GetBytes($payload) + @(0))
    $st.Write($pkt, 0, $pkt.Length)
    return (Read-RconReply $st $waitMs)
}
function Stop-OwnGameHard($p, [string]$why) {
    try { $p.Kill() } catch { Write-Host "(stop) *** the kill failed too: $($_.Exception.Message)" }
    Dbg "panel stop: hard kill ($why)"
}
function Invoke-PanelStop($p) {
    $t0 = Get-Date
    $hosts = @('127.0.0.1')
    if ($multihome -match '^\d{1,3}(\.\d{1,3}){3}$') { $hosts = @($multihome, '127.0.0.1') }
    $client = $null; $why = @()
    foreach ($h in $hosts) {
        try { $client = Open-Rcon $h ([int]$env:SERVER_PORT_2) $cfg.RconPassword; break } catch { $why += "${h}: $($_.Exception.Message)" }
    }
    if (-not $client) {
        Write-Host "(stop) *** RCON unreachable ($($why -join '; ')): the game was NOT saved, hard kill"
        Stop-OwnGameHard $p 'rcon_unreachable'
        return
    }
    try {
        $saved = Send-Rcon $client 0x50 '' ($stopSaveWaitSec * 1000)
        if ($saved) { Write-Host "(stop) save: $saved" } else { Write-Host "(stop) *** save sent, no reply in $stopSaveWaitSec s" }
        [void](Send-Rcon $client 0x70 'exit' 1000)
    } catch {
        Write-Host "(stop) *** RCON failed mid-stop: $($_.Exception.Message)"
    } finally { $client.Close() }
    $deadline = (Get-Date).AddSeconds($stopExitWaitSec)
    while (-not $p.HasExited -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500; $p.Refresh() }
    $took = [int]((Get-Date) - $t0).TotalSeconds
    if ($p.HasExited) { Write-Host "(stop) the game exited cleanly $took s after the panel stop" }
    else {
        Write-Host "(stop) *** the game was still running $stopExitWaitSec s after exit was asked: hard kill"
        Stop-OwnGameHard $p 'exit_timeout'
    }
}
$script:stdinReader = $null
$script:stdinLine = $null
try {
    $script:stdinReader = New-Object IO.StreamReader([Console]::OpenStandardInput(), [Text.Encoding]::UTF8)
    $script:stdinLine = $script:stdinReader.ReadLineAsync()
    Write-Host "(stop) a panel stop ($stopVerb) saves and exits the game; a ^C stop is still a hard kill"
} catch { Write-Host "(stop) *** stdin is not readable ($($_.Exception.Message)): a panel stop will be a hard kill" }
function Read-PanelLine {
    if (-not $script:stdinLine -or -not $script:stdinLine.IsCompleted) { return $null }
    $line = $null
    try { $line = $script:stdinLine.Result } catch { }
    if ($null -eq $line) { $script:stdinLine = $null; return $null }
    $script:stdinLine = $script:stdinReader.ReadLineAsync()
    return $line.Trim()
}

$pos = 0
while (-not $proc.HasExited) {
    $panelLine = Read-PanelLine
    if ($panelLine -eq $stopVerb) {
        Write-Host "(stop) $(Get-Date -Format HH:mm:ss) panel stop: saving, then asking the game to exit"
        Invoke-PanelStop $proc
        break
    } elseif ($panelLine) {
        Write-Host "(console) a typed line was ignored: this console reaches the wrapper, not the game (only $stopVerb is read)"
    }
    Show-InjectVerdict
    Show-SkipReport
    Show-BootReports
    Sync-PakCarry
    if (Test-Path $isleLog) {
        try {
            $fs = [IO.File]::Open($isleLog, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
            if ($fs.Length -lt $pos) { $pos = 0 }   # log rotated on relaunch
            if ($fs.Length -gt $pos) {
                $fs.Position = $pos
                $sr = New-Object IO.StreamReader($fs)
                $txt = $sr.ReadToEnd(); if ($txt) { [Console]::Out.Write($txt) }
                $pos = $fs.Position; $sr.Dispose()
            }
            $fs.Dispose()
        } catch { }
    }
    Start-Sleep -Milliseconds 750
    $proc.Refresh()
}
Show-InjectVerdict
Show-SkipReport
Show-BootReports
foreach ($r in @($script:bootReports)) { Stop-Job $r.job -ErrorAction SilentlyContinue; Remove-Job $r.job -Force -ErrorAction SilentlyContinue }
if ($script:cbJob) { Stop-Job $script:cbJob -ErrorAction SilentlyContinue; Remove-Job $script:cbJob -Force -ErrorAction SilentlyContinue }
if ($script:cbSkipJob) { Stop-Job $script:cbSkipJob -ErrorAction SilentlyContinue; Remove-Job $script:cbSkipJob -Force -ErrorAction SilentlyContinue }
Dbg "server pid $($proc.Id) exited"
Write-Host "(exit) $(Get-Date -Format HH:mm:ss) server process ended; Ptero will restart per policy."
