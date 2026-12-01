# maple-dist

MapleBot distribution feed.

## Layout

- `release/` — the current build. This is the feed every installer points at.
  `release/manifest.json` lists each shipped file with its sha256 and size;
  `autopatch.exe` downloads and verifies against it.
- `dist/` — legacy alias. Its `launch.cmd` now bootstraps from `release/`.

## Feed

    https://raw.githubusercontent.com/dododo13579123-dot/maple-dist/main/release/

## Shipping a new build

    cd release
    .\make-dist.ps1 -Version 1.8.2          # rebuild manifest.json from the files
    $env:GITHUB_TOKEN = 'ghp_...'
    .\publish-github.ps1 -Repo maple-dist -RepoPath release

Or the whole thing in one go:

    .\release.ps1 -Version 1.8.2

`release.ps1` skips the build step when `build.ps1` is absent and reuses the
binaries already in `release/`.
