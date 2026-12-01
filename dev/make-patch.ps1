param(
    [string]$Version = "",
    [switch]$NoOpen
)

# Builds MapleusTool.exe, bumps the version, and stages the two files that must be
# uploaded to GitHub (release/MapleusTool.exe + release/MapleusTool.json).
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File make-patch.ps1
#   powershell -ExecutionPolicy Bypass -File make-patch.ps1 -Version 1.3.0
#   powershell -ExecutionPolicy Bypass -File make-patch.ps1 -Version 1.3.0 -NoOpen

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path          # ...\release
$src = Join-Path $root 'native\MapleusTool.cs'
$exe = Join-Path $root 'MapleusTool.exe'
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'

if (-not (Test-Path $src)) { throw "source not found: $src" }
if (-not (Test-Path $csc)) { throw "csc not found: $csc" }

$text = [IO.File]::ReadAllText($src, [Text.Encoding]::UTF8)
$m = [regex]::Match($text, 'const string AppVersion = "(\d+)\.(\d+)\.(\d+)";')
if (-not $m.Success) { throw 'AppVersion not found in source' }
$cur = $m.Groups[1].Value + '.' + $m.Groups[2].Value + '.' + $m.Groups[3].Value

if ([string]::IsNullOrWhiteSpace($Version)) {
    $Version = $m.Groups[1].Value + '.' + $m.Groups[2].Value + '.' + ([int]$m.Groups[3].Value + 1)
}
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "bad version: $Version" }

Write-Host "current: $cur  ->  new: $Version"
$text = $text.Replace('const string AppVersion = "' + $cur + '";', 'const string AppVersion = "' + $Version + '";')
[IO.File]::WriteAllText($src, $text, (New-Object Text.UTF8Encoding($true)))

Write-Host 'building...'
& $csc /nologo /target:winexe /codepage:65001 /optimize+ /unsafe "/out:$exe" /reference:System.dll /reference:System.Drawing.dll /reference:System.Windows.Forms.dll /reference:System.IO.Compression.dll /reference:System.IO.Compression.FileSystem.dll $src 2>&1 |
    Where-Object { $_ -notmatch 'warning CS0219|warning CS0649' } | ForEach-Object { Write-Host $_ }
if ($LASTEXITCODE -ne 0) { throw 'build failed' }

$stage = Join-Path ([Environment]::GetFolderPath('Desktop')) ("maple-patch-" + $Version)
Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $stage | Out-Null
Copy-Item $exe (Join-Path $stage 'MapleusTool.exe')

$files = @((Get-Item (Join-Path $stage 'MapleusTool.exe')))
$ocr = Join-Path $root 'ocr.ps1'
if (Test-Path $ocr) {
    Copy-Item $ocr (Join-Path $stage 'ocr.ps1') -Force
    $files += (Get-Item (Join-Path $stage 'ocr.ps1'))
}

$list = @()
foreach ($f in $files) {
    $list += [pscustomobject]@{
        path   = $f.Name
        sha256 = (Get-FileHash $f.FullName -Algorithm SHA256).Hash.ToLower()
        size   = [int]$f.Length
    }
}
$json = [ordered]@{ version = $Version; files = $list }
$jsonText = ($json | ConvertTo-Json -Depth 4)
[IO.File]::WriteAllText((Join-Path $stage 'MapleusTool.json'), $jsonText + "`n", (New-Object Text.UTF8Encoding($false)))

Write-Host ''
Write-Host 'staged:'
Write-Host ('  ' + $stage)
foreach ($l in $list) { Write-Host ('  ' + $l.path + '  ' + $l.size + ' bytes  ' + $l.sha256) }
Write-Host ''
Write-Host 'next steps (about 1 minute):'
Write-Host '  1) https://github.com/dododo13579123-dot/maple-dist/upload/main/release'
Write-Host '  2) drag ALL files from that folder into the page and commit'
Write-Host '  3) running apps update automatically on next check (startup / 3h)'
Write-Host ('  4) local copy: copy the exe to %LOCALAPPDATA%\MapleusMacro to update this PC now')

if (-not $NoOpen) {
    try { Start-Process explorer.exe $stage } catch { }
    try { Start-Process 'https://github.com/dododo13579123-dot/maple-dist/upload/main/release' } catch { }
}
