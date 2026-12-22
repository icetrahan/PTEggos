# Which day and night lengths Game.ini holds, by the pak that boots (BUGS #1690).
# Runs the REAL block lifted from the shipping wrapper, never a copy of it, then plants faults in it.
#   powershell -ExecutionPolicy Bypass -File isles/evrima-windows-feathers/test_daynight.ps1
$ErrorActionPreference = 'Stop'
$src = (Get-Content (Join-Path $PSScriptRoot 'start-evrima.ps1') -Raw) -replace "`r`n", "`n"
$a = $src.IndexOf('$dn = $null; if ($canon'); $b = $src.IndexOf('# PRIMAL COMM-BAN DLL (BACKLOG A38')
if ($a -lt 0 -or $b -lt $a) { throw 'the day and night block was not found' }
$block = $src.Substring($a, $src.LastIndexOf("`n}", $b) + 2 - $a)
foreach ($f in 'function Has(', 'function EnvOr') { Invoke-Expression (($src -split "`n") | Where-Object { $_.StartsWith($f) } | Select-Object -First 1) }

$cfgDir = Join-Path $env:TEMP ('dn_' + [guid]::NewGuid().ToString('N').Substring(0, 8)); New-Item -ItemType Directory $cfgDir | Out-Null
$pakUcas = Join-Path $cfgDir 'pak.ucas'; $pakVerFile = Join-Path $cfgDir 'pak.version'; $giPath = Join-Path $cfgDir 'Game.ini'
$TMPL = Get-Content (Join-Path $PSScriptRoot 'Game.ini.tmpl') -Raw

# rendered = what the plane put in server_settings; pak = what is on disk ($null = no version file); want = day/night
$owner = @{ day = 45; night = 15 }; $dn45 = @{ owner = $owner; game = @{ day = 45; night = 20 }; builds = @(210, 211, 9306) }
$cases = @(
    @{ n = '208 keeps the owner''s 45/15';                          r = '45/15'; pak = '208';  want = '45/15'; same = $true },
    @{ n = '208 to 211, the plane still thought 208';               r = '45/15'; pak = '211';  want = '45/20' },
    @{ n = '211 back to 208, the plane still thought 211';          r = '45/20'; pak = '208';  want = '45/15' },
    @{ n = '210';                                                   r = '45/20'; pak = '210';  want = '45/20'; same = $true },
    @{ n = 'a lab pak on the list';                                 r = '45/15'; pak = '9306'; want = '45/20' },
    @{ n = 'a version that only starts like 211';                   r = '45/15'; pak = '2110'; want = '45/15'; same = $true },
    @{ n = 'a version that is no number';                           r = '45/20'; pak = '211x'; want = '45/15' },
    @{ n = 'no version file';                                       r = '45/20'; pak = $null;  want = '45/15' },
    @{ n = 'the gate holds the pak: vanilla this boot';             r = '45/20'; pak = '211';  want = '45/15'; gate = $false },
    @{ n = 'a version file and no pak';                             r = '45/20'; pak = '211';  want = '45/15'; ucas = $false },
    @{ n = 'a plane without dayNight decides alone';                r = '45/15'; pak = '211';  want = '45/15'; same = $true; dn = $null; quiet = $true },
    @{ n = 'no config at all';                                      r = '45/20'; pak = '211';  want = '45/20'; same = $true; canon = $null; quiet = $true },
    @{ n = 'a pair that is no number is said and not written';      r = '45/15'; pak = '208';  want = '45/15'; same = $true; warn = $true; dn = @{ owner = @{ day = 'x'; night = 15 }; game = @{ day = 45; night = 20 }; builds = @(211) } }
)
function Battery([string]$code) {
    $bad = @()
    foreach ($c in $cases) {
        $r = $c.r -split '/'
        [IO.File]::WriteAllText($giPath, $TMPL.Replace('{{DayLength}}', $r[0]).Replace('{{NightLength}}', $r[1]))
        $before = [IO.File]::ReadAllText($giPath)
        Remove-Item $pakUcas, $pakVerFile -ErrorAction SilentlyContinue
        if ($c.ucas -ne $false) { Set-Content $pakUcas 'x' }
        if ($null -ne $c.pak) { Set-Content $pakVerFile $c.pak -Encoding ascii }
        $pakGate = @{ open = ($c.gate -ne $false) }
        $o = @{ config = @{} }; $d = if ($c.ContainsKey('dn')) { $c.dn } else { $dn45 }; if ($d) { $o.dayNight = $d }
        # through JSON, as the wrapper gets it from the plane and from its cache
        $canon = if ($c.ContainsKey('canon')) { $null } else { ($o | ConvertTo-Json -Depth 6) | ConvertFrom-Json }
        $say = ''; try { $say = Invoke-Expression $code 6>&1 | Out-String } catch { $bad += "$($c.n): threw $($_.Exception.Message)"; continue }
        $after = [IO.File]::ReadAllText($giPath); $w = $c.want -split '/'
        $expect = $TMPL.Replace('{{DayLength}}', $w[0]).Replace('{{NightLength}}', $w[1])
        if ($after -cne $expect) { $bad += "$($c.n): Game.ini is not the template with $($c.want)" }
        if ($c.same -and $after -cne $before) { $bad += "$($c.n): the file changed" }
        if ($c.quiet) { if ($say.Trim()) { $bad += "$($c.n): said '$($say.Trim())'" } }
        elseif ($c.warn) { if ($say -notmatch 'WARNING day and night lengths NOT settled') { $bad += "$($c.n): no warning" } }
        elseif ($say -notmatch "day $($w[0]), night $($w[1]) ") { $bad += "$($c.n): did not say it" }
    }
    return , $bad
}
$fail = 0
$bad = Battery $block
foreach ($x in $bad) { $fail++; Write-Host "  FAIL $x" }
if (-not $src.Contains("'X-Primal-Day-Night' = '1' } -TimeoutSec 20")) { $fail++; Write-Host '  FAIL the boot pull does not tell the plane that this wrapper settles the lengths' }
if ($a -lt $src.IndexOf('(primal-pak) pak $($pm.version) ready')) { $fail++; Write-Host '  FAIL the lengths are settled before the pak lane is done' }
if ($a -gt $src.IndexOf('$massT = ')) { $fail++; Write-Host '  FAIL the lengths are settled after the last Game.ini write' }
$faults = @(
    @{ n = '45/20 on every pak'; f = 'if ($dnTakes) { $dn.game } else { $dn.owner }'; t = '$dn.game' },
    @{ n = 'the owner''s on every pak'; f = 'if ($dnTakes) { $dn.game } else { $dn.owner }'; t = '$dn.owner' },
    @{ n = 'a held pak counts'; f = '$pakGate.open -and '; t = '' },
    @{ n = 'a missing pak counts'; f = '(Test-Path $pakUcas) -and '; t = '' },
    @{ n = 'a version that only contains the number counts'; f = "(@(`$dn.builds | ForEach-Object { '' + `$_ }) -contains `$dnVer)"; t = '(@($dn.builds | Where-Object { $dnVer.StartsWith("$_") }).Count -gt 0)' },
    @{ n = 'Game.ini is not written'; f = '-NoNewline }'; t = '-NoNewline -WhatIf }' },
    @{ n = 'the file grows a line'; f = ' -NoNewline }'; t = ' }' },
    @{ n = 'a bad pair is written'; f = 'if ($dnGood) {'; t = 'if ($true) {' }
)
foreach ($m in $faults) {
    if (-not $block.Contains($m.f)) { $fail++; Write-Host "  FAIL fault '$($m.n)': its text is not in the block"; continue }
    if ((Battery $block.Replace($m.f, $m.t)).Count -eq 0) { $fail++; Write-Host "  FAIL fault '$($m.n)' was not caught" }
}
Remove-Item $cfgDir -Recurse -Force
Write-Host ("{0}: {1} cases, {2} planted faults, {3} failed" -f $(if ($fail) { 'FAIL' } else { 'PASS' }), $cases.Count, $faults.Count, $fail)
exit $(if ($fail) { 1 } else { 0 })
