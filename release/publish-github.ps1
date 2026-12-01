# publish-github.ps1 - push every file in this folder to the repo in one commit.
#
#   .\publish-github.ps1 -Repo maple-dist -RepoPath release
#   .\publish-github.ps1 -Repo maple-dist -RepoPath release -Token ghp_xxx
#
# Owner and token come from the parameters or GITHUB_TOKEN. Uses the Git Data
# API: upload blobs, build one tree on top of the branch, one commit, move the ref.

param(
  [string]$Owner = "dododo13579123-dot",
  [Parameter(Mandatory = $true)][string]$Repo,
  [string]$RepoPath = "release",
  [string]$Branch = "main",
  [string]$Message = "",
  [string]$Token = "",
  [string]$Path = ""
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($Path)) { $Path = $PSScriptRoot }
$root = (Resolve-Path $Path).Path

$tok = $Token
if ([string]::IsNullOrWhiteSpace($tok)) {
  foreach ($scope in 'Process', 'User', 'Machine') {
    $v = [Environment]::GetEnvironmentVariable('GITHUB_TOKEN', $scope)
    if (-not [string]::IsNullOrWhiteSpace($v)) { $tok = $v; break }
  }
}
if ([string]::IsNullOrWhiteSpace($tok)) { throw "GITHUB_TOKEN is not set (or pass -Token)" }

$api = "https://api.github.com/repos/$Owner/$Repo"
$headers = @{
  Authorization          = "Bearer $tok"
  Accept                 = "application/vnd.github+json"
  'X-GitHub-Api-Version' = '2022-11-28'
  'User-Agent'           = 'maplebot-publish'
}

function Invoke-Api([string]$method, [string]$url, $body) {
  if ($null -eq $body) {
    return Invoke-RestMethod -Method $method -Uri $url -Headers $headers
  }
  return Invoke-RestMethod -Method $method -Uri $url -Headers $headers `
    -Body ($body | ConvertTo-Json -Depth 6 -Compress) -ContentType 'application/json'
}

$repoPath = $RepoPath.Trim('/')
$ref = Invoke-Api 'GET' "$api/git/ref/heads/$Branch" $null
$baseCommit = $ref.object.sha
$commitInfo = Invoke-Api 'GET' "$api/git/commits/$baseCommit" $null
$baseTree = $commitInfo.tree.sha

if ([string]::IsNullOrWhiteSpace($Message)) {
  $ver = ''
  $mf = Join-Path $root 'manifest.json'
  if (Test-Path $mf) { try { $ver = [string](Get-Content $mf -Raw | ConvertFrom-Json).version } catch { } }
  if ($ver -ne '') { $Message = "release $ver" }
  else { $Message = "update " + (Get-Date -Format 'yyyy-MM-dd HH:mm') }
}

$entries = @()
Get-ChildItem $root -Recurse -File | ForEach-Object {
  $rel = $_.FullName.Substring($root.Length).TrimStart('\', '/') -replace '\\', '/'
  $b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($_.FullName))
  $blob = Invoke-Api 'POST' "$api/git/blobs" @{ content = $b64; encoding = 'base64' }
  $full = if ($repoPath -ne '') { "$repoPath/$rel" } else { $rel }
  $entries += [pscustomobject]@{ path = $full; mode = '100644'; type = 'blob'; sha = $blob.sha }
  Write-Host ("  blob {0}" -f $full)
}

$tree = Invoke-Api 'POST' "$api/git/trees" @{ base_tree = $baseTree; tree = @($entries) }
$commit = Invoke-Api 'POST' "$api/git/commits" @{ message = $Message; tree = $tree.sha; parents = @($baseCommit) }
Invoke-Api 'PATCH' "$api/git/refs/heads/$Branch" @{ sha = $commit.sha; force = $false } | Out-Null

Write-Host ("pushed {0} -> {1}/{2}:{3} ({4} files)" -f $commit.sha.Substring(0, 7), $Owner, $Repo, $Branch, $entries.Count)
