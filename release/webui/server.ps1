# server.ps1 - local backend for webui/panel.html
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 -Port 8791 -NoBrowser
#
# Serves webui/panel.html and the /api/* endpoints the page calls, backed by
# the real tools in the release folder (launch.cmd, macro.exe, rune_tool.exe,
# memfind.exe, grab.exe). No external dependencies, one process, loopback only.

param(
  [int]$Port = 8791,
  [switch]$NoBrowser,
  [switch]$Quiet
)

$ErrorActionPreference = 'Continue'
$webui = $PSScriptRoot
$rel = Split-Path $webui -Parent
$build = Join-Path $rel 'build'
$macroExe = Join-Path $rel 'macro.exe'
$runeExe = Join-Path $build 'rune_tool.exe'
$grabExe = Join-Path $build 'grab.exe'
$memExe = Join-Path $build 'memfind.exe'
$launchCmd = Join-Path $rel 'launch.cmd'
$macrosDir = Join-Path $rel 'macros'
if (-not (Test-Path $macrosDir)) { New-Item -ItemType Directory -Force $macrosDir | Out-Null }

$state = @{
  startedAt = $null
  playing = $null
  recording = $null
  playFile = ''
  state = 'idle'
  sched = $false
  schedMinutes = 60
  schedNext = $null
  logs = New-Object System.Collections.ArrayList
  seq = 0
  lastStatusSeq = 0
  loops = 0
}

function Add-Log([string]$text) {
  if ([string]::IsNullOrWhiteSpace($text)) { return }
  $script:state.seq++
  [void]$script:state.logs.Add([pscustomobject]@{ seq = $script:state.seq; text = $text; time = (Get-Date -Format 'HH:mm:ss') })
  if ($script:state.logs.Count -gt 300) { $script:state.logs.RemoveAt(0) }
}

function Get-ProcByName([string]$name) {
  return (Get-Process -Name $name -ErrorAction SilentlyContinue | Select-Object -First 1)
}

function Start-Hidden([string]$file, [string[]]$argv) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $file
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  if ($argv -and $argv.Count -gt 0) {
    $parts = @()
    foreach ($a in $argv) { if ($a -match '\s') { $parts += ('"' + $a + '"') } else { $parts += $a } }
    $psi.Arguments = ($parts -join ' ')
  }
  $psi.WorkingDirectory = $rel
  return [System.Diagnostics.Process]::Start($psi)
}

function Get-StackState {
  $mac = Get-ProcByName 'maplebot'
  $sup = $false
  $wd = $false
  foreach ($p in (Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue)) {
    if ($p.CommandLine -like '*supervisor.ps1*') { $sup = $true }
    elseif ($p.CommandLine -like '*watchdog.ps1*') { $wd = $true }
  }
  $coord = ''
  $ini = Join-Path $rel 'settings.ini'
  if (Test-Path $ini) {
    $hit = Select-String -LiteralPath $ini -Pattern '^coord_addr=' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($hit) { $coord = ($hit.Line -replace '^coord_addr=', '').Trim() }
  }
  $rvk = '-'
  if (Test-Path $ini) {
    $hit = Select-String -LiteralPath $ini -Pattern '^revive_vk=' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($hit) { $rvk = ($hit.Line -replace '^revive_vk=', '').Trim() }
  }
  $ver = ''
  $vt = Join-Path $rel 'version.txt'
  if (Test-Path $vt) { $ver = (Get-Content $vt -Raw).Trim() }
  else {
    $mf = Join-Path $rel 'manifest.json'
    if (Test-Path $mf) { try { $ver = [string](Get-Content $mf -Raw | ConvertFrom-Json).version } catch { } }
  }
  return [pscustomobject]@{
    supervisor = $sup
    macro      = [bool]$mac
    msw        = [bool](Get-ProcByName 'msw')
    wd         = $wd
    coord      = [bool]($coord -ne '')
    gp         = $false
    rvk        = $rvk
    web        = $false
    cap        = (Get-ChildItem (Join-Path $rel 'captcha_templates') -Filter 'auto_*.bin' -ErrorAction SilentlyContinue | Measure-Object).Count
    rune       = 0
    gather     = (Get-ChildItem (Join-Path $rel 'gather_templates') -Filter 'auto_*.bin' -ErrorAction SilentlyContinue | Measure-Object).Count
    learnC     = (Get-ChildItem (Join-Path $rel 'captcha_templates') -Filter 'auto_*.bin' -ErrorAction SilentlyContinue | Measure-Object).Count
    learnG     = (Get-ChildItem (Join-Path $rel 'gather_templates') -Filter 'auto_*.bin' -ErrorAction SilentlyContinue | Measure-Object).Count
    learn      = 0
    version    = $ver
    state      = $script:state.state
    sched      = $script:state.sched
    schedMinutes = $script:state.schedMinutes
    loops      = $script:state.loops
  }
}

function Get-MacroFiles {
  $list = @()
  $list += @(Get-ChildItem $rel -Filter '*.macro' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
  $list += @(Get-ChildItem $macrosDir -Filter '*.macro' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
  return @($list | Sort-Object -Unique)
}

function Get-PreviewBytes {
  if ((Get-ProcByName 'msw') -and (Test-Path $grabExe)) {
    $tmp = Join-Path $env:TEMP ('mb_prev_' + [guid]::NewGuid().ToString('N') + '.bmp')
    try {
      $game = Get-ProcByName 'msw'
      & $grabExe $game.Id $tmp 2>$null | Out-Null
      if (Test-Path $tmp) {
        $bytes = [IO.File]::ReadAllBytes($tmp)
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
        if ($bytes.Length -gt 0) { return $bytes }
      }
    } catch { }
  }
  Add-Type -AssemblyName System.Drawing
  $bmp = New-Object System.Drawing.Bitmap 480, 270
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.Clear([System.Drawing.Color]::FromArgb(20, 18, 32))
  $font = New-Object System.Drawing.Font('Malgun Gothic', 12)
  $brush = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(120, 110, 160))
  $g.DrawString('game not running', $font, $brush, 150, 120)
  $g.Dispose()
  $ms = New-Object System.IO.MemoryStream
  $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Bmp)
  $bytes = $ms.ToArray()
  $ms.Dispose(); $bmp.Dispose()
  Add-Type -AssemblyName System.Drawing
  return $bytes
}

function Stop-MacroEngine {
  Get-Process -Name 'macro' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  $script:state.playing = $null
  $script:state.recording = $null
  $script:state.state = 'idle'
}

function Invoke-Api([string]$cmd, $body) {
  switch ($cmd) {
    'status' {
      $mac = Get-ProcByName 'maplebot'
      $runtime = 0
      if ($mac -and $mac.StartTime) { $runtime = [int]((Get-Date) - $mac.StartTime).TotalSeconds }
      $newLogs = @()
      foreach ($l in $script:state.logs) { if ($l.seq -gt $script:state.lastStatusSeq) { $newLogs += $l.text } }
      if ($script:state.logs.Count -gt 0) { $script:state.lastStatusSeq = $script:state.logs[$script:state.logs.Count - 1].seq }
      return [pscustomobject]@{
        running = [bool]$mac
        runtime = $runtime
        loops   = $script:state.loops
        newLogs = $newLogs
      }
    }
    'botstatus' { return Get-StackState }
    'botstart' {
      if (Get-ProcByName 'maplebot') { return @{ ok = $true; note = 'already running' } }
      if (-not (Test-Path $launchCmd)) { return @{ ok = $false; error = 'launch.cmd not found' } }
      Start-Process -FilePath $launchCmd -WorkingDirectory $rel -WindowStyle Minimized | Out-Null
      $script:state.startedAt = Get-Date
      Add-Log ('start requested' + $(if ($body -and $body.feat) { ' feat=' + $body.feat } else { '' }))
      return @{ ok = $true }
    }
    'botstop' {
      Get-Process -Name 'maplebot' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
      $me = $PID
      foreach ($p in (Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue)) {
        if ($p.ProcessId -ne $me -and ($p.CommandLine -like '*watchdog.ps1*' -or $p.CommandLine -like '*supervisor.ps1*')) {
          Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
        }
      }
      Add-Log 'stop requested'
      return @{ ok = $true }
    }
    'botcalib' {
      if (Test-Path $memExe) {
        Start-Hidden $memExe @('--pid', '0', '--type', 'float') | Out-Null
        Add-Log 'coordinate calibration started (memfind)'
        return @{ ok = $true }
      }
      return @{ ok = $false; error = 'memfind.exe not found' }
    }
    'botrollback' { return @{ ok = $true; note = 'no rollback target' } }

    'macro' {
      $map = ''
      if ($body -and $body.map) { $map = [string]$body.map }
      $script:state.playFile = ($map + '.macro')
      Add-Log ('macro target: ' + $script:state.playFile)
      return @{ ok = $true; file = $script:state.playFile }
    }
    'macroList' {
      $files = @(Get-MacroFiles)
      return [pscustomobject]@{
        files = [string[]]$files
        state = [string]$script:state.state
        sched = [bool]$script:state.sched
        schedMinutes = [int]$script:state.schedMinutes
      }
    }
    'macroRecord' {
      if (-not (Test-Path $macroExe)) { return @{ ok = $false; error = 'macro.exe not found' } }
      Stop-MacroEngine
      $map = 'rec'
      if ($body -and $body.map) { $map = [string]$body.map }
      $slot = '1'
      if ($body -and $body.slot) { $slot = [string]$body.slot }
      $safe = ($map + '_' + $slot) -replace '[\\/:*?"<>|]', '_'
      $file = Join-Path $macrosDir ($safe + '.macro')
      $p = Start-Hidden $macroExe @('record', $file)
      $script:state.recording = $p
      $script:state.state = 'record'
      Add-Log ('recording -> ' + (Split-Path $file -Leaf))
      return @{ ok = $true; file = (Split-Path $file -Leaf) }
    }
    'macroRecStop' {
      Stop-MacroEngine
      Add-Log 'recording stopped'
      return @{ ok = $true }
    }
    'macroStop' {
      Stop-MacroEngine
      Add-Log 'playback stopped'
      return @{ ok = $true }
    }
    'macroPlay' {
      if (-not (Test-Path $macroExe)) { return @{ ok = $false; error = 'macro.exe not found' } }
      Stop-MacroEngine
      $file = ''
      if ($body -and $body.file) { $file = [string]$body.file }
      if ($file -eq '' -and $body -and $body.map) { $file = ([string]$body.map) + '.macro' }
      $path = Join-Path $rel $file
      if (-not (Test-Path $path)) { $path = Join-Path $macrosDir $file }
      if (-not (Test-Path $path)) { return @{ ok = $false; error = ('not found: ' + $file) } }
      $loops = '0'; $speed = '1.0'; $jitter = '15'
      if ($body) {
        if ($body.loops) { $loops = [string]$body.loops }
        if ($body.speed) { $speed = [string]$body.speed }
        if ($body.jitter) { $jitter = [string]$body.jitter }
      }
      $p = Start-Hidden $macroExe @('play', $path, '--loops', $loops, '--speed', $speed, '--jitter', $jitter)
      $script:state.playing = $p
      $script:state.playFile = (Split-Path $path -Leaf)
      $script:state.state = 'play'
      $script:state.loops++
      Add-Log ('playing ' + $script:state.playFile + ' loops=' + $loops)
      return @{ ok = $true; file = $script:state.playFile }
    }
    'start' {
      if (Test-Path $launchCmd -and -not (Get-ProcByName 'maplebot')) {
        Start-Process -FilePath $launchCmd -WorkingDirectory $rel -WindowStyle Minimized | Out-Null
      }
      Add-Log 'macro start requested'
      return @{ ok = $true }
    }
    'stop' {
      Stop-MacroEngine
      Get-Process -Name 'maplebot' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
      Add-Log 'macro stop requested'
      return @{ ok = $true }
    }
    'schedStart' {
      $script:state.sched = $true
      if ($body -and $body.minutes) { $script:state.schedMinutes = [int]$body.minutes }
      $script:state.schedNext = (Get-Date).AddMinutes($script:state.schedMinutes)
      Add-Log ('rotation armed: ' + $script:state.schedMinutes + ' min')
      return @{ ok = $true }
    }
    'schedStop' {
      $script:state.sched = $false
      $script:state.schedNext = $null
      Add-Log 'rotation disarmed'
      return @{ ok = $true }
    }
    'lpdStart' {
      if (Test-Path $runeExe) {
        Start-Hidden $runeExe @('--pid', '0', '--auto') | Out-Null
        Add-Log 'rune tool started'
        return @{ ok = $true }
      }
      return @{ ok = $false; error = 'rune_tool.exe not found' }
    }
    'lpdStop' {
      Get-Process -Name 'rune_tool' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
      Add-Log 'rune tool stopped'
      return @{ ok = $true }
    }
    'hotkeys' {
      $target = Join-Path $rel 'hotkeys.json'
      try {
        ($body | ConvertTo-Json -Compress) | Set-Content -LiteralPath $target -Encoding UTF8
        Add-Log 'hotkeys saved'
        return @{ ok = $true }
      } catch { return @{ ok = $false; error = $_.Exception.Message } }
    }
    'keycapture' {
      $kc = Join-Path $build 'keycapture.exe'
      if (-not (Test-Path $kc)) { return @{ ok = $false; error = 'keycapture.exe not found' } }
      $out = Join-Path $env:TEMP ('kc_' + [guid]::NewGuid().ToString('N') + '.txt')
      try {
        $p = Start-Process -FilePath $kc -ArgumentList @('--timeout', '10') -PassThru -WindowStyle Hidden -RedirectStandardOutput $out
        if (-not $p.WaitForExit(12000)) { try { $p.Kill() } catch { } }
        $line = $null
        if (Test-Path $out) { $line = Get-Content $out -Encoding UTF8 | Where-Object { $_ -like 'VK=*' } | Select-Object -Last 1 }
        if ($line -match 'VK=(\d+)\s+NAME=(\S+)') {
          Add-Log ('key captured: ' + $Matches[2] + ' (VK ' + $Matches[1] + ')')
          return @{ ok = $true; vk = [int]$Matches[1]; name = [string]$Matches[2] }
        }
        return @{ ok = $false; error = 'no key pressed' }
      } catch {
        return @{ ok = $false; error = $_.Exception.Message }
      } finally {
        Remove-Item $out -Force -ErrorAction SilentlyContinue
      }
    }
    'setkeys' {
      $ini = Join-Path $rel 'settings.ini'
      $map = @{}
      if (Test-Path $ini) {
        foreach ($line in (Get-Content $ini -Encoding UTF8)) {
          $tt = $line.Trim()
          if ($tt -eq '' -or $tt.StartsWith('#')) { continue }
          $eq = $tt.IndexOf('=')
          if ($eq -lt 1) { continue }
          $map[$tt.Substring(0, $eq).Trim()] = $tt.Substring($eq + 1).Trim()
        }
      }
      if ($body) {
        foreach ($prop in $body.PSObject.Properties) { $map[$prop.Name] = [string]$prop.Value }
      }
      $lines = @('# maplebot settings - written by panel')
      foreach ($k in ($map.Keys | Sort-Object)) { $lines += ($k + '=' + $map[$k]) }
      [IO.File]::WriteAllLines($ini, $lines, (New-Object Text.UTF8Encoding($false)))
      Add-Log 'keys saved to settings.ini'
      return @{ ok = $true }
    }
    default { return @{ ok = $false; error = ('unknown command: ' + $cmd) } }
  }
}

# ---------------------------------------------------------------- listener --
$listener = New-Object System.Net.HttpListener
$prefix = 'http://127.0.0.1:' + $Port + '/'
$listener.Prefixes.Add($prefix)
try { $listener.Start() }
catch {
  Write-Host ("port {0} unavailable: {1}" -f $Port, $_.Exception.Message)
  exit 1
}

if (-not $Quiet) { Write-Host ("serving {0} at {1}" -f $webui, $prefix) }
try { [IO.File]::WriteAllText((Join-Path $webui 'server.pid'), "$PID") } catch { }

if (-not $NoBrowser) {
  Start-Process ($prefix + 'panel.html') | Out-Null
}

$ctHtml = 'text/html; charset=utf-8'
$ctJson = 'application/json; charset=utf-8'

while ($listener.IsListening) {
  $ctx = $null
  try {
    $ctx = $listener.GetContext()
    $req = $ctx.Request
    $res = $ctx.Response
    $path = $req.Url.AbsolutePath

    if ($path -like '/api/*') {
      $cmd = $path.Substring(5)
      $body = $null
      if ($req.HasEntityBody) {
        $reader = New-Object System.IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8)
        $raw = $reader.ReadToEnd()
        $reader.Close()
        if (-not [string]::IsNullOrWhiteSpace($raw)) {
          try { $body = $raw | ConvertFrom-Json } catch { $body = $null }
        }
      }
      try { $result = Invoke-Api $cmd $body }
      catch { $result = @{ ok = $false; error = $_.Exception.Message } }
      $json = $result | ConvertTo-Json -Depth 6 -Compress
      $bytes = [Text.Encoding]::UTF8.GetBytes($json)
      $res.ContentType = $ctJson
      $res.Headers.Add('Cache-Control', 'no-store')
      $res.OutputStream.Write($bytes, 0, $bytes.Length)
    }
    elseif ($path -eq '/preview.bmp') {
      $bytes = Get-PreviewBytes
      $res.ContentType = 'image/bmp'
      $res.Headers.Add('Cache-Control', 'no-store')
      $res.OutputStream.Write($bytes, 0, $bytes.Length)
    }
    else {
      $name = $path.TrimStart('/')
      if ([string]::IsNullOrWhiteSpace($name)) { $name = 'panel.html' }
      $file = Join-Path $webui $name
      if (Test-Path -LiteralPath $file -PathType Leaf) {
        $bytes = [IO.File]::ReadAllBytes($file)
        if ($file -like '*.html') { $res.ContentType = $ctHtml }
        elseif ($file -like '*.js') { $res.ContentType = 'application/javascript; charset=utf-8' }
        elseif ($file -like '*.css') { $res.ContentType = 'text/css; charset=utf-8' }
        else { $res.ContentType = 'application/octet-stream' }
        $res.Headers.Add('Cache-Control', 'no-store, no-cache, must-revalidate')
        $res.OutputStream.Write($bytes, 0, $bytes.Length)
      } else {
        $res.StatusCode = 404
      }
    }
    $res.Close()
  } catch {
    if ($ctx) { try { $ctx.Response.StatusCode = 500; $ctx.Response.Close() } catch { } }
  }
}
