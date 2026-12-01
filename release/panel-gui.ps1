# panel-gui.ps1 - 모든 실행 파일과 기능을 한 창에서 다룬다.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File panel-gui.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File panel-gui.ps1 -SelfTest
#
# 실행 탭 : 도구 11개 시작/중지 (전체 스택, 매크로, 감시견, 슈퍼바이저, 룬,
#           거탐, 캡차 1회/감시, 매크로 반복/엔진/녹화)
# 기능 탭 : 캡차·룬·채집·자동학습 토글, 학습 주기/시간, 키, 좌표, 웹훅 저장
# 로그 탭 : autopatch.log + stats.txt
# 상태는 이름 붙은 뮤텍스와 프로세스로 읽고, 중복 기동은 막는다.

param([switch]$SelfTest)

$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$root = $PSScriptRoot
if (-not (Test-Path (Join-Path $root 'maplebot.exe'))) {
  $alt = Join-Path $env:LOCALAPPDATA 'MapleBot'
  if (Test-Path $alt) { $root = $alt }
}
$build = Join-Path $root 'build'
$ini = Join-Path $root 'settings.ini'
$defaultFeed = 'https://raw.githubusercontent.com/dododo13579123-dot/maple-dist/main/release/'

# ---- 설정 파일 -------------------------------------------------------------
function Read-Ini {
  $map = @{}
  if (Test-Path $ini) {
    foreach ($line in (Get-Content $ini -Encoding UTF8 -ErrorAction SilentlyContinue)) {
      $t = $line.Trim()
      if ($t -eq '' -or $t.StartsWith('#') -or $t.StartsWith(';')) { continue }
      $eq = $t.IndexOf('=')
      if ($eq -lt 1) { continue }
      $map[$t.Substring(0, $eq).Trim()] = $t.Substring($eq + 1).Trim()
    }
  }
  return $map
}

function Write-IniValue([string]$key, [string]$value) {
  $map = Read-Ini
  $map[$key] = $value
  $lines = @('# maplebot settings - written by panel-gui')
  foreach ($k in ($map.Keys | Sort-Object)) { $lines += ("{0}={1}" -f $k, $map[$k]) }
  [IO.File]::WriteAllLines($ini, $lines, (New-Object Text.UTF8Encoding($false)))
}

function Get-IniValue([string]$key, [string]$fallback) {
  $map = Read-Ini
  if ($map.ContainsKey($key)) { return $map[$key] }
  return $fallback
}

function Get-Feed {
  $l = Join-Path $root 'launch.cmd'
  if (Test-Path $l) {
    $hit = Select-String -Path $l -Pattern '^set FEED=' | Select-Object -First 1
    if ($hit) { return (($hit.Line -replace '^set FEED=', '').Trim()) }
  }
  return $defaultFeed
}

function Get-Version {
  $v = Join-Path $root 'version.txt'
  if (Test-Path $v) { return (Get-Content $v -Raw).Trim() }
  $m = Join-Path $root 'manifest.json'
  if (Test-Path $m) { try { return [string](Get-Content $m -Raw | ConvertFrom-Json).version } catch { } }
  return '-'
}

function Count-Bins([string]$dir, [string]$pat) {
  try { return (Get-ChildItem (Join-Path $root $dir) -Filter $pat -ErrorAction SilentlyContinue | Measure-Object).Count }
  catch { return 0 }
}

# ---- 상태 -------------------------------------------------------------------
function Test-Mutex([string]$name) {
  $h = $null
  try {
    if ([System.Threading.Mutex]::TryOpenExisting($name, [ref]$h)) { if ($h) { $h.Dispose() }; return $true }
  } catch { }
  return $false
}
function Test-Proc([string]$name) { return [bool](Get-Process -Name $name -ErrorAction SilentlyContinue | Select-Object -First 1) }
function Test-Script([string]$leaf) {
  try {
    $hit = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
           Where-Object { $_.CommandLine -like ("*" + $leaf + "*") } | Select-Object -First 1
    return [bool]$hit
  } catch { return $false }
}

$script:Cache = @{ captcha = $false }
function Update-Cache { $script:Cache.captcha = Test-Script 'captcha_solver.ps1' }

function Get-ToolState([string]$key) {
  switch ($key) {
    'stack'      { if (Test-Mutex 'Global\MapleBot.Stack') { return 'running' }; return 'stopped' }
    'maplebot'   { if (Test-Proc 'maplebot') { return 'running' }; return 'stopped' }
    'watchdog'   { if (Test-Mutex 'Global\MapleBot.Watchdog') { return 'running' }; return 'stopped' }
    'supervisor' { if (Test-Mutex 'Global\MapleBot.Supervisor') { return 'running' }; return 'stopped' }
    'rune'       { if (Test-Proc 'rune_tool') { return 'running' }; return 'stopped' }
    'geotam'     { if (Test-Proc 'geotam') { return 'running' }; return 'stopped' }
    'captcha'    { if ($script:Cache.captcha) { return 'running' }; return 'stopped' }
    'captchaw'   { if ($script:Cache.captcha) { return 'running' }; return 'stopped' }
    'macroplay'  { if (Test-Mutex 'Global\MapleMacro.Player') { return 'running' }; return 'stopped' }
    'macroexe'   { if (Test-Proc 'macro') { return 'running' }; return 'stopped' }
    'macrorec'   { if (Test-Script 'file-macro.ps1') { return 'running' }; return 'stopped' }
    default      { return 'stopped' }
  }
}

# ---- 실행/중지 --------------------------------------------------------------
function Start-Exe([string]$exe, [string[]]$argv) {
  if (-not (Test-Path $exe)) { return ("없음: " + (Split-Path $exe -Leaf)) }
  if ($argv -and $argv.Count -gt 0) {
    Start-Process -FilePath $exe -ArgumentList $argv -WorkingDirectory $root -WindowStyle Minimized | Out-Null
  } else {
    Start-Process -FilePath $exe -WorkingDirectory $root -WindowStyle Minimized | Out-Null
  }
  return $null
}

function Start-Ps([string]$leaf, [string[]]$argv, [switch]$Visible) {
  $p = Join-Path $root $leaf
  if (-not (Test-Path $p)) { return ("없음: " + $leaf) }
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $p)
  if ($argv) { $a += $argv }
  if ($Visible) {
    Start-Process -FilePath 'powershell' -ArgumentList $a -WorkingDirectory $root | Out-Null
  } else {
    Start-Process -FilePath 'powershell' -ArgumentList $a -WorkingDirectory $root -WindowStyle Hidden | Out-Null
  }
  return $null
}

function Stop-Script([string]$leaf) {
  try {
    $ps = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
          Where-Object { $_.CommandLine -like ("*" + $leaf + "*") }
    foreach ($p in @($ps)) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
  } catch { }
}

function Stop-Name([string]$name) {
  Get-Process -Name $name -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}

function Invoke-ToolStart([string]$key) {
  if ($key -ne 'stack' -and (Get-ToolState $key) -eq 'running') {
    Set-Status ('이미 실행 중: ' + $key)
    return
  }
  $err = $null
  switch ($key) {
    'stack'      { $err = Start-Ps 'boot.ps1' @('-Feed', (Get-Feed)) }
    'maplebot'   { $err = Start-Exe (Join-Path $root 'maplebot.exe') @() }
    'watchdog'   { $err = Start-Ps 'watchdog.ps1' @() }
    'supervisor' {
      $err = Start-Ps 'supervisor.ps1' @(
        '-Macro', 'maplebot.exe',
        '-Attack', (Get-IniValue 'attack_vk' '17'),
        '-Jump', (Get-IniValue 'jump_vk' '18'),
        '-Interact', (Get-IniValue 'interact_vk' '90'))
    }
    'rune'       { $err = Start-Exe (Join-Path $build 'rune_tool.exe') @('--pid', '0', '--auto') }
    'geotam'     { $err = Start-Exe (Join-Path $build 'geotam.exe') @() }
    'captcha'    { $err = Start-Ps 'captcha_solver.ps1' @('-Once') }
    'captchaw'   { $err = Start-Ps 'captcha_solver.ps1' @() }
    'macroplay'  { $err = Start-Ps 'file-macro.ps1' @('-Auto') }
    'macroexe'   { $err = Start-Exe (Join-Path $root 'macro.exe') @() }
    'macrorec'   { $err = Start-Ps 'file-macro.ps1' @() -Visible }
    default      { $err = '알 수 없는 도구' }
  }
  if ($err) { Set-Status $err } else { Set-Status ('시작: ' + $key) }
  Start-Sleep -Milliseconds 350
  Refresh-All
}

function Invoke-ToolStop([string]$key) {
  switch ($key) {
    'stack' {
      Stop-Script 'watchdog.ps1'
      Stop-Script 'supervisor.ps1'
      Stop-Script 'captcha_solver.ps1'
      Stop-Name 'maplebot'
      Stop-Name 'rune_tool'
      Stop-Name 'geotam'
    }
    'maplebot'   { Stop-Name 'maplebot' }
    'watchdog'   { Stop-Script 'watchdog.ps1' }
    'supervisor' { Stop-Script 'supervisor.ps1' }
    'rune'       { Stop-Name 'rune_tool' }
    'geotam'     { Stop-Name 'geotam' }
    'captcha'    { Stop-Script 'captcha_solver.ps1' }
    'captchaw'   { Stop-Script 'captcha_solver.ps1' }
    'macroplay'  { Stop-Script 'file-macro.ps1' }
    'macroexe'   { Stop-Name 'macro' }
    'macrorec'   { Stop-Script 'file-macro.ps1' }
  }
  Set-Status ('중지: ' + $key)
  Start-Sleep -Milliseconds 350
  Refresh-All
}

function Restart-Supervisor {
  if (Get-ToolState 'supervisor' -eq 'running') {
    Invoke-ToolStop 'supervisor'
    Start-Sleep -Milliseconds 600
    Invoke-ToolStart 'supervisor'
  }
}

# ---- 색/폰트 ----------------------------------------------------------------
$C = @{
  bg     = [System.Drawing.Color]::FromArgb(13, 11, 22)
  panel  = [System.Drawing.Color]::FromArgb(22, 19, 39)
  panel2 = [System.Drawing.Color]::FromArgb(28, 24, 48)
  line   = [System.Drawing.Color]::FromArgb(42, 36, 64)
  text   = [System.Drawing.Color]::FromArgb(234, 230, 247)
  muted  = [System.Drawing.Color]::FromArgb(155, 147, 184)
  accent = [System.Drawing.Color]::FromArgb(124, 77, 255)
  ok     = [System.Drawing.Color]::FromArgb(74, 222, 128)
  bad    = [System.Drawing.Color]::FromArgb(239, 68, 68)
}
$fontBase = New-Object System.Drawing.Font('Malgun Gothic', 9)
$fontBold = New-Object System.Drawing.Font('Malgun Gothic', 10, [System.Drawing.FontStyle]::Bold)

function New-Btn([string]$text, [int]$x, [int]$y, [int]$w, [int]$h) {
  $b = New-Object System.Windows.Forms.Button
  $b.Text = $text
  $b.Location = New-Object System.Drawing.Point($x, $y)
  $b.Size = New-Object System.Drawing.Size($w, $h)
  $b.FlatStyle = 'Flat'
  $b.BackColor = $C.panel2
  $b.ForeColor = $C.text
  $b.FlatAppearance.BorderColor = $C.line
  $b.Cursor = [System.Windows.Forms.Cursors]::Hand
  return $b
}

# ---- 창 ---------------------------------------------------------------------
$form = New-Object System.Windows.Forms.Form
$form.Text = 'MapleBot 관제 패널'
$form.Size = New-Object System.Drawing.Size(940, 820)
$form.StartPosition = 'CenterScreen'
$form.BackColor = $C.bg
$form.ForeColor = $C.text
$form.Font = $fontBase
$form.MinimumSize = New-Object System.Drawing.Size(820, 640)

$layout = New-Object System.Windows.Forms.TableLayoutPanel
$layout.Dock = 'Fill'
$layout.ColumnCount = 1
$layout.RowCount = 3
$layout.BackColor = $C.bg
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 64)))
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 24)))
$form.Controls.Add($layout)

$head = New-Object System.Windows.Forms.Panel
$head.Dock = 'Fill'
$head.BackColor = $C.panel
$layout.Controls.Add($head, 0, 0)

$title = New-Object System.Windows.Forms.Label
$title.Text = 'MapleBot 관제 패널'
$title.Font = New-Object System.Drawing.Font('Malgun Gothic', 14, [System.Drawing.FontStyle]::Bold)
$title.ForeColor = $C.text
$title.Location = New-Object System.Drawing.Point(18, 10)
$title.AutoSize = $true
$head.Controls.Add($title)

$subtitle = New-Object System.Windows.Forms.Label
$subtitle.Text = ''
$subtitle.ForeColor = $C.muted
$subtitle.Location = New-Object System.Drawing.Point(20, 38)
$subtitle.AutoSize = $true
$head.Controls.Add($subtitle)

$btnAllStart = New-Btn '전체 시작' 660 16 80 28
$btnAllStart.BackColor = $C.accent
$btnAllStop = New-Btn '전체 중지' 746 16 80 28
$btnUpdate = New-Btn '업데이트' 832 16 80 28
$head.Controls.AddRange(@($btnAllStart, $btnAllStop, $btnUpdate))

$status = New-Object System.Windows.Forms.Label
$status.Text = 'ready'
$status.Dock = 'Fill'
$status.ForeColor = $C.muted
$status.TextAlign = 'MiddleLeft'
$status.Padding = New-Object System.Windows.Forms.Padding(12, 0, 0, 0)
$layout.Controls.Add($status, 0, 2)

function Set-Status([string]$t) { $status.Text = ("  " + (Get-Date -Format 'HH:mm:ss') + "  " + $t) }

$tabs = New-Object System.Windows.Forms.TabControl
$tabs.Dock = 'Fill'
$tabs.Font = $fontBold
$layout.Controls.Add($tabs, 0, 1)

$tabRun = New-Object System.Windows.Forms.TabPage
$tabRun.Text = '  실행  '
$tabRun.BackColor = $C.bg
$tabs.TabPages.Add($tabRun)

$tabFeat = New-Object System.Windows.Forms.TabPage
$tabFeat.Text = '  기능  '
$tabFeat.BackColor = $C.bg
$tabs.TabPages.Add($tabFeat)

$tabRaw = New-Object System.Windows.Forms.TabPage
$tabRaw.Text = '  도구  '
$tabRaw.BackColor = $C.bg
$tabs.TabPages.Add($tabRaw)

$tabLog = New-Object System.Windows.Forms.TabPage
$tabLog.Text = '  로그  '
$tabLog.BackColor = $C.bg
$tabs.TabPages.Add($tabLog)

# ---- 탭1: 도구 --------------------------------------------------------------
$tools = @(
  @{ key = 'stack';      name = '전체 스택 (boot.ps1)';         desc = '패치 + 감시견 + 매크로를 한 벌로' },
  @{ key = 'maplebot';   name = '매크로 (maplebot.exe)';        desc = '본체 매크로' },
  @{ key = 'watchdog';   name = '감시견 (watchdog.ps1)';        desc = '죽음 감지, 게임/슈퍼바이저 유지' },
  @{ key = 'supervisor'; name = '슈퍼바이저 (supervisor.ps1)';  desc = '캡차 / 룬 / 채집 / 학습 조율' },
  @{ key = 'rune';       name = '룬 도구 (rune_tool.exe)';      desc = '룬 해제 / 채집 단독' },
  @{ key = 'geotam';     name = '거탐 (geotam.exe)';            desc = '단독 실행' },
  @{ key = 'captcha';    name = '캡차 해결 (1회)';              desc = 'captcha_solver.ps1 -Once' },
  @{ key = 'captchaw';   name = '캡차 감시 (지속)';             desc = 'captcha_solver.ps1 (SweepMs)' },
  @{ key = 'macroplay';  name = '매크로 반복 (file-macro.ps1)'; desc = '저장한 .macro 무한 반복' },
  @{ key = 'macroexe';   name = '매크로 엔진 (macro.exe)';      desc = '녹화 / 재생 엔진 단독' },
  @{ key = 'macrorec';   name = '매크로 녹화 (콘솔)';           desc = 'file-macro.ps1 메뉴 창' }
)

$list = New-Object System.Windows.Forms.FlowLayoutPanel
$list.Dock = 'Fill'
$list.FlowDirection = 'TopDown'
$list.WrapContents = $false
$list.AutoScroll = $true
$list.BackColor = $C.bg
$list.Padding = New-Object System.Windows.Forms.Padding(12, 8, 12, 8)
$tabRun.Controls.Add($list)

$script:Rows = @{}
foreach ($t in $tools) {
  $row = New-Object System.Windows.Forms.Panel
  $row.Width = 860
  $row.Height = 44
  $row.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 5)
  $row.BackColor = $C.panel

  $dot = New-Object System.Windows.Forms.Label
  $dot.Text = '●'
  $dot.ForeColor = $C.bad
  $dot.Location = New-Object System.Drawing.Point(14, 12)
  $dot.AutoSize = $true
  $dot.Font = New-Object System.Drawing.Font('Malgun Gothic', 11)
  $row.Controls.Add($dot)

  $nm = New-Object System.Windows.Forms.Label
  $nm.Text = $t.name
  $nm.ForeColor = $C.text
  $nm.Font = $fontBold
  $nm.Location = New-Object System.Drawing.Point(38, 5)
  $nm.AutoSize = $true
  $row.Controls.Add($nm)

  $ds = New-Object System.Windows.Forms.Label
  $ds.Text = $t.desc
  $ds.ForeColor = $C.muted
  $ds.Location = New-Object System.Drawing.Point(40, 24)
  $ds.AutoSize = $true
  $row.Controls.Add($ds)

  $bs = New-Btn '시작' 670 8 78 28
  $bs.Tag = $t.key
  $bs.Add_Click({ Invoke-ToolStart $this.Tag })
  $row.Controls.Add($bs)

  $bt = New-Btn '중지' 754 8 78 28
  $bt.Tag = $t.key
  $bt.Add_Click({ Invoke-ToolStop $this.Tag })
  $row.Controls.Add($bt)

  $list.Controls.Add($row)
  $script:Rows[$t.key] = @{ dot = $dot; row = $row }
}
$list.Add_Resize({
  foreach ($r in $script:Rows.Values) { $r.row.Width = [Math]::Max(420, ($list.ClientSize.Width - 44)) }
})

# ---- 탭2: 기능 --------------------------------------------------------------
function New-Chk([string]$text, [int]$x, [int]$y) {
  $cb = New-Object System.Windows.Forms.CheckBox
  $cb.Text = $text
  $cb.Location = New-Object System.Drawing.Point($x, $y)
  $cb.AutoSize = $true
  $cb.ForeColor = $script:C.text
  return $cb
}

$grpAuto = New-Object System.Windows.Forms.GroupBox
$grpAuto.Text = '자동 처리'
$grpAuto.ForeColor = $C.muted
$grpAuto.Location = New-Object System.Drawing.Point(16, 12)
$grpAuto.Size = New-Object System.Drawing.Size(430, 92)
$tabFeat.Controls.Add($grpAuto)

$chkCaptcha = New-Chk '캡차 자동 해결' 16 26
$chkRune = New-Chk '룬 해제' 170 26
$chkGather = New-Chk '채집' 270 26
$chkLearn = New-Chk '자동 학습' 16 56
$grpAuto.Controls.AddRange(@($chkCaptcha, $chkRune, $chkGather, $chkLearn))

$grpLearn = New-Object System.Windows.Forms.GroupBox
$grpLearn.Text = '학습 주기'
$grpLearn.ForeColor = $C.muted
$grpLearn.Location = New-Object System.Drawing.Point(16, 114)
$grpLearn.Size = New-Object System.Drawing.Size(430, 88)
$tabFeat.Controls.Add($grpLearn)

$lblMin = New-Object System.Windows.Forms.Label
$lblMin.Text = '주기(분)'
$lblMin.ForeColor = $C.muted
$lblMin.Location = New-Object System.Drawing.Point(14, 28)
$lblMin.AutoSize = $true
$grpLearn.Controls.Add($lblMin)

$numMin = New-Object System.Windows.Forms.NumericUpDown
$numMin.Location = New-Object System.Drawing.Point(84, 25)
$numMin.Size = New-Object System.Drawing.Size(70, 24)
$numMin.Minimum = 1
$numMin.Maximum = 240
$numMin.Value = 10
$grpLearn.Controls.Add($numMin)

$lblSec = New-Object System.Windows.Forms.Label
$lblSec.Text = '시간(초)'
$lblSec.ForeColor = $C.muted
$lblSec.Location = New-Object System.Drawing.Point(180, 28)
$lblSec.AutoSize = $true
$grpLearn.Controls.Add($lblSec)

$numSec = New-Object System.Windows.Forms.NumericUpDown
$numSec.Location = New-Object System.Drawing.Point(250, 25)
$numSec.Size = New-Object System.Drawing.Size(70, 24)
$numSec.Minimum = 5
$numSec.Maximum = 600
$numSec.Value = 20
$grpLearn.Controls.Add($numSec)

$grpKeys = New-Object System.Windows.Forms.GroupBox
$grpKeys.Text = '키 설정'
$grpKeys.ForeColor = $C.muted
$grpKeys.Location = New-Object System.Drawing.Point(470, 12)
$grpKeys.Size = New-Object System.Drawing.Size(430, 92)
$tabFeat.Controls.Add($grpKeys)

$lblKeys = New-Object System.Windows.Forms.Label
$lblKeys.Text = ''
$lblKeys.ForeColor = $C.text
$lblKeys.Location = New-Object System.Drawing.Point(14, 24)
$lblKeys.AutoSize = $true
$grpKeys.Controls.Add($lblKeys)

$btnKeys = New-Btn '키 다시 설정' 14 50 120 26
$btnKeys.Add_Click({ Start-Ps 'settings.ps1' @() -Visible; Start-Sleep -Milliseconds 600; Load-Features })
$grpKeys.Controls.Add($btnKeys)

$grpAdv = New-Object System.Windows.Forms.GroupBox
$grpAdv.Text = '좌표 / 웹훅 (고급)'
$grpAdv.ForeColor = $C.muted
$grpAdv.Location = New-Object System.Drawing.Point(470, 114)
$grpAdv.Size = New-Object System.Drawing.Size(430, 88)
$tabFeat.Controls.Add($grpAdv)

$lblCoord = New-Object System.Windows.Forms.Label
$lblCoord.Text = '좌표'
$lblCoord.ForeColor = $C.muted
$lblCoord.Location = New-Object System.Drawing.Point(14, 28)
$lblCoord.AutoSize = $true
$grpAdv.Controls.Add($lblCoord)

$txtCoord = New-Object System.Windows.Forms.TextBox
$txtCoord.Location = New-Object System.Drawing.Point(56, 24)
$txtCoord.Size = New-Object System.Drawing.Size(200, 24)
$txtCoord.BackColor = $C.panel2
$txtCoord.ForeColor = $C.text
$txtCoord.BorderStyle = 'FixedSingle'
$grpAdv.Controls.Add($txtCoord)

$lblHook = New-Object System.Windows.Forms.Label
$lblHook.Text = '웹훅'
$lblHook.ForeColor = $C.muted
$lblHook.Location = New-Object System.Drawing.Point(14, 58)
$lblHook.AutoSize = $true
$grpAdv.Controls.Add($lblHook)

$txtHook = New-Object System.Windows.Forms.TextBox
$txtHook.Location = New-Object System.Drawing.Point(56, 54)
$txtHook.Size = New-Object System.Drawing.Size(356, 24)
$txtHook.BackColor = $C.panel2
$txtHook.ForeColor = $C.text
$txtHook.BorderStyle = 'FixedSingle'
$grpAdv.Controls.Add($txtHook)

$btnSave = New-Btn '설정 저장 + 슈퍼바이저 재시작' 16 214 300 30
$btnSave.BackColor = $C.accent
$tabFeat.Controls.Add($btnSave)

$btnReload = New-Btn '다시 읽기' 324 214 100 30
$tabFeat.Controls.Add($btnReload)

$lblFeatInfo = New-Object System.Windows.Forms.Label
$lblFeatInfo.Text = ''
$lblFeatInfo.ForeColor = $C.muted
$lblFeatInfo.Location = New-Object System.Drawing.Point(20, 256)
$lblFeatInfo.AutoSize = $true
$tabFeat.Controls.Add($lblFeatInfo)

function Load-Features {
  $feat = (Get-IniValue 'features' 'captcha,rune,gather,learn')
  $chkCaptcha.Checked = $feat -match 'captcha'
  $chkRune.Checked = $feat -match 'rune'
  $chkGather.Checked = $feat -match 'gather'
  $chkLearn.Checked = ((Get-IniValue 'autolearn' '1') -eq '1')
  $m = 0; if ([int]::TryParse((Get-IniValue 'learn_every_min' '10'), [ref]$m) -and $m -ge 1) { $numMin.Value = $m }
  $s = 0; if ([int]::TryParse((Get-IniValue 'learn_seconds' '20'), [ref]$s) -and $s -ge 5) { $numSec.Value = $s }
  $txtCoord.Text = (Get-IniValue 'coord_addr' '')
  $txtHook.Text = (Get-IniValue 'webhook' '')
  $lblKeys.Text = ("공격 {0}   점프 {1}   상호작용 {2}   정지 {3}" -f (Get-IniValue 'attack_vk' '17'), (Get-IniValue 'jump_vk' '18'), (Get-IniValue 'interact_vk' '90'), (Get-IniValue 'stop_vk' '0'))
  $lblFeatInfo.Text = ("설정 파일: {0}" -f $ini)
}

$btnSave.Add_Click({
  $feat = @()
  if ($chkCaptcha.Checked) { $feat += 'captcha' }
  if ($chkRune.Checked) { $feat += 'rune' }
  if ($chkGather.Checked) { $feat += 'gather' }
  if ($chkLearn.Checked) { $feat += 'learn' }
  Write-IniValue 'features' ($feat -join ',')
  if ($chkLearn.Checked) { Write-IniValue 'autolearn' '1' } else { Write-IniValue 'autolearn' '0' }
  Write-IniValue 'learn_every_min' ([string]$numMin.Value)
  Write-IniValue 'learn_seconds' ([string]$numSec.Value)
  Write-IniValue 'coord_addr' ($txtCoord.Text.Trim())
  Write-IniValue 'webhook' ($txtHook.Text.Trim())
  Set-Status '설정 저장됨'
  Restart-Supervisor
  Load-Features
})
$btnReload.Add_Click({ Load-Features; Set-Status '설정 다시 읽음' })

# ---- 탭3: 도구 (모든 exe 직접 실행) ----------------------------------------
function Start-Raw([string]$rel, [string]$argv) {
  $exe = Join-Path $root $rel
  if (-not (Test-Path $exe)) { Set-Status ('없음: ' + $rel); return }
  if ($argv -and $argv.Trim() -ne '') {
    Start-Process -FilePath $exe -ArgumentList $argv -WorkingDirectory $root -WindowStyle Minimized | Out-Null
  } else {
    Start-Process -FilePath $exe -WorkingDirectory $root -WindowStyle Minimized | Out-Null
  }
  Set-Status ('실행: ' + $rel)
  Start-Sleep -Milliseconds 300
  Refresh-All
}

function Stop-ProcName([string]$n) {
  Get-Process -Name $n -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Set-Status ('중지: ' + $n)
  Start-Sleep -Milliseconds 250
  Refresh-All
}

$rawList = New-Object System.Windows.Forms.FlowLayoutPanel
$rawList.Dock = 'Fill'
$rawList.FlowDirection = 'TopDown'
$rawList.WrapContents = $false
$rawList.AutoScroll = $true
$rawList.BackColor = $C.bg
$rawList.Padding = New-Object System.Windows.Forms.Padding(12, 8, 12, 8)
$tabRaw.Controls.Add($rawList)

$hint = New-Object System.Windows.Forms.Label
$hint.Text = '내부 헬퍼(grab / kstr / memfind / utype / keycapture / watch / procctl)는 단독 실행용 인자가 없습니다. 필요한 인자를 직접 넣고 실행하세요.'
$hint.ForeColor = $C.muted
$hint.AutoSize = $true
$hint.Margin = New-Object System.Windows.Forms.Padding(2, 0, 0, 8)
$rawList.Controls.Add($hint)

$rawTools = @(
  @{ n = 'autopatch.exe';  p = 'autopatch.exe';        a = ('--base ' + (Get-Feed)) },
  @{ n = 'maplebot.exe';   p = 'maplebot.exe';         a = '' },
  @{ n = 'macro.exe';      p = 'macro.exe';            a = '' },
  @{ n = 'procctl.exe';    p = 'procctl.exe';          a = '' },
  @{ n = 'geotam.exe';     p = 'build\geotam.exe';     a = '' },
  @{ n = 'grab.exe';       p = 'build\grab.exe';       a = '' },
  @{ n = 'keycapture.exe'; p = 'build\keycapture.exe'; a = '--timeout 12' },
  @{ n = 'kstr.exe';       p = 'build\kstr.exe';       a = '' },
  @{ n = 'memfind.exe';    p = 'build\memfind.exe';    a = '--pid 0 --type float' },
  @{ n = 'rune_tool.exe';  p = 'build\rune_tool.exe';  a = '--pid 0 --auto' },
  @{ n = 'utype.exe';      p = 'build\utype.exe';      a = '' },
  @{ n = 'watch.exe';      p = 'build\watch.exe';      a = '' }
)

$script:RawRows = @{}
foreach ($t in $rawTools) {
  $row = New-Object System.Windows.Forms.Panel
  $row.Width = 880
  $row.Height = 36
  $row.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 4)
  $row.BackColor = $C.panel

  $dot = New-Object System.Windows.Forms.Label
  $dot.Text = '●'
  $dot.ForeColor = $C.bad
  $dot.Location = New-Object System.Drawing.Point(10, 9)
  $dot.AutoSize = $true
  $dot.Font = New-Object System.Drawing.Font('Malgun Gothic', 10)
  $row.Controls.Add($dot)

  $nm = New-Object System.Windows.Forms.Label
  $nm.Text = $t.n
  $nm.ForeColor = $C.text
  $nm.Location = New-Object System.Drawing.Point(30, 8)
  $nm.Size = New-Object System.Drawing.Size(150, 20)
  $nm.AutoSize = $false
  $row.Controls.Add($nm)

  $box = New-Object System.Windows.Forms.TextBox
  $box.Text = $t.a
  $box.Location = New-Object System.Drawing.Point(186, 5)
  $box.Size = New-Object System.Drawing.Size(470, 24)
  $box.BackColor = $C.panel2
  $box.ForeColor = $C.text
  $box.BorderStyle = 'FixedSingle'
  $row.Controls.Add($box)

  $bs = New-Btn '실행' 666 4 70 26
  $bs.Tag = @{ rel = $t.p; box = $box }
  $bs.Add_Click({ $tg = $this.Tag; Start-Raw $tg.rel $tg.box.Text })
  $row.Controls.Add($bs)

  $bt = New-Btn '중지' 742 4 70 26
  $bt.Tag = $t.n
  $bt.Add_Click({ Stop-ProcName ([IO.Path]::GetFileNameWithoutExtension($this.Tag)) })
  $row.Controls.Add($bt)

  $rawList.Controls.Add($row)
  $script:RawRows[$t.n] = $dot
}
$rawList.Add_Resize({
  foreach ($c in $rawList.Controls) {
    if ($c -is [System.Windows.Forms.Panel]) { $c.Width = [Math]::Max(680, ($rawList.ClientSize.Width - 44)) }
  }
})

# ---- 탭4: 로그 --------------------------------------------------------------
$log = New-Object System.Windows.Forms.TextBox
$log.Multiline = $true
$log.ReadOnly = $true
$log.ScrollBars = 'Vertical'
$log.Dock = 'Fill'
$log.BackColor = $C.bg
$log.ForeColor = $C.muted
$log.BorderStyle = 'FixedSingle'
$log.Font = New-Object System.Drawing.Font('Consolas', 9)
$tabLog.Controls.Add($log)

# ---- 하단 버튼 (실행 탭 안) -------------------------------------------------
$bar = New-Object System.Windows.Forms.Panel
$bar.Dock = 'Bottom'
$bar.Height = 40
$bar.BackColor = $C.panel
$tabRun.Controls.Add($bar)

$btnPanel = New-Btn '콘솔 패널' 12 7 96 26
$btnLearn = New-Btn '노드 학습' 114 7 96 26
$btnFolder = New-Btn '폴더 열기' 216 7 96 26
$btnUninstall = New-Btn '제거' 318 7 96 26
$bar.Controls.AddRange(@($btnPanel, $btnLearn, $btnFolder, $btnUninstall))

function Open-Console([string]$leaf, [string[]]$argv) {
  $p = Join-Path $root $leaf
  if (-not (Test-Path $p)) { Set-Status ("없음: " + $leaf); return }
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $p)
  if ($argv) { $a += $argv }
  Start-Process -FilePath 'powershell' -ArgumentList $a -WorkingDirectory $root | Out-Null
}

$btnPanel.Add_Click({ Open-Console 'panel.ps1' @() })
$btnLearn.Add_Click({ Open-Console 'learn.ps1' @() })
$btnFolder.Add_Click({ Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $root + '"') | Out-Null })
$btnUninstall.Add_Click({
  $r = [System.Windows.Forms.MessageBox]::Show('MapleBot을 제거할까요? (파일도 삭제)', '제거', 'YesNo', 'Warning')
  if ($r -eq 'Yes') { Open-Console 'uninstall-buyer.ps1' @('-RemoveFiles') }
})
$btnAllStart.Add_Click({ Invoke-ToolStart 'stack' })
$btnAllStop.Add_Click({
  $r = [System.Windows.Forms.MessageBox]::Show('스택 전체를 중지할까요?', '중지', 'YesNo', 'Question')
  if ($r -eq 'Yes') { Invoke-ToolStop 'stack' }
})
$btnUpdate.Add_Click({
  $patch = Join-Path $root 'autopatch.exe'
  if (Test-Path $patch) {
    Set-Status '업데이트 중...'
    Start-Process -FilePath $patch -ArgumentList @('--base', (Get-Feed)) -WorkingDirectory $root | Out-Null
  } else { Set-Status 'autopatch.exe 없음' }
})

# ---- 새로고침 ---------------------------------------------------------------
function Refresh-All {
  $subtitle.Text = ("버전 {0}   ·   캡차학습 {1}   ·   노드학습 {2}   ·   {3}" -f (Get-Version), (Count-Bins 'captcha_templates' 'auto_*.bin'), (Count-Bins 'gather_templates' 'auto_*.bin'), $root)
  foreach ($k in @($script:Rows.Keys)) {
    $st = Get-ToolState $k
    if ($st -eq 'running') { $script:Rows[$k].dot.ForeColor = $C.ok }
    else { $script:Rows[$k].dot.ForeColor = $C.bad }
  }
  foreach ($k in @($script:RawRows.Keys)) {
    if (Test-Proc ([IO.Path]::GetFileNameWithoutExtension($k))) { $script:RawRows[$k].ForeColor = $C.ok }
    else { $script:RawRows[$k].ForeColor = $C.bad }
  }
}

function Refresh-Log {
  $lines = @()
  $ap = Join-Path $root 'autopatch.log'
  if (Test-Path $ap) { $lines += (Get-Content $ap -Tail 12 -ErrorAction SilentlyContinue) }
  $stt = Join-Path $root 'stats.txt'
  if (Test-Path $stt) {
    $lines += ''
    $lines += '--- stats ---'
    $lines += (Get-Content $stt -ErrorAction SilentlyContinue)
  }
  if ($lines.Count -eq 0) { $lines = @('(로그 없음)') }
  $log.Text = ($lines -join "`r`n")
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 2000
$timer.Add_Tick({ Refresh-All })
$timer.Start()

$timerLog = New-Object System.Windows.Forms.Timer
$timerLog.Interval = 5000
$timerLog.Add_Tick({ Refresh-Log })
$timerLog.Start()

$timerCache = New-Object System.Windows.Forms.Timer
$timerCache.Interval = 5000
$timerCache.Add_Tick({ Update-Cache })
$timerCache.Start()

Load-Features
Refresh-All
Refresh-Log
Set-Status 'ready'

if ($SelfTest) {
  $okCount = $script:Rows.Count
  $form.Dispose()
  Write-Host ("selftest ok: rows=" + $okCount + " raw=" + $script:RawRows.Count + " root=" + $root)
  exit 0
}

[void]$form.ShowDialog()
