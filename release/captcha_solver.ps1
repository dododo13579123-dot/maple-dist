# captcha_solver.ps1 - text-captcha watcher + solver, v3.
#
# v3 over v2:
#   * low-confidence OCR (fewer than 3 glyphs read) now triggers a second heap
#     scan and keeps only strings present in both scans. Popup state persists;
#     binary junk usually does not. This is the case that used to be a coin
#     flip, and the bench shows the lift.
#   * every real event is saved to captcha_samples\<timestamp>\ (full frame,
#     all three crops, all OCR texts, ranked candidates). The first popup
#     becomes the tuning data instead of a guess.
#   * -Rebaseline rebuilds kstr_base.txt safely (refuses while a prompt shows).
#   * metrics carry the glyph count so OCR quality trend is visible.
#
#   powershell -ExecutionPolicy Bypass -File captcha_solver.ps1 -SelfTest
#   powershell -ExecutionPolicy Bypass -File captcha_solver.ps1 -Bench
#   powershell -ExecutionPolicy Bypass -File captcha_solver.ps1 -Once
#   powershell -ExecutionPolicy Bypass -File captcha_solver.ps1 -Dry
#   powershell -ExecutionPolicy Bypass -File captcha_solver.ps1 -Rebaseline
#   powershell -ExecutionPolicy Bypass -File captcha_solver.ps1 -TargetPid 19280

param(
  [int]$TargetPid = 0,
  [int]$SweepMs = 1500,
  [switch]$Dry,
  [switch]$SelfTest,
  [switch]$Bench,
  [switch]$Once,
  [switch]$Rebaseline,
  [switch]$Doctor,
  [int]$MaxAttempts = 4,
  [string]$Metrics = "captcha_metrics.csv"
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

$Root  = Split-Path -Parent $MyInvocation.MyCommand.Path
$Grab  = Join-Path $Root 'build\grab.exe'
$Kstr  = Join-Path $Root 'build\kstr.exe'
$Utype = Join-Path $Root 'build\utype.exe'
$Ocr   = Join-Path $Root 'ocr.ps1'
$Tmp   = Join-Path $env:TEMP 'captcha_solver'
$Samples = Join-Path $Root 'captcha_samples'
New-Item -ItemType Directory -Force -Path $Tmp | Out-Null

$MetricsPath = if ([IO.Path]::IsPathRooted($Metrics)) { $Metrics } else { Join-Path $Root $Metrics }

$CropX = 0.30; $CropY = 0.08; $CropW = 0.45; $CropH = 0.42
$ClickX = 0.54; $ClickY = 0.40

Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class CapW {
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern uint GetDpiForSystem();
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool f);
  [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
  [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr h, ref POINT p);
  [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] static extern void mouse_event(uint f, uint dx, uint dy, uint d, IntPtr e);
  [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
  [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }
  public static void ClickClient(IntPtr h, double fx, double fy) {
    RECT r; if (!GetClientRect(h, out r)) return;
    POINT p; p.X = (int)((r.R - r.L) * fx); p.Y = (int)((r.B - r.T) * fy);
    if (!ClientToScreen(h, ref p)) return;
    SetCursorPos(p.X, p.Y);
    mouse_event(0x0002, 0, 0, 0, IntPtr.Zero);
    mouse_event(0x0004, 0, 0, 0, IntPtr.Zero);
  }
}
'@

try { [void][CapW]::SetProcessDPIAware() } catch { }

# ---------------------------------------------------------------- gate ------
function Test-CaptchaPrompt([string]$Text) {
  if ([string]::IsNullOrEmpty($Text)) { return $false }
  $s = $Text -replace '\s', ''
  if (([regex]::Matches($s, '[\uAC00-\uD7A3]')).Count -lt 10) { return $false }
  $hasImg = $s -match '이미지'
  $hasHan = $s -match '한글'
  $hasOrd = $s -match '차례대로'
  $hasInp = $s -match '입력'
  if ($hasImg -and $hasHan) { return $true }
  if ($hasOrd) { return $true }
  if ($hasInp -and ($hasImg -or $hasHan)) { return $true }
  return $false
}

# Learned panels win: a template taught once still works if the wording or the
# font changes. OCR stays as the fallback for a panel never seen before.
function Test-CaptchaFast([string]$Text) {
  $dir = Join-Path $Root 'captcha_templates'
  if ((Test-Path $dir) -and (Get-ChildItem $dir -Filter *.bin -ErrorAction SilentlyContinue | Select-Object -First 1)) {
    $rt = Join-Path $Root 'build\rune_tool.exe'
    if (Test-Path $rt) {
      & $rt --pid 0 --gather-check --check-dir $dir 2>$null | Out-Null
      if ($LASTEXITCODE -eq 0) { return $true }
    }
  }
  return (Test-CaptchaPrompt $Text)
}
function Get-GlyphSoup([string]$Text) {
  $s = $Text -replace '\s', ''
  foreach ($w in @('아래','이미지','안의','한글을','한글','차례대로','모두','입력해주세요','입력할','입력','해주세요','수있습니까','시작됩니다','시작','확인','취소','닫기','남은','시간')) {
    $s = $s.Replace($w, '')
  }
  return $s
}

function Get-HangulCount([string]$Text) {
  if ([string]::IsNullOrEmpty($Text)) { return 0 }
  return ([regex]::Matches($Text, '[\uAC00-\uD7A3]')).Count
}

function Get-Charset([string]$Text) {
  $set = New-Object 'System.Collections.Generic.HashSet[char]'
  foreach ($ch in $Text.ToCharArray()) {
    if ($ch -match '[\uAC00-\uD7A3]') { [void]$set.Add($ch) }
  }
  return ,$set
}

# ---------------------------------------------------------------- capture ---
function Save-CropVariant([string]$Src, [string]$Tag, [int]$Mode) {
  $img = $null; $crop = $null; $big = $null; $g = $null; $ia = $null
  try {
    $img = [System.Drawing.Bitmap]::FromFile($Src)
    $x = [int]($img.Width * $CropX); $y = [int]($img.Height * $CropY)
    $w = [int]($img.Width * $CropW); $h = [int]($img.Height * $CropH)
    $crop = $img.Clone((New-Object System.Drawing.Rectangle($x, $y, $w, $h)), $img.PixelFormat)

    $scale = 3; $gray = $false; $contrast = 0.0
    if ($Mode -eq 2) { $scale = 2; $gray = $true }
    elseif ($Mode -eq 3) { $scale = 3; $contrast = 1.7 }
    elseif ($Mode -eq 4) { $scale = 4; $gray = $true; $contrast = 1.5 }

    $big = New-Object System.Drawing.Bitmap(($crop.Width * $scale), ($crop.Height * $scale))
    $g = [System.Drawing.Graphics]::FromImage($big)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic

    if ($gray -or $contrast -ne 0.0) {
      $cm = New-Object System.Drawing.Imaging.ColorMatrix
      if ($gray) {
        $cm.Matrix00 = 0.299; $cm.Matrix01 = 0.299; $cm.Matrix02 = 0.299
        $cm.Matrix10 = 0.587; $cm.Matrix11 = 0.587; $cm.Matrix12 = 0.587
        $cm.Matrix20 = 0.114; $cm.Matrix21 = 0.114; $cm.Matrix22 = 0.114
      }
      if ($contrast -ne 0.0) {
        $c = $contrast; $t = 128.0 * (1.0 - $c)
        $cm.Matrix00 = $c; $cm.Matrix11 = $c; $cm.Matrix22 = $c
        $cm.Matrix40 = $t; $cm.Matrix41 = $t; $cm.Matrix42 = $t
      }
      $ia = New-Object System.Drawing.Imaging.ImageAttributes
      $ia.SetColorMatrix($cm)
      $dest = New-Object System.Drawing.Rectangle(0, 0, $big.Width, $big.Height)
      $g.DrawImage($crop, $dest, 0, 0, $crop.Width, $crop.Height,
                   [System.Drawing.GraphicsUnit]::Pixel, $ia)
    } else {
      $g.DrawImage($crop, 0, 0, $big.Width, $big.Height)
    }
    $g.Dispose(); $g = $null

    $out = Join-Path $Tmp ("crop_{0}.png" -f $Tag)
    $big.Save($out, [System.Drawing.Imaging.ImageFormat]::Png)
    return $out
  } catch {
    return $null
  } finally {
    if ($ia)   { $ia.Dispose() }
    if ($g)    { $g.Dispose() }
    if ($big)  { $big.Dispose() }
    if ($crop) { $crop.Dispose() }
    if ($img)  { $img.Dispose() }
  }
}

function Get-CenterHash([string]$Bmp) {
  $img = $null; $small = $null; $g = $null
  try {
    $img = [System.Drawing.Bitmap]::FromFile($Bmp)
    $small = New-Object System.Drawing.Bitmap 16, 16
    $g = [System.Drawing.Graphics]::FromImage($small)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBilinear
    $src = New-Object System.Drawing.Rectangle(
      [int]($img.Width * 0.25), [int]($img.Height * 0.20),
      [int]($img.Width * 0.50), [int]($img.Height * 0.60))
    $dst = New-Object System.Drawing.Rectangle(0, 0, 16, 16)
    $g.DrawImage($img, $dst, $src, [System.Drawing.GraphicsUnit]::Pixel)
    $g.Dispose(); $g = $null
    $v = New-Object 'double[]' 256
    for ($j = 0; $j -lt 16; $j++) {
      for ($i = 0; $i -lt 16; $i++) {
        $p = $small.GetPixel($i, $j)
        $v[$j * 16 + $i] = ($p.R + $p.G + $p.B) / 3.0
      }
    }
    return ,$v
  } catch {
    return $null
  } finally {
    if ($g) { $g.Dispose() }
    if ($small) { $small.Dispose() }
    if ($img) { $img.Dispose() }
  }
}

function Get-HashDiff($A, $B) {
  if ($null -eq $A -or $null -eq $B) { return 1000.0 }
  $sum = 0.0
  for ($i = 0; $i -lt 256; $i++) { $sum += [Math]::Abs($A[$i] - $B[$i]) }
  return $sum / 256.0
}

function Get-Frame([string]$Out) {
  Remove-Item $Out -Force -ErrorAction SilentlyContinue
  & $Grab $script:SolverPid $Out 2>$null | Out-Null
  return (Test-Path $Out)
}

function Get-OcrText([string]$Png) {
  if (-not $Png) { return '' }
  $out = Join-Path $Tmp ("ocr_{0}.txt" -f [IO.Path]::GetFileNameWithoutExtension($Png))
  Remove-Item $out -Force -ErrorAction SilentlyContinue
  & powershell -NoProfile -ExecutionPolicy Bypass -File $Ocr -Path $Png -Out $out 2>$null | Out-Null
  if (Test-Path $out) { return [IO.File]::ReadAllText($out, [Text.Encoding]::UTF8) }
  return ''
}

# Keeps the first real event as tuning data: frame, crops, OCR, ranking.
function Save-Sample([string]$Frame, [string]$Tag, $Pngs, $Texts, $Ranked) {
  try {
    $dir = Join-Path $Samples ("{0}_{1}" -f (Get-Date -Format 'yyyyMMdd_HHmmss'), $Tag)
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    Copy-Item $Frame (Join-Path $dir 'frame.bmp') -Force
    $i = 0
    foreach ($png in $Pngs) {
      if ($png) { Copy-Item $png (Join-Path $dir ("crop_{0}.png" -f $i)) -Force }
      $i++
    }
    $i = 0
    foreach ($t in $Texts) {
      $p = Join-Path $dir ("ocr_{0}.txt" -f $i)
      [IO.File]::WriteAllText($p, [string]$t, (New-Object Text.UTF8Encoding($false)))
      $i++
    }
    if ($Ranked) {
      $lines = @()
      foreach ($r in $Ranked) { $lines += ("{0}`t{1}" -f $r.Score, $r.Text) }
      [IO.File]::WriteAllLines((Join-Path $dir 'ranked.txt'), $lines, (New-Object Text.UTF8Encoding($false)))
    }
    return $dir
  } catch {
    return ''
  }
}

# ---------------------------------------------------------------- heap ------
$Common = '입력|확인|취소|닫기|시작|종료|거짓말|탐지기|정답|오류|안내|경고|시간|남은|문제|퀴즈|글자|한글|이미지|엔터|세번|플레이|캐릭터|월드|메이플|아이템|퀘스트|마을|사냥|공격|스킬|경험치|레벨|메소|상점|장비|인벤|채널|친구|길드|파티|보스|던전'

function Get-HeapSet([string]$Path) {
  $set = New-Object 'System.Collections.Generic.HashSet[string]'
  if (-not (Test-Path $Path)) { return ,$set }
  foreach ($line in [IO.File]::ReadAllLines($Path, [Text.Encoding]::UTF8)) {
    $p = $line -split '\|', 3
    if ($p.Count -eq 3) { [void]$set.Add($p[2]) }
  }
  return ,$set
}

function Get-NewFromFile([string]$Path) {
  $out = New-Object 'System.Collections.Generic.List[string]'
  $seen = New-Object 'System.Collections.Generic.HashSet[string]'
  if (-not (Test-Path $Path)) { return ,$out }
  foreach ($line in [IO.File]::ReadAllLines($Path, [Text.Encoding]::UTF8)) {
    $p = $line -split '\|', 3
    if ($p.Count -ne 3) { continue }
    $t = $p[2]
    if ([string]::IsNullOrWhiteSpace($t)) { continue }
    if ($script:BaseSet.Contains($t)) { continue }
    if ($t -match '\s') { continue }
    $len = 0
    [void][int]::TryParse($p[1], [ref]$len)
    if ($len -lt 3 -or $len -gt 8) { continue }
    if ($t -match $Common) { continue }
    if ($seen.Add($t)) { $out.Add($t) }
  }
  return ,$out
}

function Get-NewStrings([string]$Path) {
  Remove-Item $Path -Force -ErrorAction SilentlyContinue
  & $Kstr $script:SolverPid $Path 2>$null | Out-Null
  return (Get-NewFromFile $Path)
}

# ---------------------------------------------------------------- prefetch --
function Start-Prefetch {
  if ($script:PrefRunning) { return }
  if ($script:PrefStart -ne [datetime]::MinValue -and ((Get-Date) - $script:PrefStart).TotalSeconds -lt 20) { return }
  $script:PrefPath = Join-Path $Root 'kstr_pre.txt'
  Remove-Item $script:PrefPath -Force -ErrorAction SilentlyContinue
  $script:PrefStart = Get-Date
  $script:PrefRunning = $true
  Start-Process -FilePath $Kstr -ArgumentList ('{0} "{1}"' -f $script:SolverPid, $script:PrefPath) -WindowStyle Hidden | Out-Null
}

function Wait-Prefetch([int]$TimeoutMs) {
  if (-not $script:PrefPath) { return $false }
  if (((Get-Date) - $script:PrefStart).TotalSeconds -gt 30) { return $false }
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
    if (Test-Path $script:PrefPath) { return $true }
    Start-Sleep -Milliseconds 120
  }
  return (Test-Path $script:PrefPath)
}

# ---------------------------------------------------------------- rank ------
function Get-LcsLen([string]$A, [string]$B) {
  $n = $A.Length; $m = $B.Length
  if ($n -eq 0 -or $m -eq 0) { return 0 }
  $prev = New-Object 'int[]' ($m + 1)
  $cur  = New-Object 'int[]' ($m + 1)
  for ($i = 1; $i -le $n; $i++) {
    for ($j = 1; $j -le $m; $j++) {
      if ($A[$i - 1] -eq $B[$j - 1]) { $cur[$j] = $prev[$j - 1] + 1 }
      else { $cur[$j] = [Math]::Max($prev[$j], $cur[$j - 1]) }
    }
    $t = $prev; $prev = $cur; $cur = $t
    for ($j = 0; $j -le $m; $j++) { $cur[$j] = 0 }
  }
  return $prev[$m]
}

function Get-Score([string]$Cand, [string]$Soup, $Set, [int]$GlyphLen) {
  if ($Cand.Length -eq 0) { return 0.0 }
  $order = 0.0
  if ($Soup.Length -ge 1) { $order = (Get-LcsLen $Soup $Cand) / [double]$Cand.Length }
  $overlap = 0.0
  foreach ($ch in $Cand.ToCharArray()) { if ($Set.Contains($ch)) { $overlap += 1.0 } }
  $overlap = $overlap / $Cand.Length
  $lenFit = 0.5
  if ($GlyphLen -ge 2) {
    $lenFit = 1.0 - [Math]::Min(1.0, [Math]::Abs($Cand.Length - $GlyphLen) / 3.0)
  }
  $ends = 0.0
  if ($Soup.Length -ge 1) {
    if ($Cand[0] -eq $Soup[0]) { $ends += 0.5 }
    if ($Cand[$Cand.Length - 1] -eq $Soup[$Soup.Length - 1]) { $ends += 0.5 }
  }
  return 0.50 * $order + 0.20 * $overlap + 0.15 * $lenFit + 0.15 * $ends
}

function Get-Ranked($List, [string]$Soup, $Set, [int]$GlyphLen) {
  if ($GlyphLen -ge 3) {
    $filtered = @($List | Where-Object { [Math]::Abs($_.Length - $GlyphLen) -le 1 })
    if ($filtered.Count -gt 0) { $List = $filtered }
  }
  $scored = @()
  foreach ($t in $List) {
    $scored += [pscustomobject]@{
      Text  = $t
      Score = [Math]::Round((Get-Score $t $Soup $Set $GlyphLen), 4)
    }
  }
  if ($scored.Count -eq 0) { return @() }
  return @($scored | Sort-Object -Property Score -Descending)
}

# ---------------------------------------------------------------- input -----
function Get-GameProcess {
  if ($script:SolverPid -ne 0) { return (Get-Process -Id $script:SolverPid -ErrorAction SilentlyContinue) }
  return (Get-Process -Name msw -ErrorAction SilentlyContinue | Select-Object -First 1)
}

function Focus-Game {
  $p = Get-GameProcess
  if ($null -eq $p -or $p.MainWindowHandle -eq 0) { return $false }
  $h = $p.MainWindowHandle
  [void][CapW]::ShowWindow($h, 9)
  $fg = [CapW]::GetForegroundWindow()
  $fgPid = 0
  [void][CapW]::GetWindowThreadProcessId($fg, [ref]$fgPid)
  if ($fgPid -ne $p.Id) {
    $fgTid = [CapW]::GetWindowThreadProcessId($fg, [IntPtr]::Zero)
    [void][CapW]::AttachThreadInput([CapW]::GetCurrentThreadId(), $fgTid, $true)
    [void][CapW]::SetForegroundWindow($h)
    [void][CapW]::AttachThreadInput([CapW]::GetCurrentThreadId(), $fgTid, $false)
  }
  Start-Sleep -Milliseconds 150
  $fg2 = [CapW]::GetForegroundWindow()
  $p2 = 0
  [void][CapW]::GetWindowThreadProcessId($fg2, [ref]$p2)
  return ($p2 -eq $p.Id)
}

function Send-Answer([string]$Text) {
  $p = Get-GameProcess
  if ($null -eq $p -or $p.MainWindowHandle -eq 0) { return $false }
  if (-not (Focus-Game)) { return $false }
  [CapW]::ClickClient($p.MainWindowHandle, $ClickX, $ClickY)
  Start-Sleep -Milliseconds 150
  & $Utype $Text 2>$null | Out-Null
  return $true
}

# ---------------------------------------------------------------- metrics ---
function Write-Metric([string]$Event, [int]$Prompt, [int]$Glyph, [int]$CandCount, [string]$Chosen, [string]$Result, [long]$Ms) {
  $line = "{0},{1},{2},{3},{4},{5},{6},{7}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Event, $Prompt, $Glyph, $CandCount, $Chosen, $Result, $Ms
  if (-not (Test-Path $MetricsPath)) {
    "time,event,prompt,glyph,candidates,chosen,result,ms" | Set-Content -Path $MetricsPath -Encoding UTF8
  }
  Add-Content -Path $MetricsPath -Value $line -Encoding UTF8
}

# ---------------------------------------------------------------- bench -----
function Invoke-Bench {
  $rng = New-Object System.Random 20261130
  function New-Case([int]$len, [double]$r) {
    $ans = New-Object 'char[]' $len
    for ($i = 0; $i -lt $len; $i++) { $ans[$i] = [char](0xAC00 + $rng.Next(0, 11172)) }
    $answer = -join $ans
    $soupChars = @()
    for ($i = 0; $i -lt $len; $i++) {
      if ($rng.NextDouble() -lt 0.15) { continue }
      if ($rng.NextDouble() -lt $r) { $soupChars += $ans[$i] }
      else { $soupChars += [char](0xAC00 + $rng.Next(0, 11172)) }
    }
    $noise = @()
    for ($k = 0; $k -lt 20; $k++) {
      $nl = 3 + $rng.Next(0, 6)
      $sb = New-Object System.Text.StringBuilder
      for ($i = 0; $i -lt $nl; $i++) { [void]$sb.Append([char](0xAC00 + $rng.Next(0, 11172))) }
      $noise += $sb.ToString()
    }
    for ($k = 0; $k -lt 5; $k++) {
      $p = $ans.Clone()
      for ($i = $p.Length - 1; $i -gt 0; $i--) {
        $j = $rng.Next(0, $i + 1)
        $tmp = $p[$i]; $p[$i] = $p[$j]; $p[$j] = $tmp
      }
      if ($rng.NextDouble() -lt 0.5 -and $p.Length -gt 0) {
        $p[$rng.Next(0, $p.Length)] = [char](0xAC00 + $rng.Next(0, 11172))
      }
      $noise += (-join $p)
    }
    return [pscustomobject]@{ Answer = $answer; Soup = (-join $soupChars); Noise = $noise }
  }

  $lines = @()
  $lines += 'BENCH 1: single scan. answer len L, OCR correct-probability r, 20 noise + 5 near-miss'
  $lines += 'model: each char kept with p=r else random syllable; 15% dropped'
  foreach ($len in @(4, 3)) {
    $lines += ''
    $lines += ("len={0}" -f $len)
    foreach ($r in @(0.0, 0.25, 0.5, 0.75, 1.0)) {
      $trials = 120; $top1 = 0; $top3 = 0
      for ($t = 0; $t -lt $trials; $t++) {
        $c = New-Case $len $r
        $set = Get-Charset $c.Soup
        $glyphLen = Get-HangulCount $c.Soup
        $pool = New-Object System.Collections.Generic.List[string]
        $pool.Add($c.Answer)
        foreach ($n in $c.Noise) { $pool.Add($n) }
        $ranked = Get-Ranked $pool $c.Soup $set $glyphLen
        if ($ranked[0].Text -eq $c.Answer) { $top1++ }
        $first3 = @($ranked | Select-Object -First 3 | ForEach-Object { $_.Text })
        if ($first3 -contains $c.Answer) { $top3++ }
      }
      $lines += ("r={0:N2}  top1={1,5}%  top3={2,5}%" -f $r,
        [Math]::Round(100.0 * $top1 / $trials, 1), [Math]::Round(100.0 * $top3 / $trials, 1))
    }
  }

  $lines += ''
  $lines += 'BENCH 2: low-confidence path. two scans, keep only strings seen twice.'
  $lines += 'noise survives to scan 2 with p=0.40; the answer always survives.'
  foreach ($r in @(0.0, 0.25, 0.5, 0.75)) {
    $trials = 120; $top1 = 0; $top3 = 0; $kept = 0
    for ($t = 0; $t -lt $trials; $t++) {
      $c = New-Case 4 $r
      $set = Get-Charset $c.Soup
      $glyphLen = Get-HangulCount $c.Soup
      $persist = New-Object System.Collections.Generic.List[string]
      $persist.Add($c.Answer)
      foreach ($n in $c.Noise) { if ($rng.NextDouble() -lt 0.40) { $persist.Add($n) } }
      $kept += $persist.Count
      $ranked = Get-Ranked $persist $c.Soup $set $glyphLen
      if ($ranked.Count -gt 0 -and $ranked[0].Text -eq $c.Answer) { $top1++ }
      $first3 = @($ranked | Select-Object -First 3 | ForEach-Object { $_.Text })
      if ($first3 -contains $c.Answer) { $top3++ }
    }
    $lines += ("r={0:N2}  top1={1,5}%  top3={2,5}%  avg_kept={3:N1}" -f $r,
      [Math]::Round(100.0 * $top1 / $trials, 1),
      [Math]::Round(100.0 * $top3 / $trials, 1), ($kept / $trials))
  }

  $report = Join-Path $Root 'captcha_bench.txt'
  [IO.File]::WriteAllLines($report, $lines, (New-Object Text.UTF8Encoding($false)))
  $lines | ForEach-Object { Write-Host $_ }
  Write-Host ("bench -> {0}" -f $report)
}

# ---------------------------------------------------------------- doctor ----
# Everything a fresh customer machine can break. Read-only: it never types,
# never rewrites the baseline.
function Invoke-Doctor {
  $lines = New-Object System.Collections.Generic.List[string]
  $fail = 0
  $warn = 0

  $p = $null
  if ($TargetPid -ne 0) { $p = Get-Process -Id $TargetPid -ErrorAction SilentlyContinue }
  if ($null -eq $p) { $p = Get-Process -Name msw -ErrorAction SilentlyContinue | Select-Object -First 1 }
  if ($null -eq $p) {
    $lines.Add('FAIL  target process msw.exe not found - start the client first')
    [IO.File]::WriteAllLines((Join-Path $Root 'captcha_doctor.txt'), $lines, (New-Object Text.UTF8Encoding($false)))
    Write-Host 'doctor: FAIL (no process)'
    return 1
  }
  $script:SolverPid = $p.Id
  $lines.Add(("PASS  target {0} pid={1} hwnd=0x{2:X}" -f $p.ProcessName, $p.Id, $p.MainWindowHandle))

  # DPI: a scaled display breaks click coordinates unless the process is aware.
  $dpi = 0
  try { $dpi = [CapW]::GetDpiForSystem() } catch { }
  if ($dpi -eq 0 -or $dpi -eq 96) {
    $lines.Add(("PASS  DPI awareness active (system dpi={0})" -f $dpi))
  } else {
    $lines.Add(("WARN  system dpi={0} ({1:N0}%) - crop is fine, clicks may drift; verify with -Dry" -f $dpi, (100.0 * $dpi / 96.0)))
    $warn++
  }

  $admin = $false
  try {
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
      [Security.Principal.WindowsBuiltInRole]::Administrator)
  } catch { }
  $lines.Add(("INFO  running as administrator: {0}" -f $admin))

  # Capture.
  $frame = Join-Path $Tmp 'doctor.bmp'
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $got = Get-Frame $frame
  $sw.Stop()
  if (-not $got) {
    $lines.Add('FAIL  window capture failed (fullscreen exclusive or protected window?) - run windowed')
    $fail++
  } else {
    $img = $null
    try {
      $img = [System.Drawing.Bitmap]::FromFile($frame)
      $cw = $img.Width; $ch = $img.Height
      $lines.Add(("PASS  capture {0}x{1} in {2} ms" -f $cw, $ch, $sw.ElapsedMilliseconds))
      $cropW = [int]($cw * $CropW); $cropH = [int]($ch * $CropH)
      if ($cropW -lt 400) {
        $lines.Add(("WARN  crop only {0}x{1} - small client; captcha glyphs may be too small for OCR" -f $cropW, $cropH))
        $warn++
      } else {
        $lines.Add(("PASS  crop geometry {0}x{1} at client {2}x{3}" -f $cropW, $cropH, $cw, $ch))
      }
    } catch {
      $lines.Add('FAIL  captured file unreadable')
      $fail++
    } finally {
      if ($img) { $img.Dispose() }
    }
  }

  # Korean OCR pack: without it the OCR returns nothing and r collapses to 0.
  $pngKr = Join-Path $Tmp 'doctor_kr.png'
  try {
    $bmp = New-Object System.Drawing.Bitmap 360, 140
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.Clear([System.Drawing.Color]::White)
    $font = $null
    try { $font = New-Object System.Drawing.Font('Malgun Gothic', 52) } catch { }
    if ($null -eq $font) { $font = New-Object System.Drawing.Font('Arial', 52) }
    $g.DrawString('가나다라', $font, [System.Drawing.Brushes]::Black, 12, 24)
    $g.Dispose()
    $bmp.Save($pngKr, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    $font.Dispose()
    $krText = (Get-OcrText $pngKr) -replace '\s', ''
    if ($krText -match '가나다라') {
      $lines.Add('PASS  Korean OCR pack present (rendered 가나다라 read back)')
    } else {
      $lines.Add(("FAIL  Korean OCR pack missing - got '{0}'. Windows Settings > Time & Language > Language > 한국어 추가" -f $krText))
      $fail++
    }
  } catch {
    $lines.Add('WARN  Korean OCR probe could not run')
    $warn++
  }

  # Heap read access: without PROCESS_VM_READ there are no candidates at all.
  $dump = Join-Path $Tmp 'doctor_dump.txt'
  $sw2 = [Diagnostics.Stopwatch]::StartNew()
  Remove-Item $dump -Force -ErrorAction SilentlyContinue
  & $Kstr $p.Id $dump 2>$null | Out-Null
  $sw2.Stop()
  if (Test-Path $dump) {
    $count = 0
    $reader = [IO.File]::OpenText($dump)
    try { while ($null -ne $reader.ReadLine()) { $count++ } } finally { $reader.Close() }
    $lines.Add(("PASS  heap scan {0} strings in {1} ms" -f $count, $sw2.ElapsedMilliseconds))
    if ($count -lt 1000) {
      $lines.Add('WARN  suspiciously few strings - the client may be packed or protected')
      $warn++
    }
  } else {
    $lines.Add('FAIL  heap read denied - the client runs at higher integrity or blocks PROCESS_VM_READ')
    $fail++
  }

  # Baseline: a stale or foreign baseline turns every string into a candidate.
  $base = Join-Path $Root 'kstr_base.txt'
  if (Test-Path $base) {
    $n = 0
    $reader = [IO.File]::OpenText($base)
    try { while ($null -ne $reader.ReadLine()) { $n++ } } finally { $reader.Close() }
    $age = ((Get-Date) - (Get-Item $base).LastWriteTime)
    $lines.Add(("PASS  baseline {0} strings, age {1:N1} h" -f $n, $age.TotalHours))
    if ($age.TotalHours -gt 24) {
      $lines.Add('WARN  baseline older than 24 h - rebuild with -Rebaseline after a client patch')
      $warn++
    }
  } else {
    $lines.Add('WARN  no baseline file - run -Rebaseline once on this machine')
    $warn++
  }

  # Timing budget: the customer's captcha timer must outlast this.
  $budget = $sw2.ElapsedMilliseconds + 3 * 400
  $lines.Add(("INFO  per-event budget ~{0} ms (heap {1} ms + 3 OCR passes)" -f $budget, $sw2.ElapsedMilliseconds))
  if ($budget -gt 15000) {
    $lines.Add('WARN  slow machine - if the popup timer is under 15 s this will miss')
    $warn++
  }

  $lines.Add(("RESULT fail={0} warn={1}" -f $fail, $warn))
  $report = Join-Path $Root 'captcha_doctor.txt'
  [IO.File]::WriteAllLines($report, $lines, (New-Object Text.UTF8Encoding($false)))
  $lines | ForEach-Object { Write-Host $_ }
  Write-Host ("doctor -> {0}" -f $report)
  return $(if ($fail -eq 0) { 0 } else { 1 })
}

# ---------------------------------------------------------------- selftest --
if ($SelfTest) {
  $cases = @(
    @{ T = '아래 이미지 안의 한글을 차례대로 모두 입력해주세요'; E = $true },
    @{ T = '아래 이미지 안의 한글을 차례대로 입력할 수 있습니까?'; E = $true },
    @{ T = '아래이미지안의한글을차례대로모두입력해주세요'; E = $true },
    @{ T = '안녕하세요 모험가님 오늘도 좋은 하루 되세요'; E = $false },
    @{ T = '이미지'; E = $false },
    @{ T = ''; E = $false }
  )
  $lines = @()
  $fail = 0
  foreach ($c in $cases) {
    $got = Test-CaptchaPrompt $c.T
    $ok = ($got -eq $c.E)
    if (-not $ok) { $fail++ }
    $lines += ("{0} expected={1} got={2} text='{3}'" -f ($(if ($ok) { 'PASS' } else { 'FAIL' })), $c.E, $got, $c.T)
  }
  $lines += ("SOUP '{0}'" -f (Get-GlyphSoup '아래 이미지 안의 한글을 차례대로 모두 입력해주세요 가나다라'))
  $lines += ("RESULT fail={0}" -f $fail)
  $report = Join-Path $Root 'captcha_selftest.txt'
  [IO.File]::WriteAllLines($report, $lines, (New-Object Text.UTF8Encoding($false)))
  Write-Host ("selftest: {0} cases, {1} failed -> {2}" -f $cases.Count, $fail, $report)
  exit $(if ($fail -eq 0) { 0 } else { 1 })
}

if ($Bench) { Invoke-Bench; exit 0 }
if ($Doctor) { exit (Invoke-Doctor) }

# ---------------------------------------------------------------- main ------
$script:SolverPid = $TargetPid
$script:PrefPath = $null
$script:PrefStart = [datetime]::MinValue
$script:PrefRunning = $false
$script:IdleHash = $null

$proc = Get-GameProcess
if ($proc -eq $null) { Write-Host "msw not running and no -TargetPid"; exit 3 }
$script:SolverPid = $proc.Id
Write-Host ("target pid={0} window=0x{1:X}" -f $proc.Id, $proc.MainWindowHandle)

$basePath = Join-Path $Root 'kstr_base.txt'
if (Test-Path $basePath) {
  $script:BaseSet = Get-HeapSet $basePath
  Write-Host ("baseline: {0} strings (cached file)" -f $script:BaseSet.Count)
} else {
  $script:BaseSet = New-Object 'System.Collections.Generic.HashSet[string]'
  Write-Host "baseline missing; run: .\captcha_solver.ps1 -Rebaseline"
}

if ($Rebaseline) {
  $frame = Join-Path $Tmp 'rebase.bmp'
  if (-not (Get-Frame $frame)) { Write-Host 'grab failed'; exit 4 }
  $png = Save-CropVariant $frame 'rebase' 1
  if (Test-CaptchaPrompt (Get-OcrText $png)) {
    Write-Host 'refusing: a captcha is on screen - solving it would poison the baseline'
    exit 5
  }
  $dump = Join-Path $Tmp 'rebase_dump.txt'
  Remove-Item $dump -Force -ErrorAction SilentlyContinue
  & $Kstr $script:SolverPid $dump 2>$null | Out-Null
  if (Test-Path $dump) {
    Copy-Item $dump $basePath -Force
    Write-Host ("baseline rebuilt -> {0}" -f $basePath)
    exit 0
  }
  Write-Host 'kstr produced nothing'
  exit 6
}

if ($Once) {
  $frame = Join-Path $Tmp 'once.bmp'
  $t0 = [Diagnostics.Stopwatch]::StartNew()
  if (-not (Get-Frame $frame)) { Write-Host 'grab failed'; exit 4 }
  $png = Save-CropVariant $frame 'once' 1
  $text = Get-OcrText $png
  $prompt = Test-CaptchaFast $text
  $t0.Stop()
  $soup = Get-GlyphSoup $text
  $lines = @(
    ("crop={0}" -f $png),
    ("ms={0}" -f $t0.ElapsedMilliseconds),
    ("prompt={0}" -f $prompt),
    ("glyph_len={0}" -f (Get-HangulCount $soup)),
    ("text={0}" -f ($text -replace '\r?\n', ' ')),
    ("soup={0}" -f $soup)
  )
  $report = Join-Path $Root 'captcha_once.txt'
  [IO.File]::WriteAllLines($report, $lines, (New-Object Text.UTF8Encoding($false)))
  Write-Host ("once: prompt={0} ms={1} -> {2}" -f $prompt, $t0.ElapsedMilliseconds, $report)
  exit 0
}

Write-Host ("watching, sweep={0}ms dry={1} attempts={2} metrics={3}" -f $SweepMs, [bool]$Dry, $MaxAttempts, $MetricsPath)
$lastEvent = [datetime]::MinValue
$sweepCount = 0

while ($true) {
  try {
    $frame = Join-Path $Tmp 'sweep.bmp'
    if (-not (Get-Frame $frame)) { Start-Sleep -Milliseconds 500; continue }

    $hash = Get-CenterHash $frame
    if ($null -ne $script:IdleHash) {
      if ((Get-HashDiff $script:IdleHash $hash) -gt 8.0) { Start-Prefetch }
    }

    $png = Save-CropVariant $frame 'sweep' 1
    $text = Get-OcrText $png
    $prompt = Test-CaptchaFast $text

    if (-not $prompt) {
      $script:IdleHash = $hash
      $sweepCount++
      if (($sweepCount % 30) -eq 0) { Write-Metric 'heartbeat' 0 0 0 '' 'no_prompt' 0 }
      Start-Sleep -Milliseconds $SweepMs
      continue
    }

    if (((Get-Date) - $lastEvent).TotalSeconds -lt 4) {
      Start-Sleep -Milliseconds $SweepMs
      continue
    }
    $lastEvent = Get-Date
    $t0 = [Diagnostics.Stopwatch]::StartNew()

    $png2 = Save-CropVariant $frame 'sweep_g' 2
    $png3 = Save-CropVariant $frame 'sweep_c' 3
    $t2 = Get-OcrText $png2
    $t3 = Get-OcrText $png3
    $union = $text + ' ' + $t2 + ' ' + $t3

    $soupA = Get-GlyphSoup $text
    $soupB = Get-GlyphSoup $t2
    $soupC = Get-GlyphSoup $t3
    $soup = Get-GlyphSoup $union
    $chars = Get-Charset $soup
    $glyphLen = [Math]::Max((Get-HangulCount $soupA),
                 [Math]::Max((Get-HangulCount $soupB), (Get-HangulCount $soupC)))

    $new = $null
    if ((Wait-Prefetch 9000)) {
      $new = Get-NewFromFile $script:PrefPath
      $script:PrefRunning = $false
      Remove-Item $script:PrefPath -Force -ErrorAction SilentlyContinue
    } else {
      $script:PrefRunning = $false
      $new = Get-NewStrings (Join-Path $Root 'kstr_now.txt')
    }

    # OCR read fewer than three glyphs: the scan was weak, so confirm the
    # candidates with a second scan. Transient binary junk does not repeat;
    # the popup's own string does.
    if ($glyphLen -lt 3) {
      $second = Get-NewStrings (Join-Path $Root 'kstr_now2.txt')
      if ($second.Count -gt 0) {
        $secondSet = New-Object 'System.Collections.Generic.HashSet[string]'
        foreach ($s in $second) { [void]$secondSet.Add($s) }
        $persisted = @($new | Where-Object { $secondSet.Contains($_) })
        if ($persisted.Count -gt 0) { $new = $persisted }
        Write-Host ("persistence filter: {0} -> {1}" -f $new.Count, $persisted.Count)
      }
    }

    $ranked = Get-Ranked $new $soup $chars $glyphLen
    Write-Host ("PROMPT glyphLen={0} new={1} cand={2} soup='{3}'" -f $glyphLen, $new.Count, $ranked.Count, $soup)

    if ($ranked.Count -gt 0) {
      $dir = Save-Sample $frame 'event' @($png, $png2, $png3) @($text, $t2, $t3) $ranked
      if ($dir) { Write-Host ("sample -> {0}" -f $dir) }
    }

    if ($ranked.Count -eq 0) {
      Write-Metric 'event' 1 $glyphLen 0 '' 'no_candidates' $t0.ElapsedMilliseconds
      Start-Sleep -Milliseconds $SweepMs
      continue
    }

    if ($Dry) {
      $top = @($ranked | Select-Object -First 5)
      foreach ($c in $top) { Write-Host ("  cand {0:N3} {1}" -f $c.Score, $c.Text) }
      $joined = (($top | ForEach-Object { $_.Text }) -join '|')
      Write-Metric 'event' 1 $glyphLen $ranked.Count $joined 'dry_run' $t0.ElapsedMilliseconds
      Start-Sleep -Milliseconds $SweepMs
      continue
    }

    $cleared = $false
    $tries = 0
    $idleRef = $script:IdleHash
    foreach ($cand in ($ranked | Select-Object -First $MaxAttempts)) {
      $tries++
      Write-Host ("type[{0}] {1:N3}: {2}" -f $tries, $cand.Score, $cand.Text)
      if (-not (Send-Answer $cand.Text)) { Write-Host 'focus failed'; continue }
      Start-Sleep -Milliseconds 1300
      $chk = Join-Path $Tmp 'check.bmp'
      if (-not (Get-Frame $chk)) { continue }
      $chkPng = Save-CropVariant $chk 'check' 1
      $chkText = Get-OcrText $chkPng
      if (-not (Test-CaptchaFast $chkText)) {
        $chkHash = Get-CenterHash $chk
        $back = Get-HashDiff $idleRef $chkHash
        if ($back -lt 8.0) {
          $cleared = $true
          Write-Host ("cleared with '{0}' (idle diff {1:N1})" -f $cand.Text, $back)
          # 같은 패널을 다시 만나면 OCR 없이 알아보도록 표본을 저장한다.
          $rt = Join-Path $Root 'build\rune_tool.exe'
          if (Test-Path $rt -and (Test-Path $frame)) {
            try {
              $im = [System.Drawing.Bitmap]::FromFile($frame)
              $bx = [int]($im.Width * 0.30); $by = [int]($im.Height * 0.08)
              $bw = [int]($im.Width * 0.45); $bh = [int]($im.Height * 0.42)
              $im.Dispose()
              $nm = 'auto_' + (Get-Date -Format 'yyyyMMdd_HHmmss')
              & $rt --save-patch $frame $bx $by $bw $bh $nm 2>$null | Out-Null
            } catch { }
          }
          Write-Metric 'event' 1 $glyphLen $ranked.Count $cand.Text 'cleared' $t0.ElapsedMilliseconds
          foreach ($s in $new) { [void]$script:BaseSet.Add($s) }
        } else {
          Write-Host ("popup gone but screen changed (idle diff {0:N1}) - not counted" -f $back)
          Write-Metric 'event' 1 $glyphLen $ranked.Count $cand.Text 'closed_unknown' $t0.ElapsedMilliseconds
        }
        break
      }
      Write-Host ("still up after '{0}'" -f $cand.Text)
      Write-Metric 'event' 1 $glyphLen $ranked.Count $cand.Text 'wrong' $t0.ElapsedMilliseconds
    }

    if (-not $cleared) {
      Write-Metric 'event' 1 $glyphLen $ranked.Count '' 'failed' $t0.ElapsedMilliseconds
    }
  } catch {
    Write-Host ("error: {0}" -f $_.Exception.Message)
    Start-Sleep -Milliseconds 500
  }
  Start-Sleep -Milliseconds $SweepMs
}
