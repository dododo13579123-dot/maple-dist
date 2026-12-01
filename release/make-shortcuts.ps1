# make-shortcuts.ps1 - 바탕화면 / 시작프로그램 바로가기를 만든다.
#
# .cmd 는 한글이 깨지므로 바로가기 생성만 이 스크립트가 맡는다.

param(
  [string]$Name = "메이플매크로",
  [string]$InstallDir = ""
)

$ErrorActionPreference = 'Continue'
if ([string]::IsNullOrWhiteSpace($InstallDir)) {
  $InstallDir = Join-Path $env:LOCALAPPDATA 'MapleBot'
}
$target = Join-Path $InstallDir 'launch.cmd'
if (-not (Test-Path $target)) { Write-Host "launch.cmd 없음: $target"; exit 1 }

$ws = New-Object -ComObject WScript.Shell

$startupDir = [Environment]::GetFolderPath('Startup')
if ($startupDir) {
  $lnk = Join-Path $startupDir ($Name + '.lnk')
  $sc = $ws.CreateShortcut($lnk)
  $sc.TargetPath = $target
  $sc.WorkingDirectory = $InstallDir
  $sc.WindowStyle = 7
  $sc.Description = $Name
  $sc.Save()
  Write-Host ("시작프로그램: " + $lnk)
}

$desktop = [Environment]::GetFolderPath('Desktop')
if ($desktop) {
  $lnk = Join-Path $desktop ($Name + '.lnk')
  $sc = $ws.CreateShortcut($lnk)
  $sc.TargetPath = $target
  $sc.WorkingDirectory = $InstallDir
  $sc.WindowStyle = 7
  $sc.Description = $Name
  $sc.Save()
  Write-Host ("바탕화면   : " + $lnk)
}

# 예전 이름 바로가기 정리
# 패널 바로가기 (panel-gui.ps1)
$panelScript = Join-Path $InstallDir 'panel-gui.ps1'
if ((Test-Path $panelScript) -and $desktop) {
  $lnk2 = Join-Path $desktop ($Name + ' 패널.lnk')
  $sc2 = $ws.CreateShortcut($lnk2)
  $sc2.TargetPath = 'powershell.exe'
  $sc2.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $panelScript + '"'
  $sc2.WorkingDirectory = $InstallDir
  $sc2.WindowStyle = 7
  $sc2.Description = $Name + ' panel'
  $sc2.Save()
  Write-Host ("패널 바로가기: " + $lnk2)
}

foreach ($old in @('MapleBot.lnk', '메이플스토리 매크로.lnk', '메이플매크로 (2).lnk')) {
  foreach ($dir in @($startupDir, $desktop)) {
    if ($dir) {
      $p = Join-Path $dir $old
      if (Test-Path $p) { Remove-Item $p -Force -ErrorAction SilentlyContinue }
    }
  }
}
