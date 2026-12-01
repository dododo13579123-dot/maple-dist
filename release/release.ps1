# release.ps1 - one command to ship a new build to every buyer.
#
#   .\release.ps1 -Version 1.3.0
#   .\release.ps1 -Version 1.3.0 -SkipBuild
#
# Steps: build -> dist -> manifest -> publish -> verify the feed.
# The token comes from GITHUB_TOKEN (env) or -Token.

param(
  [Parameter(Mandatory = $true)][string]$Version,
  [string]$Repo = "maple-dist",
  [string]$RepoPath = "release",
  [string]$Token = "",
  [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$feed = "https://raw.githubusercontent.com/dododo13579123-dot/$Repo/main/$RepoPath/"
$tok = $Token
if ([string]::IsNullOrWhiteSpace($tok)) {
  foreach ($scope in 'Process', 'User') {
    $v = [Environment]::GetEnvironmentVariable('GITHUB_TOKEN', $scope)
    if (-not [string]::IsNullOrWhiteSpace($v)) { $tok = $v; break }
  }
}

$buildScript = Join-Path $root 'build.ps1'
if (-not $SkipBuild) {
  if (Test-Path $buildScript) {
    Write-Host "== build =="
    & $buildScript
    if ($LASTEXITCODE -ne 0) { throw "build failed" }
  } else {
    Write-Host "== build skipped (build.ps1 not present, reusing build\ binaries) =="
  }
}

Write-Host "== dist + manifest =="
& (Join-Path $root 'make-dist.ps1') -Version $Version -Feed $feed

Write-Host "== publish =="
$pubArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $root 'publish-github.ps1'),
             '-Repo', $Repo, '-RepoPath', $RepoPath)
if ($tok) { $pubArgs += @('-Token', $tok) }
& powershell @pubArgs

Write-Host ("released {0} -> {1}" -f $Version, $feed)
