# DevDock

DevDock is a native macOS developer utility built with Swift, SwiftUI, AppKit, and Foundation for managing local development projects on Apple Silicon Macs without Electron, web views, or background daemons.

## Requirements

- **macOS 14.0 (Sonoma) or later**
- **Apple Silicon (`arm64`)**
- **Apple Command Line Tools** (full `Xcode.app` is **not** required)

Verify your toolchain:

```bash
swift --version
```

## Build, Run, and Test (Editor Terminal)

All build, run, and test commands use Swift Package Manager (`Package.swift`) and Apple Command Line Tools—no `xcodebuild` required.

### 1. Build the release `.app` bundle

```bash
./scripts/build.sh
```

This compiles `DevDock` in release mode (`arm64`), packages `dist/DevDock.app` with `Info.plist`, `PkgInfo`, `AppIcon.icns`, and entitlements, and applies an ad-hoc code signature (`codesign --force --deep --sign -`).

To build a debug `.app` bundle instead:

```bash
./scripts/build.sh debug
```

### 2. Build and open DevDock

```bash
./scripts/run.sh
```

Once built, you can also launch `dist/DevDock.app` directly by **double-clicking it in Finder** (or dragging `dist/DevDock.app` into `/Applications`) without keeping a terminal open.

### 3. Run the automated test suite

```bash
./scripts/test.sh
```

(`scripts/test.sh` automatically configures Command Line Tools' `Testing.framework` search path when full Xcode is not installed.)

### 4. Direct SwiftPM build

```bash
swift build -c release --arch arm64
```

## Implemented Features

- **Main Window (`NavigationSplitView` + `VSplitView`)**
  - Sidebar with project groups, workspaces (showing combined `running/total` counts), and saved projects with live status indicators.
  - Resizable project detail pane and live log panel with toolbar actions (`Add Project`, `Start`, `Stop`, `Restart`, `Open in Editor`).
  - Helpful empty states, light/dark/system appearance support, and keyboard shortcuts (`⌘N`, `⌘R`, `⌘.`, `⇧⌘R`, `⇧⌘O`, `⇧⌘B`).
- **Project Configuration & `package.json` Discovery**
  - Native `NSOpenPanel` folder picker with missing-folder detection and a **Locate Folder…** action.
  - Safe, non-executing `package.json` inspection that parses `scripts`, detects package managers (`pnpm`, `yarn`, `bun`, `npm`) from the `packageManager` field and lockfiles (`pnpm-lock.yaml`, `yarn.lock`, `bun.lockb`, `bun.lock`, `package-lock.json`), and offers editable start-command suggestions.
  - Edit, duplicate, and delete saved projects (deleting a project removes its DevDock configuration only and never deletes files on disk).
  - Per-project environment variable overrides, with optional **Keychain** storage for secrets.
  - Optional automatic restart policy (disabled by default).
- **Process & Localhost Management**
  - Executes commands in the project directory with resolved Apple Silicon `PATH` (`/opt/homebrew/bin`, `nvm`, `fnm`, `volta`, `bun`, `mise`, `asdf`, `pyenv`, `cargo`, plus Settings overrides) so Finder-launched apps find Node.js, npm, pnpm, yarn, bun, and Python.
  - Distinguishes **process running** from **server ready** via bounded asynchronous TCP/HTTP readiness probes.
  - Detects already-occupied ports with a clear warning without ever terminating external processes.
- **Live Logs**
  - Streams `stdout`, `stderr`, and DevDock lifecycle events without blocking the main thread.
  - Handles partial lines, UTF-8 characters split across read boundaries, and strips ANSI CSI/OSC escape sequences.
  - Bounded log retention per project, batched UI updates, pause/resume display (while continuing to drain pipes in the background), search, stream filters, timestamps toggle, copy selected/all, export to `.txt`, and auto-scroll that pauses when scrolling up.
- **Editor Integration**
  - Supports Visual Studio Code, Cursor, Antigravity, Xcode, and user-selected `.app` bundles via `NSWorkspace` without assuming CLI launchers are installed.
- **Workspaces & Menu Bar**
  - Workspaces group related projects (e.g., frontend + backend) with **Start All**, **Stop All**, and per-project result summaries.
  - `MenuBarExtra` provides running count, per-project Start/Stop and Open Localhost controls, Open DevDock, Stop All, and Quit.
  - Closing the main window keeps DevDock accessible in the menu bar; quitting while servers are running offers **Stop Projects and Quit** or **Cancel**.

## Architecture

- **`Sources/DevDockCore/`** (platform logic, testable independently of SwiftUI views):
  - `Models/`: `Project`, `Workspace`, `AppSettings`, `ProcessRuntimeStatus`, `ReadinessState`, `LogEntry`.
  - `Persistence/`: `ProjectStore` (atomic JSON persistence in `~/Library/Application Support/DevDock/config.json`, schema versioning, corrupted-file backup) and `KeychainSecretStore` (`Security.framework`).
  - `Discovery/`: `PackageJSONParser` and `ShellPathResolver`.
  - `Process/`: `ProcessManager`, `ProcessTreeInspector`, `StreamLineDecoder`, and `LogStore`.
  - `Network/`: `ReadinessChecker` (`Network.framework` `NWConnection` + bounded `URLSession`).
  - `Integration/`: `EditorLauncher` (`NSWorkspace`).
- **`Sources/DevDockApp/`** (SwiftUI + AppKit desktop & menu bar UI):
  - `DevDockApp.swift` & `AppCoordinator.swift`
  - `Views/`: `MainWindowView`, `SidebarView`, `ProjectDetailView`, `ProjectEditorSheet`, `LogPanelView`, `WorkspaceDetailView`, `WorkspaceEditorSheet`, `MenuBarView`, `SettingsView`.
- **`Tests/DevDockTests/`**: Swift Testing suites covering persistence, `package.json` parsing, stream decoding/log retention, process lifecycle/child cleanup, PATH resolution, and TCP readiness probes.

## Process Shutdown Strategy

When launching a project, DevDock uses `Foundation.Process` with `Pipe` for `stdout`/`stderr`, passing `currentDirectoryURL` and `environment` separately (never interpolating paths or commands into shell strings).

1. **Dedicated Process Group:** DevDock runs `/bin/sh` with job control enabled briefly (`set -m`, then `set +m` to suppress interactive job notifications) so the target shell (`$2 -c "$1" &`, defaulting to `/bin/zsh`) starts in its **own dedicated process group** (`pgid == child_pid`). Descendant processes spawned by `npm`, `pnpm`, `yarn`, `bun`, or Python inherit this process group.
2. **Descendant Snapshot:** Before stopping, `ProcessTreeInspector` inspects descendant PIDs and PGIDs via macOS Darwin `libproc` (`proc_listchildpids` + `getpgid`). This ensures child PGIDs are known even if an intermediate parent (`npm`) exits before its child (`vite`/`node`).
3. **Graceful `SIGTERM`:** DevDock sends `SIGTERM` to the wrapper (whose `trap` signals `-$child`) as well as the snapshotted child process groups (`kill(-pgid, SIGTERM)`).
4. **Bounded Escalation:** DevDock waits up to 3.0 seconds for processes to exit cleanly. Only if processes remain alive after the timeout does DevDock escalate to `SIGKILL` targeting exclusively the tracked child PGIDs and PIDs. DevDock never runs broad commands such as `killall node` and never kills unrelated processes.

## Permissions & Signing

- **Non-Sandboxed Local Utility:** `Resources/DevDock.entitlements` sets `com.apple.security.app-sandbox` to `false` so DevDock can execute user-installed developer toolchains (`node`, `python3`, `Homebrew`, etc.) in arbitrary user-selected folders without broken sandbox restrictions.
- **No Admin Privileges:** DevDock runs strictly under the current user account and never requests `sudo` or administrator elevation.
- **Ad-Hoc Signing:** `scripts/build.sh` applies an ad-hoc signature (`codesign --force --deep --sign -`) suitable for local execution on your Mac.

## Known Limitations

- **Detached Daemon Spawners:** If a user command explicitly creates its own new session (`setsid`) *and* immediately closes ties before `ProcessTreeInspector` snapshots it, that detached grandchild could escape process-group tracking (standard dev servers such as Vite, Next.js, Express, Django, and FastAPI do not do this).
- **Cursor Detection:** Cursor is detected by bundle name (`Cursor.app`) in `/Applications`, `~/Applications`, and `/System/Applications` rather than an assumed bundle identifier; if installed in a non-standard folder, select it via **Select Custom Application…**.
- **Workspace Dependency Ordering:** Workspaces start/stop all member projects without inter-project dependency ordering or health-gated sequencing.
- **No Xcode Project:** Built and tested directly via Swift Package Manager and Apple Command Line Tools (`Package.swift`).
