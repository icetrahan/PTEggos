# #4744 - Hold-Sky, the player's half of always day / always night. Runs the REAL function out of start-legacy.ps1
# in an empty folder with a clock we move ourselves, then breaks it five ways and expects each break to be seen.
#   powershell -NoProfile -ExecutionPolicy Bypass -File test_hold_sky.ps1
$ErrorActionPreference = 'Stop'
$src = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'start-legacy.ps1'))
$ast = [Management.Automation.Language.Parser]::ParseInput($src, [ref]$null, [ref]$null)
$fn = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Hold-Sky' }, $true))
if ($fn.Count -ne 1) { Write-Host "FAIL Hold-Sky found $($fn.Count) times"; exit 1 }
$loop = $src.Substring($src.IndexOf('while (-not $proc.HasExited)')); $loop = $loop.Substring(0, $loop.IndexOf('Start-Sleep'))

function Test-Sky([string]$body, [string]$loopText) {
    $script:bad = New-Object System.Collections.Generic.List[string]; $script:said = New-Object System.Collections.Generic.List[string]
    function Get-Date { $script:now }
    function Write-Host { param($m) $script:said.Add("$m") }
    . ([scriptblock]::Create($body))
    $primalDir = Join-Path ([IO.Path]::GetTempPath()) ('holdsky_' + [guid]::NewGuid().ToString('N')); New-Item -ItemType Directory $primalDir | Out-Null
    $f = Join-Path $primalDir 'legacy_commands.txt'
    function Reset($v) { $script:cfg = @{ DayNight = $v }; $script:now = [datetime]'2026-01-01'; $script:skyNext = [datetime]::MinValue; $script:skyTick = 0; $script:skyWait = 0; $script:said.Clear(); Remove-Item "$primalDir\*" -Force }
    # one minute of the supervise loop (it comes by every 750 ms); the mod takes the command at once
    function Minute([bool]$modTakes = $true) { $got = @(); for ($i = 0; $i -lt 80; $i++) { Hold-Sky; if ($modTakes -and (Test-Path $f)) { $got += [IO.File]::ReadAllText($f).Trim(); Remove-Item $f }; $script:now = $script:now.AddMilliseconds(750) }; , $got }
    function Is($cond, $what) { if (-not $cond) { $script:bad.Add($what) } }
    try {
        Reset 'day';   $g = Minute; Is (($g -join '|') -eq 'time 12:01|time 12:00|time 12:01|time 12:00') "day: a minute gives four commands, noon and a minute past in turn (got $($g -join '|'))"
        Reset 'night'; $g = Minute; Is (($g -join '|') -eq 'time 0:01|time 0:00|time 0:01|time 0:00') "night: the same around midnight (got $($g -join '|'))"
        Reset '';      $g = Minute; Is ($g.Count -eq 0 -and @(Get-ChildItem $primalDir).Count -eq 0 -and $script:said.Count -eq 0) 'a server that did not choose: no command, no file, no line'
        Reset 'day';   [IO.File]::WriteAllText($f, 'kick somebody'); [void](Minute $false); Is ([IO.File]::ReadAllText($f) -eq 'kick somebody') 'a command that is waiting is left alone'
        Is ($script:said.Count -eq 0) 'one minute of waiting is not reported yet'
        for ($m = 0; $m -lt 4; $m++) { [void](Minute $false) }
        Is (@($script:said | Where-Object { $_ -like '*taken no command*' }).Count -eq 1) 'a mod that takes nothing is reported, once'
        Remove-Item $f; $g = Minute; Is ($g.Count -gt 0 -and @($script:said | Where-Object { $_ -like '*takes commands again*' }).Count -eq 1) 'and it goes on, and says so, when the mod is back'
        Is (@(Get-ChildItem $primalDir -Filter '*.sky').Count -eq 0) 'no half-written file stays behind'
        Is ($loopText -match '(?m)^\s*Hold-Sky\s*$') 'the supervise loop calls it'
    } finally { Remove-Item $primalDir -Recurse -Force }
    , $script:bad
}

$body = $fn[0].Extent.Text; $fail = 0
$r = Test-Sky $body $loop
if ($r.Count) { $fail++; Write-Output 'FAIL the script as it is:'; $r | ForEach-Object { Write-Output "     $_" } } else { Write-Output 'ok   the script as it is: 9 checks' }
$breaks = @(
    @('the clock never changes', '$script:skyTick = 1 - $script:skyTick', '$script:skyTick = 0'),
    @('it runs on every server', "`$cfg.DayNight -eq '' -or ", ''),
    @('it does not wait 15 seconds', 'AddSeconds(15)', 'AddSeconds(0)'),
    @('night gets noon', "{ '0' }", "{ '12' }"),
    @('it replaces a waiting command', 'if (Test-Path -LiteralPath $cmdFile)', 'if ((Remove-Item $cmdFile -ErrorAction SilentlyContinue))')
)
foreach ($b in $breaks) {
    if (($body.Split(@($b[1]), [StringSplitOptions]::None).Count - 1) -ne 1) { $fail++; Write-Output "FAIL the break '$($b[0])' does not find its text once"; continue }
    if ((Test-Sky $body.Replace($b[1], $b[2]) $loop).Count) { Write-Output "ok   seen: $($b[0])" } else { $fail++; Write-Output "FAIL not seen: $($b[0])" }
}
if ((Test-Sky $body ($loop -replace 'Hold-Sky', '')).Count) { Write-Output 'ok   seen: the loop does not call it' } else { $fail++; Write-Output 'FAIL not seen: the loop does not call it' }
if ($fail) { Write-Output "RED: $fail"; exit 1 }
Write-Output 'GREEN'
