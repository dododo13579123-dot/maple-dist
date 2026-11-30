# uninstall-buyer.ps1 - remove the install, the shortcuts and the startup entry.
#
#   .\uninstall-buyer.ps1
#   .\uninstall-buyer.ps1 -InstallDir C:\path -RemoveFiles

param(
  [string]$InstallDir = "",
  [switch]$RemoveFiles
)

$ErrorActionPreference = 'Continue'
if ([string]::IsNullOrWhiteSpace($InstallDir)) {
  $InstallDir = Join-Path $env:LOCALAPPDATA 'MapleBot'
}

taskkill /f /im geotam.exe 2>$null | Out-Null
taskkill /f /im rune_tool.exe 2>$null | Out-Null

$startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'MapleBot.lnk'
$desktop = Join-Path ([Environment]::GetFolderPath('Desktop')) 'MapleBot.lnk'
foreach ($l in @($startup, $desktop)) {
  if (Test-Path $l) { Remove-Item $l -Force; Write-Host ("removed {0}" -f $l) }
}

if ($RemoveFiles -and (Test-Path $InstallDir)) {
  Remove-Item $InstallDir -Recurse -Force
  Write-Host ("removed {0}" -f $InstallDir)
} else {
  Write-Host ("files kept at {0} (pass -RemoveFiles to delete)" -f $InstallDir)
}
