# learn.ps1 - teach gather nodes fast, then publish in one go.
#
#   1. 게임에서 광석/약초에 마우스를 올린다
#   2. Enter
#   3. 다 배웠으면 Enter만 (입력 없이)
#   4. -Publish 주면 바로 릴리스까지
#
#   .\learn.ps1
#   .\learn.ps1 -Publish -Version 1.3.6
#   .\learn.ps1 -Test        # 커서→클라이언트 좌표 변환만 확인

param(
  [int]$Size = 64,
  [string]$Prefix = "node",
  [string]$Dir = "gather_templates",
  [switch]$Publish,
  [string]$Version = "",
  [switch]$Test
)

$ErrorActionPreference = 'Continue'
$root = $PSScriptRoot
$build = Join-Path $root 'build'
$rune = Join-Path $build 'rune_tool.exe'
$tplDir = Join-Path $root $Dir
New-Item -ItemType Directory -Force -Path $tplDir | Out-Null

Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class Cur {
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
  [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
  [DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr h, ref POINT p);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
}
"@

function Get-ClientPoint {
  $p = New-Object Cur+POINT
  [void][Cur]::GetCursorPos([ref]$p)
  $proc = Get-Process -Name msw -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($null -eq $proc -or $proc.MainWindowHandle -eq 0) { return $null }
  $q = New-Object Cur+POINT
  $q.X = $p.X; $q.Y = $p.Y
  [void][Cur]::ScreenToClient($proc.MainWindowHandle, [ref]$q)
  return @{ X = $q.X; Y = $q.Y }
}

if ($Test) {
  $c = Get-ClientPoint
  if ($null -eq $c) { Write-Host "msw.exe 없음"; exit 3 }
  Write-Host ("cursor -> client ({0}, {1})  box {2}x{2}" -f $c.X, $c.Y, $Size)
  exit 0
}

if (-not (Test-Path $rune)) { Write-Host "rune_tool.exe 없음: $rune"; exit 3 }

$i = 0
Write-Host "노드에 마우스를 올리고 Enter. 끝내려면 그냥 Enter."
while ($true) {
  Write-Host -NoNewline ("[{0}] Enter (빈 Enter=종료): " -f $i)
  $line = Read-Host
  if ([string]::IsNullOrWhiteSpace($line)) { break }

  $c = Get-ClientPoint
  if ($null -eq $c) { Write-Host "  msw.exe 창을 찾을 수 없음"; continue }

  $i++
  $name = "{0}_{1:D3}" -f $Prefix, $i
  $half = [int]($Size / 2)
  $x = [Math]::Max(0, $c.X - $half)
  $y = [Math]::Max(0, $c.Y - $half)
  & $rune --pid 0 --teach-obj $x $y $Size $Size $name 2>$null | ForEach-Object { Write-Host ("  " + $_) }
}

$count = (Get-ChildItem $tplDir -File -ErrorAction SilentlyContinue | Measure-Object).Count
Write-Host ("학습 완료: {0}개 템플릿 ({1})" -f $count, $tplDir)

if ($Publish) {
  if ([string]::IsNullOrWhiteSpace($Version)) {
    $Version = "1.3.0"
    try {
      $murl = "https://raw.githubusercontent.com/dododo13579123-dot/maple-dist/main/release/manifest.json?t=" + [int](Get-Date -UFormat %s)
      $Version = [string](Invoke-RestMethod -Uri $murl -TimeoutSec 15).version
    } catch { }
    $v = @(($Version -split "\.") + @("0", "0", "0"))
    $v[1] = [string]([int]$v[1] + 1)
    $v[2] = "0"
    $Version = ($v[0..2] -join ".")
  }
  Write-Host ("릴리스: {0}" -f $Version)
  & (Join-Path $root 'release.ps1') -Version $Version
}
