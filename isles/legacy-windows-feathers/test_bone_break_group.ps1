# Behaviour test for the two bone-break add-ons and the grouping (#4715): the REAL lines of start-legacy.ps1, from the mod
# catalog to the mod-sync summary, against a made-up server folder. Downloads are answered from memory.
#   powershell -ExecutionPolicy Bypass -File isles/legacy-windows-feathers/test_bone_break_group.ps1 [-Wrapper <file>]
param([string]$Wrapper = (Join-Path $PSScriptRoot 'start-legacy.ps1'))
$ErrorActionPreference = 'Stop'
$text = Get-Content $Wrapper -Raw
$from = $text.IndexOf('$MOD_CATALOG = @{'); $to = $text.IndexOf('Write-Host "(mods) grouping=')
if ($from -lt 0 -or $to -lt $from) { throw 'anchors not found in the wrapper' }
$script:pass = 0; $script:fail = 0
function Ok([string]$label, [bool]$cond, [string]$detail = '') { if ($cond) { $script:pass++ } else { $script:fail++; Write-Host "  FAIL $label $detail" } }
function EnvOr($v, $d) { if ($v) { $v } else { $d } }
$sha = -join ([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::ASCII.GetBytes('PACHY-HERBIVORE')) | ForEach-Object { $_.ToString('x2') })
# The real file's sha256 is replaced by the made-up one's; everything else runs as it ships.
$block = [scriptblock]::Create(($text.Substring($from, $to - $from) -replace "(?<=\`$pbSha = ')[0-9a-f]{64}", $sha))
$script:web = @{}; $script:asked = @()
function Invoke-RestMethod { param($Uri, $TimeoutSec) throw 'no network' }
function Invoke-WebRequest { param($Uri, $OutFile, $TimeoutSec, [switch]$UseBasicParsing) $script:asked += "$Uri"; if (-not $script:web.ContainsKey("$Uri")) { throw "404" }; [IO.File]::WriteAllText($OutFile, $script:web["$Uri"]) }
$url = "https://pub-fb6fdcc2ce914775ba41c9813f80dc10.r2.dev/legacy-mods-extra/$sha.pak"
$W = 'TheIsle-WindowsServer'; $oldP = "${W}_zPachyBoneBreak"; $newP = "${W}_zPachyBoneBreak_DietHerbieGrouping"; $anky = "${W}_zzAnkyBonebreak"
$root = Join-Path ([IO.Path]::GetTempPath()) ('bbtest_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$paksDir = Join-Path $root 'Paks'; $primalDir = Join-Path $root '_primal'; $modsSrc = Join-Path $root '_mods'
New-Item -ItemType Directory -Force -Path $paksDir, $primalDir | Out-Null
function Put($p, $t) { New-Item -ItemType Directory -Force -Path (Split-Path $p) | Out-Null; [IO.File]::WriteAllText($p, $t) }
function Paks([string]$names) { ($names.Split(',') | Where-Object { $_ } | Sort-Object) -join ',' }   # as Boot lists them
function Text($p) { if (Test-Path $p) { [IO.File]::ReadAllText($p) } else { '' } }
Put (Join-Path $paksDir "$W.pak") 'GAME'; Put (Join-Path $paksDir "$W.sig") 'gamesig'; Put (Join-Path $paksDir 'PrimalVoice.pak') 'other'
foreach ($m in @(@('UniversalGrouping', "${W}_zUniversalGrouping"), @('DietGrouping', "${W}_zDietGrouping"), @('HerbieGrouping', "${W}_zHerbieGrouping"), @('PachyBoneBreak', $oldP), @('AnkyBonebreak', $anky),
        @('EnhancedPara', "${W}_zEnhancedPara_DietHerbieGrouping"))) { foreach ($e in 'pak', 'sig') { Put (Join-Path $modsSrc "$($m[0])\$($m[1]).$e") "$($m[1]).$e" } }
function Boot([string]$group, [string[]]$mods) {
    $script:asked = @(); $cfg = @{ GroupingMod = $group; EnabledMods = $mods }
    $out = (. $block 6>&1 | Out-String -Width 4000)   # without a window the lines would wrap at 80
    [pscustomobject]@{ out = $out; installed = ($installed -join ','); paks = ((Get-ChildItem $paksDir -Filter '*.pak' | Where-Object { $_.Name -notin "$W.pak", 'PrimalVoice.pak' } | ForEach-Object { $_.BaseName -replace "^${W}_", '' } | Sort-Object) -join ',') }
}
$cached = Join-Path $modsSrc "PachyBoneBreak\$newP.pak"
try {
    # Nothing to fetch: the file that is not there yet must not cost anybody the add-on, and the log must say what it means.
    $r = Boot 'diet' @('PachyBoneBreak')
    Ok 'not fetchable: the old file goes in as before' ($r.paks -eq (Paks 'zDietGrouping,zPachyBoneBreak')) $r.paks
    Ok 'not fetchable: the log says so and what it does' ($r.out -match 'WARNING: PachyBoneBreak' -and $r.out -match 'carnivores') $r.out
    $script:web[$url] = '<html>error</html>'; $r = Boot 'diet' @('PachyBoneBreak')
    Ok 'an error page instead of the file is not taken' ($r.paks -eq (Paks 'zDietGrouping,zPachyBoneBreak') -and -not (Test-Path $cached) -and -not (Test-Path "$cached.new") -and $r.out -match 'another sha256') $r.out

    $script:web[$url] = 'PACHY-HERBIVORE'
    foreach ($g in 'diet', 'herbie') {
        $gp = @{ diet = 'zDietGrouping'; herbie = 'zHerbieGrouping' }[$g]
        Remove-Item $cached -Force -ErrorAction SilentlyContinue
        $r = Boot $g @('PachyBoneBreak')
        Ok "$g + Pachy: only the herbivore build is in Paks" ($r.paks -eq (Paks "$gp,zPachyBoneBreak_DietHerbieGrouping") -and (Text (Join-Path $paksDir "$newP.pak")) -eq 'PACHY-HERBIVORE') $r.paks
        Ok "$g + Pachy: its .sig is the server's own" ((Text (Join-Path $paksDir "$newP.sig")) -eq 'gamesig')
        Ok "$g + Pachy: the old .sig is gone too" (-not (Test-Path (Join-Path $paksDir "$oldP.sig")))
        Ok "$g + Pachy: no warning" ($r.out -notmatch 'WARNING') $r.out
        $r = Boot $g @('PachyBoneBreak'); Ok "$g + Pachy: fetched once" ($script:asked.Count -eq 0) ($script:asked -join ' ')
        $script:web = @{}; $r = Boot $g @('PachyBoneBreak'); $script:web[$url] = 'PACHY-HERBIVORE'
        Ok "$g + Pachy: later starts need no network" ($r.paks -eq (Paks "$gp,zPachyBoneBreak_DietHerbieGrouping")) $r.paks
        Put $cached 'cut'; $r = Boot $g @('PachyBoneBreak')
        Ok "$g + Pachy: a damaged copy on the server is fetched again" ((Text (Join-Path $paksDir "$newP.pak")) -eq 'PACHY-HERBIVORE') $r.out
        $r = Boot $g @('AnkyBonebreak', 'EnhancedPara', 'AnkyBonebreak')
        Ok "$g + Anky: left out, the others stay, the log says why" ($r.paks -eq (Paks "$gp,zEnhancedPara_DietHerbieGrouping") -and $r.out -match 'AnkyBonebreak left out') "$($r.paks) $($r.out)"
        $r = Boot $g @('PachyBoneBreak', 'AnkyBonebreak')
        Ok "$g + both: herbivore Pachy, no Anky" ($r.paks -eq (Paks "$gp,zPachyBoneBreak_DietHerbieGrouping")) $r.paks
    }
    foreach ($g in 'universal', 'none') {
        $gp = @{ universal = 'zUniversalGrouping,'; none = '' }[$g]
        $r = Boot $g @('PachyBoneBreak', 'AnkyBonebreak')
        Ok "$g + both: the same two files as always, the herbivore build is gone" ($r.paks -eq (Paks "${gp}zPachyBoneBreak,zzAnkyBonebreak") -and -not (Test-Path (Join-Path $paksDir "$newP.sig"))) $r.paks
        Ok "$g + both: nothing fetched, nothing left out" ($script:asked.Count -eq 0 -and $r.out -notmatch 'left out|WARNING') $r.out
    }
    $r = Boot 'diet' @('PachyBoneBreak'); $r = Boot 'diet' @()
    Ok 'switched off again: gone' ($r.paks -eq (Paks 'zDietGrouping') -and $script:asked.Count -eq 0) $r.paks
    Ok 'other paks and the game''s own .sig are never touched' ((Text (Join-Path $paksDir 'PrimalVoice.pak')) -eq 'other' -and (Text (Join-Path $paksDir "$W.sig")) -eq 'gamesig')
} finally { Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host "bone-break add-ons and the grouping: $script:pass passed, $script:fail failed"
exit $(if ($script:fail) { 1 } else { 0 })
