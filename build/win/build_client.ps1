# Build the BeamDisc Windows client with the patched libmpv.
# Flutter and MSYS2 come from tools\flutter and tools\msys64 if present,
# otherwise Flutter from PATH and MSYS2 from $env:MSYS2_ROOT (default C:\msys64).
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot)
if (Test-Path "$root\tools\flutter\bin") { $env:PATH = "$root\tools\flutter\bin;$env:PATH" }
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
"client: $out\beamdisc.exe"
