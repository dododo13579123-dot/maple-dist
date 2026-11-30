# panel.ps1 - 상태 패널. 실행 중이면 2초마다 갱신되는 창 하나가 뜬다.
#
#   .\panel.ps1
#   .\panel.ps1 -Once

param([switch]$Once)

$root = $PSScriptRoot
$dir = $root
if (-not (Test-Path (Join-Path $dir 'version.txt'))) {
  $dir = Join-Path $env:LOCALAPPDATA 'MapleBot'
}
$logPath = Join-Path $dir 'autopatch.log'

$host.UI.RawUI.WindowTitle = '메이플스토리 매크로 - 상태'

function Get-Running([string]$name) {
  $p = Get-Process -Name $name -ErrorAction SilentlyContinue
  if ($p) { return ($p | Measure-Object).Count } else { return 0 }
}

function Show {
  Clear-Host
  $ver = ''
  try { $ver = (Get-Content (Join-Path $dir 'version.txt') -Raw).Trim() } catch { }
  $learnC = 0; $learnG = 0
  try { $learnC = (Get-ChildItem (Join-Path $dir 'captcha_templates\auto_*.bin') -ErrorAction SilentlyContinue | Measure-Object).Count } catch { }
  try { $learnG = (Get-ChildItem (Join-Path $dir 'gather_templates\auto_*.bin') -ErrorAction SilentlyContinue | Measure-Object).Count } catch { }

  $sup = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
         Where-Object { $_.CommandLine -like '*supervisor.ps1*' }

  Write-Host '  ================================================' -ForegroundColor DarkGray
  Write-Host '    메이플스토리 매크로   상태' -ForegroundColor Cyan
  Write-Host '  ================================================' -ForegroundColor DarkGray
  Write-Host ("   버전        : {0}" -f $(if ($ver) { $ver } else { '(없음)' }))
  Write-Host ("   설치 경로    : {0}" -f $dir)
  Write-Host ''
  Write-Host ("   게임(msw)    : {0}" -f $(if ((Get-Running 'msw') -gt 0) { '실행 중' } else { '꺼짐' })) `
    -ForegroundColor $(if ((Get-Running 'msw') -gt 0) { 'Green' } else { 'DarkYellow' })
  Write-Host ("   감시자       : {0}" -f $(if ($sup) { '실행 중' } else { '꺼짐' })) `
    -ForegroundColor $(if ($sup) { 'Green' } else { 'Red' })
  Write-Host ("   매크로       : {0}" -f $(if ((Get-Running 'maplebot') -gt 0) { '실행 중' } else { '없음' })) `
    -ForegroundColor $(if ((Get-Running 'maplebot') -gt 0) { 'Green' } else { 'DarkYellow' })
  Write-Host ("   룬 도구      : {0}" -f $(if ((Get-Running 'rune_tool') -gt 0) { '실행 중' } else { '대기' }))
  Write-Host ''
  Write-Host ("   캡차 학습    : {0} 개" -f $learnC) -ForegroundColor $(if ($learnC -gt 0) { 'Green' } else { 'DarkGray' })
  Write-Host ("   노드 학습    : {0} 개" -f $learnG) -ForegroundColor $(if ($learnG -gt 0) { 'Green' } else { 'DarkGray' })
  Write-Host ''
  Write-Host '   최근 패치 로그' -ForegroundColor DarkGray
  if (Test-Path $logPath) {
    Get-Content $logPath -Tail 4 -ErrorAction SilentlyContinue | ForEach-Object { Write-Host ("     " + $_) -ForegroundColor DarkGray }
  } else {
    Write-Host '     (로그 없음)' -ForegroundColor DarkGray
  }
  Write-Host ''
  Write-Host ("   {0:HH:mm:ss}  갱신 (Ctrl+C 로 닫기)" -f (Get-Date)) -ForegroundColor DarkGray
}

if ($Once) { Show; exit 0 }
while ($true) { Show; Start-Sleep -Seconds 2 }
