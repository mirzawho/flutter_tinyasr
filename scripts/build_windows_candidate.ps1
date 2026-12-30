param(
  [Parameter(Mandatory = $true)]
  [string]$SourceDir
)

$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$sourceDir = (Resolve-Path $SourceDir).Path
$target = 'x86_64-pc-windows-msvc'
$rustVersion = '1.98.1'
$tinyAsrCommit = '39021c5372df3d311c9968583c60331e03ab097b'
$visualStudioInstallVersion = '17.14.37930.15'
$msvcToolset = '14.44.35207'
$windowsSdkVersion = '10.0.26100.0'

if (-not [Runtime.InteropServices.RuntimeInformation]::IsOSPlatform(
    [Runtime.InteropServices.OSPlatform]::Windows)) {
  throw 'The Windows candidate recipe requires a native Windows host.'
}
if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
  throw "The verified Windows target is native x86_64; found $env:PROCESSOR_ARCHITECTURE."
}

$os = Get-CimInstance Win32_OperatingSystem
if ($os.Caption -notmatch 'Windows Server 2022' -or $os.BuildNumber -ne '20348') {
  throw "The verified runner baseline is Windows Server 2022 build 20348; found $($os.Caption) build $($os.BuildNumber)."
}

foreach ($tool in @('git', 'python', 'rustup', 'cl', 'link', 'dumpbin')) {
  if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
    throw "Required Windows build tool is not available in PATH: $tool"
  }
}
if (-not $env:VCToolsVersion -or -not $env:VisualStudioVersion -or
    -not $env:WindowsSDKVersion) {
  throw 'Run this recipe from the Visual Studio x64 developer environment.'
}
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
if (-not (Test-Path -LiteralPath $vswhere)) {
  throw 'The pinned Visual Studio installation could not be located with vswhere.'
}
$actualVisualStudioInstallVersion = (& $vswhere -latest -products '*' -requires `
  Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationVersion).Trim()
if ($LASTEXITCODE -ne 0 -or $actualVisualStudioInstallVersion -ne $visualStudioInstallVersion) {
  throw "Visual Studio $visualStudioInstallVersion is required; found $actualVisualStudioInstallVersion."
}
$actualMsvcToolset = $env:VCToolsVersion.TrimEnd([char]92)
if ($actualMsvcToolset -ne $msvcToolset) {
  throw "MSVC toolset $msvcToolset is required; found $actualMsvcToolset."
}
$actualWindowsSdkVersion = $env:WindowsSDKVersion.TrimEnd([char]92)
if ($actualWindowsSdkVersion -ne $windowsSdkVersion) {
  throw "Windows SDK $windowsSdkVersion is required; found $actualWindowsSdkVersion."
}

$toolchain = (& rustup run $rustVersion rustc --version).Trim()
if ($LASTEXITCODE -ne 0 -or $toolchain -notmatch "^rustc $([regex]::Escape($rustVersion)) ") {
  throw "Rust $rustVersion is required; found $toolchain."
}
$targetList = & rustup target list --installed --toolchain $rustVersion
if ($LASTEXITCODE -ne 0 -or $targetList -notcontains $target) {
  throw "Rust target $target is not installed for Rust $rustVersion."
}

function Invoke-Checked {
  param(
    [Parameter(Mandatory = $true)][string]$Command,
    [Parameter(Mandatory = $true)][string[]]$Arguments
  )
  & $Command @Arguments
  if ($LASTEXITCODE -ne 0) {
    throw "$Command failed with exit code $LASTEXITCODE."
  }
}

$python = (Get-Command python).Source
$git = (Get-Command git).Source
Invoke-Checked $python @(
  (Join-Path $repoRoot 'scripts/check_upstream_lock.py'),
  '--source-dir',
  $sourceDir
)
Invoke-Checked $python @(
  (Join-Path $repoRoot 'scripts/apply_upstream_patches.py'),
  '--source-dir',
  $sourceDir
)

$patchApplied = $true
$priorRustFlags = $env:RUSTFLAGS
$env:RUSTFLAGS = '-C target-cpu=x86-64 -C target-feature=+crt-static'
try {
  Invoke-Checked 'rustup' @(
    'run', $rustVersion, 'cargo', 'fetch', '--locked',
    '--manifest-path', (Join-Path $sourceDir 'Cargo.toml')
  )
  Invoke-Checked 'rustup' @(
    'run', $rustVersion, 'cargo', 'test', '--offline', '--locked',
    '--manifest-path', (Join-Path $sourceDir 'Cargo.toml'),
    '--target', $target, '--features', 'c-api'
  )
  Invoke-Checked 'rustup' @(
    'run', $rustVersion, 'cargo', 'build', '--offline', '--locked',
    '--manifest-path', (Join-Path $sourceDir 'Cargo.toml'),
    '--target', $target, '--release', '--features', 'c-api'
  )
}
finally {
  if ($patchApplied) {
    Invoke-Checked $python @(
      (Join-Path $repoRoot 'scripts/apply_upstream_patches.py'),
      '--source-dir', $sourceDir, '--reverse'
    )
    $patchApplied = $false
  }
  if ($null -eq $priorRustFlags) {
    Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue
  }
  else {
    $env:RUSTFLAGS = $priorRustFlags
  }
}
$sourceStatus = & $git -C $sourceDir status --porcelain
if ($LASTEXITCODE -ne 0 -or $sourceStatus) {
  throw 'The upstream checkout was not restored to a clean state after the build.'
}

$buildDir = Join-Path $sourceDir "target\$target\release"
$staticLibrary = @(
  (Join-Path $buildDir 'tinyasr.lib'),
  (Join-Path $buildDir 'libtinyasr.lib')
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $staticLibrary) {
  throw "Cargo did not produce the TinyASR MSVC static library in $buildDir."
}

$artifactDir = Join-Path $repoRoot 'native/artifacts/windows-x64'
New-Item -ItemType Directory -Force -Path $artifactDir | Out-Null
$artifact = Join-Path $artifactDir 'tinyasr.dll'
$importLibrary = Join-Path $artifactDir 'tinyasr-import.lib'
$entryObject = Join-Path $artifactDir 'dll_entry.obj'
$definition = Join-Path $repoRoot 'native/windows/tinyasr.exports.def'
$entrySource = Join-Path $repoRoot 'native/windows/dll_entry.c'
$cl = (Get-Command cl).Source
$link = (Get-Command link).Source
$dumpbin = (Get-Command dumpbin).Source

Invoke-Checked $cl @('/nologo', '/MT', '/O2', '/c', $entrySource, "/Fo$entryObject")
Invoke-Checked $link @(
  '/nologo', '/DLL', '/MACHINE:X64', "/DEF:$definition",
  "/OUT:$artifact", "/IMPLIB:$importLibrary", "/WHOLEARCHIVE:$staticLibrary",
  '/DYNAMICBASE', '/NXCOMPAT', $entryObject,
  'advapi32.lib', 'bcrypt.lib', 'kernel32.lib', 'ntdll.lib', 'userenv.lib', 'ws2_32.lib'
)

$peBytes = [IO.File]::ReadAllBytes($artifact)
if ($peBytes.Length -lt 256 -or $peBytes[0] -ne 0x4d -or $peBytes[1] -ne 0x5a) {
  throw 'The TinyASR Windows candidate is not a PE image.'
}
$peOffset = [BitConverter]::ToInt32($peBytes, 0x3c)
if ($peOffset -lt 0 -or ($peOffset + 26) -gt $peBytes.Length -or
    $peBytes[$peOffset] -ne 0x50 -or $peBytes[$peOffset + 1] -ne 0x45 -or
    $peBytes[$peOffset + 2] -ne 0 -or $peBytes[$peOffset + 3] -ne 0) {
  throw 'The TinyASR Windows candidate has an invalid PE header.'
}
$machine = [BitConverter]::ToUInt16($peBytes, $peOffset + 4)
$characteristics = [BitConverter]::ToUInt16($peBytes, $peOffset + 22)
$optionalMagic = [BitConverter]::ToUInt16($peBytes, $peOffset + 24)
if ($machine -ne 0x8664 -or $optionalMagic -ne 0x20b) {
  throw 'The TinyASR Windows candidate is not a 64-bit x86_64 PE DLL.'
}
if (($characteristics -band 0x2000) -eq 0) {
  throw 'The TinyASR Windows candidate is not a PE DLL.'
}

$requiredSymbols = Get-Content -LiteralPath $definition |
  Where-Object { $_ -match '^\s{2}[A-Za-z_][A-Za-z0-9_]*\s*$' } |
  ForEach-Object { $_.Trim() }
if ($requiredSymbols.Count -ne 40) {
  throw "Expected 40 pinned C API exports; found $($requiredSymbols.Count)."
}
$exportsOutput = (& $dumpbin /nologo /exports $artifact 2>&1 | Out-String)
if ($LASTEXITCODE -ne 0) {
  throw 'dumpbin could not inspect the TinyASR DLL exports.'
}
foreach ($symbol in $requiredSymbols) {
  if ($exportsOutput -notmatch "(?m)^\s*\d+\s+\w+\s+[0-9A-Fa-f]+\s+$([regex]::Escape($symbol))\s*$") {
    throw "The TinyASR Windows DLL is missing C API export $symbol."
  }
}
Write-Output "Verified C API exports ($($requiredSymbols.Count)):"
$requiredSymbols | ForEach-Object { Write-Output "  $_" }

$dependenciesOutput = (& $dumpbin /nologo /dependents $artifact 2>&1 | Out-String)
if ($LASTEXITCODE -ne 0) {
  throw 'dumpbin could not inspect the TinyASR DLL dependencies.'
}
$dependencies = @(
  [regex]::Matches($dependenciesOutput, '(?im)^\s*([A-Za-z0-9_.-]+\.dll)\s*$') |
    ForEach-Object { $_.Groups[1].Value }
)
if ($dependencies.Count -eq 0) {
  throw 'No direct Windows DLL dependencies were found in the candidate.'
}
foreach ($dependency in $dependencies) {
  $apiSet = $dependency.StartsWith('api-ms-win-', [StringComparison]::OrdinalIgnoreCase) -or
    $dependency.StartsWith('ext-ms-win-', [StringComparison]::OrdinalIgnoreCase)
  $systemDll = Test-Path -LiteralPath (Join-Path (Join-Path $env:WINDIR 'System32') $dependency)
  if (-not $apiSet -and -not $systemDll) {
    throw "The candidate depends on a non-system DLL absent from its package: $dependency"
  }
}
Write-Output 'Resolved Windows DLL dependencies:'
$dependencies | Sort-Object -Unique | ForEach-Object { Write-Output "  $_" }

$sha256 = (Get-FileHash -LiteralPath $artifact -Algorithm SHA256).Hash.ToLowerInvariant()
[IO.File]::WriteAllText("$artifact.sha256", "$sha256`n", [Text.UTF8Encoding]::new($false))
$metadata = [ordered]@{
  schemaVersion = 1
  platform = 'windows'
  target = $target
  architecture = 'x86_64'
  testedWindows = $os.Caption
  windowsBuild = $os.BuildNumber
  rustVersion = $rustVersion
  visualStudioVersion = $env:VisualStudioVersion
  visualStudioInstallVersion = $actualVisualStudioInstallVersion
  msvcToolset = $actualMsvcToolset
  windowsSdkVersion = $actualWindowsSdkVersion
  tinyasrCommit = $tinyAsrCommit
  cApiVersion = 10
  profile = 'release'
  features = @('c-api')
  sha256 = $sha256
}
[IO.File]::WriteAllText(
  "$artifact.target.json",
  (($metadata | ConvertTo-Json -Depth 4) + "`n"),
  [Text.UTF8Encoding]::new($false)
)
$sourceBundle = Join-Path $artifactDir 'tinyasr-corresponding-source.zip'
& python (Join-Path $repoRoot 'scripts/package_tinyasr_corresponding_source.py') `
  --source-dir $sourceDir `
  --artifact $artifact `
  --target windows-x64 `
  --output $sourceBundle
if ($LASTEXITCODE -ne 0) {
  throw 'Could not package the Windows candidate corresponding source.'
}

Write-Output "Built $artifact ($target, $($os.Caption), build $($os.BuildNumber))"
Write-Output "Rust $rustVersion, Visual Studio $actualVisualStudioInstallVersion, MSVC $actualMsvcToolset, Windows SDK $actualWindowsSdkVersion"
Write-Output "TinyASR API 10, SHA-256 $sha256"
