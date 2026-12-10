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

function Read-Sha256([string] $Path) {
    $algorithm = [System.Security.Cryptography.SHA256]::Create()
    $stream = [System.IO.File]::OpenRead($Path)
    try {
        return [System.BitConverter]::ToString($algorithm.ComputeHash($stream)).Replace('-', '').ToLowerInvariant()
    }
    finally {
        $stream.Dispose()
        $algorithm.Dispose()
    }
}
$ProgressPreference = 'SilentlyContinue'

# Upstream retains its last build of the month longer than daily builds.
$tag = 'autobuild-2026-11-30-12-45'
$version = 'n8.1.3-1018-g945159fc5b'
$sourceRevision = '945159fc5b'
$builds = @{
    x64 = @{
        Platform = 'win64'
        Sha256 = 'ee25bbe9f737686b2184ff119cada3f3db3371e73d9a5839c63feaee84537d4e'
    }
    arm64 = @{
        Platform = 'winarm64'
        Sha256 = 'dde12c5d3b03a9c1d6aa1084fd792f3071da7009b4b518e51c34e5cddaaee503'
    }
}
$build = $builds[$Arch]
$name = "ffmpeg-$version-$($build.Platform)-lgpl-shared-8.1"
$distribution = "https://github.com/FFmpeg-Builds/FFmpeg-Builds/releases/tag/$tag"
$archiveUrl = "https://github.com/FFmpeg-Builds/FFmpeg-Builds/releases/download/$tag/$name.zip"
$gplUrl = "https://raw.githubusercontent.com/FFmpeg/FFmpeg/$sourceRevision/COPYING.GPLv3"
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
    if ((Read-Sha256 $archive) -ne $build.Sha256) {
        throw "The archive for FFmpeg $Arch does not match its pinned SHA-256."
    }
    Invoke-WebRequest -UseBasicParsing -Uri $gplUrl -OutFile $gpl
    if ((Read-Sha256 $gpl) -ne $gplHash) {
        throw 'The FFmpeg GPL license text does not match its pinned SHA-256.'
    }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::ExtractToDirectory($archive, $scratch)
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

FFmpeg source: https://github.com/FFmpeg/FFmpeg/tree/$sourceRevision
Build scripts and dependency recipes: https://github.com/FFmpeg-Builds/FFmpeg-Builds/tree/$tag
Upstream binary distribution: $distribution
"@
    Set-Content -LiteralPath $stamp -Encoding Ascii -Value $build.Sha256
}
finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
