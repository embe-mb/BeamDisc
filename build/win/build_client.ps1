# Build the BeamDisc Windows client with the patched libmpv.
# Flutter and MSYS2 come from tools\flutter and tools\msys64 if present,
# otherwise Flutter from PATH and MSYS2 from $env:MSYS2_ROOT (default C:\msys64).
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot)
if (Test-Path "$root\tools\flutter\bin") { $env:PATH = "$root\tools\flutter\bin;$env:PATH" }
# A stray quote in PATH stops Microsoft's own compiler scripts.
$env:PATH = $env:PATH.Replace('"', '')
$msys = if (Test-Path "$root\tools\msys64") { "$root\tools\msys64" } elseif ($env:MSYS2_ROOT) { $env:MSYS2_ROOT } else { 'C:\msys64' }
Push-Location "$root\client"
try {
    # A TMDB API key for looking films up, if build\tmdb_key.txt has one
    # (that file stays out of git). Without it, users enter their own in Settings.
    $keyFile = "$root\build\tmdb_key.txt"
    $define = @()
    if (Test-Path $keyFile) { $k = (Get-Content $keyFile -Raw).Trim(); if ($k) { $define = @("--dart-define=TMDB_API_KEY=$k") } }
    flutter build windows --release @define
    if ($LASTEXITCODE) { throw "flutter build failed" }
} finally { Pop-Location }
$out = "$root\client\build\windows\x64\runner\Release"
$env:MSYSTEM = 'UCRT64'; $env:CHERE_INVOKING = '1'
$script = "$root\build\win\bundle_libmpv.sh".Replace('\', '/')
$dest = $out.Replace('\', '/')
& "$msys\usr\bin\bash.exe" -lc "bash `"`$(cygpath -u '$script')`" `"`$(cygpath -u '$dest')`""
if ($LASTEXITCODE) { throw "bundling libmpv failed" }
# Microsoft's C++ runtime, which the app and its plugins need and not every
# PC has: beside the app, as Microsoft allows.
$vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -property installationPath
$crt = Get-ChildItem "$vs\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" -Directory | Sort-Object { [version]$_.Parent.Parent.Name } | Select-Object -Last 1
if (-not $crt) { throw "no Visual C++ runtime in $vs" }
foreach ($f in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') { Copy-Item "$($crt.FullName)\$f" $out -Force }
# Comes with ANGLE, but nothing uses it, and it needs a debug runtime.
Remove-Item "$out\zlib.dll" -ErrorAction SilentlyContinue
& "$msys\usr\bin\bash.exe" -lc "bash `"`$(cygpath -u '$("$root\build\win\check_dlls.sh".Replace('\', '/'))')`" `"`$(cygpath -u '$dest')`""
if ($LASTEXITCODE) { throw "the app would not start on every PC" }
"client: $out\beamdisc.exe"
