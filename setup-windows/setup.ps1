[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$release = if ($env:OCTAVE_RUNTIME_RELEASE) { $env:OCTAVE_RUNTIME_RELEASE } else { 'latest' }
$repository = if ($env:OCTAVE_RUNTIME_REPOSITORY) { $env:OCTAVE_RUNTIME_REPOSITORY } else { 'precise-simulation/octave-minimal-runtime' }
$expectedSha256 = if ($env:OCTAVE_RUNTIME_EXPECTED_SHA256) { $env:OCTAVE_RUNTIME_EXPECTED_SHA256.Trim() } else { '' }
$downloadBaseUrl = if ($env:OCTAVE_RUNTIME_BASE_URL) { $env:OCTAVE_RUNTIME_BASE_URL.Trim() } else { '' }

if ($release -ne 'latest' -and $release -notmatch '^[A-Za-z0-9._-]+$') {
    throw "Invalid release tag: $release"
}
if ($repository -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
    throw "Invalid repository: $repository"
}
if ($expectedSha256 -and $expectedSha256 -notmatch '^[A-Fa-f0-9]{64}$') {
    throw 'expected-sha256 must be a 64-character hexadecimal SHA-256'
}
if ($env:OS -ne 'Windows_NT') {
    throw 'The minimal Windows runner supports Windows x64 only'
}
if ([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne [System.Runtime.InteropServices.Architecture]::X64) {
    throw 'The minimal Windows runner supports Windows x64 only'
}
if (-not $env:RUNNER_TEMP -or -not $env:GITHUB_ENV -or -not $env:GITHUB_PATH -or -not $env:GITHUB_OUTPUT) {
    throw 'RUNNER_TEMP, GITHUB_ENV, GITHUB_PATH, and GITHUB_OUTPUT must be set'
}

if ($downloadBaseUrl) {
    if ($downloadBaseUrl -notmatch '^(https|file)://') {
        throw 'download-base-url must use https:// or file://'
    }
    $baseUrl = $downloadBaseUrl.TrimEnd('/')
} else {
    $releasePath = if ($release -eq 'latest') { 'latest/download' } else { "download/$release" }
    $baseUrl = "https://github.com/$repository/releases/$releasePath"
}

$downloadDir = Join-Path $env:RUNNER_TEMP 'featool-octave-download'
$runtimeRoot = Join-Path $env:RUNNER_TEMP 'featool-octave-runtime'
$shimDir = Join-Path $env:RUNNER_TEMP 'featool-octave-bin'
foreach ($path in @($downloadDir, $runtimeRoot, $shimDir)) {
    if (Test-Path -LiteralPath $path) {
        Remove-Item -LiteralPath $path -Recurse -Force
    }
    New-Item -ItemType Directory -Path $path -Force | Out-Null
}

function Get-AssetUri([string]$AssetName) {
    return [Uri]::new("$baseUrl/$AssetName")
}

function Receive-Asset([string]$AssetName, [string]$Destination) {
    $uri = Get-AssetUri $AssetName
    if ($uri.Scheme -eq 'file') {
        if (-not (Test-Path -LiteralPath $uri.LocalPath -PathType Leaf)) {
            throw "Release asset not found: $($uri.LocalPath)"
        }
        Copy-Item -LiteralPath $uri.LocalPath -Destination $Destination -Force
        return
    }
    Invoke-WebRequest -Uri $uri.AbsoluteUri -OutFile $Destination
}

function Test-ReceiveAsset([string]$AssetName, [string]$Destination) {
    try {
        Receive-Asset $AssetName $Destination
        return $true
    } catch {
        Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
        return $false
    }
}

function Confirm-Asset([string]$AssetName) {
    $archivePath = Join-Path $downloadDir $AssetName
    $checksumPath = "$archivePath.sha256"
    Receive-Asset "$AssetName.sha256" $checksumPath
    $line = (Get-Content -LiteralPath $checksumPath -Raw).Trim()
    if ($line -notmatch '^([A-Fa-f0-9]{64})\s+\*?(.+)$') {
        throw "Invalid checksum sidecar for $AssetName"
    }
    $publishedSha256 = $Matches[1].ToLowerInvariant()
    $publishedName = $Matches[2].Trim()
    if ($publishedName -ne $AssetName) {
        throw "Checksum sidecar names '$publishedName', expected '$AssetName'"
    }
    $actualSha256 = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualSha256 -ne $publishedSha256) {
        throw "Published SHA-256 mismatch for $AssetName`: expected $publishedSha256, got $actualSha256"
    }
    if ($expectedSha256 -and $actualSha256 -ne $expectedSha256.ToLowerInvariant()) {
        throw "Archive SHA-256 mismatch for $AssetName`: expected $expectedSha256, got $actualSha256"
    }
    return $actualSha256
}

$runnerAsset = 'featool-octave-runtime-win-x64-headless-runner.tar.zst'
$standardAsset = 'featool-octave-runtime-win-x64-headless.tar.gz'
$runnerArchive = Join-Path $downloadDir $runnerAsset
$zstd = Get-Command zstd.exe -ErrorAction SilentlyContinue
$tar = Get-Command tar.exe -ErrorAction Stop

if ($zstd -and (Test-ReceiveAsset $runnerAsset $runnerArchive)) {
    $asset = $runnerAsset
    $actualSha256 = Confirm-Asset $asset
    $tarPath = Join-Path $downloadDir 'featool-octave-runtime.tar'
    & $zstd.Source -q -d -f $runnerArchive -o $tarPath
    if ($LASTEXITCODE -ne 0) {
        throw "zstd extraction failed with exit code $LASTEXITCODE"
    }
    & $tar.Source -xf $tarPath -C $runtimeRoot
    if ($LASTEXITCODE -ne 0) {
        throw "tar extraction failed with exit code $LASTEXITCODE"
    }
    Remove-Item -LiteralPath $tarPath -Force
} else {
    $asset = $standardAsset
    Write-Host "Using gzip fallback for $release`: $asset"
    $archivePath = Join-Path $downloadDir $asset
    Receive-Asset $asset $archivePath
    $actualSha256 = Confirm-Asset $asset
    & $tar.Source -xzf $archivePath -C $runtimeRoot
    if ($LASTEXITCODE -ne 0) {
        throw "tar extraction failed with exit code $LASTEXITCODE"
    }
}

$mingwRoot = Join-Path $runtimeRoot 'mingw64'
$binDir = Join-Path $mingwRoot 'bin'
$octaveCli = Join-Path $binDir 'octave-cli.exe'
$manifest = Join-Path $runtimeRoot 'runtime-manifest.json'
if (-not (Test-Path -LiteralPath $octaveCli -PathType Leaf) -or -not (Test-Path -LiteralPath $manifest -PathType Leaf)) {
    throw 'Extracted archive is not a valid minimal Octave runtime'
}

$shim = @'
@echo off
setlocal
set "OCTAVE_HOME=%FEATOOL_OCTAVE_RUNTIME%\mingw64"
set "OCTAVE_EXEC_HOME=%FEATOOL_OCTAVE_RUNTIME%\mingw64"
set "PATH=%FEATOOL_OCTAVE_RUNTIME%\mingw64\bin;%PATH%"
set "OCTAVE_SITE_INITFILE="
set "OCTAVE_VERSION_INITFILE="
"%FEATOOL_OCTAVE_RUNTIME%\mingw64\bin\octave-cli.exe" --no-window-system --no-init-all %*
exit /b %ERRORLEVEL%
'@
Set-Content -LiteralPath (Join-Path $shimDir 'octave.cmd') -Value $shim -Encoding ascii
Set-Content -LiteralPath (Join-Path $shimDir 'octave-cli.cmd') -Value $shim -Encoding ascii

"FEATOOL_OCTAVE_RUNTIME=$runtimeRoot" | Out-File -FilePath $env:GITHUB_ENV -Encoding utf8 -Append
"OCTAVE_HOME=$mingwRoot" | Out-File -FilePath $env:GITHUB_ENV -Encoding utf8 -Append
"OCTAVE_EXEC_HOME=$mingwRoot" | Out-File -FilePath $env:GITHUB_ENV -Encoding utf8 -Append
$shimDir | Out-File -FilePath $env:GITHUB_PATH -Encoding utf8 -Append
"runtime-root=$runtimeRoot" | Out-File -FilePath $env:GITHUB_OUTPUT -Encoding utf8 -Append
"asset=$asset" | Out-File -FilePath $env:GITHUB_OUTPUT -Encoding utf8 -Append
"asset-sha256=$actualSha256" | Out-File -FilePath $env:GITHUB_OUTPUT -Encoding utf8 -Append

$oldPath = $env:PATH
$oldOctaveHome = $env:OCTAVE_HOME
$oldOctaveExecHome = $env:OCTAVE_EXEC_HOME
try {
    $env:PATH = "$binDir;$oldPath"
    $env:OCTAVE_HOME = $mingwRoot
    $env:OCTAVE_EXEC_HOME = $mingwRoot
    & $octaveCli --quiet --no-window-system --no-init-all --eval "disp(['GNU Octave ', OCTAVE_VERSION])"
    if ($LASTEXITCODE -ne 0) {
        throw "GNU Octave startup probe failed with exit code $LASTEXITCODE"
    }
} finally {
    $env:PATH = $oldPath
    $env:OCTAVE_HOME = $oldOctaveHome
    $env:OCTAVE_EXEC_HOME = $oldOctaveExecHome
}
