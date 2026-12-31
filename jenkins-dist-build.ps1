#
# PHREEQC x64 MSI distribution build for current Visual Studio / GitHub Actions.
# Optional environment overrides: DATE, VER, REL, NAME
#

$ErrorActionPreference = "Stop"

function Get-PythonCommand {
  if (Get-Command py -ErrorAction SilentlyContinue) {
    return @("py", "-3")
  }
  if (Get-Command python -ErrorAction SilentlyContinue) {
    return @("python")
  }
  if (Get-Command python3 -ErrorAction SilentlyContinue) {
    return @("python3")
  }
  throw "Python is required to compute REL from rel.py"
}

function Get-MSBuildPath {
  $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
  if (-not (Test-Path $vswhere)) {
    throw "vswhere.exe was not found"
  }
  $msbuild = & $vswhere -latest -products * -requires Microsoft.Component.MSBuild -find "MSBuild\**\Bin\MSBuild.exe" |
    Select-Object -First 1
  if ([string]::IsNullOrEmpty($msbuild) -or -not (Test-Path $msbuild)) {
    throw "MSBuild.exe was not found"
  }
  return $msbuild
}

function Get-VSInstallPath {
  $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
  $installPath = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath |
    Select-Object -First 1
  if ([string]::IsNullOrEmpty($installPath)) {
    throw "Visual Studio installation path was not found"
  }
  return $installPath
}

function Get-CrtMergeModule {
  param([string]$InstallPath)

  $redistRoot = Join-Path $InstallPath "VC\Redist\MSVC"
  if (-not (Test-Path $redistRoot)) {
    throw "Visual C++ redistributable directory was not found under $InstallPath"
  }

  $mergeDirs = @()
  $mergeDirs += Join-Path $redistRoot "v145\MergeModules"
  $mergeDirs += Get-ChildItem $redistRoot -Directory |
    Sort-Object Name -Descending |
    ForEach-Object { Join-Path $_.FullName "MergeModules" }

  foreach ($mergeDir in $mergeDirs) {
    if (-not (Test-Path $mergeDir)) {
      continue
    }
    $msm = Get-ChildItem $mergeDir -Filter "Microsoft_VC*_CRT_x64.msm" |
      Sort-Object Name -Descending |
      Select-Object -First 1
    if ($null -ne $msm) {
      return @{
        Dir = $mergeDir
        Name = $msm.Name
      }
    }
  }

  throw "x64 VC CRT merge modules were not found under $redistRoot"
}

function Get-WixInstallPath {
  $roots = @()
  if (-not [string]::IsNullOrEmpty($env:WIX)) {
    $roots += $env:WIX
  }
  $roots += @(
    "${env:ProgramFiles(x86)}\WiX Toolset v3.14\",
    "${env:ProgramFiles}\WiX Toolset v3.14\",
    "${env:ProgramFiles(x86)}\WiX Toolset v3.11\",
    "${env:ProgramFiles}\WiX Toolset v3.11\"
  )
  foreach ($root in $roots) {
    $trimmed = $root.TrimEnd('\')
    $bin = Join-Path $trimmed "bin"
    if (Test-Path (Join-Path $bin "WixTasks.dll")) {
      return $bin
    }
    if (Test-Path (Join-Path $trimmed "WixTasks.dll")) {
      return $trimmed
    }
  }
  throw "WiX Toolset v3.14 was not found"
}

function Get-WixTargetsPath {
  param([string]$WixInstallPath)

  $candidates = @(
    "${env:ProgramFiles(x86)}\MSBuild\Microsoft\WiX\v3.x\Wix.targets",
    "${env:ProgramFiles}\MSBuild\Microsoft\WiX\v3.x\Wix.targets",
    (Join-Path $WixInstallPath "Wix.targets"),
    (Join-Path $WixInstallPath "bin\Wix.targets")
  )
  foreach ($candidate in $candidates) {
    if (Test-Path $candidate) {
      return $candidate
    }
  }
  throw "Wix.targets was not found"
}

function Invoke-NativeChecked {
  param(
    [string]$FilePath,
    [string[]]$Arguments
  )
  Write-Output "$FilePath $($Arguments -join ' ')"
  & $FilePath @Arguments
  if ($LASTEXITCODE -ne 0) {
    throw "$FilePath failed with exit code $LASTEXITCODE"
  }
}

function Find-BuiltFile {
  param(
    [string]$BuildDir,
    [string]$Configuration,
    [string]$FileName
  )
  $candidates = @(
    (Join-Path $BuildDir "$Configuration\$FileName"),
    (Join-Path $BuildDir "bin\$Configuration\$FileName"),
    (Join-Path $BuildDir "$Configuration\phreeqc\$FileName")
  )
  foreach ($candidate in $candidates) {
    if (Test-Path $candidate) {
      return $candidate
    }
  }
  $found = Get-ChildItem -Path $BuildDir -Recurse -Filter $FileName -ErrorAction SilentlyContinue |
    Where-Object { $_.Directory.Name -eq $Configuration } |
    Select-Object -First 1
  if ($null -ne $found) {
    return $found.FullName
  }
  throw "Missing $FileName for configuration $Configuration under $BuildDir"
}

function Update-VersionFile {
  param([string]$Path)

  $content = [System.IO.File]::ReadAllText((Resolve-Path $Path))
  $content = $content `
    -replace "(#define PHREEQC_VER_MAJOR\s*)[0-9]*", "`${1}$Env:ver_major" `
    -replace "(#define PHREEQC_VER_MINOR\s*)[0-9]*", "`${1}$Env:ver_minor" `
    -replace "(#define PHREEQC_VER_PATCH\s*)[0-9]*", "`${1}$Env:ver_patch" `
    -replace "(#define PHREEQC_VER_TAG\s*)[0-9]*", "`${1} ($Env:VER_TAG)" `
    -replace "(#define PHREEQC_VER_NUMTAG\s*)[0-9]*", "`${1}$Env:VER_NUMTAG" `
    -replace "(#define PHREEQC_VER_REVISION\s*)[0-9]*", "`${1}$Env:REVISION" `
    -replace "(define *Major=\s*)[0-9]+", "`${1}$Env:ver_major" `
    -replace "(define *Minor=\s*)[0-9]+", "`${1}$Env:ver_minor" `
    -replace "(define *Build=\s*)[0-9]+", "`${1}$Env:REVISION" `
    -replace "@RELEASE_DATE@", "$Env:RELEASE_DATE" `
    -replace "@VER_DATE@", "$Env:RELEASE_DATE" `
    -replace "@VER@", "$Env:VER" `
    -replace "@VERSION@", "$Env:VER" `
    -replace "@VER_UC@", "$Env:VER_UC" `
    -replace "@REVISION@", "$Env:REL" `
    -replace "@MAJOR@", "$Env:ver_major" `
    -replace "@MINOR@", "$Env:ver_minor" `
    -replace "@REL@", "$Env:REL" `
    -replace "@VERSION_LONG@", "$Env:VERSION_LONG" `
    -replace "@PHREEQC_VER@", "$Env:VER" `
    -replace "@PHREEQC_DATE@", "$Env:RELEASE_DATE"
  $utf8 = New-Object System.Text.UTF8Encoding $false
  [System.IO.File]::WriteAllText((Resolve-Path $Path), $content, $utf8)
}

# set DATE
$parsedDate = $null
if ([string]::IsNullOrEmpty($Env:DATE)) {
  $parsedDate = Get-Date
}
else {
  $parsedDate = [datetime]::Parse($Env:DATE)
}
$Env:DATE = $parsedDate.ToString("MM/dd/yyyy")
$Env:RELEASE_DATE = $parsedDate.ToString("MMMM d, yyyy")

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

if ([string]::IsNullOrEmpty($Env:NAME)) {
  $Env:NAME = "phreeqc"
}

# set VER
if ([string]::IsNullOrEmpty($Env:VER)) {
  $request = Invoke-WebRequest https://raw.githubusercontent.com/usgs-coupled/phreeqc-version/main/phreeqc-version.txt -UseBasicParsing
  $v = ($request.Content.Trim()) -split "\."
  if ([string]::IsNullOrEmpty($v[2])) {
    $v += "0"
  }
  else {
    $v[2] = [string](1 + [int]$v[2])
  }
  $Env:VER = $v -join "."
}
$v = ($Env:VER) -split "\."
if ([string]::IsNullOrEmpty($v[0]) -or [string]::IsNullOrEmpty($v[1])) {
  throw "Bad VER"
}
if ($v.Length -lt 3 -or [string]::IsNullOrEmpty($v[2])) {
  $v = @($v[0], $v[1], "0")
  $Env:VER = $v -join "."
}
$Env:ver_major = $v[0]
$Env:ver_minor = $v[1]
$Env:ver_patch = $v[2]
if ([int]$Env:ver_major -gt 255 -or [int]$Env:ver_minor -gt 255) {
  throw "MSI Major/Minor cannot exceed 255: $Env:VER"
}

# set REL
if ([string]::IsNullOrEmpty($Env:REL)) {
  $relPy = Join-Path $env:TEMP "phreeqc-rel.py"
  Invoke-WebRequest https://raw.githubusercontent.com/usgs-coupled/phreeqc-version/main/rel.py -OutFile $relPy -UseBasicParsing
  $pythonCmd = Get-PythonCommand
  $pythonExe = $pythonCmd[0]
  $pythonArgs = @()
  if ($pythonCmd.Length -gt 1) {
    $pythonArgs = $pythonCmd[1..($pythonCmd.Length - 1)]
  }
  $HEAD = & $pythonExe @pythonArgs $relPy
  if ($HEAD -is [array]) {
    $HEAD = $HEAD[-1]
  }
  $Env:REL = "$HEAD".Trim()
}
if ($Env:REL -notmatch '^[0-9]+$') {
  throw "Bad REL: $Env:REL"
}
if ([int]$Env:REL -gt 65535) {
  throw "MSI Build cannot exceed 65535: $Env:REL"
}

$Env:VER_TAG = "r$Env:REL"
$Env:VER_NUMTAG = "-$Env:REL"
$Env:VERSION_LONG = "$Env:ver_major.$Env:ver_minor.$Env:ver_patch.$Env:REL"
$Env:VERSION = $Env:VER
$Env:VER_UC = $Env:VERSION.ToUpper()
$Env:REVISION = $Env:REL
$Env:MSI_VERSION = "$Env:ver_major.$Env:ver_minor.$Env:REL"
$Env:FULLPKG = "$Env:NAME-$Env:VER-$Env:REL"

Write-Output "Env:DATE=$Env:DATE"
Write-Output "Env:RELEASE_DATE=$Env:RELEASE_DATE"
Write-Output "Env:ver_major=$Env:ver_major"
Write-Output "Env:ver_minor=$Env:ver_minor"
Write-Output "Env:ver_patch=$Env:ver_patch"
Write-Output "Env:VER=$Env:VER"
Write-Output "Env:REL=$Env:REL"
Write-Output "Env:VERSION_LONG=$Env:VERSION_LONG"
Write-Output "Env:MSI_VERSION=$Env:MSI_VERSION"
Write-Output "Env:FULLPKG=$Env:FULLPKG"

$sed_files = @(
  'phreeqc_version.h',
  'src\class_main.cpp',
  'doc\RELEASE.TXT',
  'doc\README.Phreeqc.TXT'
)
foreach ($file in $sed_files) {
  if (-not (Test-Path $file)) {
    throw "Missing version file $file"
  }
  Update-VersionFile -Path $file
}

if (-not (Test-Path "HTMLversion\phreeqc3.chm")) {
  throw "Missing HTMLversion\phreeqc3.chm"
}
if (-not (Get-Command cmake -ErrorAction SilentlyContinue)) {
  throw "cmake was not found"
}

$MsBuild = Get-MSBuildPath
$vsInstall = Get-VSInstallPath
$crt = Get-CrtMergeModule -InstallPath $vsInstall
$wixInstall = Get-WixInstallPath
$wixTargets = Get-WixTargetsPath -WixInstallPath $wixInstall
$wixExtDir = $wixInstall
if (-not (Test-Path (Join-Path $wixExtDir "WixUIExtension.dll"))) {
  throw "WixUIExtension.dll was not found in $wixExtDir"
}

$Env:MergeDir = $crt.Dir
$Env:CrtMsm = $crt.Name
$Env:WIX = $wixInstall.TrimEnd('\')
$wixInstall = $Env:WIX
$wixExtDir = $wixExtDir.TrimEnd('\')
$wixTargets = $wixTargets.TrimEnd('\')

Write-Output "MSBuild=$MsBuild"
Write-Output "VSInstall=$vsInstall"
Write-Output "MergeDir=$($crt.Dir)"
Write-Output "CrtMsm=$($crt.Name)"
Write-Output "WIX=$wixInstall"
Write-Output "WixTargetsPath=$wixTargets"
Write-Output "WixExtDir=$wixExtDir"

$buildDir = Join-Path (Get-Location) "_build-msi"
Invoke-NativeChecked -FilePath "cmake" -Arguments @(
  "-S", ".",
  "-B", $buildDir,
  "-A", "x64"
)
Invoke-NativeChecked -FilePath "cmake" -Arguments @(
  "--build", $buildDir,
  "--config", "Release",
  "--target", "phreeqc",
  "--parallel"
)
Invoke-NativeChecked -FilePath "cmake" -Arguments @(
  "--build", $buildDir,
  "--config", "ClrRelease",
  "--target", "phreeqc",
  "--parallel"
)

$releaseExe = Find-BuiltFile -BuildDir $buildDir -Configuration "Release" -FileName "phreeqc.exe"
$clrExe = Find-BuiltFile -BuildDir $buildDir -Configuration "ClrRelease" -FileName "phreeqc.exe"
$clrConfig = $null
try {
  $clrConfig = Find-BuiltFile -BuildDir $buildDir -Configuration "ClrRelease" -FileName "phreeqc.exe.config"
}
catch {
  $clrConfig = $null
}

New-Item -ItemType Directory -Force -Path "x64\Release" | Out-Null
New-Item -ItemType Directory -Force -Path "x64\ClrRelease" | Out-Null
Copy-Item $releaseExe "x64\Release\phreeqc.exe" -Force
Copy-Item $clrExe "x64\ClrRelease\phreeqc.exe" -Force
if (-not [string]::IsNullOrEmpty($clrConfig) -and (Test-Path $clrConfig)) {
  Copy-Item $clrConfig "x64\ClrRelease\phreeqc.exe.config" -Force
}
else {
  Copy-Item "app.config" "x64\ClrRelease\phreeqc.exe.config" -Force
}

if (-not (Test-Path "x64\Release\phreeqc.exe")) {
  throw "Failed to stage x64\Release\phreeqc.exe"
}
if (-not (Test-Path "x64\ClrRelease\phreeqc.exe")) {
  throw "Failed to stage x64\ClrRelease\phreeqc.exe"
}
if (-not (Test-Path "x64\ClrRelease\phreeqc.exe.config")) {
  throw "Failed to stage x64\ClrRelease\phreeqc.exe.config"
}

$msiProps = @(
  "/p:Configuration=Release",
  "/p:Platform=x64",
  "/p:WixTargetsPath=$wixTargets",
  "/p:WixExtDir=$wixExtDir",
  "/p:WixInstallPath=$wixInstall",
  "/p:WixToolPath=$wixInstall",
  "/p:WixTasksPath=$(Join-Path $wixInstall 'WixTasks.dll')",
  "/p:Major=$Env:ver_major",
  "/p:Minor=$Env:ver_minor",
  "/p:Patch=$Env:ver_patch",
  "/p:Build=$Env:REL",
  "/p:MergeDir=$($crt.Dir)",
  "/p:CrtMsm=$($crt.Name)"
)

Invoke-NativeChecked -FilePath $MsBuild -Arguments (@(
  "msi\msi.wixproj",
  "/m",
  "/nologo"
) + $msiProps)

$builtMsi = "msi\bin\x64\Release\Phreeqc.msi"
$namedMsi = "phreeqc-$Env:VER-$Env:REL-x64.msi"
if (-not (Test-Path $builtMsi)) {
  throw "Missing $builtMsi"
}
Copy-Item $builtMsi $namedMsi -Force
if (-not (Test-Path $namedMsi)) {
  throw "Missing $namedMsi"
}

Write-Output "Built $namedMsi"
