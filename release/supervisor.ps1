# supervisor.ps1 - run the macro, pause it for a captcha or a rune, resume it.
#
#   .\supervisor.ps1 -Macro maplebot.exe -Coord 0x70B17F9800 -Attack 17
#   .\supervisor.ps1 -Macro maplebot.exe -Dry -NoPatch
#
# Per event:
#   captcha : suspend macro -> run the solver until the prompt is gone -> resume
#   rune    : suspend macro -> hunt / approach / solve / return -> resume
#
# settings.ini (written by settings.ps1) supplies stop_vk; pressing it resumes
# the macro and exits the supervisor.

param(
  [string]$Macro = "maplebot.exe",
  [string]$Coord = "",
  [int]$Attack = 0,
  [int]$Jump = 18,
  [int]$PollMs = 2000,
  [string]$Feed = "",
  [switch]$Dry,
  [switch]$NoPatch,
  [switch]$AutoCalib
)

$ErrorActionPreference = 'Continue'
$root = $PSScriptRoot
$build = Join-Path $root 'build'

$procctl = Join-Path $root 'procctl.exe'
if (-not (Test-Path $procctl)) { $procctl = Join-Path $build 'procctl.exe' }
$rune = Join-Path $build 'rune_tool.exe'
$cap = Join-Path $root 'captcha_solver.ps1'
$patch = Join-Path $root 'autopatch.exe'

Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class HotKey {
  [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
}
"@

function Write-Log([string]$m) {
  Write-Host ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $m)
}

if (-not $NoPatch -and $Feed -ne '' -and (Test-Path $patch)) {
  Write-Log "patch: $Feed"
  & $patch --base $Feed | ForEach-Object { Write-Log ("  " + $_) }
}

$stopVk = 0
$iniPath = Join-Path $root 'settings.ini'
if (Test-Path $iniPath) {
  $line = Get-Content $iniPath -Encoding utf8 | Where-Object { $_ -like 'stop_vk=*' }
  if ($line) { $stopVk = [int](($line -replace 'stop_vk=', '').Trim()) }
}

function Get-MacroPid {
  $name = [IO.Path]::GetFileNameWithoutExtension($Macro)
  $pr = Get-Process -Name $name -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($pr) { return $pr.Id }
  return 0
}

function Pause-Macro {
  if ($Dry) { Write-Log 'dry: would suspend'; return 0 }
  $id = Get-MacroPid
  if ($id -eq 0) { Write-Log ("macro '{0}' not running" -f $Macro); return 0 }
  if (Test-Path $procctl) { & $procctl suspend ("pid:" + $id) | Out-Null }
  return $id
}

function Resume-Macro([int]$id) {
  if ($Dry) { Write-Log 'dry: would resume'; return }
  if ($id -le 0) { return }
  if (Test-Path $procctl) { & $procctl resume ("pid:" + $id) | Out-Null }
}

function Test-Captcha {
  if (-not (Test-Path $cap)) { return $false }
  $report = Join-Path $root 'captcha_once.txt'
  Remove-Item $report -Force -ErrorAction SilentlyContinue
  & powershell -NoProfile -ExecutionPolicy Bypass -File $cap -Once 2>$null | Out-Null
  if (-not (Test-Path $report)) { return $false }
  $line = Get-Content $report -Encoding utf8 | Where-Object { $_ -like 'prompt=*' }
  return ($line -eq 'prompt=True')
}

function Test-RunePanel {
  if (-not (Test-Path $rune)) { return $false }
  & $rune --pid 0 --once 2>$null | Out-Null
  return ($LASTEXITCODE -eq 0)
}

# Coordinate: settings.ini -> command line -> auto-discovery. memfind prints
# exactly one confirm line, so the address can be parsed and stored without a
# human copying it.
if ($Coord -eq '' -and (Test-Path $iniPath)) {
  $cl = Get-Content $iniPath -Encoding utf8 | Where-Object { $_ -like 'coord_addr=*' }
  if ($cl) { $Coord = ($cl -replace 'coord_addr=', '').Trim() }
}
if ($AutoCalib -and $Coord -eq '') {
  $mf = Join-Path $build 'memfind.exe'
  if (Test-Path $mf) {
    Write-Log 'auto-calibrating coordinate (memfind, ~20 s, character must be able to walk)'
    $out = & $mf --pid 0 --type float 2>$null
    $hit = $out | Select-String -Pattern '--track (0x[0-9A-Fa-f]+)' | Select-Object -First 1
    if ($hit) {
      $Coord = $hit.Matches[0].Groups[1].Value
      Write-Log ("coord discovered: {0}" -f $Coord)
      $lines = @()
      if (Test-Path $iniPath) { $lines = @(Get-Content $iniPath -Encoding utf8 | Where-Object { $_ -notlike 'coord_addr=*' }) }
      $lines += ("coord_addr={0}" -f $Coord)
      [IO.File]::WriteAllLines($iniPath, $lines, (New-Object Text.UTF8Encoding($false)))
    } else {
      Write-Log 'auto-calibration found nothing; screen-only mode'
    }
  }
}
Write-Log ("supervisor: macro={0} coord={1} attack={2} jump={3} stop_vk={4} dry={5}" -f `
  $Macro, $Coord, $Attack, $Jump, $stopVk, [bool]$Dry)

while ($true) {
  try {
    if ($stopVk -gt 0 -and ([HotKey]::GetAsyncKeyState($stopVk) -band 0x8000)) {
      Write-Log 'stop key -> resuming macro and exiting'
      $stopId = Get-MacroPid
      if ($stopId -gt 0 -and (Test-Path $procctl)) { & $procctl resume ("pid:" + $stopId) | Out-Null }
      exit 0
    }

    if (Test-Captcha) {
      Write-Log 'captcha detected -> pausing macro'
      $id = Pause-Macro

      $solver = $null
      if (-not $Dry) {
        $solver = Start-Process -FilePath 'powershell' -PassThru -WindowStyle Hidden -ArgumentList (
          '-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $cap)
      }
      $deadline = (Get-Date).AddSeconds(30)
      while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 1500
        if (-not (Test-Captcha)) { break }
      }
      if ($solver -ne $null) { Stop-Process -Id $solver.Id -Force -ErrorAction SilentlyContinue }

      Resume-Macro $id
      Write-Log 'captcha handled -> macro resumed'
      Start-Sleep -Milliseconds 800
      continue
    }

    if (Test-RunePanel) {
      Write-Log 'rune panel detected -> pausing macro'
      $id = Pause-Macro

      $runeArgs = @('--pid', '0', '--auto', '--run-once', '--jump', "$Jump", '--attack', "$Attack")
      if ($Coord -ne '') { $runeArgs += @('--coord', $Coord) }
      if (-not $Dry) {
        & $rune $runeArgs
      } else {
        Write-Log 'dry: would run the rune cycle'
      }

      Resume-Macro $id
      Write-Log 'rune handled -> macro resumed'
      Start-Sleep -Milliseconds 800
      continue
    }
  } catch {
    Write-Log ("error: " + $_.Exception.Message)
  }
  Start-Sleep -Milliseconds $PollMs
}
