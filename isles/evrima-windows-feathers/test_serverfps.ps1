# Behaviour test for the server speed line start-evrima.ps1 renders from mod_settings.serverFps (the plane's pick):
#   Engine.ini [ConsoleVariables] t.MaxFPS=60, no line at 30, and nothing touched while the owner's switch is off.
# Runs the REAL lines lifted from the shipping wrapper, never a copy of them.
#   powershell -ExecutionPolicy Bypass -File isles/evrima-windows-feathers/test_serverfps.ps1
param([string]$Wrapper = (Join-Path $PSScriptRoot 'start-evrima.ps1'))
$ErrorActionPreference = 'Stop'
$all = (Get-Content $Wrapper) -join "`n"
$from = $all.IndexOf('# Server speed: mod_settings.serverFps'); $to = $all.IndexOf("`n}`n", $from)
if ($from -lt 0 -or $to -lt 0) { throw 'anchor not found: the server speed block' }
$block = $all.Substring($from, $to - $from + 2)
function Has($o, [string]$n) { return ($null -ne $o) -and ($null -ne $o.PSObject.Properties[$n]) }
$T = Get-Content (Join-Path $PSScriptRoot 'Engine.ini.tmpl') -Raw
$pass = 0; $fail = 0
function Ok([string]$label, [bool]$cond, [string]$detail = '') { if ($cond) { $script:pass++ } else { $script:fail++; Write-Host "  FAIL $label $detail" } }
function Run($ms, [string]$tmpl = $T, [string]$code = $block) { $eng = $tmpl; $out = Invoke-Expression $code 6>&1 | Out-String; return @{ eng = $eng; out = $out } }
function Lines([string]$ini) { return ([regex]::Matches($ini, '(?mi)^\s*t\.MaxFPS\s*=')).Count }
function CV([string]$ini) { return [regex]::Match($ini, '(?ms)^\[ConsoleVariables\][^\n]*\n(.*?)(?=^\[|\z)').Groups[1].Value }
$hand = $T.Replace("wp.Runtime.EnableServerStreamingOut=1", "wp.Runtime.EnableServerStreamingOut=1`r`nT.maxfps = 60")

Ok 'the template itself has no speed line and one [ConsoleVariables]' ((Lines $T) -eq 0 -and ([regex]::Matches($T, '(?m)^\[ConsoleVariables\]')).Count -eq 1)
foreach ($v in @(60, '60')) {
    $r = Run ([pscustomobject]@{ serverFps = $v })
    Ok "60 ($($v.GetType().Name)): the line is in [ConsoleVariables]" ((CV $r.eng) -match '(?m)^t\.MaxFPS=60\r?$') $r.out
    Ok '60: once, and nothing else changed' ((Lines $r.eng) -eq 1 -and $r.eng.Replace("t.MaxFPS=60`r`n", '') -eq $T)
    Ok '60: the boot says it' ($r.out -match 'server speed 60')
}
$r = Run ([pscustomobject]@{ serverFps = 60 }) $hand
Ok '60 over a hand-set line: one line' ((Lines $r.eng) -eq 1 -and $r.eng -cmatch '(?m)^t\.MaxFPS=60')
$r = Run ([pscustomobject]@{ serverFps = 30 })
Ok '30: untouched, and said' ($r.eng -eq $T -and $r.out -match 'server speed 30')
$r = Run ([pscustomobject]@{ serverFps = 30 }) $hand
Ok '30 over a hand-set 60: the line goes, nothing else' ((Lines $r.eng) -eq 0 -and $r.eng.Replace("`r", '') -eq $T.Replace("`r", ''))
$r = Run ([pscustomobject]@{ serverFps = 30 }) ($T.TrimEnd() + "`r`nt.MaxFPS=60")
Ok '30: a line at the very end without a line break goes too' ((Lines $r.eng) -eq 0)
foreach ($c in @(@{ n = 'switch off (field not served)'; ms = [pscustomobject]@{ aiMaxCount = 40 } }, @{ n = 'no plane config'; ms = $null })) {
    $r = Run $c.ms $hand
    Ok "$($c.n): a hand-set line stays, the file is untouched" ($r.eng -ceq $hand -and $r.out.Trim() -eq '')
}
foreach ($v in @(45, 0, 'abc', '', $null, 600)) {
    $r = Run ([pscustomobject]@{ serverFps = $v }) $hand
    Ok "'$v' is refused: untouched, and said" ($r.eng -ceq $hand -and $r.out -match 'SKIPPED server speed')
}
$r = Run ([pscustomobject]@{ serverFps = 60 }) ($T.Replace('[ConsoleVariables]', '[SomethingElse]'))
Ok 'no [ConsoleVariables]: said, and nothing added' ((Lines $r.eng) -eq 0 -and $r.out -match 'WARNING no \[ConsoleVariables\] section')
$iW = $all.IndexOf("[System.IO.File]::WriteAllText((Join-Path `$cfgDir 'Engine.ini')"); $iMod = $all.IndexOf('no Primal session block (mod disabled or no PHSK_KEY)')
Ok 'it comes after the mod branch and before Engine.ini is written' ($from -gt $iMod -and $iW -gt $to)

# Planted faults: the same checks on a broken block must see it.
$bad = $block.Replace('t.MaxFPS=60`r`n', 't.MaxFPS=30`r`n')
Ok 'PLANTED the wrong number is seen' ($bad -ne $block -and (CV (Run ([pscustomobject]@{ serverFps = 60 }) $T $bad).eng) -notmatch '(?m)^t\.MaxFPS=60')
$bad = $block.Replace("if (Has `$ms 'serverFps') {", 'if ($true) {').Replace("-ne '30') {", "-ne '30' -and `$false) {")
Ok 'PLANTED a switched-off server whose line is touched is seen' ($bad -ne $block -and (Run ([pscustomobject]@{ aiMaxCount = 40 }) $hand $bad).eng -cne $hand)
Write-Host ("{0} {1} passed, {2} failed" -f $(if ($fail) { 'FAIL' } else { 'PASS' }), $pass, $fail)
if ($fail) { exit 1 }
