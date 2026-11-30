# install-buyer.ps1 - one-time setup for a customer machine that keeps its
# files (home PC). After this runs, launch.cmd on the desktop / at logon does
# the patching, so the buyer never touches it again.
#
#   .\install-buyer.ps1 -Source D:\maple-dist -Feed https://host/dist/
#   .\install-buyer.ps1 -Source D:\maple-dist -Feed https://host/dist/ -Startup
#
# Options:
#   -InstallDir   where it lands (default %LOCALAPPDATA%\MapleBot)
#   -Startup      register a logon shortcut that patches and starts the tools
#   -StartupDir   override the startup folder (used by tests)

param(
  [Parameter(Mandatory = $true)][string]$Source,
  [Parameter(Mandatory = $true)][string]$Feed,
  [string]$InstallDir = "",
  [switch]$Startup,
  [switch]$NoDesktop,
  [string]$StartupDir = ""
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($InstallDir)) {
  $InstallDir = Join-Path $env:LOCALAPPDATA 'MapleBot'
}
Write-Host ("install dir: {0}" -f $InstallDir)

if (Test-Path $InstallDir) { Remove-Item $InstallDir -Recurse -Force -ErrorAction SilentlyContinue }
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

if ($Source -like '*.zip') {
  Expand-Archive -Path $Source -DestinationPath $InstallDir -Force
} else {
  Copy-Item (Join-Path $Source '*') $InstallDir -Recurse -Force
}

# The feed is baked into launch.cmd at install time so the buyer's shortcut
# never needs editing.
$launch = Join-Path $InstallDir 'launch.cmd'
if (Test-Path $launch) {
  $text = Get-Content $launch -Raw
  $text = [regex]::Replace($text, 'set FEED=.*', ("set FEED=" + $Feed.TrimEnd('/') + '/'))
  [System.IO.File]::WriteAllText($launch, $text, (New-Object System.Text.ASCIIEncoding))
  Write-Host ("feed baked: {0}" -f $Feed)
}

$patch = Join-Path $InstallDir 'autopatch.exe'
if (Test-Path $patch) {
  Write-Host "first patch:"
  & $patch --base $Feed | ForEach-Object { Write-Host ("  " + $_) }
  if ($LASTEXITCODE -ne 0) { Write-Host ("  patch exit {0} - the bundled build still runs" -f $LASTEXITCODE) }
}

if ($Startup) {
  if ([string]::IsNullOrWhiteSpace($StartupDir)) {
    $StartupDir = [Environment]::GetFolderPath('Startup')
  }
  New-Item -ItemType Directory -Force -Path $StartupDir | Out-Null
  $lnk = Join-Path $StartupDir 'MapleBot.lnk'
  $shell = New-Object -ComObject WScript.Shell
  $sc = $shell.CreateShortcut($lnk)
  $sc.TargetPath = $launch
  $sc.WorkingDirectory = $InstallDir
  $sc.WindowStyle = 7
  $sc.Description = 'MapleBot (auto-patch on launch)'
  $sc.Save()
  Write-Host ("startup shortcut: {0}" -f $lnk)
}

# Desktop shortcut for the first run, so the buyer has one thing to click.
if (-not $NoDesktop) {
$desktop = [Environment]::GetFolderPath('Desktop')
if (Test-Path $desktop) {
  $lnk = Join-Path $desktop 'MapleBot.lnk'
  $shell = New-Object -ComObject WScript.Shell
  $sc = $shell.CreateShortcut($lnk)
  $sc.TargetPath = (Join-Path $InstallDir 'launch.cmd')
  $sc.WorkingDirectory = $InstallDir
  $sc.WindowStyle = 7
  $sc.Save()
  Write-Host ("desktop shortcut: {0}" -f $lnk)
}
}

Write-Host ("done: {0}" -f $InstallDir)
