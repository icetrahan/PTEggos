# Behaviour test for the panel stop in start-evrima.ps1 (#5100): save over RCON, ask the game to exit, wait,
# and fall back to the kill only when it must, saying so. Runs the REAL lines lifted from the shipping wrapper.
# RCON is a local fake (a TcpListener in a runspace); "the game" is a throwaway child process.
#   powershell -NoProfile -ExecutionPolicy Bypass -File isles/evrima-windows-feathers/test_panelstop.ps1
$ErrorActionPreference = 'Stop'
$wrapper = Join-Path $PSScriptRoot 'start-evrima.ps1'
$lines = Get-Content $wrapper

function Lift([string]$from, [string]$to, [int]$dropLast) {
    $a = ($lines | Select-String -SimpleMatch $from | Select-Object -First 1).LineNumber
    if (-not $a) { throw "anchor not found: $from" }
    $b = ($lines[($a-1)..($lines.Count-1)] | Select-String -SimpleMatch $to | Select-Object -First 1).LineNumber
    if (-not $b) { throw "end anchor not found: $to" }
    return (($lines[($a-1)..($a+$b-2)] | Select-Object -SkipLast $dropLast) -join "`n")
}
$stopBlock = Lift '$stopVerb = ' '$script:stdinReader = $null' 1
$readerBlock = Lift '$script:stdinReader = $null' '$pos = 0' 1
$rconOn = Lift 'if ($cfg.RconEnabled -ne ' '$scalars = @{' 1
Write-Host "lifted: stop $(($stopBlock -split "`n").Count) lines, stdin $(($readerBlock -split "`n").Count), rcon-on $(($rconOn -split "`n").Count)`n"

$script:dbgLines = @()
function Dbg($m) { $script:dbgLines += $m }
Invoke-Expression $stopBlock

$pass = 0; $fail = 0
function Ok([string]$label, [bool]$cond, [string]$detail = '') {
    if ($cond) { $script:pass++; Write-Host "  ok   $label" } else { $script:fail++; Write-Host "  FAIL $label $detail" }
}

# A throwaway "game": a hidden PowerShell that sleeps. Killed by the fake RCON on `exit` (a clean exit) or by
# the wrapper's kill (a hard one); the fake records which.
function New-Game { Start-Process powershell -ArgumentList '-NoProfile', '-Command', 'Start-Sleep 600' -WindowStyle Hidden -PassThru }

# The fake RCON. mode: 'good' (Accepted, 'Game saved', exits the game on `exit`), 'stuck' (never exits),
# 'refuse' (rejects the login). A good game takes 3 s to exit, as a real shutdown does. Records every packet as op:payload.
function Start-FakeRcon([string]$mode, [int]$gamePid) {
    $l = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
    $l.Start()
    $port = ([Net.IPEndPoint]$l.LocalEndpoint).Port
    $log = [Collections.ArrayList]::Synchronized((New-Object Collections.ArrayList))
    $ps = [PowerShell]::Create()
    [void]$ps.AddScript({
        param($l, $mode, $gamePid, $log)
        $c = $l.AcceptTcpClient(); $s = $c.GetStream(); $buf = New-Object byte[] 4096
        while ($true) {
            $n = 0; try { $n = $s.Read($buf, 0, $buf.Length) } catch { break }
            if ($n -le 0) { break }
            $kind = $buf[0]
            if ($kind -eq 1) {
                [void]$log.Add('auth')
                $r = if ($mode -eq 'refuse') { 'Denied' } else { 'Accepted' }
                $b = [Text.Encoding]::UTF8.GetBytes($r); $s.Write($b, 0, $b.Length)
            } elseif ($kind -eq 2) {
                $op = $buf[1]; $payload = [Text.Encoding]::UTF8.GetString($buf, 2, [Math]::Max(0, $n - 3))
                [void]$log.Add(('0x{0:x2}:{1}' -f $op, $payload))
                if ($op -eq 0x50) { $b = [Text.Encoding]::UTF8.GetBytes('Game saved'); $s.Write($b, 0, $b.Length) }
                if ($op -eq 0x70 -and $payload -eq 'exit' -and $mode -eq 'good') {
                    Start-Sleep -Seconds 3; [void]$log.Add('game-exited-cleanly'); Stop-Process -Id $gamePid -Force
                }
            }
        }
        $c.Close(); $l.Stop()
    }).AddArgument($l).AddArgument($mode).AddArgument($gamePid).AddArgument($log)
    $h = $ps.BeginInvoke()
    return @{ port = $port; log = $log; ps = $ps; listener = $l }
}
function Stop-Fake($f) { try { $f.listener.Stop() } catch { }; $f.ps.Dispose() }

function Run-Stop($game, [int]$port, [int]$exitWait = 90) {
    $env:SERVER_PORT_2 = "$port"
    $script:cfg = @{ RconPassword = 'pw-for-test' }
    $script:multihome = '(all interfaces)'
    $script:stopExitWaitSec = $exitWait
    $script:dbgLines = @()
    $out = (Invoke-PanelStop $game 6>&1 | Out-String)
    $game.Refresh()
    return $out
}

Write-Host "1. RCON answers and the game exits: save first, then exit, no kill"
$g = New-Game; $f = Start-FakeRcon 'good' $g.Id
$out = Run-Stop $g $f.port
Ok '1a the packets were auth, save (0x50), exit (0x70 exit), in that order' (($f.log -join ',') -eq 'auth,0x50:,0x70:exit,game-exited-cleanly') ($f.log -join ',')
Ok '1b the console says the save reply' ($out -match '\(stop\) save: Game saved') $out
Ok '1c the console says it exited cleanly' ($out -match 'exited cleanly') $out
Ok '1d no kill was issued' (-not ($script:dbgLines -match 'hard kill')) ($script:dbgLines -join '|')
Ok '1e the game is gone' $g.HasExited
Stop-Fake $f

Write-Host "`n2. RCON answers but the game never exits: the kill, and it says so"
$g = New-Game; $f = Start-FakeRcon 'stuck' $g.Id
$out = Run-Stop $g $f.port 3
Ok '2a the save was still sent first' (($f.log | Select-Object -First 2) -join ',' -eq 'auth,0x50:') ($f.log -join ',')
Ok '2b the console names the timeout and the kill' ($out -match 'still running 3 s after exit was asked: hard kill') $out
Ok '2c the game is gone' $g.HasExited
Stop-Fake $f

Write-Host "`n3. RCON refuses the login: no save, the kill, and it says the game was NOT saved"
$g = New-Game; $f = Start-FakeRcon 'refuse' $g.Id
$out = Run-Stop $g $f.port
Ok '3a the console says NOT saved, hard kill' ($out -match 'was NOT saved, hard kill') $out
Ok '3b it names why' ($out -match 'login refused') $out
Ok '3c the game is gone' $g.HasExited
Stop-Fake $f

Write-Host "`n4. Nothing listens on the RCON port"
$g = New-Game
$probe = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0); $probe.Start(); $dead = ([Net.IPEndPoint]$probe.LocalEndpoint).Port; $probe.Stop()
$out = Run-Stop $g $dead
Ok '4a the console says NOT saved, hard kill' ($out -match 'was NOT saved, hard kill') $out
Ok '4b the game is gone' $g.HasExited

Write-Host "`n5. The stdin reader under a real pipe (what feathers writes to), in a separate powershell -File"
$tmp = Join-Path $env:TEMP ('ps_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmp | Out-Null
$child = Join-Path $tmp 'reader.ps1'
@(
    '$stopVerb = ''primal-stop'''
    $readerBlock
    '$seen = @(); $t0 = Get-Date'
    'while (((Get-Date) - $t0).TotalSeconds -lt 15) { $l = Read-PanelLine; if ($l) { $seen += $l; if ($l -eq $stopVerb) { break } }; Start-Sleep -Milliseconds 100 }'
    'Write-Host ("SEEN=" + ($seen -join "|"))'
) | Set-Content -Path $child -Encoding UTF8
$psi = New-Object Diagnostics.ProcessStartInfo 'powershell.exe', "-NoProfile -ExecutionPolicy Bypass -File `"$child`""
$psi.UseShellExecute = $false; $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true
$cp = [Diagnostics.Process]::Start($psi)
Start-Sleep -Seconds 2
$cp.StandardInput.WriteLine('say hello'); Start-Sleep -Milliseconds 400
$cp.StandardInput.WriteLine('primal-stop'); $cp.StandardInput.Flush()
$childOut = $cp.StandardOutput.ReadToEnd(); $cp.WaitForExit(20000) | Out-Null
Ok '5a the reader announced itself' ($childOut -match 'a panel stop \(primal-stop\) saves and exits') $childOut
Ok '5b both lines arrived, in order, while the loop kept running' ($childOut -match 'SEEN=say hello\|primal-stop') $childOut
Remove-Item $tmp -Recurse -Force

Write-Host "`n6. RCON is forced on, with a fresh random password, only when the owner left it off or unset"
function Run-RconOn($enabled, $pw) { $script:cfg = @{ RconEnabled = $enabled; RconPassword = $pw }; Invoke-Expression $rconOn 6>&1 | Out-Null; return $script:cfg }
$a = Run-RconOn 'False' 'ownerpw'
Ok '6a off: turned on' ($a.RconEnabled -eq 'True')
Ok '6b off: the owner password is not used, a 48-hex one is' ($a.RconPassword -ne 'ownerpw' -and $a.RconPassword -match '^[0-9a-f]{48}$') $a.RconPassword.Length
$b = Run-RconOn 'True' 'CHANGEME'
Ok '6c placeholder: replaced' ($b.RconPassword -match '^[0-9a-f]{48}$')
$c = Run-RconOn 'True' 'ownerpw'
Ok '6d on with a real password: left exactly as the owner set it' ($c.RconEnabled -eq 'True' -and $c.RconPassword -eq 'ownerpw')
$d1 = (Run-RconOn 'False' '').RconPassword; $d2 = (Run-RconOn 'False' '').RconPassword
Ok '6e two boots get two different passwords' ($d1 -ne $d2)

Write-Host "`n$pass passed, $fail failed"
if ($fail) { exit 1 } else { exit 0 }
