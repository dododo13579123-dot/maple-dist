param(
    [string]$Target = "$env:USERPROFILE\Desktop\maple-dist",
    [switch]$NoInstall
)

# Rebuilds the Mapleus developer folder from the GitHub repository.
# Works on a fresh PC (no git, no Visual Studio required).
#
#   powershell -ExecutionPolicy Bypass -File setup-dev.ps1
#   powershell -ExecutionPolicy Bypass -File setup-dev.ps1 -Target D:\work\maple -NoInstall

$ErrorActionPreference = 'Stop'
$raw = 'https://raw.githubusercontent.com/dododo13579123-dot/maple-dist/main/dev/'
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'

if (-not (Test-Path $csc)) { throw "csc not found: $csc" }

$release = Join-Path $Target 'release'
$native = Join-Path $release 'native'
New-Item -ItemType Directory -Force $native | Out-Null

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# remote name -> local name (Korean names are URL-encoded on purpose)
$map = [ordered]@{
    'MapleusTool.cs'   = 'native\MapleusTool.cs'
    'make-patch.ps1'   = 'make-patch.ps1'
    'ocr.ps1'          = 'ocr.ps1'
    'supabase.txt'     = 'supabase.txt'
    'supabase_setup.txt' = 'supabase_setup.txt'
    '%EC%82%AC%EC%9A%A9%EB%B2%95.txt' = 'native\manual_ko.txt'
    'AGENT.md'         = 'native\AGENT.md'
    'setup-dev.ps1'    = 'native\setup-dev.ps1'
}

$wc = New-Object System.Net.WebClient
$wc.Headers.Add('User-Agent', 'MapleusSetup')
foreach ($k in $map.Keys) {
    $dest = Join-Path $release $map[$k]
    New-Item -ItemType Directory -Force (Split-Path -Parent $dest) | Out-Null
    Write-Host ('download ' + $k)
    $wc.DownloadFile($raw + $k + '?t=' + [DateTime]::Now.Ticks, $dest)
}

# Korean manual should keep its real name
$manual = Join-Path $native 'manual_ko.txt'
$manualKo = Join-Path $native ([string]([char]0xC0AC) + [char]0xC6A9 + [char]0xBC95 + '.txt')
if (Test-Path $manual) { Move-Item $manual $manualKo -Force }

Write-Host 'building...'
$out = Join-Path $release 'MapleusTool.exe'
& $csc /nologo /target:winexe /codepage:65001 /optimize+ /unsafe "/out:$out" /reference:System.dll /reference:System.Drawing.dll /reference:System.Windows.Forms.dll /reference:System.IO.Compression.dll /reference:System.IO.Compression.FileSystem.dll (Join-Path $native 'MapleusTool.cs') 2>&1 |
    Where-Object { $_ -notmatch 'warning CS0219|warning CS0649' } | ForEach-Object { Write-Host $_ }
if ($LASTEXITCODE -ne 0) { throw 'build failed' }
Write-Host ('built ' + (Get-Item $out).Length + ' bytes')

if (-not $NoInstall) {
    $install = Join-Path $env:LOCALAPPDATA 'MapleusMacro'
    New-Item -ItemType Directory -Force $install | Out-Null
    New-Item -ItemType Directory -Force (Join-Path $install 'templates') | Out-Null
    New-Item -ItemType Directory -Force (Join-Path $install 'macros') | Out-Null

    Get-Process -Name MapleusTool -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 800

    Copy-Item $out (Join-Path $install 'MapleusTool.exe') -Force
    Copy-Item (Join-Path $release 'ocr.ps1') (Join-Path $install 'ocr.ps1') -Force
    Copy-Item (Join-Path $release 'supabase.txt') (Join-Path $install 'supabase.txt') -Force
    Copy-Item (Join-Path $release 'supabase_setup.txt') (Join-Path $install 'supabase_setup.txt') -Force
    if (Test-Path $manualKo) { Copy-Item $manualKo (Join-Path $install 'manual.txt') -Force }

    Write-Host 'installed to: ' + $install
    Start-Process (Join-Path $install 'MapleusTool.exe') | Out-Null
    Write-Host 'launched.'
}

Write-Host ''
Write-Host 'done. next:'
Write-Host ('  cd ' + $release)
Write-Host '  powershell -ExecutionPolicy Bypass -File .\make-patch.ps1'
