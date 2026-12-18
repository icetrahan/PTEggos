# Behaviour test for browserMapLabel - the Map text the game's server list shows.
# Runs the WHOLE shipping wrapper in its render-only mode, once per case, against a
# local stand-in for the plane's /v1/boot-config, and reads the Game.ini the game reads.
#   powershell -NoProfile -ExecutionPolicy Bypass -File isles/evrima-windows-feathers/test_maplabel.ps1
#   ... -Wrapper <path> -Templates <dir>   judges another copy (an older commit, a mutant)
param(
    [string]$Wrapper = (Join-Path $PSScriptRoot 'start-evrima.ps1'),
    [string]$Templates = $PSScriptRoot
)
$ErrorActionPreference = 'Stop'
$Wrapper = (Resolve-Path -LiteralPath $Wrapper).Path
Write-Host "wrapper under test: $Wrapper`n"

$KEY  = 'phsk_' + ('0' * 48)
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
$planeUp   = "http://localhost:$port"
$planeDown = 'http://localhost:1'

$work = Join-Path $env:TEMP ('rs_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $work | Out-Null

function New-Volume {
    $v = Join-Path $work ([guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path (Join-Path $v '_primal') -Force | Out-Null
    foreach ($t in @('Game.ini.tmpl', 'Engine.ini.tmpl')) { Copy-Item (Join-Path $Templates $t) (Join-Path $v "_primal\$t") }
    return $v
}
function GamePath([string]$vol) { return (Join-Path $vol 'server\TheIsle\Saved\Config\WindowsServer\Game.ini') }

# $ss = the plane's server_settings for this boot (a hashtable), or $null for "the plane is unreachable".
function Boot([string]$vol, $ss) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName               = (Get-Process -Id $PID).Path
    $psi.Arguments              = "-NoProfile -ExecutionPolicy Bypass -File `"$Wrapper`""
    $psi.WorkingDirectory       = $vol
    $psi.UseShellExecute        = $false
    $psi.CreateNoWindow         = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true
    $psi.EnvironmentVariables['PHSK_KEY']           = $KEY
    $psi.EnvironmentVariables['ENABLE_PRIMAL_MOD']  = '1'
    $psi.EnvironmentVariables['PRIMAL_RENDER_ONLY'] = '1'
    $psi.EnvironmentVariables['AUTO_UPDATE']        = '0'
    $psi.EnvironmentVariables['PRIMAL_DATA_BASE']   = $(if ($null -ne $ss) { $planeUp } else { $planeDown })
    $p    = [System.Diagnostics.Process]::Start($psi)
    $outT = $p.StandardOutput.ReadToEndAsync()
    $errT = $p.StandardError.ReadToEndAsync()
    if ($null -ne $ss) {
        $ctxT = $listener.GetContextAsync()
        if (-not $ctxT.Wait(60000)) { try { $p.Kill() } catch {}; throw 'the wrapper never asked for /v1/boot-config' }
        $ctx  = $ctxT.Result
        $s    = @{ serverName = 'RS-TEST' }
        foreach ($k in $ss.Keys) { $s[$k] = $ss[$k] }
        $body = @{
            serverId = 9999; scope = @{}; updatedAt = '2026-01-01T00:00:00.000Z'; clamped = @()
            config   = @{ server_settings = $s; mod_settings = @{} }
        } | ConvertTo-Json -Depth 8
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
        $ctx.Response.ContentType = 'application/json'
        $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
        $ctx.Response.Close()
    }
    if (-not $p.WaitForExit(120000)) { try { $p.Kill() } catch {}; throw 'the wrapper did not finish its render-only run' }
    $gi = ''
    if (Test-Path -LiteralPath (GamePath $vol)) { $gi = [System.IO.File]::ReadAllText((GamePath $vol)) }
    return @{ Exit = $p.ExitCode; Out = $outT.Result; Err = $errT.Result; Game = $gi }
}

function Lines([string]$gi, [string]$key) { return @($gi -split "`r?`n" | Where-Object { $_ -match ('^\s*' + [regex]::Escape($key) + '\s*=') }) }
function One([string]$gi, [string]$key) { $l = @(Lines $gi $key); if ($l.Count -eq 1) { return $l[0].Trim() } return ($l -join ' | ') }

try {
    Write-Host 'browserMapLabel - off is exactly today'
    $off = Boot (New-Volume) @{ mapName = 'Gateway' }
    Check 'the render-only run exits 0' ($off.Exit -eq 0) "exit=$($off.Exit) err=$($off.Err)"
    Check 'no label => MapName=Gateway' ((One $off.Game 'MapName') -ceq 'MapName=Gateway') (One $off.Game 'MapName')
    $r = Boot (New-Volume) @{ mapName = 'Gateway'; browserMapLabel = '' }
    Check 'empty label => MapName=Gateway' ((One $r.Game 'MapName') -ceq 'MapName=Gateway') (One $r.Game 'MapName')

    Write-Host 'browserMapLabel - on'
    foreach ($good in 'PrimalHosted', 'Gateway (PH)') {
        $r = Boot (New-Volume) @{ mapName = 'Gateway'; browserMapLabel = $good }
        Check "'$good' reaches MapName" ((One $r.Game 'MapName') -ceq "MapName=$good") (One $r.Game 'MapName')
        Check '...and the boot says so' ($r.Out -match 'server list Map text') ''
    }

    Write-Host 'browserMapLabel - refused or ignored, and said'
    foreach ($bad in "Primal`nServerPassword=x", ('A' * 33), 'Gate|way', '[x]', 5) {
        $r = Boot (New-Volume) @{ mapName = 'Gateway'; browserMapLabel = $bad }
        Check "bad label ($($bad -replace '\s', '_')) => MapName=Gateway, said" ((One $r.Game 'MapName') -ceq 'MapName=Gateway' -and $r.Out -match 'browserMapLabel REFUSED') (One $r.Game 'MapName')
    }
    $r = Boot (New-Volume) @{ mapName = 'Isla_Spiro'; browserMapLabel = 'PrimalHosted' }
    Check 'another map keeps its own name, said' ((One $r.Game 'MapName') -ceq 'MapName=Isla_Spiro' -and $r.Out -match 'browserMapLabel IGNORED') (One $r.Game 'MapName')

    Write-Host 'browserMapLabel - the launch line names the map'
    $launch = @(Get-Content -LiteralPath $Wrapper | Where-Object { $_ -match '^\s*& \$exe ' })
    Check 'every game launch names Gateway' ($launch.Count -ge 1 -and @($launch | Where-Object { $_ -notmatch '"/Game/TheIsle/Maps/Game/Gateway/Gateway\?' }).Count -eq 0) "$($launch.Count) launch line(s)"
} finally {
    $listener.Stop()
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}

Write-Host "`n$pass passed, $fail failed"
if ($fail) { exit 1 }
