# make-shortcuts.ps1 - 바로가기는 하나. 바탕화면 = 패널, 시작프로그램 = 자동 실행.
#
#   .\make-shortcuts.ps1
#   .\make-shortcuts.ps1 -Name "메이플매크로"
#
# 바탕화면: panel-gui.ps1 이 있으면 패널 창, 없으면 launch.cmd
# 시작프로그램: launch.cmd (부팅 시 스택 자동 시작)

param(
  [string]$Name = "메이플매크로",
  [string]$InstallDir = ""
)

$ErrorActionPreference = 'Continue'
if ([string]::IsNullOrWhiteSpace($InstallDir)) {
  $InstallDir = Join-Path $env:LOCALAPPDATA 'MapleBot'
}

$panel = Join-Path $InstallDir 'panel-gui.ps1'
$launch = Join-Path $InstallDir 'launch.cmd'
$ws = New-Object -ComObject WScript.Shell

function New-Lnk([string]$dir, [string]$file, [string]$target, [string]$arguments, [string]$desc) {
  if (-not $dir) { return }
  $lnk = Join-Path $dir $file
  $sc = $ws.CreateShortcut($lnk)
  $sc.TargetPath = $target
  if ($arguments -ne '') { $sc.Arguments = $arguments }
  $sc.WorkingDirectory = $InstallDir
  $sc.WindowStyle = 7
  $sc.Description = $desc
  $sc.Save()
  Write-Host ("바로가기: " + $lnk)
}

# ---- 바탕화면: 패널 하나 ----
$desktop = [Environment]::GetFolderPath('Desktop')
if (Test-Path $panel) {
  New-Lnk $desktop ($Name + '.lnk') 'powershell.exe' ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $panel + '"') $Name
} elseif (Test-Path $launch) {
  New-Lnk $desktop ($Name + '.lnk') $launch '' $Name
}

# ---- 시작프로그램: 자동 실행 ----
$startupDir = [Environment]::GetFolderPath('Startup')
if (Test-Path $launch) {
  New-Lnk $startupDir ($Name + '.lnk') $launch '' ($Name + ' auto')
}

# ---- 예전 바로가기 정리 (패널이 두 개로 보이던 것들) ----
$obsolete = @('MapleBot.lnk', ($Name + ' 패널.lnk'), '메이플매크로 패널.lnk', '메이플스토리 매크로.lnk', ($Name + ' (2).lnk'))
foreach ($old in $obsolete) {
  foreach ($dir in @($desktop, $startupDir)) {
    if (-not $dir) { continue }
    $p = Join-Path $dir $old
    if (Test-Path $p) { Remove-Item $p -Force -ErrorAction SilentlyContinue; Write-Host ("정리: " + $p) }
  }
}
