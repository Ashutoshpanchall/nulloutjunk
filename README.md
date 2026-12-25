<div align="center">

<img src="assets/wordmark.gif" alt="nulloutjunk — null the junk. not your work." width="100%" />

<img src="assets/platter.gif" alt="Animated monochrome point-cloud disk platter" width="100%" />

</div>

# nulloutjunk

**null the junk. not your work.**

A PowerShell-backed agent skill that finds reclaimable Windows storage, explains the cost of cleanup, and waits for approval before deleting files.

**Windows · PowerShell · Read-only scan first**

[Quick start](#quick-start) / [Coverage](#what-it-understands) / [Safety](#safety-by-design)

## How it works

```mermaid
flowchart LR
    A[Scan read-only] --> B[Rank opportunities]
    B --> C[Review consequences]
    C --> D[User approval]
    D --> E[Dry run]
    E --> F[Guarded cleanup]
    F --> G[Report actual space change]
```

| Scan | Understand | Clean |
| :--- | :--- | :--- |
| Inspect drives and known targets | Distinguish on-disk size from reclaimable space | Execute only selected targets |
| Discover large files and generated artifacts | Explain rebuild and download costs | Report skipped, refused and partial operations |

<img src="assets/preserve.gif" alt="Pixel-art illustration of selective data reclamation" width="100%" />

*Conceptual animation, not a recording of actual cleanup.*

## Quick start

**Requirements:** Windows 10/11, Windows PowerShell 5.1 or PowerShell 7 (`pwsh`). Some operations require administrator permissions; do not elevate automatically.

Clone the repository (or import `windows-disk-cleanup.skill`), open PowerShell in the repo root, and start with a read-only scan:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\windows-disk-cleanup\scripts\scan_drive.ps1 -Quick
```

Run the included self-test before using cleanup on a new machine. It creates and removes temporary test fixtures under `%TEMP%` and starts and stops a dummy process.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\windows-disk-cleanup\scripts\selftest.ps1
```

If any test fails, do not execute cleanup.

### Use with an AI agent

Install via the `skills` CLI or copy `.agents/skills/windows-disk-cleanup` (or extract `windows-disk-cleanup.skill`) into your agent's skills directory. The agent needs local Windows shell access.

```bash
npx skills add Ashutoshpanchall/nulloutjunk
```

Or paste this zero-setup prompt directly to an agent on Windows:

> Clone `https://github.com/Ashutoshpanchall/nulloutjunk` into a temporary folder, read `.agents/skills/windows-disk-cleanup/SKILL.md`, and run `scan_drive.ps1 -Quick` first (read-only). Show me what is safe to delete with exact sizes and ask for my approval before running `safe_clean.ps1 -Execute`.

Once installed, you can also ask:

> My C drive is almost full. Use `windows-disk-cleanup` to find the largest reclaimable caches, explain what each cleanup would cost, and ask before deleting anything.

> Find old generated Android and Node.js project artifacts. Keep source code and release files intact.

### Use directly from PowerShell

```powershell
# Full scan of another drive (or -AllDrives for every fixed drive)
powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\windows-disk-cleanup\scripts\scan_drive.ps1 -Drive D

# Export a report
powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\windows-disk-cleanup\scripts\scan_drive.ps1 -Quick -JsonOut report.json

# List supported targets
powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\windows-disk-cleanup\scripts\safe_clean.ps1 -List

# Preview cleanup — no deletion
powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\windows-disk-cleanup\scripts\safe_clean.ps1 -Id temp

# Only after reviewing and approving the preview
powershell -NoProfile -ExecutionPolicy Bypass -File .\.agents\skills\windows-disk-cleanup\scripts\safe_clean.ps1 -Id temp -Execute
```

The execution-policy override applies to the launched PowerShell process; review scripts before running them.

## What it understands

| Ecosystem | Examples |
| :--- | :--- |
| Android & JVM | Gradle, Maven, Android SDK guidance, build artifacts |
| JavaScript | npm, Yarn, pnpm, generated project dependencies |
| Python | pip, uv, virtual environments |
| Developer tools | VS Code, Cursor, Windsurf, Antigravity |
| Other runtimes | Go, Rust, .NET |
| Local AI | Ollama, Hugging Face, LM Studio |
| Virtualisation | Docker and WSL disk guidance |
| Windows & browsers | Temporary files, browser caches, crash dumps, shader caches |

Not every target is automatically deletable. See [`targets.json`](.agents/skills/windows-disk-cleanup/scripts/targets.json) for the catalog and [`manual-reclaim.md`](.agents/skills/windows-disk-cleanup/references/manual-reclaim.md) for manual operations.

## Safety by design

| Tier | Meaning | Approval |
| :--- | :--- | :--- |
| `safe` | Disposable or regenerated data | General cleanup approval |
| `redownload` | Bandwidth or rebuild cost | Explain the cost first |
| `ask` | Potentially important data | Explicit approval per target |
| `manual` | Requires Windows or application tooling | Provide guidance |

Generated project folders require separate path-specific approval. The cleaner checks project markers, Git-tracked files, running processes, protected paths, recent files and filesystem links. Android release outputs receive additional protection.

> [!WARNING]
> Cleanup is not risk-free. Executed deletion can be permanent. Process detection is imperfect, particularly for dev servers launched with relative paths. Stop development servers, back up important files and review every dry run. Never bypass a refusal with a hand-written recursive delete.

The skill does not manually delete Windows component stores, installer caches, virtual disks or other protected system data. Manual guidance is provided instead.

## Repository structure

```text
.
├── LICENSE
├── README.md
├── windows-disk-cleanup.skill               # Packaged skill archive
├── assets/
│   ├── wordmark.gif
│   ├── platter.gif
│   └── preserve.gif
└── .agents/
    └── skills/
        └── windows-disk-cleanup/
            ├── SKILL.md                     # Agent workflow and safety rules
            ├── references/
            │   └── manual-reclaim.md        # Application-specific guidance
            └── scripts/
                ├── scan_drive.ps1           # Read-only analysis
                ├── safe_clean.ps1           # Guarded cleanup
                ├── common.ps1               # Shared safety checks
                ├── targets.json             # Cleanup catalog
                └── selftest.ps1             # Safety regression tests
```

## Reporting & limitations

Cleanup logs are written to `disk-cleanup-logs` in the user's profile by default. Actual freed space may differ from estimates due to hard links, nested directories, inaccessible files and filesystem accounting. Reports can contain local paths; redact personal information before sharing.

The included self-test is not a guarantee against data loss. This README does not claim independent Windows testing, benchmark results or verified support for every AI agent.

## Contributing

Found a missing cache or an unsafe edge case? Open an issue with the application version, Windows version, expected behavior and a redacted dry-run report. For catalog changes, document why the target is disposable and add a regression test where appropriate.

---

<div align="center">

**null the junk. not your work.**

If this project helps you, consider giving the repository a star.

</div>
