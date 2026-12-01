# watchdog.ps1 - 무한 감시. 무언가 죽으면 다시 살린다.
#
#   .\watchdog.ps1
#   .\watchdog.ps1 -CheckSeconds 20
#
# 감시 대상:
#   maplebot.exe   (패널)   -> 꺼지면 재시작
#   supervisor.ps1 (봇 본체) -> status.txt 하트비트가 끊기면 재시작
#   msw.exe        (게임)   -> 꺼지면 game_path로 재실행 (설정 시)
#   사망 화면               -> 부활 키 입력 (revive_vk)

param(
  [int]$CheckSeconds = 20,
  [switch]$NoPanel,
  [switch]$NoGame
)

$ErrorActionPreference = 'Continue'
$root = $PSScriptRoot
$build = Join-Path $root 'build'
$defaultFeed = 'https://raw.githubusercontent.com/dododo13579123-dot/maple-dist/main/release/'

Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class WD {
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
}
"@

function Log([string]$m) {
  Write-Host ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $m)
}

function Get-Setting([string]$key, [string]$fallback) {
  $ini = Join-Path $root 'settings.ini'
  if (Test-Path $ini) {
    $line = Get-Content $ini -Encoding utf8 | Where-Object { $_ -like "$key=*" } | Select-Object -First 1
    if ($line) { return (($line -replace "$key=", '').Trim()) }
  }
  return $fallback
}

function Get-Feed {
  $l = Join-Path $root 'launch.cmd'
  if (Test-Path $l) {
    $line = Get-Content $l -Encoding utf8 | Where-Object { $_ -like 'set FEED=*' } | Select-Object -First 1
    if ($line) { return (($line -replace 'set FEED=', '').Trim()) }
  }
  return $defaultFeed
}

function Notify([string]$t) {
  $url = Get-Setting 'webhook' ''
  if ([string]::IsNullOrWhiteSpace($url)) { return }
  try {
    $body = @{ content = ("[MapleBot] " + $t); username = 'MapleBot' } | ConvertTo-Json -Compress
    Invoke-RestMethod -Uri $url -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 8 | Out-Null
  } catch { }
}

function SupervisorAlive {
  $p = Join-Path $root 'status.txt'
  if (-not (Test-Path $p)) { return $false }
  return (((Get-Date) - (Get-Item $p).LastWriteTime).TotalSeconds -lt 25)
}

function Start-Supervisor {
  $sup = Join-Path $root 'supervisor.ps1'
  if (-not (Test-Path $sup)) { return }
  $supArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $sup,
               '-Macro', 'maplebot.exe',
               '-Attack', (Get-Setting 'attack_vk' '17'),
               '-Jump', (Get-Setting 'jump_vk' '18'),
               '-Interact', (Get-Setting 'interact_vk' '90'),
               '-Features', 'captcha,rune,gather,learn', '-AutoLearn',
               '-Feed', (Get-Feed))
  Start-Process -FilePath 'powershell' -ArgumentList $supArgs -WorkingDirectory $root -WindowStyle Hidden
  Log 'supervisor 재시작'
}

function PanelAlive {
  return ((Get-Process maplebot -ErrorAction SilentlyContinue | Measure-Object).Count -gt 0)
}

function GameProc {
  return (Get-Process msw -ErrorAction SilentlyContinue | Select-Object -First 1)
}

function Test-DeathScreen {
  $grab = Join-Path $build 'grab.exe'
  $ocr = Join-Path $root 'ocr.ps1'
  if (-not (Test-Path $grab) -or -not (Test-Path $ocr)) { return $false }
  $p = GameProc
  if ($null -eq $p -or $p.MainWindowHandle -eq 0) { return $false }
  if ([WD]::IsIconic($p.MainWindowHandle)) { [void][WD]::ShowWindow($p.MainWindowHandle, 9); Start-Sleep -Milliseconds 400 }

  $bmp = Join-Path $env:TEMP 'wd_frame.bmp'
  Remove-Item $bmp -Force -ErrorAction SilentlyContinue
  & $grab $p.Id $bmp 2>$null | Out-Null
  if (-not (Test-Path $bmp)) { return $false }

  try {
    Add-Type -AssemblyName System.Drawing
    $img = [System.Drawing.Bitmap]::FromFile($bmp)
    $x = [int]($img.Width * 0.20); $y = [int]($img.Height * 0.40)
    $w = [int]($img.Width * 0.60); $h = [int]($img.Height * 0.45)
    $crop = $img.Clone((New-Object System.Drawing.Rectangle($x, $y, $w, $h)), $img.PixelFormat)
    $png = Join-Path $env:TEMP 'wd_crop.png'
    $crop.Save($png, [System.Drawing.Imaging.ImageFormat]::Png)
    $crop.Dispose(); $img.Dispose()

    $txt = Join-Path $env:TEMP 'wd_ocr.txt'
    Remove-Item $txt -Force -ErrorAction SilentlyContinue
    & powershell -NoProfile -ExecutionPolicy Bypass -File $ocr -Path $png -Out $txt 2>$null | Out-Null
    if (-not (Test-Path $txt)) { return $false }
    $s = ((Get-Content $txt -Raw -Encoding utf8) -replace '\s', '')
    Remove-Item $bmp -Force -ErrorAction SilentlyContinue
    return ($s -match '부활|REVIVE|마을로')
  } catch {
    return $false
  }
}

function PressRevive([int]$vk) {
  $p = GameProc
  if ($null -eq $p -or $p.MainWindowHandle -eq 0) { return }
  [void][WD]::ShowWindow($p.MainWindowHandle, 9)
  [void][WD]::SetForegroundWindow($p.MainWindowHandle)
  Start-Sleep -Milliseconds 150
  [WD]::keybd_event([byte]$vk, 0, 0, [UIntPtr]::Zero)
  Start-Sleep -Milliseconds 60
  [WD]::keybd_event([byte]$vk, 0, 2, [UIntPtr]::Zero)
}

Log ('watchdog 시작 (check={0}s)' -f $CheckSeconds)
$n = 0
$deathTries = 0
$gamePath = Get-Setting 'game_path' ''
$reviveVk = [int](Get-Setting 'revive_vk' '13')

while ($true) {
  $n++
  try { [IO.File]::WriteAllText((Join-Path $root 'wd_heartbeat.txt'), (Get-Date -Format o)) } catch { }

  if (-not $NoPanel -and -not (PanelAlive)) {
    $exe = Join-Path $root 'maplebot.exe'
    if (Test-Path $exe) { Start-Process -FilePath $exe -WorkingDirectory $root; Log '패널 재시작' }
  }

  if (-not $NoGame) {
    if ($null -eq (GameProc)) {
      if ($gamePath -ne '' -and (Test-Path $gamePath)) {
        Start-Process -FilePath $gamePath
        Log '게임 재실행'
        Notify '게임 종료 감지 -> 재실행'
        Start-Sleep -Seconds 20
      } elseif (($n % 15) -eq 0) {
        Log '게임 꺼짐 (settings.ini game_path 미설정)'
      }
    } elseif (Test-DeathScreen) {
      $deathTries++
      Log ("사망 화면 감지 #{0} -> 부활 키 {1}" -f $deathTries, $reviveVk)
      PressRevive $reviveVk
      if ($deathTries -ge 3) {
        Notify ("사망 복구 {0}회 시도" -f $deathTries)
        $deathTries = 0
      }
      Start-Sleep -Seconds 3
    } else {
      $deathTries = 0
    }
  }

  if (-not (SupervisorAlive)) {
    Start-Supervisor
    Start-Sleep -Seconds 8
  }

  if (($n % 30) -eq 0) { Log ("생존 확인 #{0}" -f $n) }
  Start-Sleep -Seconds $CheckSeconds
}
