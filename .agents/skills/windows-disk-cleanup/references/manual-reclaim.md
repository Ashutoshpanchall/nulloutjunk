# Space the scripts do not reclaim

Commands marked (admin) need an elevated shell. Get the user's agreement before each step that removes something.

Contents: Docker and WSL disks, Windows component store, Windows Update and old installs, restore points, hibernation, Android, AI models, Downloads.

## Docker and WSL virtual disks

The `.vhdx` file grows as data is written and does not shrink when data is deleted inside it. Deleting the file destroys every distro, image and volume in it.

Find the files (the scan lists the usual ones):
- WSL distros: `BasePath` under `HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss`, plus `ext4.vhdx`.
- Docker Desktop: newer versions use `%LOCALAPPDATA%\Docker\wsl\disk\docker_data.vhdx`, older ones `...\wsl\data\ext4.vhdx`. The location can be moved in Docker Desktop settings.

Shrink:
1. `docker system df`, then agree what to prune. `docker system prune` removes stopped containers and dangling data; `-a` also removes every unused image; `--volumes` deletes volume data, so leave it off unless the user names the volumes as disposable.
2. Inside each distro: `sudo fstrim -av`.
3. Offer a backup of anything irreplaceable (`wsl --export <distro> <file.tar>` onto a drive with room).
4. Quit Docker Desktop, then `wsl --shutdown`.
5. (admin) In `diskpart`:
   ```
   select vdisk file="C:\full\path\to\file.vhdx"
   attach vdisk readonly
   compact vdisk
   detach vdisk
   ```
   `Optimize-VHD -Path <file> -Mode Full` does the same where the Hyper-V PowerShell module is installed.
6. Do not interrupt compaction or let the PC sleep.

Do not turn on WSL "sparse VHD" (`--set-sparse`) as part of a cleanup. WSL 2.5.6 put it behind `--allow-unsafe` because of possible data corruption. A 3.0.2 pre-release (October 2026) lifted that restriction; check the current state before saying anything more, and never pass `--allow-unsafe`.

## Windows component store (WinSxS)

Its apparent size includes hard links to files already counted in `Windows`.
1. (admin) `Dism.exe /Online /Cleanup-Image /AnalyzeComponentStore` shows the real size and whether cleanup is recommended.
2. (admin) `Dism.exe /Online /Cleanup-Image /StartComponentCleanup`.
3. Adding `/ResetBase` frees more but installed updates can no longer be uninstalled. Ask for that separately.

## Windows Update leftovers and old installs

Settings > System > Storage > Temporary files handles Windows Update Cleanup and "Previous Windows installation(s)". Removing `Windows.old` ends rollback, and `Windows.old\Users` may hold files that never migrated: have the user look first.

## Restore points

(admin) `vssadmin list shadowstorage` shows usage. Lower the limit in System Properties > System Protection > Configure. Shrinking it discards the oldest restore points, so it is the user's call.

## Hibernation

`hiberfil.sys` is often several GB. (admin) `powercfg /h /type reduced` makes it smaller and keeps Fast Startup. `powercfg /h off` removes it, along with hibernate and Fast Startup. Never delete the file.

## Android

- SDK: Android Studio > SDK Manager with "Show Package Details", or `sdkmanager --list_installed` then `sdkmanager --uninstall "system-images;android-34;google_apis;x86_64"`. Before removing platforms, build-tools or NDKs, search their projects for `compileSdk`, `buildToolsVersion` and `ndkVersion`.
- Emulators: Device Manager > Wipe Data keeps the device; Delete removes it.
- Old Android Studio data: the IDE offers "Delete Unused Android Studio Directories" on the first run of a new major version.
- Gradle: it already removes unused downloads after about 30 days and locally rebuildable entries after about 7, so clearing everything mostly buys a long re-download.
- Release keystores (`*.jks`, `*.keystore`) are not junk wherever they sit. R8 `mapping.txt` for a shipped build is needed to read its crash reports.

## AI models

Remove by name with the tool (`ollama rm`, the `hf` CLI, LM Studio's My Models). Gated, fine-tuned or locally converted models may not be downloadable again.

## Downloads and personal files

Offer a list of the largest and oldest files and let the user choose. Never select for them.

## Sources (checked December 2026)

- https://learn.microsoft.com/en-us/windows/wsl/disk-space
- https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/clean-up-the-winsxs-folder
- https://docs.gradle.org/current/userguide/directory_layout.html
- https://docs.astral.sh/uv/concepts/cache
- https://learn.microsoft.com/en-us/nuget/consume-packages/managing-the-global-packages-and-cache-folders
- https://developer.android.com/studio/intro/update
- https://github.com/microsoft/WSL/issues/13075
