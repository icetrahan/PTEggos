# Behaviour test for the patrol keys (Prime condition 6, 12-21) and verify_ms (12-23) start-evrima.ps1 writes into commban.ini.
# Runs the REAL lines lifted from the shipping wrapper, never a copy of them: patrol_credit / patrol_keep are 1 only for a
# manifest that says `patrol: true` (commban 1.9.5 on); 1.9.4's manifest, a missing manifest or any other value gives 0.
#   powershell -ExecutionPolicy Bypass -File isles/evrima-windows-feathers/test_patrolini.ps1
$ErrorActionPreference = 'Stop'
$lines = Get-Content (Join-Path $PSScriptRoot 'start-evrima.ps1')

function Lift([string]$from, [string]$to) {
    $a = ($lines | Select-String -SimpleMatch $from | Select-Object -First 1).LineNumber
    if (-not $a) { throw "anchor not found: $from" }
    $b = ($lines[($a-1)..($lines.Count-1)] | Select-String -SimpleMatch $to | Select-Object -First 1).LineNumber
    if (-not $b) { throw "end anchor not found: $to" }
    return ($lines[($a-1)..($a+$b-2)] -join "`n")
}
# from the patrol decision to the end of the commban.ini text
$block = Lift '$cbPatrolV = ' ') -join "`n"'

$pass = 0; $fail = 0
function Ok([string]$label, [bool]$cond, [string]$detail = '') {
    if ($cond) { $script:pass++ } else { $script:fail++; Write-Host "  FAIL $label $detail" }
}
$cbBase = 'https://plane.test'; $phsk = 'phsk_test'; $env:P_SERVER_UUID = 'uuid-test'
function Render($manifest) { $script:cm = $manifest; Invoke-Expression $block; return $cbCfg }
function Keys([string]$ini) { return @(($ini -split "`n") | Where-Object { $_ -match '^patrol_(credit|keep) = ' }) }

$cases = @(
    @{ n = '1.9.5 with patrol: true turns both on';        cm = [pscustomobject]@{ version = '1.9.5'; patrol = $true };    want = '1' },
    @{ n = '1.9.4 (no patrol key) keeps both off';         cm = [pscustomobject]@{ version = '1.9.4' };                    want = '0' },
    @{ n = 'patrol: false keeps both off';                 cm = [pscustomobject]@{ version = '1.9.5'; patrol = $false };   want = '0' },
    @{ n = 'patrol: "true" (a string) keeps both off';     cm = [pscustomobject]@{ version = '1.9.5'; patrol = 'true' };   want = '0' },
    @{ n = 'no manifest keeps both off';                   cm = $null;                                                     want = '0' }
)
foreach ($c in $cases) {
    $ini = Render $c.cm
    $k = Keys $ini
    Ok $c.n ($k.Count -eq 2 -and $k[0] -eq "patrol_credit = $($c.want)" -and $k[1] -eq "patrol_keep = $($c.want)") ("got: " + ($k -join ' / '))
}
$ini = Render ([pscustomobject]@{ version = '1.9.5'; patrol = $true })
Ok 'the rest of commban.ini is untouched' ($ini -match '(?m)^\[commban\]$' -and $ini -match '(?m)^echo = on$' -and $ini -match '(?m)^server_key = phsk_test$')
Ok 'each patrol key once' ((Keys $ini).Count -eq 2)
# commban reads the leading number and holds it to 0..60000 (config.cpp clamp_int): '60s' would mean 60 ms, and 0 refuses every start
foreach ($cm in @([pscustomobject]@{ version = '1.9.7'; patrol = $true }), $null) {
    $v = @(((Render $cm) -split "`n") | Where-Object { $_ -match '^verify_ms' })
    Ok 'verify_ms is there once, a plain number from 30000 to 60000' ($v.Count -eq 1 -and $v[0] -match '^verify_ms = (\d+)$' -and [int]$Matches[1] -ge 30000 -and [int]$Matches[1] -le 60000) ("got: " + ($v -join ' / '))
}

Write-Host "test_patrolini: $pass passed, $fail failed"
if ($fail) { exit 1 }
