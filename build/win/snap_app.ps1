# Start the BeamDisc client (optionally opening a disc), wait, screenshot
# its window to a PNG, then close it.
#   snap_app.ps1 -Out shot.png [-Disc <path or id>] [-DvdStart menu|wholeDisc] [-Seconds 20]
param(
    [Parameter(Mandatory)] [string] $Out,
    [string] $Disc = '',
    [string] $DvdStart = '',
    [int] $Seconds = 20,
    [string] $Server = '127.0.0.1:18080'
)
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class Win {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
}
'@
[Win]::SetProcessDPIAware() | Out-Null
$env:BEAMDISC_SERVER = $Server
$env:BEAMDISC_AUTOPLAY = $Disc
$env:BEAMDISC_DVD_START = $DvdStart
$env:BEAMDISC_MPV_LOGFILE = ''
$p = Start-Process "$PSScriptRoot\..\..\client\build\windows\x64\runner\Release\beamdisc.exe" -PassThru
Start-Sleep $Seconds
$p.Refresh()
$h = $p.MainWindowHandle
if ($h -eq [IntPtr]::Zero) { "no window"; Stop-Process -Id $p.Id -Force; return }
[Win]::ShowWindow($h, 9) | Out-Null   # restore
[Win]::SetForegroundWindow($h) | Out-Null
Start-Sleep -Milliseconds 700
$r = New-Object Win+RECT
[Win]::GetWindowRect($h, [ref]$r) | Out-Null
$w = $r.R - $r.L; $hgt = $r.B - $r.T
$bmp = New-Object System.Drawing.Bitmap $w, $hgt
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen($r.L, $r.T, 0, 0, $bmp.Size)
$bmp.Save($Out, [System.Drawing.Imaging.ImageFormat]::Png)
$g.Dispose(); $bmp.Dispose()
Stop-Process -Id $p.Id -Force
"saved $Out ($w x $hgt)"
