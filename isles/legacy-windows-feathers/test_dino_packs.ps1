# Behaviour test for the dino packs of start-legacy.ps1: the REAL lines lifted from the shipping wrapper, from the mod
# catalog to the end of the packs (the owner-mod queue is in between), against a made-up server folder and a made-up store.
#   powershell -ExecutionPolicy Bypass -File isles/legacy-windows-feathers/test_dino_packs.ps1 [-Wrapper <file>]
param([string]$Wrapper = (Join-Path $PSScriptRoot 'start-legacy.ps1'))
$ErrorActionPreference = 'Stop'
$text = Get-Content $Wrapper -Raw -Encoding utf8
$from = $text.IndexOf('$MOD_CATALOG = @{'); $to = $text.IndexOf("if (`$env:PRIMAL_RENDER_ONLY -eq '1')")
if ($from -lt 0 -or $to -lt $from) { throw 'anchors not found in the wrapper' }
$block = [scriptblock]::Create($text.Substring($from, $to - $from))
$dllFrom = $text.IndexOf('$primalDll = Join-Path $primalDir'); $dllTo = $text.IndexOf('# Per-server mod config:')
if ($dllFrom -lt 0 -or $dllTo -lt $dllFrom) { throw 'the mod download was not found in the wrapper' }
$dll = [scriptblock]::Create($text.Substring($dllFrom, $dllTo - $dllFrom) + '}')
$script:pass = 0; $script:fail = 0
function Ok([string]$label, [bool]$cond, [string]$detail = '') { if ($cond) { $script:pass++ } else { $script:fail++; Write-Host "  FAIL $label $detail" } }
function EnvOr($v, $d) { if ($v) { $v } else { $d } }
$script:web = @{}; $script:asked = @()
function Invoke-RestMethod { param($Uri, $TimeoutSec) $script:asked += $Uri; if (-not $script:web.ContainsKey($Uri)) { throw "no answer from $Uri" }; $script:web[$Uri] }
function Invoke-WebRequest { param($Uri, $OutFile, [switch]$UseBasicParsing, $TimeoutSec) $script:asked += $Uri; if (-not $script:web.ContainsKey($Uri)) { throw "no answer from $Uri" }; [IO.File]::WriteAllText($OutFile, $script:web[$Uri]) }
function Sha([string]$s) { $h = [Security.Cryptography.SHA256]::Create(); ($h.ComputeHash([Text.Encoding]::UTF8.GetBytes($s)) | ForEach-Object { $_.ToString('x2') }) -join '' }
$KEY = 'LegacyPlusQuetz'; $GROUND = 'LegacyPlusSpawnGround'; $ACTOR = 'ServerActors=/Game/LegacyPlus/Playables/BP_LP_SelectRows.BP_LP_SelectRows_C'
$STORE = 'https://pub-fb6fdcc2ce914775ba41c9813f80dc10.r2.dev/'; $MAN = $STORE + 'legacyplus/latest.json'
$root = Join-Path ([IO.Path]::GetTempPath()) ('dptest_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$paksDir = Join-Path $root 'Paks'; $primalDir = Join-Path $root '_primal'; $modsSrc = Join-Path $root '_mods'; $savedDir = Join-Path $root 'Saved'
$dbs = Join-Path $savedDir 'Databases'; $ini = Join-Path $savedDir 'Config\WindowsServer\Engine.ini'; $live = Join-Path $paksDir '~mods'; $stage = Join-Path $modsSrc $KEY; $motd = Join-Path $savedDir 'MOTD.txt'
New-Item -ItemType Directory -Force -Path $paksDir, $primalDir, $modsSrc, (Join-Path $dbs 'Survival\Players'), (Split-Path $ini) | Out-Null
Set-Content (Join-Path $dbs 'Survival\Players\1.json') 'a saved Rex' -NoNewline
Set-Content (Join-Path $paksDir 'TheIsle-WindowsServer.pak') 'game BP_Quetz.uasset EQS_FindSpawnLocation.uasset' -NoNewline; Set-Content (Join-Path $paksDir 'TheIsle-WindowsServer.sig') 'game sig' -NoNewline
$names = 'LegacyPlus_Playables_P', 'LegacyPlus_Quetz_P', 'LegacyPlus_Quetz_Art_P', 'LegacyPlus_RockCollision_P'
function Publish([string]$v, [string[]]$q = $names) {
    $row = { param($n) $u = "$STORE$n-$v.pak"; $t = "$n $v" + $(if ($n -eq 'LegacyPlus_Quetz_P') { ' BP_Quetz.uasset' } elseif ($n -match 'Ground') { ' EQS_FindSpawnLocation.uasset' }); $script:web[$u] = $t; [pscustomobject]@{ name = $n; url = $u; sha256 = (Sha $t).ToUpper() } }
    $script:web[$MAN] = [pscustomobject]@{ version = $v; packs = [pscustomobject]@{ $KEY = @($q | ForEach-Object { & $row $_ }); $GROUND = @(& $row 'LegacyPlus_SpawnGround_P') } }
}
function Boot([string[]]$mods, [string]$hello = '', $notice = $null) {
    $cfg = @{ GroupingMod = 'none'; EnabledMods = $mods; Motd = $hello }; $canon = [pscustomobject]@{ packNotice = $notice }
    Set-Content $motd $hello -NoNewline; $script:asked = @()
    $out = (. $block 6>&1 | Out-String -Width 4000)
    [pscustomobject]@{ out = $out; installed = ($installed -join ','); mod = $packMod }
}
function Live { @(Get-ChildItem $live -File -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { Get-Content $_.FullName -Raw }) }
function At([string]$v) { @(Live | Where-Object { $_ -match " $v( |$)" }).Count }
function Backups { @(Get-ChildItem $primalDir -Directory -Filter "saves-before-$KEY-*") }
function Text($p) { if (Test-Path -LiteralPath $p) { [IO.File]::ReadAllText($p) } else { '' } }
try {
    $owner = "[/Script/Engine.GameEngine]`r`nServerActors=/Script/Other.Thing`r`nMaxFPS=60`r`n"
    [IO.File]::WriteAllText($ini, $owner); Publish 'v1'
    $r = Boot @() 'Welcome'
    Ok 'off and never on: nothing in Paks, no copy, no download, Engine.ini and the join message untouched, not a word' ((Live).Count -eq 0 -and (Backups).Count -eq 0 -and (Text $ini) -eq $owner -and $r.out -notmatch 'packs' -and $asked.Count -eq 0 -and (Text $motd) -eq 'Welcome' -and -not $r.mod) $r.out
    $r = Boot @($KEY) 'Welcome' 'Get it at dino.example/quetz'
    Ok 'on: all 4 paks are fetched and in ~mods, each with the game''s own .sig' ((Live).Count -eq 8 -and (At 'v1') -eq 4 -and @(Live | Where-Object { $_ -eq 'game sig' }).Count -eq 4 -and $r.installed -match $KEY) $r.out
    Ok 'the saved animals were copied first' ((Backups).Count -eq 1 -and (Text (Join-Path (Backups)[0].FullName 'Survival\Players\1.json')) -eq 'a saved Rex')
    Ok 'our ServerActors line sits right under the owner''s' ((Text $ini) -eq "[/Script/Engine.GameEngine]`r`nServerActors=/Script/Other.Thing`r`n$ACTOR`r`nMaxFPS=60`r`n") (Text $ini)
    Ok 'it is not called an unknown mod' ($r.out -notmatch 'not in the catalog')
    Ok 'the join message keeps the owner''s words and gets ours under them' ((Text $motd) -match "Welcome\nGet it at dino\.example/quetz$") (Text $motd)
    $before = Text $ini; $r = Boot @($KEY) 'We have a QUETZ!' 'Get it at dino.example/quetz'
    Ok 'the next boot changes, fetches and copies nothing' ((Live).Count -eq 8 -and (Backups).Count -eq 1 -and (Text $ini) -eq $before -and $r.out -match 'installed, 8 files' -and ($asked -join ',') -eq $MAN) "$($r.out) $asked"
    Ok 'a join message that names the Quetz stays the owner''s' ((Text $motd) -eq 'We have a QUETZ!') (Text $motd)
    $r = Boot @($KEY); Ok 'without words from our service the join message still says it' ((Text $motd) -match '^\W*This server has a new flying dinosaur') (Text $motd)
    Set-Content (Join-Path $live 'LegacyPlus_Quetz_Art_P.pak') 'cut' -NoNewline; $r = Boot @($KEY)
    Ok 'a damaged installed file is put right' ((Live) -notcontains 'cut' -and (At 'v1') -eq 4 -and (Backups).Count -eq 2)
    Publish 'v2'; $r = Boot @($KEY)
    Ok 'a new version replaces all four' ((At 'v2') -eq 4 -and (At 'v1') -eq 0 -and (Backups).Count -eq 3) $r.out
    Publish 'v3'; $script:web["${STORE}LegacyPlus_RockCollision_P-v3.pak"] = 'something else'; $r = Boot @($KEY)
    Ok 'one file with another sum: nothing of the new version goes in, the old set stays' ((At 'v2') -eq 4 -and $r.out -match 'sha256 mismatch' -and (Backups).Count -eq 3 -and @(Get-ChildItem $stage -Filter *.new).Count -eq 0) $r.out
    Publish 'v3' @('LegacyPlus_Quetz_P', 'LegacyPlus_Quetz_Art_P'); $r = Boot @($KEY)
    Ok 'a list without all four files is refused, the old set stays' ((At 'v2') -eq 4 -and $r.out -match 'does not name exactly') $r.out
    $script:web.Remove($MAN); $r = Boot @($KEY)
    Ok 'the store does not answer: the set of last time stays on' ((At 'v2') -eq 4 -and $r.out -match 'failed' -and $r.out -match 'installed, 8 files') $r.out
    Remove-Item (Join-Path $live 'LegacyPlus_Playables_P.pak'); $r = Boot @($KEY)
    Ok 'and a missing installed file comes back from the kept set' ((At 'v2') -eq 4) $r.out
    Set-Content (Join-Path $stage 'LegacyPlus_Quetz_P.pak') 'broken' -NoNewline; $n = (Backups).Count; $r = Boot @($KEY)
    Ok 'a bad kept copy leaves the complete installed set alone and says so' ((At 'v2') -eq 4 -and $r.out -match 'missing or damaged' -and (Backups).Count -eq $n) $r.out
    Remove-Item (Join-Path $live 'LegacyPlus_Playables_P.pak'); $r = Boot @($KEY)
    Ok 'a bad kept copy and part of a set: the part is taken out' ((Live).Count -eq 0 -and $r.out -match 'not installed, 0 files' -and $r.installed -notmatch $KEY) $r.out
    Ok 'and our ServerActors line goes with it' ((Text $ini) -eq $owner) (Text $ini)
    Ok 'and nobody is told about a Quetz that is not there' ((Text $motd) -eq '') (Text $motd)
    Publish 'v4'; $r = Boot @($KEY); Ok 'the store is back: whole again' ((At 'v4') -eq 4) $r.out
    $n = (Backups).Count; $r = Boot @()
    Ok 'off: all gone, the saves copied, Engine.ini as the owner had it' ((Live).Count -eq 0 -and (Backups).Count -eq $n + 1 -and (Text $ini) -eq $owner -and $asked.Count -eq 0) $r.out
    Ok 'the kept files stay for the next time' (@(Get-ChildItem $stage -File).Count -eq 9)
    Ok 'the game''s own pak is never touched' ((Text (Join-Path $paksDir 'TheIsle-WindowsServer.pak')) -match '^game')

    # an owner's own copy: in Paks as on Noobz V3, in ~mods as the maker's text says, inside another file under another name
    $mine = Join-Path $paksDir 'LegacyPlus_Quetz_P.pak'; Set-Content $mine 'x BP_Quetz.uasset' -NoNewline; $n = (Backups).Count
    $r = Boot @($KEY)
    Ok 'the owner''s copy in Paks: no second set, theirs untouched, nothing fetched, and it says so' ((Live).Count -eq 0 -and (Text $mine) -eq 'x BP_Quetz.uasset' -and $r.out -match 'owner''s own copy is here \(LegacyPlus_Quetz_P\.pak\).*stays out' -and $asked.Count -eq 0 -and (Backups).Count -eq $n -and $r.installed -notmatch $KEY) $r.out
    Ok 'the mod that knows the Quetz comes all the same' ($r.mod -eq '0.3.73')
    Ok 'their Engine.ini and join message stay theirs' ((Text $ini) -eq $owner -and (Text $motd) -eq '')
    $r = Boot @(); Ok 'the owner''s copy with our switch off: untouched' (Test-Path $mine)
    Remove-Item $mine; New-Item -ItemType Directory -Force $live | Out-Null; $mine = Join-Path $live 'LegacyPlus_Quetz_P.pak'; Set-Content $mine 'x BP_Quetz.uasset' -NoNewline
    $r = Boot @(); Ok 'their copy in ~mods, switch off: not taken out' ((Text $mine) -eq 'x BP_Quetz.uasset') $r.out
    $r = Boot @($KEY); Ok 'their copy in ~mods, switch on: left as it is' ((Live).Count -eq 1 -and $r.out -match 'owner''s own copy') $r.out
    Remove-Item $mine; $r = Boot @($KEY); Ok 'theirs is gone: ours goes in' ((At 'v4') -eq 4) $r.out
    $mine = Join-Path $paksDir 'TheIsle-Zzz_NightThing.pak'; [IO.File]::WriteAllText($mine, ('a' * 5MB) + 'BP_Quetz.uasset' + ('b' * 2000))
    $r = Boot @($KEY); Ok 'a copy the owner brings in later under another name: ours goes out' ((Live).Count -eq 0 -and (Test-Path $mine) -and $r.out -match 'NightThing' -and -not (Test-Path (Join-Path $primalDir "pack-$KEY.txt"))) $r.out
    New-Item -ItemType Directory -Force (Join-Path $root '_owner_mods') | Out-Null; Set-Content (Join-Path $root '_owner_mods\queue.txt') 'remove TheIsle-Zzz_NightThing'; Set-Content ($mine -replace 'pak$', 'sig') 's'
    $r = Boot @($KEY); Ok 'their queued removal at the same start counts: ours goes in' ((At 'v4') -eq 4 -and -not (Test-Path $mine)) $r.out

    # the ground file is a switch of its own
    $r = Boot @($GROUND)
    Ok 'only the ground switch: one pak, no ServerActors line, no word to players, no newer mod' ((Live).Count -eq 2 -and (Live)[0] -match 'SpawnGround_P v4' -and (Text $ini) -eq $owner -and (Text $motd) -eq '' -and -not $r.mod -and $r.installed -match $GROUND -and $r.installed -notmatch $KEY) $r.out
    Ok 'the ground file brings no animal: the saves are not copied for it' (@(Get-ChildItem $primalDir -Directory -Filter "saves-before-$GROUND-*").Count -eq 0)
    $r = Boot @($GROUND, $KEY); Ok 'both switches: ten files' ((Live).Count -eq 10) $r.out
    Set-Content (Join-Path $paksDir 'MyGround.pak') 'x EQS_FindSpawnLocation.uasset' -NoNewline
    $r = Boot @($GROUND, $KEY); Ok 'the owner''s own ground file keeps only that part out' ((Live).Count -eq 8 -and $r.out -match "$GROUND`: the owner's own copy") $r.out
    Remove-Item (Join-Path $paksDir 'MyGround.pak'); $r = Boot @()

    [IO.File]::WriteAllText($ini, "[Core.System]`r`n"); $r = Boot @($KEY)
    Ok 'no ServerActors line: Engine.ini is left alone' ((Text $ini) -eq "[Core.System]`r`n" -and $r.out -match 'the pack''s own') $r.out
    $r = Boot @(); Remove-Item $ini

    # which mod the server takes
    $REGULAR = $STORE + 'primal-mod/latest.json'; $PIN = $STORE + 'primal-mod/pin-quetz.json'
    function Mod([string]$latest, [string]$packMod, [string]$own = '') {
        $env:ENABLE_PRIMAL_MOD = '1'; $env:PRIMAL_MOD_MANIFEST = $own; Remove-Item (Join-Path $primalDir 'LegacyMod.dll'), (Join-Path $primalDir 'primal-mod.version') -ErrorAction SilentlyContinue
        foreach ($x in @(@($REGULAR, $latest), @($PIN, '0.3.73'), @('own://pin', '0.3.70'))) { $script:web[$x[0]] = [pscustomobject]@{ version = $x[1]; dll_url = "dll://$($x[1])"; sha256 = (Sha $x[1]); size = 1 }; $script:web["dll://$($x[1])"] = $x[1] }
        $o = (. $dll 6>&1 | Out-String -Width 4000); "$(Text (Join-Path $primalDir 'LegacyMod.dll'))"
    }
    Ok 'no pack: the regular mod' ((Mod '0.3.67' '') -eq '0.3.67')
    Ok 'a pack and an older regular mod: the pack''s own pinned one' ((Mod '0.3.67' '0.3.73') -eq '0.3.73')
    Ok 'a pack and a newer regular mod: the regular one (0.3.100 is newer than 0.3.73)' ((Mod '0.3.100' '0.3.73') -eq '0.3.100')
    Ok 'a server with a pin of its own keeps it' ((Mod '0.3.67' '0.3.73' 'own://pin') -eq '0.3.70')

    function Copy-Item { param([Parameter(Position = 0)]$Path, $LiteralPath, $Destination, [switch]$Recurse, [switch]$Force) if ($Recurse) { throw 'disk full' }; Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination -Force }
    $r = Boot @($KEY)
    Ok 'the saves cannot be copied: no file goes in, and it says so' ((Live).Count -eq 0 -and $r.out -match 'install FAILED - disk full') $r.out
    function Copy-Item { param([Parameter(Position = 0)]$Path, $LiteralPath, $Destination, [switch]$Recurse, [switch]$Force) if ($LiteralPath -match 'RockCollision_P\.pak$') { throw 'disk full' }; Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination -Force -Recurse:$Recurse }
    $r = Boot @($KEY)
    Ok 'a copy that stops half way leaves no part of the pack' ((Live).Count -eq 0 -and $r.out -match 'install FAILED' -and $r.out -match 'not installed') $r.out
    function Copy-Item { param([Parameter(Position = 0)]$Path, $LiteralPath, $Destination, [switch]$Recurse, [switch]$Force) Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination -Force -Recurse:$Recurse; if ($LiteralPath -match 'Quetz_Art_P\.pak$') { Set-Content (Join-Path $Destination (Split-Path $LiteralPath -Leaf)) 'short' -NoNewline } }
    $r = Boot @($KEY)
    Ok 'a file that comes out different after the copy: no part stays' ((Live).Count -eq 0 -and $r.out -match 'not the same after the copy') $r.out
} finally { $env:PRIMAL_MOD_MANIFEST = $null; Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host "dino packs: $script:pass passed, $script:fail failed"
exit $(if ($script:fail) { 1 } else { 0 })
