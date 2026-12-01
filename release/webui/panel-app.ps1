# panel-app.ps1 - the panel as a desktop window (WebView2 host).
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File panel-app.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File panel-app.ps1 -SelfTest
#
# Starts the local backend if it is not already listening, then opens a normal
# Windows window (no browser chrome, own taskbar entry) that hosts the panel.
# Falls back to an Edge app window if the WebView2 assemblies cannot load.

param(
  [int]$Port = 8791,
  [switch]$SelfTest,
  [switch]$NoServer
)

$ErrorActionPreference = 'Continue'
$webui = $PSScriptRoot
$lib = Join-Path $webui 'lib'
$rel = Split-Path $webui -Parent
$url = 'http://127.0.0.1:' + $Port + '/panel.html'

function Test-Port([int]$p) {
  try {
    $c = New-Object Net.Sockets.TcpClient
    $c.Connect('127.0.0.1', $p)
    $c.Close()
    return $true
  } catch { return $false }
}

function Start-Server {
  $srv = Join-Path $webui 'server.ps1'
  if (-not (Test-Path $srv)) { return $false }
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = 'powershell'
  $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $srv + '" -Port ' + $Port + ' -NoBrowser -Quiet'
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.WorkingDirectory = $webui
  [void][System.Diagnostics.Process]::Start($psi)
  for ($i = 0; $i -lt 30; $i++) {
    Start-Sleep -Milliseconds 250
    if (Test-Port $Port) { return $true }
  }
  return $false
}

if (-not $NoServer -and -not (Test-Port $Port)) {
  if (-not (Start-Server)) {
    [System.Windows.Forms.MessageBox]::Show('backend did not start (port ' + $Port + ')') | Out-Null
    exit 1
  }
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$ok = $true
try {
  Add-Type -Path (Join-Path $lib 'Microsoft.Web.WebView2.Core.dll') -ErrorAction Stop
  Add-Type -Path (Join-Path $lib 'Microsoft.Web.WebView2.WinForms.dll') -ErrorAction Stop
} catch {
  $ok = $false
  Write-Host ('webview2 load failed: ' + $_.Exception.Message)
}

if (-not $ok) {
  # fallback: Edge/Chrome app window (no tabs, no address bar)
  foreach ($exe in @(
      "$env:ProgramFiles(x86)\Microsoft\Edge\Application\msedge.exe",
      "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
      "$env:ProgramFiles\Google\Chrome\Application\chrome.exe")) {
    if (Test-Path $exe) {
      Start-Process -FilePath $exe -ArgumentList @('--app=' + $url, '--window-size=1100,820', '--no-first-run') | Out-Null
      exit 0
    }
  }
  exit 2
}

$form = New-Object System.Windows.Forms.Form
$form.Text = '메이플매크로 패널'
$form.Size = New-Object System.Drawing.Size(1280, 900)
$form.MinimumSize = New-Object System.Drawing.Size(880, 620)
$form.StartPosition = 'CenterScreen'
$form.BackColor = [System.Drawing.Color]::FromArgb(13, 11, 22)

$wv = New-Object Microsoft.Web.WebView2.WinForms.WebView2
$wv.Dock = 'Fill'
$udf = Join-Path $env:LOCALAPPDATA 'MapleBot\webview2'
New-Item -ItemType Directory -Force $udf | Out-Null
try { $wv.CreationProperties.UserDataFolder = $udf } catch { }

$form.Controls.Add($wv)

if ($SelfTest) {
  Write-Host ('selftest ok: webview2 type=' + $wv.GetType().FullName + ' url=' + $url)
  $form.Dispose()
  exit 0
}

$wv.add_CoreWebView2InitializationCompleted({
  param($s, $e)
  if ($e.IsSuccess) {
    try {
      $wv.CoreWebView2.Settings.AreDefaultContextMenusEnabled = $false
      $wv.CoreWebView2.Settings.IsStatusBarEnabled = $false
      $wv.CoreWebView2.Settings.IsZoomControlEnabled = $false
    } catch { }
    $wv.CoreWebView2.Navigate($url)
  } else {
    Write-Host ('webview2 init failed: ' + $e.InitializationException)
  }
})

[void]$wv.EnsureCoreWebView2Async($null)

[void]$form.ShowDialog()
