# Copies the architecture-specific LGPL tools into an app's ffmpeg directory.
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('x64', 'arm64')]
    [string] $Arch,

    [Parameter(Mandatory)]
    [string] $Output
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$tag = 'autobuild-2026-12-04-12-45'
$version = 'n8.1.4-3-gdda796fddf'
$builds = @{
    x64 = @{
        Platform = 'win64'
        Sha256 = 'b5b8b170e1f682e5e6da8a759cfd36d542cb910c233145a2f555da635d9540df'
    }
    arm64 = @{
        Platform = 'winarm64'
        Sha256 = 'f8ef41b06f329ee35ba42ce8375ccc1cf17144a9a954b19e7d07048cb89a7f11'
    }
}
$build = $builds[$Arch]
$name = "ffmpeg-$version-$($build.Platform)-lgpl-shared-8.1"
$distribution = "https://github.com/FFmpeg-Builds/FFmpeg-Builds/releases/tag/$tag"
$archiveUrl = "https://github.com/FFmpeg-Builds/FFmpeg-Builds/releases/download/$tag/$name.zip"
$gplUrl = 'https://raw.githubusercontent.com/FFmpeg/FFmpeg/dda796fddf/COPYING.GPLv3'
$gplHash = '8ceb4b9ee5adedde47b31e975c1d90c73ad27b6b165a1dcd80c7c545eb65b903'

$destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Output)
$stamp = Join-Path $destination 'Bardo-FFmpeg-build.txt'
$binaries = @(
    'ffmpeg.exe', 'ffprobe.exe',
    'avcodec-62.dll', 'avdevice-62.dll', 'avfilter-11.dll', 'avformat-62.dll',
    'avutil-60.dll', 'swresample-6.dll', 'swscale-9.dll'
)
$required = $binaries + @('LICENSE.txt', 'COPYING.GPLv3', 'Bardo-FFmpeg-sources.txt')
$missing = $required | Where-Object { -not (Test-Path -LiteralPath (Join-Path $destination $_) -PathType Leaf) }
if (-not $missing -and (Test-Path -LiteralPath $stamp -PathType Leaf) -and (Get-Content -LiteralPath $stamp -Raw).Trim() -eq $build.Sha256) {
    return
}

$scratch = Join-Path ([System.IO.Path]::GetTempPath()) "bardo-ffmpeg-$([Guid]::NewGuid())"
New-Item -Path $scratch -ItemType Directory | Out-Null
try {
    $archive = Join-Path $scratch 'ffmpeg.zip'
    $gpl = Join-Path $scratch 'COPYING.GPLv3'
    Invoke-WebRequest -UseBasicParsing -Uri $archiveUrl -OutFile $archive
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $build.Sha256) {
        throw "The archive for FFmpeg $Arch does not match its pinned SHA-256."
    }
    Invoke-WebRequest -UseBasicParsing -Uri $gplUrl -OutFile $gpl
    if ((Get-FileHash -LiteralPath $gpl -Algorithm SHA256).Hash -ne $gplHash) {
        throw 'The FFmpeg GPL license text does not match its pinned SHA-256.'
    }

    Expand-Archive -LiteralPath $archive -DestinationPath $scratch
    $package = Join-Path $scratch $name
    $bin = Join-Path $package 'bin'
    New-Item -Path $destination -ItemType Directory -Force | Out-Null
    if (Test-Path -LiteralPath $stamp -PathType Leaf) { Remove-Item -LiteralPath $stamp }
    foreach ($binary in $binaries) {
        Copy-Item -LiteralPath (Join-Path $bin $binary) -Destination $destination -Force
    }
    Copy-Item -LiteralPath (Join-Path $package 'LICENSE.txt') -Destination $destination -Force
    Copy-Item -LiteralPath $gpl -Destination $destination -Force
    Set-Content -LiteralPath (Join-Path $destination 'Bardo-FFmpeg-sources.txt') -Encoding Ascii -Value @"
Bardo starts FFmpeg and FFprobe as separate programs for audio conversion.
Copyright (c) 2000-2026 the FFmpeg developers.
This LGPL version 3 build uses shared FFmpeg libraries. See LICENSE.txt and COPYING.GPLv3.

FFmpeg source: https://github.com/FFmpeg/FFmpeg/tree/dda796fddf
Build scripts and dependency recipes: https://github.com/FFmpeg-Builds/FFmpeg-Builds/tree/$tag
Upstream binary distribution: $distribution
"@
    Set-Content -LiteralPath $stamp -Encoding Ascii -Value $build.Sha256
}
finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
