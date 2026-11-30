# watchdog.ps1 - 무한 반복. 무언가 죽으면 다시 살린다.
#
#   .\watchdog.ps1
#   .\watchdog.ps1 -CheckSeconds 20
#
# 감시 대상:
#   maplebot.exe   (패널)
#   supervisor.ps1 (봇 본체)
#
# supervisor가 살아있는지는 status.txt 하트비트로 판단한다(20초 이내 갱신).

param(
  [int]$CheckSeconds = 20,
  [switch]$NoPanel
)

$ErrorActionPreference = 'Continue'
$root = $PSScriptRoot
$build = Join-Path $root 'build'
$feed = 'https://raw.githubusercontent.com/dododo13579123-dot/maple-dist/main/release/'

function Log([string]$m) {
  Write-Host ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $m)
}

function Get-Feed {
  $l = Join-Path $root 'launch.cmd'
  if (Test-Path $l) {
    $line = Get-Content $l -Encoding utf8 | Where-Object { $_ -like 'set FEED=*' } | Select-Object -First 1
    if ($line) { return (($line -replace 'set FEED=', '').Trim()) }
  }
  return $feed
}

function Get-Setting([string]$key, [string]$fallback) {
  $ini = Join-Path $root 'settings.ini'
  if (Test-Path $ini) {
    $line = Get-Content $ini -Encoding utf8 | Where-Object { $_ -like "$key=*" } | Select-Object -First 1
    if ($line) { return (($line -replace "$key=", '').Trim()) }
  }
  return $fallback
}

function SupervisorAlive {
  $p = Join-Path $root 'status.txt'
  if (-not (Test-Path $p)) { return $false }
  return (((Get-Date) - (Get-Item $p).LastWriteTime).TotalSeconds -lt 25)
}

function Start-Supervisor {
  $sup = Join-Path $root 'supervisor.ps1'
  if (-not (Test-Path $sup)) { return }
  $args = @('-NoProfile','-ExecutionPolicy','Bypass','-File', $sup,
            '-Macro','macro.exe',
            '-Attack', (Get-Setting 'attack_vk' '17'),
            '-Jump', (Get-Setting 'jump_vk' '18'),
            '-Interact', (Get-Setting 'interact_vk' '90'),
            '-Features','captcha,rune,gather,learn','-AutoLearn',
            '-Feed', (Get-Feed))
  Start-Process -FilePath 'powershell' -ArgumentList $args -WorkingDirectory $root -WindowStyle Hidden
  Log 'supervisor 재시작'
}

function PanelAlive {
  return ((Get-Process maplebot -ErrorAction SilentlyContinue | Measure-Object).Count -gt 0)
}

Log ('watchdog 시작 (check={0}s)' -f $CheckSeconds)
$n = 0
while ($true) {
  $n++
  if (-not $NoPanel -and -not (PanelAlive)) {
    $exe = Join-Path $root 'maplebot.exe'
    if (Test-Path $exe) { Start-Process -FilePath $exe -WorkingDirectory $root; Log '패널 재시작' }
  }
  if (-not (SupervisorAlive)) {
    Start-Supervisor
    Start-Sleep -Seconds 8
  }
  if (($n % 30) -eq 0) { Log ("생존 확인 #{0}" -f $n) }
  Start-Sleep -Seconds $CheckSeconds
}
