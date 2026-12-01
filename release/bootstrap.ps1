# bootstrap.ps1 - PC-bang friendly entry point.
#
# A cafe machine is wiped on reboot, so nothing may depend on a previous
# install. Everything is staged into %TEMP%\maplebot from a USB folder or a zip,
# patched from the feed if it is reachable, then started. Run it again after a
# reboot and you are back to the same state.
#
#   .\bootstrap.ps1 -Source D:\maple-dist
#   .\bootstrap.ps1 -Source D:\maple-dist.zip -Feed https://host/dist/
#   .\bootstrap.ps1 -Source D:\maple-dist -StageOnly

param(
  [string]$Source = "",
  [string]$Feed = "https://raw.githubusercontent.com/dododo13579123-dot/maple-dist/main/release/",
  [switch]$StageOnly,
  [switch]$NoPatch,
  [string]$WorkDir = ""
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($Source)) { $Source = $PSScriptRoot }
if ([string]::IsNullOrWhiteSpace($WorkDir)) { $work = Join-Path $env:TEMP 'maplebot' }
else { $work = $WorkDir }
Write-Host ("stage: {0} -> {1}" -f $Source, $work)

if (Test-Path $work) { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }
New-Item -ItemType Directory -Force -Path $work | Out-Null

if ($Source -like '*.zip') {
  Expand-Archive -Path $Source -DestinationPath $work -Force
} else {
  Copy-Item (Join-Path $Source '*') $work -Recurse -Force
}

$patch = Join-Path $work 'autopatch.exe'
if (-not (Test-Path $patch)) { throw "autopatch.exe missing in $work" }

if (-not $NoPatch) {
  Write-Host ("patch: {0}" -f $Feed)
  & $patch --base $Feed | ForEach-Object { Write-Host ("  " + $_) }
  if ($LASTEXITCODE -ne 0) {
    Write-Host ("patch skipped/failed (exit {0}); running the staged build" -f $LASTEXITCODE)
  }
}

# The string baseline is per-boot and per-client-build: rebuild it when missing.
$base = Join-Path $work 'kstr_base.txt'
$game = Get-Process -Name msw -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not (Test-Path $base) -and $game -ne $null) {
  $kstr = Join-Path $work 'build\kstr.exe'
  if (Test-Path $kstr) {
    Write-Host ("baseline: building from pid {0} (about 6 s)" -f $game.Id)
    $kp = Start-Process -FilePath $kstr -ArgumentList @($game.Id, $base) -NoNewWindow -Wait -PassThru
    if ($kp.ExitCode -ne 0) { Write-Host ("baseline: kstr exit {0}" -f $kp.ExitCode) }
  }
} elseif (-not (Test-Path $base)) {
  Write-Host "baseline: skipped (msw.exe not running) - captcha_solver will build it on first run"
}

if ($StageOnly) {
  Write-Host ("staged: {0}" -f $work)
  exit 0
}

# Start the tool set. Missing pieces are skipped, not fatal.
$starts = @(
  @{ exe = 'build\geotam.exe'; args = '' },
  @{ exe = 'build\rune_tool.exe'; args = '--pid 0 --auto' }
)
foreach ($s in $starts) {
  $p = Join-Path $work $s.exe
  if (Test-Path $p) {
    if ($s.args -ne '') { Start-Process -FilePath $p -ArgumentList $s.args -WindowStyle Minimized }
    else { Start-Process -FilePath $p -WindowStyle Minimized }
    Write-Host ("started: {0}" -f $s.exe)
  }
}

$cap = Join-Path $work 'captcha_solver.ps1'
if (Test-Path $cap) {
  Start-Process -FilePath 'powershell' -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $cap) -WindowStyle Minimized
  Write-Host "started: captcha_solver.ps1"
}

Write-Host ("ready: {0}" -f $work)
