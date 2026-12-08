# Run the real BeamDisc client against a local server, open one disc by
# itself, and report from mpv's log what happened.
#   test_app.ps1 -Disc <library path or id> [-DvdStart menu|wholeDisc] [-Seconds 40]
param(
    [Parameter(Mandatory)] [string] $Disc,
    [string] $DvdStart = '',
    [int] $Seconds = 40,
    [string] $Server = '127.0.0.1:18080'
)
$exe = "$PSScriptRoot\..\..\client\build\windows\x64\runner\Release\beamdisc.exe"
$log = Join-Path $env:TEMP ("beamdisc-test-{0}.log" -f [guid]::NewGuid())
$env:BEAMDISC_SERVER = $Server
$env:BEAMDISC_AUTOPLAY = $Disc
$env:BEAMDISC_DVD_START = $DvdStart
$env:BEAMDISC_MPV_LOGFILE = $log
$p = Start-Process $exe -PassThru
Start-Sleep $Seconds
$alive = -not $p.HasExited
if ($alive) { Stop-Process -Id $p.Id -Force }
"app still running after $Seconds s: $alive (exit code: $(if ($alive) {'-'} else {$p.ExitCode}))"
if (-not (Test-Path $log)) { "no mpv log written"; return }
$l = Get-Content $log
$pick = { param($re) $l | Select-String -Pattern $re | ForEach-Object { $_.Line.Trim() } }
& $pick '(DVD|Blu-ray) ISO image detected' | Select-Object -First 1
& $pick 'Run command: discnav' | ForEach-Object { ($_ -replace '^.*args=\[', 'discnav [') } | Select-Object -First 6
& $pick 'VO: \[' | Select-Object -First 1
& $pick 'BD-J|bdj.*(started|loaded|Exception)|Java' | Select-Object -First 4
& $pick '\] (e|f): |\[(error|fatal)\]|Exception' | Select-Object -First 6
"log: $log ($($l.Count) lines)"
