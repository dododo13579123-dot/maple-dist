# make-dist.ps1 - regenerate manifest.json for this folder.
#
#   .\make-dist.ps1 -Version 1.8.2
#   .\make-dist.ps1 -Version 1.8.2 -Feed https://host/release/
#
# Lists every file under this folder except manifest.json and version.txt,
# with its sha256 and size, so autopatch can verify what it downloads.
# Version comes from -Version, then version.txt, then the existing manifest.

param(
  [string]$Version = "",
  [string]$Feed = "",
  [string]$Path = ""
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($Path)) { $Path = $PSScriptRoot }
$root = (Resolve-Path $Path).Path
$mfPath = Join-Path $root 'manifest.json'

if ([string]::IsNullOrWhiteSpace($Version)) {
  $vt = Join-Path $root 'version.txt'
  if (Test-Path $vt) { $Version = (Get-Content $vt -Raw).Trim() }
}
if ([string]::IsNullOrWhiteSpace($Version) -and (Test-Path $mfPath)) {
  try { $Version = [string](Get-Content $mfPath -Raw | ConvertFrom-Json).version } catch { }
}
if ([string]::IsNullOrWhiteSpace($Version)) { throw "version is required (pass -Version x.y.z)" }

$files = @()
Get-ChildItem $root -Recurse -File | ForEach-Object {
  $rel = $_.FullName.Substring($root.Length).TrimStart('\', '/') -replace '\\', '/'
  if ($rel -eq 'manifest.json' -or $rel -eq 'version.txt') { return }
  $files += [pscustomobject]@{
    path   = $rel
    sha256 = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower()
    size   = [int]$_.Length
  }
}
$files = @($files | Sort-Object path)

$obj = [ordered]@{ version = $Version; files = $files }
$json = $obj | ConvertTo-Json -Depth 4
[IO.File]::WriteAllText($mfPath, $json + "`n", (New-Object Text.UTF8Encoding($false)))

Write-Host ("manifest: {0}" -f $mfPath)
Write-Host ("version : {0}   files: {1}" -f $Version, $files.Count)
if ($Feed -ne '') { Write-Host ("feed    : {0}" -f $Feed) }
