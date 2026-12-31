<#
.SYNOPSIS
  Windows PowerShell launcher for migrate_android_game_data.sh over ADB.
.DESCRIPTION
  Auto-locates adb.exe, validates device connection and matching package versions,
  pushes migrate_android_game_data.sh with LF line endings to /data/local/tmp/,
  runs it, and cleans up the remote script afterward.
.EXAMPLE
  .\run_migrate.ps1 -Preset endfield-off-to-bili -DryRun
.EXAMPLE
  .\run_migrate.ps1 -Preset endfield-off-to-bili
.EXAMPLE
  .\run_migrate.ps1 -SrcPkg com.example.game -DstPkg com.example.game.bilibili -MoveDirs "AssetBundles" -DryRun
#>
[CmdletBinding()]
param(
  [ValidateSet("", "endfield-off-to-bili", "endfield-bili-to-off")]
  [string]$Preset = "",
  [string]$SrcPkg = "",
  [string]$DstPkg = "",
  [string]$MoveDirs = "",
  [string]$CopyFiles = "",
  [string]$CleanDst = "",
  [ValidateSet("move", "copy")]
  [string]$Mode = "move",
  [switch]$DryRun,
  [switch]$ForceCreateDst,
  [switch]$IgnoreVersionMismatch,
  [string]$AdbPath = "",
  [string]$Serial = ""
)

$ErrorActionPreference = "Stop"

function Resolve-Adb {
  param([string]$ExplicitPath)
  if ($ExplicitPath) {
    if (Test-Path $ExplicitPath) { return $ExplicitPath }
    throw "Specified AdbPath not found: $ExplicitPath"
  }
  $cmd = Get-Command adb -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  $candidates = @(
    "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe",
    "C:\platform-tools\adb.exe",
    "D:\tools\platform-tools-latest-windows\platform-tools\adb.exe"
  )
  foreach ($c in $candidates) {
    if (Test-Path $c) { return $c }
  }
  throw "adb.exe not found in PATH or common folders. Pass -AdbPath <path-to-adb.exe>."
}

$adb = Resolve-Adb -ExplicitPath $AdbPath
Write-Host "Using ADB: $adb"

$adbBaseArgs = @()
if ($Serial) {
  $adbBaseArgs = @("-s", $Serial)
}

# Check connected devices
$devicesOut = & $adb devices
$onlineDevices = $devicesOut | Where-Object { $_ -match "^\S+\s+device$" }
if ($onlineDevices.Count -eq 0) {
  throw "No authorized Android device detected. Enable USB Debugging and authorize this PC."
}
if ($onlineDevices.Count -gt 1 -and -not $Serial) {
  throw "Multiple ADB devices detected. Re-run with -Serial <device_id>."
}

# Resolve effective packages for version pre-check
$effSrc = $SrcPkg
$effDst = $DstPkg
if ($Preset -eq "endfield-off-to-bili") {
  if (-not $effSrc) { $effSrc = "com.hypergryph.endfield" }
  if (-not $effDst) { $effDst = "com.hypergryph.endfield.bilibili" }
} elseif ($Preset -eq "endfield-bili-to-off") {
  if (-not $effSrc) { $effSrc = "com.hypergryph.endfield.bilibili" }
  if (-not $effDst) { $effDst = "com.hypergryph.endfield" }
}

if (-not $effSrc -or -not $effDst) {
  throw "Specify -Preset or both -SrcPkg and -DstPkg."
}

function Get-PkgInfo {
  param([string]$Pkg)
  $dump = & $adb @adbBaseArgs shell dumpsys package $Pkg
  $vCode = ($dump | Select-String "versionCode=\d+" | Select-Object -First 1)
  $vName = ($dump | Select-String "versionName=\S+" | Select-Object -First 1)
  $user0 = ($dump | Select-String "User 0:" | Select-Object -First 1)
  $notLaunched = if ($user0) { $user0.Line -match "notLaunched=true" } else { $false }
  return @{
    VersionCode = if ($vCode) { ($vCode.Matches[0].Value -replace "versionCode=", "") } else { "" }
    VersionName = if ($vName) { ($vName.Matches[0].Value -replace "versionName=", "") } else { "" }
    NotLaunched = [bool]$notLaunched
  }
}

$srcInfo = Get-PkgInfo -Pkg $effSrc
$dstInfo = Get-PkgInfo -Pkg $effDst

Write-Host "Source [$effSrc]: versionName=$($srcInfo.VersionName) versionCode=$($srcInfo.VersionCode)"
Write-Host "Target [$effDst]: versionName=$($dstInfo.VersionName) versionCode=$($dstInfo.VersionCode) notLaunched=$($dstInfo.NotLaunched)"

if (-not $srcInfo.VersionCode) { throw "Source package $effSrc is not installed on device." }
if (-not $dstInfo.VersionCode) { throw "Target package $effDst is not installed on device." }

if (($srcInfo.VersionCode -ne $dstInfo.VersionCode -or $srcInfo.VersionName -ne $dstInfo.VersionName) -and -not $IgnoreVersionMismatch) {
  throw "Version mismatch between source ($($srcInfo.VersionName)/$($srcInfo.VersionCode)) and target ($($dstInfo.VersionName)/$($dstInfo.VersionCode)). Update both apps to the same version first (or pass -IgnoreVersionMismatch)."
}

if ($dstInfo.NotLaunched -and -not $ForceCreateDst) {
  Write-Warning "Target package $effDst has never been launched (notLaunched=true). Open it once on the device up to login/download prompt (do NOT tap download), then re-run."
}

# Prepare LF-only copy of the shell script to avoid CRLF breakage on Android mksh
$localSh = Join-Path $PSScriptRoot "migrate_android_game_data.sh"
if (-not (Test-Path $localSh)) {
  throw "Missing shell script: $localSh"
}
$tempLf = Join-Path $env:TEMP "migrate_android_game_data_lf.sh"
$raw = [System.IO.File]::ReadAllText($localSh)
[System.IO.File]::WriteAllText($tempLf, ($raw -replace "`r`n", "`n"), (New-Object System.Text.UTF8Encoding($false)))

$remoteSh = "/data/local/tmp/migrate_android_game_data.sh"
$shArgs = @()
if ($Preset) { $shArgs += @("--preset", $Preset) }
if ($SrcPkg) { $shArgs += @("--src-pkg", $SrcPkg) }
if ($DstPkg) { $shArgs += @("--dst-pkg", $DstPkg) }
if ($MoveDirs) { $shArgs += @("--move-dirs", $MoveDirs) }
if ($CopyFiles) { $shArgs += @("--copy-files", $CopyFiles) }
if ($CleanDst) { $shArgs += @("--clean-dst", $CleanDst) }
$shArgs += @("--mode", $Mode)
if ($DryRun) { $shArgs += "--dry-run" }
if ($ForceCreateDst) { $shArgs += "--force-create-dst" }

try {
  & $adb @adbBaseArgs push $tempLf $remoteSh
  if ($LASTEXITCODE -ne 0) { throw "adb push failed" }
  $argStr = ($shArgs | ForEach-Object { "'$_'" }) -join " "
  & $adb @adbBaseArgs shell "chmod +x $remoteSh && sh $remoteSh $argStr"
  $rc = $LASTEXITCODE
  if ($rc -ne 0) {
    throw "Migration script exited with code $rc"
  }
} finally {
  & $adb @adbBaseArgs shell "rm -f $remoteSh" | Out-Null
  Remove-Item -Force -ErrorAction SilentlyContinue $tempLf
}
