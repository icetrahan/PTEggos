# Behaviour test for the dino packs of start-legacy.ps1: the REAL lines lifted from the shipping wrapper, from the mod
# catalog to the owner-mod queue, against a made-up server folder.
#   powershell -ExecutionPolicy Bypass -File isles/legacy-windows-feathers/test_dino_packs.ps1 [-Wrapper <file>]
param([string]$Wrapper = (Join-Path $PSScriptRoot 'start-legacy.ps1'))
$ErrorActionPreference = 'Stop'
$text = Get-Content $Wrapper -Raw -Encoding utf8
$from = $text.IndexOf('$MOD_CATALOG = @{'); $to = $text.LastIndexOf("`n", $text.IndexOf('OWNER MODS: the panel'))
if ($from -lt 0 -or $to -lt $from) { throw 'anchors not found in the wrapper' }
$block = [scriptblock]::Create($text.Substring($from, $to - $from))
$script:pass = 0; $script:fail = 0
function Ok([string]$label, [bool]$cond, [string]$detail = '') { if ($cond) { $script:pass++ } else { $script:fail++; Write-Host "  FAIL $label $detail" } }
function EnvOr($v, $d) { if ($v) { $v } else { $d } }
function Invoke-WebRequest { throw 'this test never downloads' }
$KEY = 'LegacyPlusQuetz'; $ACTOR = 'ServerActors=/Game/LegacyPlus/Playables/BP_LP_SelectRows.BP_LP_SelectRows_C'
$root = Join-Path ([IO.Path]::GetTempPath()) ('dptest_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$paksDir = Join-Path $root 'Paks'; $primalDir = Join-Path $root '_primal'; $modsSrc = Join-Path $root '_mods'; $savedDir = Join-Path $root 'Saved'
$dbs = Join-Path $savedDir 'Databases'; $ini = Join-Path $savedDir 'Config\WindowsServer\Engine.ini'; $live = Join-Path $paksDir '~mods'; $stage = Join-Path $modsSrc $KEY
New-Item -ItemType Directory -Force -Path $paksDir, $primalDir, (Join-Path $dbs 'Survival\Players'), (Split-Path $ini), $stage | Out-Null
Set-Content (Join-Path $dbs 'Survival\Players\1.json') 'a saved Rex' -NoNewline
Set-Content (Join-Path $paksDir 'TheIsle-WindowsServer.pak') 'game' -NoNewline
$names = 'Playables', 'Quetz', 'Quetz_Art', 'RockCollision' | ForEach-Object { "LegacyPlus_${_}_P.pak"; "LegacyPlus_${_}_P.sig" }
function Stage([string]$v, [string]$prefix = 'paks/') {
    $l = foreach ($n in $names) { $f = Join-Path $stage $n; Set-Content $f "$n $v" -NoNewline; "$((Get-FileHash $f -Algorithm SHA256).Hash.ToLower())  $prefix$n" }
    Set-Content (Join-Path $stage 'SHA256SUMS') $l
}
function Boot([string[]]$mods) {
    $cfg = @{ GroupingMod = 'none'; EnabledMods = $mods }
    $out = (. $block 6>&1 | Out-String -Width 4000)
    [pscustomobject]@{ out = $out; installed = ($installed -join ',') }
}
function Live { @(Get-ChildItem $live -File -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { Get-Content $_.FullName -Raw }) }
function Backups { @(Get-ChildItem $primalDir -Directory -Filter "saves-before-$KEY-*") }
function Text($p) { if (Test-Path -LiteralPath $p) { [IO.File]::ReadAllText($p) } else { '' } }
try {
    $owner = "[/Script/Engine.GameEngine]`r`nServerActors=/Script/Other.Thing`r`nMaxFPS=60`r`n"
    [IO.File]::WriteAllText($ini, $owner); Stage 'v1'
    $r = Boot @()
    Ok 'off and never on: nothing in Paks, no copy, Engine.ini untouched, not a word' ((Live).Count -eq 0 -and (Backups).Count -eq 0 -and (Text $ini) -eq $owner -and $r.out -notmatch 'packs')
    $r = Boot @($KEY)
    Ok 'on: all 8 files are in ~mods' ((Live).Count -eq 8 -and (Live)[0] -eq 'LegacyPlus_Playables_P.pak v1' -and $r.installed -match $KEY) $r.out
    Ok 'the saved animals were copied first' ((Backups).Count -eq 1 -and (Text (Join-Path (Backups)[0].FullName 'Survival\Players\1.json')) -eq 'a saved Rex')
    Ok 'our ServerActors line sits right under the owner''s' ((Text $ini) -eq "[/Script/Engine.GameEngine]`r`nServerActors=/Script/Other.Thing`r`n$ACTOR`r`nMaxFPS=60`r`n") (Text $ini)
    Ok 'it is not called an unknown mod' ($r.out -notmatch 'not in the catalog')
    $before = Text $ini; $r = Boot @($KEY)
    Ok 'the next boot changes nothing and copies nothing' ((Live).Count -eq 8 -and (Backups).Count -eq 1 -and (Text $ini) -eq $before -and $r.out -match 'installed, 8 files') $r.out
    Set-Content (Join-Path $live $names[2]) 'cut' -NoNewline; $r = Boot @($KEY)
    Ok 'a damaged installed file is put right' ((Live) -notcontains 'cut' -and (Live).Count -eq 8 -and (Backups).Count -eq 2)
    Stage 'v2' ''; $r = Boot @($KEY)
    Ok 'a new pack replaces all 8 (sums without a folder name read too)' (@(Live | Where-Object { $_ -match 'v2$' }).Count -eq 8 -and (Backups).Count -eq 3) $r.out
    Set-Content (Join-Path $stage $names[1]) 'broken' -NoNewline; $r = Boot @($KEY)
    Ok 'a bad staged copy leaves the complete installed set alone and says so' (@(Live | Where-Object { $_ -match 'v2$' }).Count -eq 8 -and $r.out -match 'missing or damaged' -and (Backups).Count -eq 3) $r.out
    Remove-Item (Join-Path $live $names[0]); $r = Boot @($KEY)
    Ok 'a bad staged copy and part of a set: the part is taken out' ((Live).Count -eq 0 -and $r.out -match 'not installed, 0 files' -and $r.installed -notmatch $KEY) $r.out
    Ok 'and our ServerActors line goes with it' ((Text $ini) -eq $owner) (Text $ini)
    Stage 'v3'; $r = Boot @($KEY)
    $n = (Backups).Count; $r = Boot @()
    Ok 'off: all 8 gone, the saves copied, Engine.ini as the owner had it' ((Live).Count -eq 0 -and (Backups).Count -eq $n + 1 -and (Text $ini) -eq $owner) $r.out
    Ok 'the staged files stay for the next time' (@(Get-ChildItem $stage -File).Count -eq 9)
    Ok 'the game''s own pak is never touched' ((Text (Join-Path $paksDir 'TheIsle-WindowsServer.pak')) -eq 'game')
    [IO.File]::WriteAllText($ini, "[Core.System]`r`n"); $r = Boot @($KEY)
    Ok 'no ServerActors line: Engine.ini is left alone' ((Text $ini) -eq "[Core.System]`r`n" -and $r.out -match 'the pack''s own') $r.out
    $r = Boot @(); Remove-Item $ini
    function Copy-Item { param([Parameter(Position = 0)]$Path, $LiteralPath, $Destination, [switch]$Recurse, [switch]$Force) if ($Recurse) { throw 'disk full' }; Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination -Force }
    $r = Boot @($KEY)
    Ok 'the saves cannot be copied: no file goes in, and it says so' ((Live).Count -eq 0 -and $r.out -match 'install FAILED - disk full') $r.out
    function Copy-Item { param([Parameter(Position = 0)]$Path, $LiteralPath, $Destination, [switch]$Recurse, [switch]$Force) if ($LiteralPath -match 'RockCollision_P\.pak$') { throw 'disk full' }; Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination -Force -Recurse:$Recurse }
    $r = Boot @($KEY)
    Ok 'a copy that stops half way leaves no part of the pack' ((Live).Count -eq 0 -and $r.out -match 'install FAILED' -and $r.out -match 'not installed') $r.out
    function Copy-Item { param([Parameter(Position = 0)]$Path, $LiteralPath, $Destination, [switch]$Recurse, [switch]$Force) Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination -Force -Recurse:$Recurse; if ($LiteralPath -match 'Quetz_Art_P\.pak$') { Set-Content (Join-Path $Destination (Split-Path $LiteralPath -Leaf)) 'short' -NoNewline } }
    $r = Boot @($KEY)
    Ok 'a file that comes out different after the copy: no part stays' ((Live).Count -eq 0 -and $r.out -match 'not the same after the copy') $r.out
} finally { Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host "dino packs: $script:pass passed, $script:fail failed"
exit $(if ($script:fail) { 1 } else { 0 })
