# A broken answer of our service at a server's start never costs it its settings: both Windows wrappers go back to the
# last good copy, keep that copy, and say so.
# Runs the WHOLE wrapper in its render-only mode against a local stand-in for GET /v1/boot-config, once per answer, and
# reads the Game.ini the game reads.
#   powershell -NoProfile -ExecutionPolicy Bypass -File isles/test_bad_answers.ps1 -Edition evrima
#   powershell -NoProfile -ExecutionPolicy Bypass -File isles/test_bad_answers.ps1 -Edition legacy
#   ... -Wrapper <path>   judges another copy (an older commit)
param(
    [Parameter(Mandatory = $true)][ValidateSet('evrima', 'legacy')][string]$Edition,
    [string]$Wrapper = ''
)
$ErrorActionPreference = 'Stop'
$dir = Join-Path $PSScriptRoot "$Edition-windows-feathers"
if (-not $Wrapper) { $Wrapper = Join-Path $dir "start-$Edition.ps1" }
$Wrapper = (Resolve-Path -LiteralPath $Wrapper).Path
Write-Host "wrapper under test: $Wrapper`n"

$key      = 'phsk_' + ('0' * 48)
$adminKey = @{ evrima = 'AdminsSteamIDs'; legacy = 'ServerAdmins' }[$Edition]
$A, $B, $EGG = '76500000000000001', '76500000000000002', '76500000000000009'   # made up; $EGG is the egg variable's
$pass = 0; $fail = 0
function Check([string]$name, [bool]$cond, [string]$detail = '') {
    if ($cond) { $script:pass++; Write-Host "  ok   $name" } else { $script:fail++; Write-Host "  FAIL $name  $detail" }
}

$listener = $null
foreach ($try in 1..20) {
    $port = Get-Random -Minimum 20000 -Maximum 60000
    $listener = New-Object System.Net.HttpListener
    $listener.Prefixes.Add("http://localhost:$port/")
    try { $listener.Start(); break } catch { $listener = $null }
}
if (-not $listener) { throw 'could not open a local listener' }

$vol = Join-Path $env:TEMP ('ba_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path (Join-Path $vol '_primal'), (Join-Path $vol 'server') -Force | Out-Null
if ($Edition -eq 'evrima') { foreach ($t in 'Game.ini.tmpl', 'Engine.ini.tmpl') { Copy-Item (Join-Path $dir $t) (Join-Path $vol "_primal\$t") } }
$cache = Join-Path $vol '_primal\boot-config.cache.json'

function Config($admins) {
    return @{ serverId = 9999; scope = @{}; updatedAt = '2026-01-01T00:00:00.000Z'; clamped = @()
              config = @{ server_settings = @{ serverName = 'BAD-ANSWERS'; maxPlayers = 77; adminSteamIds = @($admins) }; mod_settings = @{} } } | ConvertTo-Json -Depth 8
}
# One start of the server. $status 0 = nobody answers.
function Boot([int]$status, [string]$type, [string]$body) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell'
    $psi.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Wrapper`""
    $psi.WorkingDirectory = $vol
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    foreach ($kv in @{ PHSK_KEY = $key; PRIMAL_RENDER_ONLY = '1'; AUTO_UPDATE = '0'; ENABLE_PRIMAL_MOD = '1'; ADMIN_STEAM_IDS = $EGG; MAX_PLAYERS = '33'
                       PRIMAL_DATA_BASE = $(if ($status) { "http://localhost:$port" } else { 'http://localhost:1' }) }.GetEnumerator()) { $psi.EnvironmentVariables[$kv.Key] = $kv.Value }
    $p = [System.Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    if ($status) {
        $t = $listener.GetContextAsync()
        if (-not $t.Wait(180000)) { try { $p.Kill() } catch {}; throw 'the wrapper never asked for /v1/boot-config' }
        $c = $t.Result
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
        $c.Response.StatusCode = $status; $c.Response.ContentType = $type
        $c.Response.OutputStream.Write($bytes, 0, $bytes.Length); $c.Response.Close()
    }
    if (-not $p.WaitForExit(300000)) { try { $p.Kill() } catch {}; throw 'the wrapper did not finish its render-only run' }
    $gi = Join-Path $vol 'server\TheIsle\Saved\Config\WindowsServer\Game.ini'
    $ini = if (Test-Path -LiteralPath $gi) { [System.IO.File]::ReadAllText($gi) } else { '' }
    $admins = @($ini -split "`r?`n" | Where-Object { $_ -match "^\s*$adminKey\s*=\s*(\d+)" } | ForEach-Object { ($_ -split '=')[1].Trim() }) -join ','
    return @{ Exit = $p.ExitCode; Out = $o.Result; Err = $e.Result; Admins = $admins; Players = $(if ($ini -match 'MaxPlayer(?:s|Count)\s*=\s*(\d+)') { $Matches[1] } else { '?' }) }
}

try {
    $r = Boot 200 'application/json' (Config $A, $B)
    Check 'a good answer: both admins and the slots are in Game.ini' ($r.Exit -eq 0 -and $r.Admins -eq "$A,$B" -and $r.Players -eq '77') "exit=$($r.Exit) admins=$($r.Admins) players=$($r.Players) $($r.Err)"
    $good = [System.IO.File]::ReadAllText($cache)

    $cut = (Config $A, $B); $cut = $cut.Substring(0, [int]($cut.Length / 2))
    foreach ($case in @(
        @('an error page with status 200', 200, 'text/html', "<!DOCTYPE html>`n<html><body>502 Bad Gateway</body></html>"),
        @('an error page that is also XML', 200, 'text/xml', '<html><body>502 Bad Gateway</body></html>'),
        @('an empty answer', 200, 'application/json', ''),
        @('half an answer', 200, 'application/json', $cut),
        @('an error as JSON with status 200', 200, 'application/json', '{"error":"unauthorized"}'),
        @('a list instead of a config', 200, 'application/json', '[]'),
        @('a config without settings', 200, 'application/json', '{"serverId":9999,"config":{}}'),
        @('status 503', 503, 'application/json', '{"error":"x"}'))) {
        $r = Boot $case[1] $case[2] $case[3]
        Check "$($case[0]): admins and slots stay" ($r.Exit -eq 0 -and $r.Admins -eq "$A,$B" -and $r.Players -eq '77') "exit=$($r.Exit) admins=$($r.Admins) players=$($r.Players)"
        Check '...the last good copy stays' ([System.IO.File]::ReadAllText($cache) -ceq $good) ''
        Check '...and the log says why' ($r.Out -match 'RENDERING FROM CACHE' -and ($case[1] -ne 200 -or $r.Out -match 'reason: the answer is not a config')) ''
        [System.IO.File]::WriteAllText($cache, $good)
    }

    $r = Boot 200 'application/json' (Config $B)
    Check 'the next good answer counts again' ($r.Admins -eq $B) $r.Admins

    [System.IO.File]::WriteAllText($cache, '"<html>502 Bad Gateway</html>"')
    $r = Boot 0 '' ''
    Check 'a copy that holds an error page is not taken for a config' ($r.Out -match 'CACHE PRESENT BUT UNREADABLE') ''
} finally {
    $listener.Stop()
    Remove-Item -LiteralPath $vol -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "`n$pass passed, $fail failed"
exit $(if ($fail) { 1 } else { 0 })
