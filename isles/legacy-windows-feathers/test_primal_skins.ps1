# Behaviour test for the PrimalSkins switch of start-legacy.ps1 (A1172): the REAL lines lifted from the shipping wrapper,
# from the mod catalog to the mod-sync summary, against a made-up server folder. Downloads are answered from memory.
#   powershell -ExecutionPolicy Bypass -File isles/legacy-windows-feathers/test_primal_skins.ps1 [-Wrapper <file>]
param([string]$Wrapper = (Join-Path $PSScriptRoot 'start-legacy.ps1'))
$ErrorActionPreference = 'Stop'
$text = Get-Content $Wrapper -Raw
$from = $text.IndexOf('$MOD_CATALOG = @{'); $to = $text.IndexOf('Write-Host "(mods) grouping=')
if ($from -lt 0 -or $to -lt $from) { throw 'anchors not found in the wrapper' }
$block = [scriptblock]::Create($text.Substring($from, $to - $from))
$script:pass = 0; $script:fail = 0
function Ok([string]$label, [bool]$cond, [string]$detail = '') { if ($cond) { $script:pass++ } else { $script:fail++; Write-Host "  FAIL $label $detail" } }
function EnvOr($v, $d) { if ($v) { $v } else { $d } }
function Sha([string]$s) { $h = [Security.Cryptography.SHA256]::Create(); -join ($h.ComputeHash([Text.Encoding]::ASCII.GetBytes($s)) | ForEach-Object { $_.ToString('x2') }) }
$script:web = @{}; $script:asked = @(); $script:manifest = $null
function Invoke-RestMethod { param($Uri, $TimeoutSec) $script:asked += "$Uri"; if (-not $script:manifest) { throw 'no network' }; $script:manifest }
function Invoke-WebRequest { param($Uri, $OutFile, [switch]$UseBasicParsing) $script:asked += "$Uri"; if (-not $script:web.ContainsKey("$Uri")) { throw "404 $Uri" }; [IO.File]::WriteAllText($OutFile, $script:web["$Uri"]) }
function Publish($v, $pak, $stages) {
    $script:web = @{ "u/$v.pak" = $pak; "u/$v.txt" = $stages }
    $script:manifest = [pscustomobject]@{ version = $v; pak_url = "u/$v.pak"; pak_sha256 = (Sha $pak); stages_url = "u/$v.txt"; stages_sha256 = (Sha $stages) }
}
$root = Join-Path ([IO.Path]::GetTempPath()) ('pstest_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$paksDir = Join-Path $root 'Paks'; $primalDir = Join-Path $root '_primal'; $modsSrc = Join-Path $root '_mods'
New-Item -ItemType Directory -Force -Path $paksDir, $primalDir | Out-Null
Set-Content (Join-Path $paksDir 'TheIsle-WindowsServer.sig') 'gamesig' -NoNewline
Set-Content (Join-Path $paksDir 'PrimalVoice.pak') 'other' -NoNewline
function Boot([string[]]$mods) {
    $script:asked = @(); $cfg = @{ GroupingMod = 'none'; EnabledMods = $mods }
    $out = (. $block 6>&1 | Out-String)
    [pscustomobject]@{ on = $skinsOn; out = $out; installed = ($installed -join ',') }
}
function Text($p) { if (Test-Path $p) { Get-Content $p -Raw } else { '' } }
$pak = Join-Path $paksDir 'TheIsle-WindowsServer_PrimalSkinRGB.pak'; $sig = $pak -replace 'pak$', 'sig'; $live = Join-Path $primalDir 'skins\stages.txt'
try {
    Publish '8' 'PAK8' 'per 8'
    $r = Boot @()
    Ok 'switch off: nothing fetched, nothing installed' (-not $r.on -and $script:asked.Count -eq 0 -and -not (Test-Path $pak))
    $r = Boot @('PrimalSkins')
    Ok 'switch on: the pak is in Paks' ($r.on -and (Text $pak) -eq 'PAK8') $r.out
    Ok 'its .sig is the server''s own' ((Text $sig) -eq 'gamesig')
    Ok 'stages.txt is beside the DLL' ((Text $live) -eq 'per 8')
    Ok 'the big mod zip is not fetched for it' (-not ($script:asked -match 'legacy-mods'))
    $r = Boot @('PrimalSkins')
    Ok 'same version: only the manifest is asked' ($r.on -and $script:asked.Count -eq 1)
    New-Item -ItemType Directory -Force -Path (Join-Path $primalDir 'skins') | Out-Null; Set-Content (Join-Path $primalDir 'skins\1.txt') 'a player' -NoNewline
    Publish '9' 'PAK9' 'per 8 v9'; $r = Boot @('PrimalSkins')
    Ok 'a new version replaces both files' ((Text $pak) -eq 'PAK9' -and (Text $live) -eq 'per 8 v9')
    Publish '10' 'PAK10' 'per 8 v10'; $script:web['u/10.txt'] = 'cut'; $r = Boot @('PrimalSkins')
    Ok 'a damaged half keeps the last good pair' ($r.on -and (Text $pak) -eq 'PAK9' -and (Text $live) -eq 'per 8 v9' -and $r.out -match 'mismatch') $r.out
    $script:manifest = $null; $r = Boot @('PrimalSkins')
    Ok 'no network: the last good pair still goes in' ($r.on -and (Text $pak) -eq 'PAK9')
    $r = Boot @()
    Ok 'switch off again: pak and sig gone, players'' saved skins stay' (-not $r.on -and -not (Test-Path $pak) -and -not (Test-Path $sig) -and (Test-Path (Join-Path $primalDir 'skins\1.txt')))
    Ok 'other paks and the game''s own .sig are never touched' ((Text (Join-Path $paksDir 'PrimalVoice.pak')) -eq 'other' -and (Text (Join-Path $paksDir 'TheIsle-WindowsServer.sig')) -eq 'gamesig')
    Remove-Item $modsSrc -Recurse -Force; $r = Boot @('PrimalSkins')
    Ok 'never fetched and no network: off, and it says so' (-not $r.on -and -not (Test-Path $pak) -and $r.out -match 'NOT INSTALLED' -and $r.installed -notmatch 'PrimalSkins') $r.out
    Ok 'the DLL config carries the switch' ($text -match '"skins_keep=\$\(\[int\]\$skinsOn\)"')
} finally { Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host "primal skins switch: $script:pass passed, $script:fail failed"
exit $(if ($script:fail) { 1 } else { 0 })
