# Run as the Windows desktop user, beside MyteamVideoHost.cs and a verified FFmpeg executable.
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$target = Join-Path $env:USERPROFILE 'MyteamVideo'
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (Test-Path $target) { throw "Destination exists, no files changed: $target" }
if ((Get-FileHash .\ffmpeg.exe).Hash -ne '2CE797A0F88D7F067180338FB227F7B1928EA727BD9A4D7A1D022F7C52AF71A3') {
    throw 'Expected verified Gyan FFmpeg 7.1 essentials x64.'
}
& $csc /nologo /codepage:65001 /optimize+ /platform:x64 /target:winexe /reference:System.Windows.Forms.dll /reference:System.Drawing.dll MyteamVideoHost.cs
if ($LASTEXITCODE) { throw 'Host compilation failed' }
New-Item -ItemType Directory -Path $target | Out-Null
Copy-Item .\MyteamVideoHost.exe,.\ffmpeg.exe -Destination $target
Get-ChildItem $target | Select Name,Length
