# Build a UDF 2.50 (Blu-ray style) ISO from a disc folder with Windows' IMAPI2.
# Usage: pwsh make_bd_iso.ps1 -Source <folder with BDMV> -Output <file.iso> [-Label NAME]
param(
    [Parameter(Mandatory)] [string] $Source,
    [Parameter(Mandatory)] [string] $Output,
    [string] $Label = "BDROM"
)
$ErrorActionPreference = 'Stop'

if (-not ('IsoStreamWriter' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
public static class IsoStreamWriter {
    public static void Save(object comStream, string path, long totalBytes) {
        IStream src = (IStream)comStream;
        byte[] buf = new byte[4 << 20];
        IntPtr pRead = Marshal.AllocHGlobal(sizeof(int));
        long done = 0, lastReport = 0;
        try {
            using (FileStream dst = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None, 1 << 20)) {
                while (true) {
                    src.Read(buf, buf.Length, pRead);
                    int n = Marshal.ReadInt32(pRead);
                    if (n <= 0) break;
                    dst.Write(buf, 0, n);
                    done += n;
                    if (done - lastReport >= (2L << 30)) {
                        lastReport = done;
                        Console.WriteLine("  {0:N1} / {1:N1} GB", done / 1e9, totalBytes / 1e9);
                    }
                }
            }
        } finally { Marshal.FreeHGlobal(pRead); }
    }
}
'@
}

$src = (Resolve-Path -LiteralPath $Source).Path
if (-not (Test-Path -LiteralPath (Join-Path $src 'BDMV'))) { throw "No BDMV folder in $src" }
if (Test-Path -LiteralPath $Output) { throw "Output exists, not overwriting: $Output" }

$fsi = New-Object -ComObject IMAPI2FS.MsftFileSystemImage
$fsi.FileSystemsToCreate = 4          # FsiFileSystemUDF only
$fsi.UDFRevision = 0x250              # UDF 2.50, as on BD-ROM
$fsi.VolumeName = $Label
$bytes = (Get-ChildItem -LiteralPath $src -Recurse -File | Measure-Object Length -Sum).Sum
# Room for the files plus metadata; IMAPI2 refuses to exceed FreeMediaBlocks.
$fsi.FreeMediaBlocks = [int]([math]::Ceiling($bytes / 2048) + 262144)
Write-Host "Adding $([math]::Round($bytes/1GB,1)) GB from $src"
$fsi.Root.AddTree($src, $false)
$result = $fsi.CreateResultImage()
$total = [int64]$result.TotalBlocks * $result.BlockSize
Write-Host "Writing $([math]::Round($total/1GB,1)) GB to $Output"
[IsoStreamWriter]::Save($result.ImageStream, $Output, $total)
Write-Host "Done."
