<#
Builds Lean Sheets for Windows into build\windows\<platform>:
  1. the Swift engine, LeanSheetsCore.dll, and lean-sheets-mcp.exe (swift build -c release);
  2. the engine with the Swift runtime DLLs it needs, found by following dumpbin's dependencies, gathered into
     windows\native\<platform>, where the app's project picks them up;
  3. the WinUI app, published self-contained (it needs no .NET or Windows App SDK installed).

  .\windows\build.ps1                     # this machine's architecture
  .\windows\build.ps1 -Platform ARM64
  .\windows\build.ps1 -SelfTest           # and check the built app starts, loads the engine and draws
  .\windows\build.ps1 -Msix -Version 1.2.3  # also the MSIX for the Microsoft Store (build\windows\msix)

Each step is stopped after -Timeout seconds (600 by default; 0 turns it off) and the script exits 124, so a hang
fails in minutes here as in CI.
#>
param(
    [ValidateSet('x64', 'ARM64')] [string] $Platform = $(if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'ARM64' } else { 'x64' }),
    [ValidateSet('Release', 'Debug')] [string] $Configuration = 'Release',
    [int] $Timeout = 600,
    [string] $Version = '0.0.0',
    [switch] $SelfTest,
    [switch] $Msix,
    # Only the MSIX, from an engine and runtime this script already gathered (a release's second step).
    [switch] $MsixOnly
)
if ($MsixOnly) { $Msix = $true }
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$rid = if ($Platform -eq 'ARM64') { 'win-arm64' } else { 'win-x64' }
$native = Join-Path $PSScriptRoot "native\$Platform"
$out = Join-Path $root "build\windows\$Platform"
$project = Join-Path $PSScriptRoot 'LeanSheets\LeanSheets.csproj'

function Invoke-Capped([string] $File, [string[]] $Arguments, [string] $WorkingDirectory = $root) {
    Write-Host "> $File $($Arguments -join ' ')"
    $process = Start-Process -FilePath $File -ArgumentList $Arguments -WorkingDirectory $WorkingDirectory -NoNewWindow -PassThru
    $limit = if ($Timeout -gt 0) { $Timeout * 1000 } else { -1 }
    if (-not $process.WaitForExit($limit)) {
        $process.Kill($true)
        Write-Error "timed out after ${Timeout}s: $File $($Arguments -join ' ')" -ErrorAction Continue
        exit 124
    }
    if ($process.ExitCode -ne 0) { exit $process.ExitCode }
}

# 1. The engine.
if (-not $MsixOnly) {
Invoke-Capped swift @('build', '-c', 'release', '--product', 'LeanSheetsCore')
Invoke-Capped swift @('build', '-c', 'release', '--product', 'lean-sheets-mcp')
$bin = (& swift build -c release --show-bin-path).Trim()

# 2. The engine and every Swift runtime DLL it reaches. The runtime is the folder swiftCore.dll is found in.
$runtime = Split-Path (Get-Command swiftCore.dll -ErrorAction Stop).Source
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$dumpbin = $null
if (Test-Path $vswhere) {
    $vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    # The x64 one: it runs on ARM64 too (emulated), and an ARM64 one wouldn't run on x64.
    if ($vs) { $dumpbin = Get-ChildItem (Join-Path $vs 'VC\Tools\MSVC') -Recurse -Filter dumpbin.exe | Where-Object FullName -match 'Hostx64\\x64' | Select-Object -First 1 }
}
if (-not $dumpbin) { throw 'dumpbin.exe was not found: install the Visual Studio C++ build tools.' }

Remove-Item $native -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $native | Out-Null
$seen = @{}
$queue = [System.Collections.Generic.Queue[string]]::new()
$queue.Enqueue((Join-Path $bin 'LeanSheetsCore.dll'))
while ($queue.Count -gt 0) {
    $dll = $queue.Dequeue()
    $name = Split-Path $dll -Leaf
    if ($seen.ContainsKey($name.ToLowerInvariant())) { continue }
    $seen[$name.ToLowerInvariant()] = $true
    Copy-Item $dll $native
    foreach ($line in & $dumpbin.FullName /nologo /dependents $dll) {
        $dep = $line.Trim()
        if ($dep -notmatch '\.dll$') { continue }
        # Only what ships with Swift (and the VC++ runtime beside it); Windows' own DLLs are on every PC.
        $candidate = Join-Path $runtime $dep
        if (Test-Path $candidate) { $queue.Enqueue($candidate) }
    }
}
# Foundation loads its ICU data and internationalization at run time, which dumpbin can't see.
foreach ($late in 'FoundationInternationalization.dll', '_FoundationICU.dll', 'FoundationNetworking.dll') {
    $candidate = Join-Path $runtime $late
    if ((Test-Path $candidate) -and -not $seen.ContainsKey($late.ToLowerInvariant())) {
        $queue.Enqueue($candidate)
        while ($queue.Count -gt 0) {
            $dll = $queue.Dequeue()
            $name = Split-Path $dll -Leaf
            if ($seen.ContainsKey($name.ToLowerInvariant())) { continue }
            $seen[$name.ToLowerInvariant()] = $true
            Copy-Item $dll $native
            foreach ($line in & $dumpbin.FullName /nologo /dependents $dll) {
                $dep = $line.Trim()
                if ($dep -match '\.dll$' -and (Test-Path (Join-Path $runtime $dep))) { $queue.Enqueue((Join-Path $runtime $dep)) }
            }
        }
    }
}
$size = (Get-ChildItem $native | Measure-Object Length -Sum).Sum / 1MB
Write-Host ("Engine and Swift runtime: {0} files, {1:N1} MB" -f (Get-ChildItem $native).Count, $size)

# 3. The app.
Remove-Item $out -Recurse -Force -ErrorAction SilentlyContinue
Invoke-Capped dotnet @('publish', $project, '-c', $Configuration, "-p:Platform=$Platform", '-r', $rid, '--self-contained',
    "-p:Version=$Version", '-o', $out)
Copy-Item (Join-Path $bin 'lean-sheets-mcp.exe') $out
$total = (Get-ChildItem $out -Recurse | Measure-Object Length -Sum).Sum / 1MB
Write-Host ("Lean Sheets: {0:N1} MB in {1}" -f $total, $out)
Get-ChildItem $out -Recurse -File | Sort-Object Length -Descending | Select-Object -First 15 |
    Format-Table @{ n = 'MB'; e = { '{0:N1}' -f ($_.Length / 1MB) } }, @{ n = 'File'; e = { $_.FullName.Substring($out.Length + 1) } } -AutoSize

if ($SelfTest) {
    $result = Join-Path $env:TEMP "leansheets-selftest-$PID.txt"
    Remove-Item $result -ErrorAction SilentlyContinue
    $app = Start-Process -FilePath (Join-Path $out 'LeanSheets.exe') -ArgumentList @('--self-test', $result) -PassThru
    if (-not $app.WaitForExit(60000)) { $app.Kill($true); Write-Error 'The app did not finish its self-test in 60 seconds.' -ErrorAction Continue; exit 124 }
    if (-not (Test-Path $result)) {
        $log = Join-Path $env:LOCALAPPDATA 'Lean Sheets\errors.log'
        if (Test-Path $log) { Get-Content $log | Write-Host }
        throw "The app exited ($($app.ExitCode)) without a self-test result."
    }
    $said = Get-Content $result -Raw
    Write-Host "Self-test: $said"
    if (-not $said.StartsWith('ok')) { exit 1 }
}

} # not -MsixOnly

if ($Msix) {
    # The Store signs what's uploaded, so the package isn't signed here. Its version is the release's, with a
    # fourth part of 0 as the Store requires.
    $manifest = Join-Path $PSScriptRoot 'LeanSheets\Package.appxmanifest'
    $original = Get-Content $manifest -Raw
    try {
        ($original -replace 'Version="\d+\.\d+\.\d+\.\d+"', "Version=`"$Version.0`"") | Set-Content $manifest -NoNewline
        $packages = Join-Path $root "build\windows\msix"
        Invoke-Capped dotnet @('publish', $project, '-c', $Configuration, "-p:Platform=$Platform", '-r', $rid,
            '-p:WindowsPackageType=MSIX', '-p:GenerateAppxPackageOnBuild=true', '-p:AppxPackageSigningEnabled=false',
            '-p:UapAppxPackageBuildMode=StoreUpload', "-p:AppxPackageDir=$packages\", "-p:Version=$Version")
        Write-Host "MSIX in $packages"
    }
    finally {
        Set-Content $manifest $original -NoNewline
    }
}
