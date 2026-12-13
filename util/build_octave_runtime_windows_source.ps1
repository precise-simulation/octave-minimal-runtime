[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$OctaveSource,
    [Parameter(Mandatory = $true)]
    [string]$ToolchainRoot,
    [Parameter(Mandatory = $true)]
    [string]$Destination,
    [Parameter(Mandatory = $true)]
    [string]$WorkRoot,
    [string]$ExpectedVersion = '11.3.0',
    [string]$OctaveSourceSha256 = '2b80f3149b2de6d1f4f2fcb4fe6515a17eb363b52111bf57b90f37bf6f5e12e1',
    [string]$ToolchainSha256 = 'fd3cf0e885467a15211b8ceded42800432a5462481324d49a896ef257e05d1a0',
    [ValidateSet('stock', 'schannel')]
    [string]$CurlMode = 'stock',
    [string]$CurlSource = '',
    [string]$CurlVersion = '8.23.0',
    [string]$CurlSourceSha256 = '8dadd7d2536a314f982ad05a651b713f426bf7d02cc2c76cffb9796f2218e6c5',
    [ValidateSet('fftw', 'fftpack-probe')]
    [string]$FFTBackend = 'fftw',
    [string]$FeatoolRoot = '',
    [string]$PyRuntimeSource = '',
    [switch]$ValidatePackagedPyRuntime,
    [switch]$StrictIsolation,
    [switch]$ConfigureOnly
)

$ErrorActionPreference = 'Stop'

if ($FFTBackend -eq 'fftpack-probe' -and $FeatoolRoot) {
    throw 'FFTBackend=fftpack-probe requests Octave 11.3''s documented FFTPACK fallback, but the pinned release source/runtime exposes no working public fft/ifft fallback; this probe cannot run FEATool qualification'
}

function Get-FullPath([string]$Path) {
    if ([IO.Path]::IsPathRooted($Path)) {
        $FullPath = [IO.Path]::GetFullPath($Path)
    } else {
        $FullPath = [IO.Path]::GetFullPath((Join-Path (Get-Location) $Path))
    }
    $Root = [IO.Path]::GetPathRoot($FullPath)
    if ($FullPath.Length -gt $Root.Length) {
        $FullPath = $FullPath.TrimEnd('\')
    }
    return $FullPath
}

function Convert-ToMsysPath([string]$Path) {
    $FullPath = Get-FullPath $Path
    if ($FullPath -notmatch '^([A-Za-z]):\\(.*)$') {
        throw "Only drive-letter Windows paths are supported by the pinned MSYS2 toolchain: $FullPath"
    }
    $Drive = $Matches[1].ToLowerInvariant()
    $Rest = $Matches[2].Replace('\', '/')
    return "/$Drive/$Rest"
}

function Quote-Bash([string]$Text) {
    if ($Text.Contains("'")) {
        throw "Pinned MSYS2 build paths must not contain an apostrophe: $Text"
    }
    return "'" + $Text + "'"
}

function Invoke-PinnedBash([string]$Bash, [string[]]$Arguments, [string]$Label) {
    $Command = 'export PATH=/mingw64/bin:/usr/bin; ' + (($Arguments | ForEach-Object { Quote-Bash $_ }) -join ' ')
    & $Bash -c $Command
    if ($LASTEXITCODE -ne 0) {
        throw "$Label failed with exit code $LASTEXITCODE"
    }
}

function Repair-MingwLibtoolMetadata([string]$MingwRoot) {
    $LibtoolArchives = @(Get-ChildItem -LiteralPath $MingwRoot -Recurse -Filter '*.la' -File)
    if ($LibtoolArchives.Count -eq 0) {
        throw "Pinned MinGW sysroot contains no libtool archives below $MingwRoot"
    }

    $Replacements = [ordered]@{
        '/usr//usr/lib' = '/mingw64/lib'
        '/usr/mingw/lib' = '/mingw64/lib'
        '/usr/x86_64-w64-mingw32' = '/mingw64/x86_64-w64-mingw32'
        '/usr/qt6' = '/mingw64/qt6'
        '/usr/lib' = '/mingw64/lib'
        '/usr/include' = '/mingw64/include'
    }
    $Changed = 0
    foreach ($Archive in $LibtoolArchives) {
        $Text = [IO.File]::ReadAllText($Archive.FullName)
        $Updated = $Text
        foreach ($Entry in $Replacements.GetEnumerator()) {
            $Updated = $Updated.Replace([string]$Entry.Key, [string]$Entry.Value)
        }
        if ($Updated -ne $Text) {
            [IO.File]::WriteAllText($Archive.FullName, $Updated, [Text.Encoding]::ASCII)
            $Changed++
        }
    }

    $Remaining = @()
    foreach ($Archive in $LibtoolArchives) {
        $Text = [IO.File]::ReadAllText($Archive.FullName)
        if ($Text -match '/usr/(?:lib|mingw|x86_64-w64-mingw32|qt6)(?:/|\x27)') {
            $Remaining += $Archive.FullName
        }
    }
    if ($Remaining.Count -gt 0) {
        throw "Pinned MinGW libtool metadata still contains unrelocated /usr library prefixes: $($Remaining[0])"
    }
    Write-Output "libtool_metadata_repaired=$Changed"
}

$RepositoryRoot = Get-FullPath (Split-Path -Parent $PSScriptRoot)
$OctaveSource = Get-FullPath (Resolve-Path -LiteralPath $OctaveSource).Path
$ToolchainRoot = Get-FullPath (Resolve-Path -LiteralPath $ToolchainRoot).Path
$Destination = Get-FullPath $Destination
$WorkRoot = Get-FullPath $WorkRoot
if ($CurlSource) {
    $CurlSource = Get-FullPath (Resolve-Path -LiteralPath $CurlSource).Path
}
if ($FeatoolRoot) {
    $FeatoolRoot = Get-FullPath (Resolve-Path -LiteralPath $FeatoolRoot).Path
}
if ($PyRuntimeSource) {
    $PyRuntimeSource = Get-FullPath (Resolve-Path -LiteralPath $PyRuntimeSource).Path
}

if ($FFTBackend -eq 'fftpack-probe') {
    $BundledFftpack = Join-Path $OctaveSource 'liboctave\external\fftpack'
    if (Test-Path -LiteralPath $BundledFftpack) {
        throw "Pinned Octave source unexpectedly contains a bundled FFTPACK implementation: $BundledFftpack"
    }
    foreach ($RelativeSource in @('liboctave\array\dNDArray.cc', 'liboctave\array\CNDArray.cc')) {
        $FftSource = Join-Path $OctaveSource $RelativeSource
        $FftText = Get-Content -LiteralPath $FftSource -Raw
        if ($FftText -notmatch '#if defined \(HAVE_FFTW\)' -or
            $FftText -notmatch 'support for FFTW was unavailable or disabled when liboctave was built') {
            throw "Pinned Octave FFT fallback source contract changed: $FftSource"
        }
    }
    Write-Output 'fftpack_source_fallback=absent'
    Write-Output 'fftpack_public_fft_guard=HAVE_FFTW'
}

if ($CurlMode -eq 'schannel' -and -not $CurlSource) {
    throw 'CurlSource is required when CurlMode=schannel'
}
if ($ValidatePackagedPyRuntime -and -not $FeatoolRoot) {
    throw 'FeatoolRoot is required with ValidatePackagedPyRuntime'
}
if ($StrictIsolation -and -not $FeatoolRoot) {
    throw 'FeatoolRoot is required with StrictIsolation'
}
if ($PyRuntimeSource -and -not $FeatoolRoot) {
    throw 'FeatoolRoot is required with PyRuntimeSource'
}
$ToolchainMingw = Join-Path $ToolchainRoot 'mingw64'
$ToolchainBin = Join-Path $ToolchainMingw 'bin'
$Bash = Join-Path $ToolchainRoot 'usr\bin\bash.exe'
$Objdump = Join-Path $ToolchainBin 'objdump.exe'
$Strip = Join-Path $ToolchainBin 'strip.exe'
$Python = (Get-Command python -ErrorAction Stop).Source
if ($ToolchainRoot.Contains(' ')) {
    throw "The pinned MinGW/MSYS2 toolchain path must not contain spaces because GNU libtool misparses the MinGW linker path: $ToolchainRoot"
}
foreach ($Required in @(
    $Bash,
    $Objdump,
    $Strip,
    (Join-Path $ToolchainBin 'gcc.exe'),
    (Join-Path $ToolchainBin 'g++.exe'),
    (Join-Path $ToolchainBin 'gfortran.exe'),
    (Join-Path $OctaveSource 'configure'),
    (Join-Path $OctaveSource 'COPYING'),
    (Join-Path $RepositoryRoot 'test\fixtures\octave_runtime_mex_probe.c')
)) {
    if (-not (Test-Path -LiteralPath $Required -PathType Leaf)) {
        throw "Required source-build input is missing: $Required"
    }
}

# The official Octave Windows archive is runtime-relocatable, but many bundled
# libtool .la files retain their package-build /usr paths.  Source linking uses
# those metadata files directly, so normalize them to the actual /mingw64
# sysroot before configure/build.  The CI toolchain extraction is disposable.
Repair-MingwLibtoolMetadata $ToolchainMingw

if (Test-Path -LiteralPath $WorkRoot) {
    $ExistingSourceAlias = Join-Path $WorkRoot 'octave-source'
    if (Test-Path -LiteralPath $ExistingSourceAlias) {
        $AliasItem = Get-Item -LiteralPath $ExistingSourceAlias -Force
        if (($AliasItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) {
            throw "Source-build work root contains a non-junction octave-source path: $ExistingSourceAlias"
        }
        [IO.Directory]::Delete($ExistingSourceAlias)
    }
    Remove-Item -LiteralPath $WorkRoot -Recurse -Force
}
New-Item -ItemType Directory -Path $WorkRoot -Force | Out-Null

$OctaveBuild = Join-Path $WorkRoot 'octave-build'
$OctaveSourceAlias = Join-Path $WorkRoot 'octave-source'
$InstallRoot = Join-Path $ToolchainRoot 'opt\featool-octave-source'
$InstallRootMsys = '/opt/featool-octave-source'
$ConfigureArgsFile = Join-Path $OctaveBuild 'configure-args.txt'
$ToolchainProvenance = Join-Path $OctaveBuild 'toolchain.txt'
$QualificationMex = Join-Path $OctaveBuild 'qualification\octave_runtime_mex_probe.mex'
$CurlPrefix = ''
$ExpectedCurlDll = ''
$CurlPrefixMsys = '/opt/featool-curl-schannel'

New-Item -ItemType Junction -Path $OctaveSourceAlias -Target $OctaveSource | Out-Null
if (Test-Path -LiteralPath $InstallRoot) {
    Remove-Item -LiteralPath $InstallRoot -Recurse -Force
}

$RepoMsys = Convert-ToMsysPath $RepositoryRoot
$OctaveSourceMsys = Convert-ToMsysPath $OctaveSource
$OctaveBuildMsys = Convert-ToMsysPath $OctaveBuild
$MexSourceMsys = Convert-ToMsysPath (Join-Path $RepositoryRoot 'test\fixtures\octave_runtime_mex_probe.c')

if ($CurlMode -eq 'schannel') {
    $CurlBuild = Join-Path $WorkRoot 'curl-build'
    $CurlPrefix = Join-Path $ToolchainRoot 'opt\featool-curl-schannel'
    if (Test-Path -LiteralPath $CurlPrefix) {
        Remove-Item -LiteralPath $CurlPrefix -Recurse -Force
    }
    $CurlScript = "$RepoMsys/util/build_curl_windows_schannel.sh"
    Invoke-PinnedBash $Bash @(
        'bash', $CurlScript,
        '--source-dir', (Convert-ToMsysPath $CurlSource),
        '--build-dir', (Convert-ToMsysPath $CurlBuild),
        '--prefix', $CurlPrefixMsys
    ) 'Minimal Schannel libcurl build'
    $CurlDlls = @(Get-ChildItem -LiteralPath (Join-Path $CurlPrefix 'bin') -Filter 'libcurl*.dll' -File)
    if ($CurlDlls.Count -ne 1) {
        throw "Expected exactly one private Schannel libcurl DLL, found $($CurlDlls.Count)"
    }
    $ExpectedCurlDll = $CurlDlls[0].FullName
}

$OctaveScript = "$RepoMsys/util/build_octave_runtime_windows_source.sh"
$OctaveArguments = @(
    'bash', $OctaveScript,
    '--source-dir', $OctaveSourceMsys,
    '--configure-source-dir', '../octave-source',
    '--build-dir', $OctaveBuildMsys,
    '--install-prefix', $InstallRootMsys,
    '--octave-version', $ExpectedVersion,
    '--mex-source', $MexSourceMsys,
    '--fft-backend', $FFTBackend
)
if ($CurlPrefix) {
    $OctaveArguments += @('--curl-prefix', $CurlPrefixMsys)
}
if ($ConfigureOnly) {
    $OctaveArguments += '--configure-only'
}
Invoke-PinnedBash $Bash $OctaveArguments 'GNU Octave Windows source build'

if ($ConfigureOnly) {
    Write-Output 'configure_only=pass'
    Write-Output "configure_args=$ConfigureArgsFile"
    return
}

foreach ($Required in @(
    (Join-Path $InstallRoot 'bin\octave-cli.exe'),
    $QualificationMex,
    $ConfigureArgsFile
)) {
    if (-not (Test-Path -LiteralPath $Required -PathType Leaf)) {
        throw "Source build output is missing: $Required"
    }
}

$PrepareArguments = @(
    (Join-Path $PSScriptRoot 'windows_runtime_tool.py'),
    'prepare',
    '--install-root', $InstallRoot,
    '--destination', $Destination,
    '--octave-version', $ExpectedVersion,
    '--source-sha256', $OctaveSourceSha256,
    '--toolchain-sha256', $ToolchainSha256,
    '--curl-mode', $CurlMode,
    '--fft-backend', $FFTBackend,
    '--configure-args-file', $ConfigureArgsFile,
    '--toolchain-provenance-file', $ToolchainProvenance,
    '--qualification-mex', $QualificationMex,
    '--octave-copying', (Join-Path $OctaveSource 'COPYING'),
    '--objdump', $Objdump,
    '--strip', $Strip
)
if ($CurlMode -eq 'schannel') {
    $PrepareArguments += @(
        '--curl-version', $CurlVersion,
        '--curl-source-sha256', $CurlSourceSha256,
        '--expected-curl-dll', $ExpectedCurlDll
    )
}
if ($CurlPrefix) {
    $PrepareArguments += @('--dependency-bin', (Join-Path $CurlPrefix 'bin'))
}
$PrepareArguments += @('--dependency-bin', $ToolchainBin)
$ForbiddenPrefixes = @(
    $RepositoryRoot,
    $OctaveSource,
    $WorkRoot,
    $ToolchainRoot
)
if ($CurlSource) {
    $ForbiddenPrefixes += $CurlSource
}
foreach ($ForbiddenPrefix in $ForbiddenPrefixes) {
    $PrepareArguments += @('--forbidden-prefix', $ForbiddenPrefix)
}
& $Python @PrepareArguments
if ($LASTEXITCODE -ne 0) {
    throw "Windows runtime assembly failed with exit code $LASTEXITCODE"
}

$RuntimeMingw = Join-Path $Destination 'mingw64'
$RuntimeBin = Join-Path $RuntimeMingw 'bin'
$RuntimeOctave = Join-Path $RuntimeBin 'octave-cli.exe'
$OldPath = $env:PATH
$OldOctaveHome = $env:OCTAVE_HOME
$OldOctaveExecHome = $env:OCTAVE_EXEC_HOME
$OldOctavePath = $env:OCTAVE_PATH
try {
    $SystemPath = @(
        (Join-Path $env:SystemRoot 'System32'),
        $env:SystemRoot,
        (Join-Path $env:SystemRoot 'System32\Wbem')
    ) -join ';'
    $env:PATH = "$RuntimeBin;$SystemPath"
    $env:OCTAVE_HOME = $RuntimeMingw
    $env:OCTAVE_EXEC_HOME = $RuntimeMingw
    Remove-Item Env:OCTAVE_PATH -ErrorAction SilentlyContinue

    $FFTProbe = if ($FFTBackend -eq 'fftw') {
        "f=fft([1 2 3 4]); assert(numel(f)==4);"
    } else {
        @"
try
  fft([1 2 3 4]);
  error('FEATOOL_FFTPACK_PROBE_UNEXPECTED_FFT_SUCCESS');
catch err
  assert(~isempty(strfind(err.message,'support for FFTW was unavailable or disabled')));
end
disp('WINDOWS_SOURCE_FFTPACK_FALLBACK_UNAVAILABLE=pass');
"@
    }
    $Probe = @"
assert(strcmp(OCTAVE_VERSION,'$ExpectedVersion'));
A=sparse([4 -1;-1 4]); b=[1;2]; x=A\b; assert(norm(A*x-b)<1e-12);
e=eigs(sparse(diag(1:5)),1); assert(abs(e-5)<1e-8);
$FFTProbe
fn=[tempname() '.h5']; q=magic(3); save('-hdf5',fn,'q'); clear q; load(fn); assert(isequal(q,magic(3))); unlink(fn);
fn=tempname(); fid=fopen(fn,'w'); assert(fid>=0); fputs(fid,'curl-ok'); fclose(fid); txt=urlread(['file://' fn]); unlink(fn); assert(strcmp(strtrim(txt),'curl-ok'));
disp('WINDOWS_SOURCE_RUNTIME=pass');
"@
    & $RuntimeOctave --quiet --no-init-all --no-window-system --eval $Probe
    if ($LASTEXITCODE -ne 0) {
        throw "Source-built runtime numerical probe failed with exit code $LASTEXITCODE"
    }
} finally {
    $env:PATH = $OldPath
    if ($null -eq $OldOctaveHome) { Remove-Item Env:OCTAVE_HOME -ErrorAction SilentlyContinue } else { $env:OCTAVE_HOME = $OldOctaveHome }
    if ($null -eq $OldOctaveExecHome) { Remove-Item Env:OCTAVE_EXEC_HOME -ErrorAction SilentlyContinue } else { $env:OCTAVE_EXEC_HOME = $OldOctaveExecHome }
    if ($null -eq $OldOctavePath) { Remove-Item Env:OCTAVE_PATH -ErrorAction SilentlyContinue } else { $env:OCTAVE_PATH = $OldOctavePath }
}

if ($FeatoolRoot) {
    $Qualifier = Join-Path $PSScriptRoot 'qualify_octave_runtime_windows.ps1'
    $QualifierArguments = @{
        RuntimeRoot = $Destination
        FeatoolRoot = $FeatoolRoot
        ExcludedOctaveRoot = $ToolchainRoot
    }
    if ($PyRuntimeSource) {
        $QualifierArguments.PyRuntimeSource = $PyRuntimeSource
    }
    if ($ValidatePackagedPyRuntime) {
        $QualifierArguments.ValidatePackagedPyRuntime = $true
    }
    if ($StrictIsolation) {
        $QualifierArguments.StrictIsolation = $true
    }
    & $Qualifier @QualifierArguments
}

Write-Output 'windows_source_build=pass'
