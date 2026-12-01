# panel-gui.ps1 - 모든 실행 파일을 한 창에서 시작/중지한다.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File panel-gui.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File panel-gui.ps1 -SelfTest
#
# 창 하나에서: 전체 스택, 매크로, 감시견, 슈퍼바이저, 룬 도구, 캡차,
# 거탐, 매크로 반복, 매크로 엔진을 시작/중지한다. 상태는 이름 붙은 뮤텍스와
# 프로세스 이름으로 읽는다. 이미 돌고 있는 것은 중복 기동하지 않는다.

param([switch]$SelfTest)

$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# ---- 위치/피드 -------------------------------------------------------------
$root = $PSScriptRoot
if (-not (Test-Path (Join-Path $root 'maplebot.exe'))) {
  $alt = Join-Path $env:LOCALAPPDATA 'MapleBot'
  if (Test-Path $alt) { $root = $alt }
}
$build = Join-Path $root 'build'
$defaultFeed = 'https://raw.githubusercontent.com/dododo13579123-dot/maple-dist/main/release/'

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

# ---- 상태 판정 -------------------------------------------------------------
function Test-Mutex([string]$name) {
  $h = $null
  try {
    if ([System.Threading.Mutex]::TryOpenExisting($name, [ref]$h)) {
      if ($h) { $h.Dispose() }
      return $true
    }
  } catch { }
  return $false
}

function Test-Proc([string]$name) {
  return [bool](Get-Process -Name $name -ErrorAction SilentlyContinue | Select-Object -First 1)
}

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
    'captcha'    { if ($script:Cache.captcha) { return 'running' }; return 'stopped' }
    'geotam'     { if (Test-Proc 'geotam') { return 'running' }; return 'stopped' }
    'macroplay'  { if (Test-Mutex 'Global\MapleMacro.Player') { return 'running' }; return 'stopped' }
    'macroexe'   { if (Test-Proc 'macro') { return 'running' }; return 'stopped' }
    default      { return 'stopped' }
  }
}

# ---- 실행/중지 -------------------------------------------------------------
function Start-Exe([string]$exe, [string[]]$argv) {
  if (-not (Test-Path $exe)) { return ("없음: " + (Split-Path $exe -Leaf)) }
  if ($argv -and $argv.Count -gt 0) {
    Start-Process -FilePath $exe -ArgumentList $argv -WorkingDirectory $root -WindowStyle Minimized | Out-Null
  } else {
    Start-Process -FilePath $exe -WorkingDirectory $root -WindowStyle Minimized | Out-Null
  }
  return $null
}

function Start-Ps([string]$leaf, [string[]]$argv) {
  $p = Join-Path $root $leaf
  if (-not (Test-Path $p)) { return ("없음: " + $leaf) }
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $p)
  if ($argv) { $a += $argv }
  Start-Process -FilePath 'powershell' -ArgumentList $a -WorkingDirectory $root -WindowStyle Hidden | Out-Null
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

function Read-KeySetting([string]$key, [string]$fallback) {
  $ini = Join-Path $root 'settings.ini'
  if (Test-Path $ini) {
    $hit = Select-String -Path $ini -Pattern ('^' + $key + '=') | Select-Object -First 1
    if ($hit) { return (($hit.Line -replace ('^' + $key + '='), '').Trim()) }
  }
  return $fallback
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
        '-Attack', (Read-KeySetting 'attack_vk' '17'),
        '-Jump', (Read-KeySetting 'jump_vk' '18'),
        '-Interact', (Read-KeySetting 'interact_vk' '90'),
        '-Features', 'captcha,rune,gather,learn')
    }
    'rune'       { $err = Start-Exe (Join-Path $build 'rune_tool.exe') @('--pid', '0', '--auto') }
    'captcha'    { $err = Start-Ps 'captcha_solver.ps1' @('-Once') }
    'geotam'     { $err = Start-Exe (Join-Path $build 'geotam.exe') @() }
    'macroplay'  { $err = Start-Ps 'file-macro.ps1' @('-Auto') }
    'macroexe'   { $err = Start-Exe (Join-Path $root 'macro.exe') @() }
    default      { $err = '알 수 없는 도구' }
  }
  if ($err) { Set-Status $err } else { Set-Status ('시작: ' + $key) }
  Sleep-Short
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
    'captcha'    { Stop-Script 'captcha_solver.ps1' }
    'geotam'     { Stop-Name 'geotam' }
    'macroplay'  { Stop-Script 'file-macro.ps1' }
    'macroexe'   { Stop-Name 'macro' }
  }
  Set-Status ('중지: ' + $key)
  Sleep-Short
  Refresh-All
}

function Sleep-Short { Start-Sleep -Milliseconds 350 }

# ---- 색 ---------------------------------------------------------------------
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

# ---- 창 + 레이아웃 ----------------------------------------------------------
$form = New-Object System.Windows.Forms.Form
$form.Text = 'MapleBot 관제 패널'
$form.Size = New-Object System.Drawing.Size(900, 800)
$form.StartPosition = 'CenterScreen'
$form.BackColor = $C.bg
$form.ForeColor = $C.text
$form.Font = $fontBase
$form.MinimumSize = New-Object System.Drawing.Size(780, 620)

$layout = New-Object System.Windows.Forms.TableLayoutPanel
$layout.Dock = 'Fill'
$layout.ColumnCount = 1
$layout.RowCount = 4
$layout.BackColor = $C.bg
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 64)))
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 162)))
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

$btnAllStart = New-Btn '전체 시작' 620 16 78 28
$btnAllStart.BackColor = $C.accent
$btnAllStop = New-Btn '전체 중지' 704 16 78 28
$btnUpdate = New-Btn '업데이트' 788 16 78 28
$head.Controls.AddRange(@($btnAllStart, $btnAllStop, $btnUpdate))

$status = New-Object System.Windows.Forms.Label
$status.Text = 'ready'
$status.Dock = 'Fill'
$status.ForeColor = $C.muted
$status.TextAlign = 'MiddleLeft'
$status.Padding = New-Object System.Windows.Forms.Padding(12, 0, 0, 0)
$layout.Controls.Add($status, 0, 3)

function Set-Status([string]$t) {
  $status.Text = ("  " + (Get-Date -Format 'HH:mm:ss') + "  " + $t)
}

# ---- 도구 목록 --------------------------------------------------------------
$tools = @(
  @{ key = 'stack';      name = '전체 스택 (boot.ps1)';          desc = '패치 + 감시견 + 매크로를 한 벌로' },
  @{ key = 'maplebot';   name = '매크로 (maplebot.exe)';         desc = '본체 매크로' },
  @{ key = 'watchdog';   name = '감시견 (watchdog.ps1)';         desc = '죽음 감지, 게임/슈퍼바이저 유지' },
  @{ key = 'supervisor'; name = '슈퍼바이저 (supervisor.ps1)';   desc = '캡차 / 룬 / 채집 / 학습 조율' },
  @{ key = 'rune';       name = '룬 도구 (rune_tool.exe)';       desc = '룬 해제 / 채집 단독' },
  @{ key = 'captcha';    name = '캡차 해결 (1회)';               desc = 'captcha_solver.ps1 -Once' },
  @{ key = 'geotam';     name = '거탐 (geotam.exe)';             desc = '단독 실행' },
  @{ key = 'macroplay';  name = '매크로 반복 (file-macro.ps1)';  desc = '저장한 .macro 무한 반복' },
  @{ key = 'macroexe';   name = '매크로 엔진 (macro.exe)';       desc = '녹화 / 재생 엔진 단독' }
)

$list = New-Object System.Windows.Forms.FlowLayoutPanel
$list.Dock = 'Fill'
$list.FlowDirection = 'TopDown'
$list.WrapContents = $false
$list.AutoScroll = $true
$list.BackColor = $C.bg
$list.Padding = New-Object System.Windows.Forms.Padding(14, 10, 14, 10)
$layout.Controls.Add($list, 0, 1)

$script:Rows = @{}
foreach ($t in $tools) {
  $row = New-Object System.Windows.Forms.Panel
  $row.Width = 820
  $row.Height = 46
  $row.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 6)
  $row.BackColor = $C.panel

  $dot = New-Object System.Windows.Forms.Label
  $dot.Text = '●'
  $dot.ForeColor = $C.bad
  $dot.Location = New-Object System.Drawing.Point(14, 13)
  $dot.AutoSize = $true
  $dot.Font = New-Object System.Drawing.Font('Malgun Gothic', 11)
  $row.Controls.Add($dot)

  $nm = New-Object System.Windows.Forms.Label
  $nm.Text = $t.name
  $nm.ForeColor = $C.text
  $nm.Font = $fontBold
  $nm.Location = New-Object System.Drawing.Point(38, 6)
  $nm.AutoSize = $true
  $row.Controls.Add($nm)

  $ds = New-Object System.Windows.Forms.Label
  $ds.Text = $t.desc
  $ds.ForeColor = $C.muted
  $ds.Location = New-Object System.Drawing.Point(40, 25)
  $ds.AutoSize = $true
  $row.Controls.Add($ds)

  $bs = New-Btn '시작' 620 9 76 28
  $bs.Tag = $t.key
  $bs.Add_Click({ Invoke-ToolStart $this.Tag })
  $row.Controls.Add($bs)

  $bt = New-Btn '중지' 702 9 76 28
  $bt.Tag = $t.key
  $bt.Add_Click({ Invoke-ToolStop $this.Tag })
  $row.Controls.Add($bt)

  $list.Controls.Add($row)
  $script:Rows[$t.key] = @{ dot = $dot; row = $row }
}

$list.Add_Resize({
  foreach ($r in $script:Rows.Values) { $r.row.Width = [Math]::Max(400, ($list.ClientSize.Width - 46)) }
})

# ---- 하단: 실행 메뉴 + 로그 -------------------------------------------------
$bottom = New-Object System.Windows.Forms.Panel
$bottom.Dock = 'Fill'
$bottom.BackColor = $C.panel
$layout.Controls.Add($bottom, 0, 2)

$btnSettings = New-Btn '키 설정' 14 10 96 26
$btnLearn = New-Btn '노드 학습' 116 10 96 26
$btnPanel = New-Btn '콘솔 패널' 218 10 96 26
$btnWeb = New-Btn '웹 패널' 320 10 96 26
$btnFolder = New-Btn '폴더 열기' 422 10 96 26
$btnUninstall = New-Btn '제거' 524 10 96 26
$bottom.Controls.AddRange(@($btnSettings, $btnLearn, $btnPanel, $btnWeb, $btnFolder, $btnUninstall))

$log = New-Object System.Windows.Forms.TextBox
$log.Multiline = $true
$log.ReadOnly = $true
$log.ScrollBars = 'Vertical'
$log.BackColor = $C.bg
$log.ForeColor = $C.muted
$log.BorderStyle = 'FixedSingle'
$log.Font = New-Object System.Drawing.Font('Consolas', 8)
$log.Location = New-Object System.Drawing.Point(14, 44)
$log.Size = New-Object System.Drawing.Size(840, 104)
$log.Anchor = 'Top,Left,Right'
$bottom.Controls.Add($log)

function Open-Console([string]$leaf, [string[]]$argv) {
  $p = Join-Path $root $leaf
  if (-not (Test-Path $p)) { Set-Status ("없음: " + $leaf); return }
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $p)
  if ($argv) { $a += $argv }
  Start-Process -FilePath 'powershell' -ArgumentList $a -WorkingDirectory $root | Out-Null
}

$btnSettings.Add_Click({ Open-Console 'settings.ps1' @() })
$btnLearn.Add_Click({ Open-Console 'learn.ps1' @() })
$btnPanel.Add_Click({ Open-Console 'panel.ps1' @() })
$btnFolder.Add_Click({ Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $root + '"') | Out-Null })
$btnUninstall.Add_Click({
  $r = [System.Windows.Forms.MessageBox]::Show('MapleBot을 제거할까요? (파일도 삭제)', '제거', 'YesNo', 'Warning')
  if ($r -eq 'Yes') { Open-Console 'uninstall-buyer.ps1' @('-RemoveFiles') }
})
$btnWeb.Add_Click({
  $html = Join-Path $root 'webui\panel.html'
  if (Test-Path $html) { Start-Process $html | Out-Null } else { Set-Status 'webui\panel.html 없음' }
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
}

function Refresh-Log {
  $lines = @()
  $ap = Join-Path $root 'autopatch.log'
  if (Test-Path $ap) { $lines += (Get-Content $ap -Tail 6 -ErrorAction SilentlyContinue) }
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

Refresh-All
Refresh-Log
Set-Status 'ready'

if ($SelfTest) {
  $okCount = $script:Rows.Count
  $form.Dispose()
  Write-Host ("selftest ok: rows=" + $okCount + " root=" + $root)
  exit 0
}

[void]$form.ShowDialog()
