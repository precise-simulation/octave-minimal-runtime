[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$RuntimeRoot,
    [Parameter(Mandatory = $true)]
    [string]$FeatoolRoot,
    [string]$ExcludedOctaveRoot = '',
    [string]$PyRuntimeSource = '',
    [switch]$ValidatePackagedPyRuntime,
    [switch]$StrictIsolation,
    [switch]$GraphicsSupport
)

$ErrorActionPreference = 'Stop'

function Get-FullPath([string]$Path) {
    if ([IO.Path]::IsPathRooted($Path)) {
        $FullPath = [IO.Path]::GetFullPath($Path)
    } else {
        $FullPath = [IO.Path]::GetFullPath((Join-Path (Get-Location) $Path))
    }
    $PathRoot = [IO.Path]::GetPathRoot($FullPath)
    if ($FullPath.Length -gt $PathRoot.Length) {
        $FullPath = $FullPath.TrimEnd('\')
    }
    return $FullPath
}

function Test-IsSameOrChildPath([string]$Path, [string]$Parent) {
    if ($Path.Equals($Parent, [StringComparison]::OrdinalIgnoreCase)) {
        return $true
    }
    return $Path.StartsWith($Parent.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)
}

function Invoke-CheckedOctave([string]$OctaveExe, [string[]]$Arguments, [string]$Label) {
    & $OctaveExe @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Label failed with exit code $LASTEXITCODE"
    }
}

$RuntimeRoot = Get-FullPath (Resolve-Path -LiteralPath $RuntimeRoot).Path
$FeatoolRoot = Get-FullPath (Resolve-Path -LiteralPath $FeatoolRoot).Path
if ($ExcludedOctaveRoot) {
    $ExcludedOctaveRoot = Get-FullPath (Resolve-Path -LiteralPath $ExcludedOctaveRoot).Path
}
if ($PyRuntimeSource) {
    $PyRuntimeSource = Get-FullPath (Resolve-Path -LiteralPath $PyRuntimeSource).Path
}

$RuntimeMingw = Join-Path $RuntimeRoot 'mingw64'
$RuntimeBin = Join-Path $RuntimeMingw 'bin'
$RuntimeOctave = Join-Path $RuntimeBin 'octave-cli.exe'
$RuntimeGraphicsOctave = Join-Path $RuntimeBin 'octave.exe'
$QualificationDir = Join-Path $RuntimeMingw 'share\featool\qualification'
$PackagedMex = Join-Path $QualificationDir 'octave_runtime_mex_probe.mex'

foreach ($Required in @(
    $RuntimeOctave,
    $PackagedMex,
    (Join-Path $FeatoolRoot 'featool'),
    (Join-Path $FeatoolRoot 'test\test_smoke.m'),
    (Join-Path $FeatoolRoot 'test_runner.m')
)) {
    if (-not (Test-Path -LiteralPath $Required)) {
        throw "Required qualification input is missing: $Required"
    }
}

if ($GraphicsSupport -and -not (Test-Path -LiteralPath $RuntimeGraphicsOctave -PathType Leaf)) {
    throw "Graphics qualification executable is missing: $RuntimeGraphicsOctave"
}
if ($PyRuntimeSource -and -not (Test-Path -LiteralPath (Join-Path $PyRuntimeSource 'pyruntime\backend.py') -PathType Leaf)) {
    throw "PyRuntime source backend not found: $PyRuntimeSource"
}
if ($ValidatePackagedPyRuntime -and $PyRuntimeSource) {
    throw 'ValidatePackagedPyRuntime cannot be combined with PyRuntimeSource'
}

$PackagedPyRuntime = Join-Path $FeatoolRoot 'featool\bin\pyrt\win-x64'
if ($ValidatePackagedPyRuntime) {
    foreach ($RequiredPackagedPath in @('manifest.json', 'bridge.mex')) {
        $Candidate = Join-Path $PackagedPyRuntime $RequiredPackagedPath
        if (-not (Test-Path -LiteralPath $Candidate -PathType Leaf)) {
            throw "Packaged PyRuntime component is missing: $Candidate"
        }
    }
}

$OldPath = $env:PATH
$OldOctaveHome = $env:OCTAVE_HOME
$OldOctaveExecHome = $env:OCTAVE_EXEC_HOME
$OldOctavePath = $env:OCTAVE_PATH
$OldPyRuntimeSource = $env:FEATOOL_PYRUNTIME_SOURCE
$IsolationEnvironmentNames = @(
    'PYTHONHOME',
    'PYTHONPATH',
    'TCL_LIBRARY',
    'TK_LIBRARY',
    'MEX_BRIDGE_BACKEND_PATH',
    'MEX_BRIDGE_BACKEND_MODULE',
    'MEX_BRIDGE_BACKEND_ENTRY',
    'MEX_BRIDGE_CALLBACK_ALLOWLIST'
)
$OldIsolationEnvironment = @{}
foreach ($Name in $IsolationEnvironmentNames) {
    $OldIsolationEnvironment[$Name] = [Environment]::GetEnvironmentVariable($Name, 'Process')
}

try {
    $CleanPathEntries = @()
    $RemovedPathEntries = 0
    foreach ($Entry in ($OldPath -split ';')) {
        if (-not $Entry) {
            continue
        }
        $Candidate = $Entry.Trim().Trim('"')
        $IsOctavePath = $Candidate -match '(?i)(?:^|\\)GNU Octave\\Octave-[^\\]+(?:\\|$)'
        if (-not $IsOctavePath -and $ExcludedOctaveRoot -and [IO.Path]::IsPathRooted($Candidate)) {
            $CandidateFullPath = Get-FullPath $Candidate
            $IsOctavePath = Test-IsSameOrChildPath $CandidateFullPath $ExcludedOctaveRoot
        }
        if ($IsOctavePath) {
            $RemovedPathEntries++
        } else {
            $CleanPathEntries += $Entry
        }
    }
    $CleanPath = $CleanPathEntries -join ';'
    if ($StrictIsolation) {
        $SystemRoot = [Environment]::GetEnvironmentVariable('SystemRoot', 'Process')
        if (-not $SystemRoot) {
            throw 'SystemRoot is unavailable for strict runtime isolation'
        }
        $SystemPath = @(
            (Join-Path $SystemRoot 'System32'),
            $SystemRoot,
            (Join-Path $SystemRoot 'System32\Wbem')
        ) -join ';'
        $env:PATH = "$RuntimeBin;$SystemPath"
        foreach ($Name in $IsolationEnvironmentNames) {
            [Environment]::SetEnvironmentVariable($Name, $null, 'Process')
        }
        Remove-Item Env:FEATOOL_PYRUNTIME_SOURCE -ErrorAction SilentlyContinue
    } else {
        $env:PATH = "$RuntimeBin;$CleanPath"
    }
    $env:OCTAVE_HOME = $RuntimeMingw
    $env:OCTAVE_EXEC_HOME = $RuntimeMingw
    Remove-Item Env:OCTAVE_PATH -ErrorAction SilentlyContinue

    Invoke-CheckedOctave $RuntimeOctave @(
        '--quiet', '--no-init-all', '--no-window-system',
        (Join-Path $FeatoolRoot 'test\test_smoke.m')
    ) 'FEATool smoke test'

    $RepoForOctave = $FeatoolRoot.Replace('\', '/').Replace("'", "''")
    foreach ($Selector in @(
        'testModelsAndExamples:test_ex_poisson1',
        'testSolvPoisson1',
        'testAssemblea',
        'testSolver:test_solvetime_BE_diffusion2',
        'testSolver:test_solvestat_newton_partial_solcomp'
    )) {
        $Eval = "cd('$RepoForOctave'); addpath(pwd); [ok,r]=test_runner('select','$Selector'); if ~ok, exit(1); end"
        Invoke-CheckedOctave $RuntimeOctave @(
            '--quiet', '--no-init-all', '--no-window-system', '--eval', $Eval
        ) "FEATool $Selector"
    }

    if ($GraphicsSupport) {
        $GraphicsEval = @"
assert(any(strcmp(available_graphics_toolkits(),'qt')));
graphics_toolkit('qt');
f=figure('visible','on','name','FEATool graphics validation');
plot([0 1 2],[0 1 0]); title('FEATool plot validation'); drawnow();
h=waitbar(0,'FEATool waitbar validation','createcancelbtn','set(gcbf,''userdata'',1)');
waitbar(0.5,h,'Halfway'); drawnow();
assert(strcmp(graphics_toolkit(),'qt'));
assert(ishghandle(f)); assert(ishghandle(h));
close(h); close(f);
disp('QT_GRAPHICS_WAITBAR_PROBE=pass');
exit(0);
"@
        Invoke-CheckedOctave $RuntimeGraphicsOctave @(
            '--no-gui', '--quiet', '--no-init-all', '--eval', $GraphicsEval
        ) 'Octave Qt plot/waitbar probe'

        $FeatoolGraphicsEval = @"
root='$RepoForOctave';
addpath(genpath(fullfile(root,'featool')));
grid2=rectgrid(2,2);
u2=grid2.p(1,:)+grid2.p(2,:);
h=postplot(grid2,u2,'surfexpr','u','isoexpr','u','arrowexpr',{'1','0'});
assert(~isempty(h)); drawnow(); close all;
disp('FEATOOL_POSTPLOT_2D=pass');
grid2=rectgrid(2,2);
h=plotgrid(grid2,'nodelabels',1,'cellabels',1);
assert(~isempty(h)); drawnow(); close all;
disp('FEATOOL_PLOTGRID_LABELS=pass');
grid3=blockgrid(1,1,1);
u3=sum(grid3.p,1);
h=postplot(grid3,u3,'sliceexpr','u','slicex',0.5,'slicey',0.5,'slicez',0.5);
assert(~isempty(h)); drawnow(); close all;
disp('FEATOOL_POSTPLOT_3D_SLICE=pass');
h=postplot(grid3,u3,'surfexpr','u','selexpr','x<0.75');
assert(~isempty(h)); drawnow(); close all;
disp('FEATOOL_POSTPLOT_3D_SURFACE=pass');
h=gui_Waitbar(0.1,[],'FEATool waitbar validation');
assert(ishghandle(h));
gui_Waitbar(0.5,h,'Halfway'); drawnow();
gui_Waitbar(1.0,h,'Done',-1); drawnow();
assert(~ishghandle(h)); close all;
disp('FEATOOL_GUI_WAITBAR=pass');
disp('FEATOOL_PRODUCTION_GRAPHICS=pass');
exit(0);
"@
        Invoke-CheckedOctave $RuntimeGraphicsOctave @(
            '--no-gui', '--quiet', '--no-init-all', '--eval', $FeatoolGraphicsEval
        ) 'FEATool production graphics probe'
    }

    $PackagedMexDirForOctave = $QualificationDir.Replace('\', '/').Replace("'", "''")
    $MexEval = "addpath('$PackagedMexDirForOctave'); y=octave_runtime_mex_probe(41); assert(y==42); disp('MEX_RUNTIME_PROBE=pass')"
    Invoke-CheckedOctave $RuntimeOctave @(
        '--quiet', '--no-init-all', '--no-window-system', '--eval', $MexEval
    ) 'Octave MEX runtime probe'

    if ($PyRuntimeSource -or $ValidatePackagedPyRuntime) {
        if ($PyRuntimeSource) {
            $env:FEATOOL_PYRUNTIME_SOURCE = $PyRuntimeSource
        } else {
            Remove-Item Env:FEATOOL_PYRUNTIME_SOURCE -ErrorAction SilentlyContinue
        }
        $FeatoolForOctave = (Join-Path $FeatoolRoot 'featool').Replace('\', '/').Replace("'", "''")
        $BridgeSetup = "root='$FeatoolForOctave'; addpath(root,fullfile(root,'app'),fullfile(root,'core'),fullfile(root,'ellib'),fullfile(root,'grid'),fullfile(root,'gui'),fullfile(root,'physmodes'),fullfile(root,'python'),fullfile(root,'post'),fullfile(root,'util')); app_config('python',1);"
        if ($ValidatePackagedPyRuntime) {
            $ExpectedRuntimeForOctave = $PackagedPyRuntime.Replace('\', '/').Replace("'", "''")
            $BridgeSetup += " info=pyengine('runtime'); assert(info.available); assert(strcmpi(strrep(info.path,'\','/'),'$ExpectedRuntimeForOctave'));"
        }

        Invoke-CheckedOctave $RuntimeOctave @(
            '--quiet', '--no-init-all', '--no-window-system', '--eval',
            ($BridgeSetup + " assert(pyengine('start',false)); assert(pyengine('check')); disp('PYENGINE_HEADLESS=pass')")
        ) 'FEATool Python bridge headless probe'

        Invoke-CheckedOctave $RuntimeOctave @(
            '--quiet', '--no-init-all', '--no-window-system', '--eval',
            ($BridgeSetup + " assert(pyengine('start',true)); assert(pyengine('check')); disp('PYENGINE_TK=pass')")
        ) 'FEATool Python bridge Tk probe'
    }

    Write-Output 'validation=pass'
    Write-Output "validation_octave_path_entries_removed=$RemovedPathEntries"
    Write-Output ("validation_path_mode=" + $(if ($StrictIsolation) { 'strict' } else { 'ambient-non-octave' }))
    if ($ValidatePackagedPyRuntime) {
        Write-Output 'validation_pyruntime=packaged'
    } elseif ($PyRuntimeSource) {
        Write-Output 'validation_pyruntime=source-override'
    }
} finally {
    $env:PATH = $OldPath
    if ($null -eq $OldOctaveHome) {
        Remove-Item Env:OCTAVE_HOME -ErrorAction SilentlyContinue
    } else {
        $env:OCTAVE_HOME = $OldOctaveHome
    }
    if ($null -eq $OldOctaveExecHome) {
        Remove-Item Env:OCTAVE_EXEC_HOME -ErrorAction SilentlyContinue
    } else {
        $env:OCTAVE_EXEC_HOME = $OldOctaveExecHome
    }
    if ($null -eq $OldOctavePath) {
        Remove-Item Env:OCTAVE_PATH -ErrorAction SilentlyContinue
    } else {
        $env:OCTAVE_PATH = $OldOctavePath
    }
    if ($null -eq $OldPyRuntimeSource) {
        Remove-Item Env:FEATOOL_PYRUNTIME_SOURCE -ErrorAction SilentlyContinue
    } else {
        $env:FEATOOL_PYRUNTIME_SOURCE = $OldPyRuntimeSource
    }
    foreach ($Name in $IsolationEnvironmentNames) {
        [Environment]::SetEnvironmentVariable($Name, $OldIsolationEnvironment[$Name], 'Process')
    }
}
