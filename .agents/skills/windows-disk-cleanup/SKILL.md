---
name: windows-disk-cleanup
description: >-
  Safety-first Windows disk analysis and cleanup. Use this whenever someone on
  Windows says a drive is full or low on space, asks what is taking up storage,
  wants to clear temp files, caches, node_modules, build folders, Gradle or
  Android SDK data, Docker or WSL virtual disks, or asks whether a folder is
  safe to delete, even if they never say the word "cleanup". Scans read-only
  first, then deletes only approved, verified targets through guarded scripts.
---

# Windows disk cleanup

A wrong deletion cannot be undone, and the things that look most like junk (WinSxS, `C:\Windows\Installer`, a `.vhdx`, a `build` folder holding the only copy of a release's R8 mapping) are often the ones that hurt. So the scripts here are the safety boundary: **delete only through `safe_clean.ps1` or a tool's own cleanup command.** Do not write your own `Remove-Item`, `rmdir /s` or `del` for something the script refused or does not cover. A hand-written recursive delete has none of its checks for junctions, running apps, recent files or personal folders.

Scripts are in `scripts/` next to this file. Run them with:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill folder>\scripts\scan_drive.ps1"
```

`pwsh` works too and copes better with very long paths. From bash or cmd, `$env:...` is not expanded for you, so pass literal paths.

## Workflow

### 1. Scan (changes nothing)

```powershell
scan_drive.ps1 -Quick                  # drives + known targets; start here when the disk is nearly full
scan_drive.ps1                         # also walks the system drive (can take minutes)
scan_drive.ps1 -Drive D                # another drive or a folder;  -AllDrives for every fixed drive
scan_drive.ps1 -JsonOut report.json    # if you want to process the numbers
```

Check the `Profile:` line. In a shell elevated with a different account it points at that account, not the user's.

### 2. Tell the user what you found

Lead with the biggest wins by size, not by tier. For each, give the size, what they lose, and whether you can do it or they have to. Keep these straight:

- `reclaimable` is what would go now; `on disk` includes recent or in-use files that are kept.
- Command targets (uv, npm, pnpm...) show the whole cache as an upper bound. Hard links mean uv and pnpm can free less than their size.
- Folder sizes nest, so never add parents to children.
- If the walk reports space it cannot see, say so. It is usually restore points, NTFS metadata or folders that need admin, not something to hunt for and delete.

Then ask what to clean. What an answer covers:

| Tier | Meaning | Approval |
|---|---|---|
| `safe` | Rebuilds itself or is disposable | A general "yes, clean up" covers it |
| `redownload` | Costs bandwidth or a slower next launch | A general "free up space" covers it once you have said what re-downloads |
| `ask` | Loses something that may matter | Each one named, with its cost |
| project folders | Breaks that project until reinstalled or rebuilt | Each path named |
| `manual` | Windows or the app must do it | You give instructions |

"Delete everything you can" still does not cover `ask` items or project folders: name them and let the user choose.

### 3. Dry run, then execute

Run the exact command without `-Execute`, check the output matches what was approved, then add `-Execute`.

```powershell
safe_clean.ps1 -List                                  # all target ids
safe_clean.ps1 -Tier safe                             # dry run of a tier (safe or redownload)
safe_clean.ps1 -Id temp,npm-cache,uv-prune -Execute
safe_clean.ps1 -Id recycle-bin -AllowAsk -Execute     # only after the user agreed to this item
safe_clean.ps1 -ProjectArtifact "D:\old\app\node_modules;D:\old\app\.next" -Execute
```

Project folders are accepted only when a marker proves they are generated (for example `package.json` beside `node_modules`), git tracks nothing inside, and no running runtime names the project on its command line. A dev server started with relative paths can slip past that check, so ask them to stop dev servers first. A `build` folder holding APKs, AABs or R8 mappings needs `-IncludeBuildOutputs`: ask whether that release shipped, and have them copy the mapping out first. Use the scan's `idle` days to suggest stale projects, but idle does not mean unwanted.

### 4. Report

Quote the script's own drive free-space change, not an estimate. Then explain what did not go:

- `SKIPPED`: an app is open or admin is needed. Say what to close, or ask them to reopen the terminal as administrator. Do not kill processes or elevate yourself.
- `PARTIAL`: some files were in use. Normal for temp and shader caches.
- `REFUSED`: a guard fired. Explain the reason; do not work around it.
- `FAILED`: a tool's command errored. Show the message.

Say where the log is (`disk-cleanup-logs` in their profile).

## Never delete by hand

`WinSxS`, `Windows\Installer`, `ProgramData\Package Cache`, `DriverStore`, `Windows\assembly`, `Prefetch`, `System Volume Information`, `pagefile.sys`, `hiberfil.sys`, `swapfile.sys`, any `.vhdx`, registry keys, `node_modules` inside an installed app, and anything in Documents, Desktop, Pictures, Videos, Music, Downloads or OneDrive that the user did not pick file by file. Do not run "registry cleaners".

For Docker/WSL disks, WinSxS, Windows Update leftovers, restore points, hibernation, Android SDK and emulators, or AI models, read [references/manual-reclaim.md](references/manual-reclaim.md) before advising.

## Something not in the catalog

First work out what writes the folder and whether that app has its own clear-cache option. If it is a real recurring cache, offer to add an entry to `scripts/targets.json` (the fields are visible in the existing entries), so it gets the same guards and a dry run. Put it in tier `ask` unless you are sure it regenerates.

## Self-test

`scripts/selftest.ps1` builds a fake profile under `%TEMP%`, points the cleaner at it, and checks that the guards hold. It creates and deletes files there and starts and stops one dummy process, so ask before running it. Run it on a new machine or after editing any script; if anything fails, do not use `-Execute`.
