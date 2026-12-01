# supervisor.ps1 - one process that owns everything.
#
#   .\supervisor.ps1 -Macro maplebot.exe -Coord 0x70B17F9800 -Attack 17 -Interact 90
#   .\supervisor.ps1 -Macro maplebot.exe -Dry -NoPatch
#
# Priority per loop:
#   1. stop key  -> resume macro, exit
#   2. captcha   -> suspend macro, solve, resume
#   3. rune      -> suspend macro, hunt/solve/return, resume
#   4. node      -> suspend macro, gather once, resume
#   5. auto-learn (every LearnEveryMin) -> suspend macro, learn N s, resume
#
# Everything it calls is a child process, so an update to any tool takes effect
# without touching this script.

param(
  [string]$Macro = "maplebot.exe",
  [string]$Coord = "",
  [int]$Attack = 0,
  [int]$Jump = 18,
  [int]$Interact = 0,
  [int]$PollMs = 2000,
  [int]$CaptchaEveryMs = 6000,
  [int]$RuneEveryMs = 6000,
  [int]$GatherEveryMs = 8000,
  [int]$GatherTimeoutMs = 15000,
  [switch]$AutoLearn,
  [int]$LearnEveryMin = 10,
  [int]$LearnSeconds = 20,
  [int]$UpdateEveryMin = 30,
  [string]$Feed = "",
  [switch]$Dry,
  [switch]$NoPatch,
  [string]$Features = "captcha,rune,gather,learn",
  [switch]$AutoCalib
)

$ErrorActionPreference = 'Continue'
$root = $PSScriptRoot
$build = Join-Path $root 'build'
try { (Get-Process -Id $PID).PriorityClass = 'BelowNormal' } catch { }

$procctl = Join-Path $root 'procctl.exe'
if (-not (Test-Path $procctl)) { $procctl = Join-Path $build 'procctl.exe' }
$rune = Join-Path $build 'rune_tool.exe'
$cap = Join-Path $root 'captcha_solver.ps1'
$patch = Join-Path $root 'autopatch.exe'
$iniPath = Join-Path $root 'settings.ini'

Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class HotKey {
  [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
}
"@

# ---- 단일 인스턴스 보장 ---------------------------------------------------
$__mtx = $null
try {
  $__c = $false
  $__mtx = [System.Threading.Mutex]::new($false, 'Global\MapleBot.Supervisor', [ref]$__c)
  $__ok = $false
  try { $__ok = $__mtx.WaitOne(1000) } catch [System.Threading.AbandonedMutexException] { $__ok = $true }
  if (-not $__ok) { Write-Host 'supervisor already running - exiting'; exit 0 }
} catch { }

$pidFile = Join-Path $root 'pid.txt'
if (Test-Path $pidFile) {
  $old = 0
  [void][int]::TryParse(((Get-Content $pidFile -Raw) -replace '\s', ''), [ref]$old)
  if ($old -gt 0 -and $old -ne $PID -and (Get-Process -Id $old -ErrorAction SilentlyContinue)) {
    Write-Host ("supervisor already running (pid {0}) - exiting" -f $old)
    exit 0
  }
}
[IO.File]::WriteAllText($pidFile, "$PID")
function Write-Log([string]$m) {
  Write-Host ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $m)
}

# ---------------------------------------------------------------- settings --
function Read-Setting([string]$key, [int]$fallback) {
  if (-not (Test-Path $iniPath)) { return $fallback }
  $line = Get-Content $iniPath -Encoding utf8 | Where-Object { $_ -like "$key=*" } | Select-Object -First 1
  if (-not $line) { return $fallback }
  $v = 0
  if ([int]::TryParse(($line -replace "$key=", '').Trim(), [ref]$v)) { return $v }
  return $fallback
}

$stopVk = Read-Setting 'stop_vk' 0
if ($Jump -le 0) { $Jump = 18 }
if ($Interact -le 0) { $Interact = Read-Setting 'interact_vk' 90 }
if ($Interact -le 0) { $Interact = 90 }

if ($Attack -eq 0) { $Attack = Read-Setting 'attack_vk' 0 }

# 기능 토글/학습 주기는 settings.ini 가 이긴다. 패널의 기능 탭이 여기에 쓴다.
if (Test-Path $iniPath) {
  $featLine = Get-Content $iniPath -Encoding utf8 | Where-Object { $_ -like 'features=*' } | Select-Object -First 1
  if ($featLine) {
    $fv = ($featLine -replace 'features=', '').Trim()
    if ($fv -ne '') { $Features = $fv }
  }
  $al = Read-Setting 'autolearn' -1
  if ($al -eq 1) { $AutoLearn = $true }
  if ($al -eq 0) { $AutoLearn = $false }
  $lm = Read-Setting 'learn_every_min' 0
  if ($lm -gt 0) { $LearnEveryMin = $lm }
  $lsec = Read-Setting 'learn_seconds' 0
  if ($lsec -gt 0) { $LearnSeconds = $lsec }
}

if ($Coord -eq '') {
  if (Test-Path $iniPath) {
    $cl = Get-Content $iniPath -Encoding utf8 | Where-Object { $_ -like 'coord_addr=*' } | Select-Object -First 1
    if ($cl) { $Coord = ($cl -replace 'coord_addr=', '').Trim() }
  }
}

if ($AutoCalib -and $Coord -eq '') {
  $mf = Join-Path $build 'memfind.exe'
  if (Test-Path $mf) {
    Write-Log 'auto-calibrating coordinate (memfind, ~20 s)'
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

if (-not $NoPatch -and $Feed -ne '' -and (Test-Path $patch)) {
  Write-Log "patch: $Feed"
  & $patch --base $Feed | ForEach-Object { Write-Log ("  " + $_) }
}

# ---------------------------------------------------------------- macro ------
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

function Start-Hidden([string]$file, [string[]]$argv) {
  # CreateNoWindow: no console window is created, so the desktop heap is not
  # charged for a hidden console every time a child runs.
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $file
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  if ($argv -and $argv.Count -gt 0) {
    $parts = @()
    foreach ($a in $argv) {
      if ($a -match '\s') { $parts += ('"' + $a + '"') } else { $parts += $a }
    }
    $psi.Arguments = ($parts -join ' ')
  }
  $psi.WorkingDirectory = $root
  return [System.Diagnostics.Process]::Start($psi)
}

function Test-Captcha {
  if (-not (Test-Path $cap)) { return $false }
  $report = Join-Path $root 'captcha_once.txt'
  Remove-Item $report -Force -ErrorAction SilentlyContinue
  try { $cp = Start-Hidden 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $cap, '-Once'); [void]$cp.WaitForExit(30000) } catch { }
  if (-not (Test-Path $report)) { return $false }
  $line = Get-Content $report -Encoding utf8 | Where-Object { $_ -like 'prompt=*' }
  return ($line -eq 'prompt=True')
}

function Test-RunePanel {
  if (-not (Test-Path $rune)) { return $false }
  & $rune --pid 0 --once 2>$null | Out-Null
  return ($LASTEXITCODE -eq 0)
}

function Test-GatherNode {
  if (-not (Test-Path $rune)) { return $false }
  & $rune --pid 0 --gather-check 2>$null | Out-Null
  return ($LASTEXITCODE -eq 0)
}

function Invoke-Child([string]$exe, [string[]]$childArgs, [int]$timeoutMs) {
  $p = Start-Hidden $exe $childArgs
  if ($timeoutMs -le 0) { $p.WaitForExit(); return }
  $deadline = (Get-Date).AddMilliseconds($timeoutMs)
  while (-not $p.HasExited -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 300 }
  if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
}

# ---------------------------------------------------------------- loop -------
# ---- 알림 / 지터 ----------------------------------------------------------
$script:Webhook = ''
if (Test-Path $iniPath) {
  $w = Get-Content $iniPath -Encoding utf8 | Where-Object { $_ -like 'webhook=*' } | Select-Object -First 1
  if ($w) { $script:Webhook = (($w -replace 'webhook=', '').Trim()) }
}

function Send-Webhook([string]$text) {
  if ([string]::IsNullOrWhiteSpace($script:Webhook)) { return }
  try {
    $body = @{ content = ("[MapleBot] " + $text); username = "MapleBot" } | ConvertTo-Json -Compress
    Invoke-RestMethod -Uri $script:Webhook -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 8 | Out-Null
  } catch { }
}

function Jitter([int]$ms, [int]$pct = 20) {
  if ($ms -le 0) { return 0 }
  $spread = [int]($ms * $pct / 100)
  if ($spread -le 0) { return $ms }
  return ($ms + (Get-Random -Minimum (-$spread) -Maximum ($spread + 1)))
}
# ---- 세션 통계 -----------------------------------------------------------
$script:Stats = @{ start = (Get-Date -Format 'o'); captcha = 0; rune = 0; gather = 0; learn = 0 }
function Save-Stats {
  try {
    $lines = @(
      ("start=" + $script:Stats.start),
      ("captcha=" + $script:Stats.captcha),
      ("rune=" + $script:Stats.rune),
      ("gather=" + $script:Stats.gather),
      ("learn=" + $script:Stats.learn)
    )
    [IO.File]::WriteAllLines((Join-Path $root 'stats.txt'), $lines, (New-Object Text.UTF8Encoding($false)))
  } catch { }
}
Write-Log ("supervisor: macro={0} coord={1} attack={2} jump={3} interact={4} stop={5} learn={6} dry={7}" -f `
  $Macro, $Coord, $Attack, $Jump, $Interact, $stopVk, [bool]$AutoLearn, [bool]$Dry)

function ConvertTo-Ver([string]$v) {
  $n = @(0, 0, 0)
  $parts = ($v -split '\.')
  for ($i = 0; $i -lt 3 -and $i -lt $parts.Count; $i++) { $x = 0; [void][int]::TryParse($parts[$i], [ref]$x); $n[$i] = $x }
  return $n
}

function Test-Newer([string]$feedVer, [string]$localVer) {
  $a = ConvertTo-Ver $feedVer
  $b = ConvertTo-Ver $localVer
  for ($i = 0; $i -lt 3; $i++) {
    if ($a[$i] -gt $b[$i]) { return $true }
    if ($a[$i] -lt $b[$i]) { return $false }
  }
  return $false
}

function Get-LocalVersion {
  $f = Join-Path $root 'version.txt'
  if (Test-Path $f) { return (Get-Content $f -Raw).Trim() }
  return ''
}

# 자동 업데이트: 피드 버전이 로컬보다 높으면 툴을 내리고 패치한 뒤 스스로 재시작.
function Invoke-SelfUpdate {
  if ($Feed -eq '' -or $Dry) { return $false }
  try {
    $m = Invoke-RestMethod -Uri ($Feed + 'manifest.json?t=' + [int](Get-Date -UFormat %s)) -TimeoutSec 20
  } catch { return $false }
  $fv = [string]$m.version
  $lv = Get-LocalVersion
  if ([string]::IsNullOrWhiteSpace($fv) -or [string]::IsNullOrWhiteSpace($lv)) { return $false }
  if (-not (Test-Newer $fv $lv)) { return $false }

  Write-Log ("update available: {0} -> {1}" -f $lv, $fv)
  foreach ($n in @('rune_tool', 'geotam', 'memfind', 'keycapture', 'watch')) {
    & taskkill /f /im "$n.exe" 2>$null | Out-Null
  }
  if (Test-Path $patch) { & $patch --base $Feed | ForEach-Object { Write-Log ("  " + $_) } }
  $launch = Join-Path $root 'launch.cmd'
  if (Test-Path $launch) { Start-Process -FilePath $launch -WindowStyle Minimized }
  Write-Log 'restarting via launch.cmd'
  exit 0
}
$lastGather = [datetime]::MinValue
$lastCaptcha = [datetime]::MinValue
$lastRune = [datetime]::MinValue
$lastLearn = Get-Date
$lastUpdate = Get-Date

try { [IO.File]::WriteAllText((Join-Path $root 'pid.txt'), "$PID") } catch { }
$script:loopSw = [Diagnostics.Stopwatch]::StartNew()
while ($true) {
  try {
    # heartbeat for the panel
    try { [IO.File]::WriteAllText((Join-Path $root 'status.txt'), (Get-Date -Format o)) } catch { }

    $script:loopSw.Restart()
    $gameUp = ($null -ne (Get-Process -Name msw -ErrorAction SilentlyContinue | Select-Object -First 1))

    if ($stopVk -gt 0 -and ([HotKey]::GetAsyncKeyState($stopVk) -band 0x8000)) {
      Save-Stats
      Write-Log 'stop key -> resuming macro and exiting'
      $sid = Get-MacroPid
      if ($sid -gt 0 -and (Test-Path $procctl)) { & $procctl resume ("pid:" + $sid) | Out-Null }
      exit 0
    }

    if (((Get-Date) - $lastUpdate).TotalMinutes -ge $UpdateEveryMin) {
      $lastUpdate = Get-Date
      [void](Invoke-SelfUpdate)
    }

    $dueCaptcha = $Features.Contains('captcha') -and $gameUp -and ((Get-Date) - $lastCaptcha).TotalMilliseconds -ge $CaptchaEveryMs
    if ($dueCaptcha) { $lastCaptcha = Get-Date }
    if ($dueCaptcha -and (Test-Captcha)) {
      Write-Log 'captcha -> pause'
      $id = Pause-Macro
      if (-not $Dry) {
        Invoke-Child 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $cap) 30000
      }
      Resume-Macro $id
      $script:Stats.captcha++; Save-Stats
      Write-Log 'captcha done -> resume'
      Send-Webhook '캡차 처리 완료'
      Start-Sleep -Milliseconds 700
      continue
    }

    $dueRune = $Features.Contains('rune') -and $gameUp -and ((Get-Date) - $lastRune).TotalMilliseconds -ge $RuneEveryMs
    if ($dueRune) { $lastRune = Get-Date }
    if ($dueRune -and (Test-RunePanel)) {
      Write-Log 'rune panel -> pause'
      $id = Pause-Macro
      if (-not $Dry) {
        $ra = @('--pid', '0', '--auto', '--run-once', '--jump', "$Jump", '--attack', "$Attack")
        if ($Coord -ne '') { $ra += @('--coord', $Coord) }
        Invoke-Child $rune $ra 120000
      }
      Resume-Macro $id
      $script:Stats.rune++; Save-Stats
      Write-Log 'rune done -> resume'
      Send-Webhook '룬 해제 완료'
      Start-Sleep -Milliseconds 700
      continue
    }

    if ($Features.Contains('gather') -and $gameUp -and -not $Dry -and $GatherEveryMs -gt 0 -and
        ((Get-Date) - $lastGather).TotalMilliseconds -ge $GatherEveryMs -and
        (Test-GatherNode)) {
      $lastGather = Get-Date
      Write-Log 'node -> pause'
      $id = Pause-Macro
      if ($Interact -ne 0) {
        Invoke-Child $rune @('--pid', '0', '--gather-once', '--interact', "$Interact") $GatherTimeoutMs
      } else {
        Write-Log 'interact key not set (settings.ps1 -> interact_vk)'
      }
      Resume-Macro $id
      $script:Stats.gather++; Save-Stats
      Write-Log 'node done -> resume'
      Send-Webhook '채집 완료'
      Start-Sleep -Milliseconds 500
      continue
    }

    if ($Features.Contains('learn') -and $gameUp -and -not $Dry -and $AutoLearn -and
        ((Get-Date) - $lastLearn).TotalMinutes -ge $LearnEveryMin) {
      $lastLearn = Get-Date
$lastUpdate = Get-Date
      Write-Log ("auto-learn {0}s -> pause" -f $LearnSeconds)
      $id = Pause-Macro
      if ($Interact -ne 0) {
        $learnMin = [Math]::Max(1, [int][Math]::Ceiling($LearnSeconds / 60.0))
        Invoke-Child $rune @('--pid', '0', '--autolearn', '--minutes', "$learnMin", '--interact', "$Interact") ($LearnSeconds * 1000)
      }
      Resume-Macro $id
      $script:Stats.learn++; Save-Stats
      Write-Log 'auto-learn done -> resume'
      continue
    }
  } catch {
    Write-Log ("error: " + $_.Exception.Message)
  }
  $script:loopSw.Stop()
  if ($script:loopSw.ElapsedMilliseconds -gt 1200) { Start-Sleep -Milliseconds ([Math]::Max($PollMs, 1500)) }
  else { Start-Sleep -Milliseconds $PollMs }
}
