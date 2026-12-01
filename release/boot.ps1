# boot.ps1 - single-instance launcher for the whole stack.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File boot.ps1 -Feed https://host/release/
#   powershell -NoProfile -ExecutionPolicy Bypass -File boot.ps1 -Restart
#
# One machine-wide mutex (Global\MapleBot.Stack) guards startup: a second copy
# exits without starting anything. Each child is checked by name before it is
# started too, so a stale desktop shortcut cannot stack a second macro.

param(
  [string]$Feed = "",
  [switch]$Restart,
  [switch]$NoPatch,
  [int]$LockWaitMs = 3000
)

$ErrorActionPreference = 'Continue'
$root = $PSScriptRoot
$build = Join-Path $root 'build'

function Write-Boot([string]$m) { Write-Host ("[boot] " + $m) }

function Get-ProcId([string]$name) {
  $p = Get-Process -Name $name -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($p) { return $p.Id }
  return 0
}

function Test-ScriptRunning([string]$leaf) {
  try {
    $hit = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
           Where-Object { $_.CommandLine -like ("*" + $leaf + "*") } | Select-Object -First 1
    return [bool]$hit
  } catch {
    return $false
  }
}

# ---------------------------------------------------------------- mutex -----
$mtx = $null
$owned = $false
try {
  $created = $false
  $mtx = [System.Threading.Mutex]::new($false, 'Global\MapleBot.Stack', [ref]$created)
  try { $owned = $mtx.WaitOne($LockWaitMs) }
  catch [System.Threading.AbandonedMutexException] { $owned = $true }
} catch {
  Write-Boot ("mutex unavailable: " + $_.Exception.Message)
  $owned = $false
}

if (-not $owned) {
  Write-Boot 'already running - not starting a second copy'
  exit 0
}

try {
  if ($Restart) {
    foreach ($n in @('maplebot', 'rune_tool', 'geotam', 'keycapture', 'watch')) {
      & taskkill /f /im "$n.exe" 2>$null | Out-Null
    }
    $ps = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
          Where-Object { $_.CommandLine -like '*watchdog.ps1*' -or $_.CommandLine -like '*supervisor.ps1*' }
    foreach ($p in @($ps)) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 800
    Write-Boot 'restart: previous stack stopped'
  }

  if (-not $NoPatch -and $Feed -ne '') {
    $patch = Join-Path $root 'autopatch.exe'
    if (Test-Path $patch) {
      Write-Boot ("patch: " + $Feed)
      & $patch --base $Feed | ForEach-Object { Write-Boot ("  " + $_) }
    }
  }

  # macro first, then the watcher that supervises it.
  if ((Get-ProcId 'maplebot') -eq 0) {
    $exe = Join-Path $root 'maplebot.exe'
    if (Test-Path $exe) {
      Start-Process -FilePath $exe -WorkingDirectory $root | Out-Null
      Write-Boot 'started maplebot.exe'
    } else {
      Write-Boot 'maplebot.exe not found'
    }
  } else {
    Write-Boot 'maplebot.exe already running'
  }

  $wd = Join-Path $root 'watchdog.ps1'
  if (Test-Path $wd) {
    if (Test-ScriptRunning 'watchdog.ps1') {
      Write-Boot 'watchdog.ps1 already running'
    } else {
      Start-Process -FilePath 'powershell' -WorkingDirectory $root -WindowStyle Minimized `
        -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $wd + '"')) | Out-Null
      Write-Boot 'started watchdog.ps1'
    }
  } else {
    Write-Boot 'watchdog.ps1 not found'
  }

  Write-Boot 'ready'
}
finally {
  if ($owned -and $mtx) { try { $mtx.ReleaseMutex() } catch { } }
  if ($mtx) { try { $mtx.Dispose() } catch { } }
}
