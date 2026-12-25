# Behaviour test for the owner-mods block of start-legacy.ps1: the panel's queued remove/replace of a community's
# own pak is applied at boot, before the game starts, and a change that cannot be applied stays queued and is said.
# Runs the REAL lines lifted from the shipping wrapper (from the mod-sync summary line to the render-only hook).
#   powershell -ExecutionPolicy Bypass -File isles/legacy-windows-feathers/test_owner_mods.ps1 [-Wrapper <file>]
param([string]$Wrapper = (Join-Path $PSScriptRoot 'start-legacy.ps1'))
$ErrorActionPreference = 'Stop'
$lines = Get-Content $Wrapper

function Lift([string]$from, [string]$to) {
    $a = ($lines | Select-String -SimpleMatch $from | Select-Object -First 1).LineNumber
    if (-not $a) { throw "anchor not found: $from" }
    $b = ($lines[($a-1)..($lines.Count-1)] | Select-String -SimpleMatch $to | Select-Object -First 1).LineNumber
    if (-not $b) { throw "end anchor not found: $to" }
    return ($lines[($a-1)..($a+$b-2)] -join "`n")
}
$block = Lift 'Write-Host "(mods) grouping=' '# render-only hook'

$pass = 0; $fail = 0
function Ok([string]$label, [bool]$cond, [string]$detail = '') {
    if ($cond) { $script:pass++; Write-Host "  ok   $label" } else { $script:fail++; Write-Host "  FAIL $label $detail" }
}
function Bytes([int]$tag, [int]$n) { $b = New-Object byte[] $n; for ($i = 0; $i -lt $n; $i++) { $b[$i] = $tag }; return ,$b }

# A volume like a Legacy server's: the game's pak, one of our catalog mods, a 'primal' pak, two community pairs.
function NewVolume {
    $r = Join-Path ([IO.Path]::GetTempPath()) ("omtest_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $p = Join-Path (Join-Path (Join-Path (Join-Path $r 'server') 'TheIsle') 'Content') 'Paks'
    New-Item -ItemType Directory -Force -Path $p | Out-Null
    foreach ($n in @('TheIsle-WindowsServer', 'TheIsle-WindowsServer_zUniversalGrouping', 'PrimalVoice', 'TheIsle-ZzzZ_ExampleCore-Server_V1.1.2', 'TheIsle-Zzz_ExampleAcro')) {
        [IO.File]::WriteAllBytes((Join-Path $p "$n.pak"), (Bytes 1 64))
        [IO.File]::WriteAllBytes((Join-Path $p "$n.sig"), (Bytes 2 16))
    }
    return @{ root = $r; paks = $p; owner = (Join-Path $r '_owner_mods') }
}
function Queue($v, [string[]]$q) {
    New-Item -ItemType Directory -Force -Path $v.owner | Out-Null
    [IO.File]::WriteAllText((Join-Path $v.owner 'queue.txt'), (($q -join "`n") + "`n"))
}
function Boot($v) {
    $root = $v.root; $paksDir = $v.paks; $grouping = 'none'; $installed = @(); $savedDir = Join-Path $v.root 'Saved'
    return (Invoke-Expression $block 6>&1 | Out-String)
}
$has = { param($v, [string]$n) Test-Path -LiteralPath (Join-Path $v.paks $n) }

Write-Host "A - a queued remove of a loaded mod is gone after the boot"
$v = NewVolume
Queue $v @('remove TheIsle-ZzzZ_ExampleCore-Server_V1.1.2')
$out = Boot $v
Ok 'the .pak is gone from Paks' (-not (& $has $v 'TheIsle-ZzzZ_ExampleCore-Server_V1.1.2.pak')) $out
Ok 'the .sig is gone from Paks' (-not (& $has $v 'TheIsle-ZzzZ_ExampleCore-Server_V1.1.2.sig'))
Ok 'the other community pair is untouched' ((& $has $v 'TheIsle-Zzz_ExampleAcro.pak') -and (& $has $v 'TheIsle-Zzz_ExampleAcro.sig'))
Ok 'the game''s pak, our catalog mod and our primal pak are untouched' ((& $has $v 'TheIsle-WindowsServer.pak') -and (& $has $v 'TheIsle-WindowsServer_zUniversalGrouping.pak') -and (& $has $v 'PrimalVoice.pak'))
Ok 'the queue file is gone once every line is done' (-not (Test-Path -LiteralPath (Join-Path $v.owner 'queue.txt')))
Ok 'the boot log says it' ($out -match '\(owner-mods\) remove TheIsle-ZzzZ_ExampleCore-Server_V1\.1\.2 - done') $out
Ok 'applied.txt records it' (('' + (Get-Content -LiteralPath (Join-Path $v.owner 'applied.txt') -Raw -ErrorAction SilentlyContinue)) -match 'done remove TheIsle-ZzzZ_ExampleCore-Server_V1\.1\.2')
Ok 'wrapper.txt tells the panel this boot applies the queue' (('' + (Get-Content -LiteralPath (Join-Path $v.owner 'wrapper.txt') -Raw -ErrorAction SilentlyContinue)) -match 'applies-queue 1')
Remove-Item -Recurse -Force $v.root

Write-Host "B - a queued replace puts the staged pair in Paks"
$v = NewVolume
Queue $v @('replace TheIsle-Zzz_ExampleAcro')
[IO.File]::WriteAllBytes((Join-Path $v.owner 'TheIsle-Zzz_ExampleAcro.pak'), (Bytes 9 200))
[IO.File]::WriteAllBytes((Join-Path $v.owner 'TheIsle-Zzz_ExampleAcro.sig'), (Bytes 8 20))
$out = Boot $v
Ok 'Paks carries the new bytes' ((Get-Item -LiteralPath (Join-Path $v.paks 'TheIsle-Zzz_ExampleAcro.pak')).Length -eq 200) $out
Ok 'the new .sig too' ((Get-Item -LiteralPath (Join-Path $v.paks 'TheIsle-Zzz_ExampleAcro.sig')).Length -eq 20)
Ok 'the staged copies are gone' (-not (Test-Path -LiteralPath (Join-Path $v.owner 'TheIsle-Zzz_ExampleAcro.pak')))
Remove-Item -Recurse -Force $v.root

Write-Host "C - a replace whose staged files are missing leaves the old version, stays queued and says so"
$v = NewVolume
Queue $v @('replace TheIsle-Zzz_ExampleAcro', 'remove TheIsle-ZzzZ_ExampleCore-Server_V1.1.2')
$out = Boot $v
Ok 'the old version is still in Paks' ((Get-Item -LiteralPath (Join-Path $v.paks 'TheIsle-Zzz_ExampleAcro.pak')).Length -eq 64) $out
Ok 'the line stays queued for the next boot' ((Get-Content -LiteralPath (Join-Path $v.owner 'queue.txt') -ErrorAction SilentlyContinue) -contains 'replace TheIsle-Zzz_ExampleAcro')
Ok 'the line that worked leaves the queue' (-not ((Get-Content -LiteralPath (Join-Path $v.owner 'queue.txt') -ErrorAction SilentlyContinue) -contains 'remove TheIsle-ZzzZ_ExampleCore-Server_V1.1.2'))
Ok 'the boot log says FAILED' ($out -match '\(owner-mods\) FAILED replace TheIsle-Zzz_ExampleAcro') $out
Ok 'the summary counts it kept' ($out -match '\(owner-mods\) queue: 1 done, 1 kept, 0 refused') $out
Remove-Item -Recurse -Force $v.root

Write-Host "D - a queue line naming the game's pak, ours, or a path is refused and touches nothing"
$v = NewVolume
Queue $v @('remove TheIsle-WindowsServer', 'remove TheIsle-WindowsServer_zUniversalGrouping', 'remove PrimalVoice', 'remove ..\server\TheIsle\Content\Paks\TheIsle-Zzz_ExampleAcro', 'delete TheIsle-Zzz_ExampleAcro')
$out = Boot $v
foreach ($n in @('TheIsle-WindowsServer.pak', 'TheIsle-WindowsServer_zUniversalGrouping.pak', 'PrimalVoice.pak', 'TheIsle-Zzz_ExampleAcro.pak')) { Ok "$n is untouched" (& $has $v $n) $out }
Ok 'every line is said refused' (([regex]::Matches($out, '\(owner-mods\) REFUSED')).Count -eq 5) $out
Ok 'refused lines leave the queue (they can never apply)' (-not (Test-Path -LiteralPath (Join-Path $v.owner 'queue.txt')))
Remove-Item -Recurse -Force $v.root

if ($env:OS -eq 'Windows_NT') {
    Write-Host "E - a pak a leftover game process still holds open stays queued and is said FAILED"
    $v = NewVolume
    Queue $v @('remove TheIsle-ZzzZ_ExampleCore-Server_V1.1.2')
    $h = [IO.File]::Open((Join-Path $v.paks 'TheIsle-ZzzZ_ExampleCore-Server_V1.1.2.pak'), 'Open', 'Read', 'None')
    try { $out = Boot $v } finally { $h.Close() }
    Ok 'the pak is still there' (& $has $v 'TheIsle-ZzzZ_ExampleCore-Server_V1.1.2.pak') $out
    Ok 'the line stays queued' ((Get-Content -LiteralPath (Join-Path $v.owner 'queue.txt') -ErrorAction SilentlyContinue) -contains 'remove TheIsle-ZzzZ_ExampleCore-Server_V1.1.2')
    Ok 'the boot log says FAILED' ($out -match '\(owner-mods\) FAILED remove') $out
    Remove-Item -Recurse -Force $v.root
} else {
    Write-Host "E - SKIPPED: a held-open file blocks a delete only on Windows"
}

Write-Host "F - no queue: nothing changes and the boot says so"
$v = NewVolume
$out = Boot $v
Ok 'every pair is still there' (@(Get-ChildItem -LiteralPath $v.paks).Count -eq 10) $out
Ok 'the boot says no queued change' ($out -match '\(owner-mods\) no queued change') $out
Ok 'wrapper.txt is written on every boot' (Test-Path -LiteralPath (Join-Path $v.owner 'wrapper.txt'))
Remove-Item -Recurse -Force $v.root

Write-Host "`n$pass passed, $fail failed"
if ($fail) { exit 1 }
