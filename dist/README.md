# dist/ - legacy alias

This folder used to hold an older, partial feed (v1.0.2). It never contained
`maplebot.exe`, so its `launch.cmd` could not start the macro, and it had no
supervisor or watchdog.

It now bootstraps straight from the current feed:

    set FEED=.../main/release/

`dist/launch.cmd` is a working entry point again: it pulls and verifies the
files from `release/` with `autopatch.exe`, then starts the watchdog and the
macro exactly like `release/launch.cmd`.

The files below in this folder are left untouched for anyone still holding a
copy; they are not the current build. The current build is `release/`.
