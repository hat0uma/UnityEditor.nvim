# UnityEditor.nvim

Control and integrate the Unity Editor directly from Neovim.

## Features

- **Zero-config Unity setup (`:Unity install`)**: Installs the bundled C# Editor scripts into `Assets/UnityEditorNvim/` and hides them via `.git/info/exclude` — no edits to `Packages/manifest.json`, `Packages/packages-lock.json`, or `.gitignore` (traditional UPM installation is also supported).
- **Open scripts from Unity into Neovim**: Double-clicking a script or error in Unity pushes `open_file` directly to the connected Neovim instance for that project (cross-platform, falls back to launching a new Neovim instance when disconnected).
- **Compile & Auto-Refresh**: Trigger `AssetDatabase.Refresh()` manually or automatically on save with debouncing and configurable file extensions.
- **Play Mode control**: Enter, exit, toggle, and pause Play Mode from Neovim.
- **Solution generation**: Regenerate `.sln` and `.csproj` files from Neovim.
- **Console logs**: Fetch Unity Console logs into quickfix or [snacks.nvim](https://github.com/folke/snacks.nvim) picker, and clear console logs.
- **Live Editor state & events**: Persistent bidirectional loopback TCP connection with automatic reconnection across Unity domain reloads, exposing `state()` and `User` autocmds for statusline integrations.

## Requirements

- Neovim >= 0.10.1
- Unity 2022.3+

## Installation

### 1. Neovim Plugin

Install with [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "hat0uma/UnityEditor.nvim",
  cmd = "Unity",
  ft = { "cs" },
  opts = {},
}
```

### 2. Unity Editor Bridge

#### Option A: Local Install via `:Unity install` (Recommended)

Open any file inside your Unity project in Neovim and run:

```vim
:Unity install
```

This copies the bundled Editor scripts into `Assets/UnityEditorNvim/` and adds a managed block to `.git/info/exclude` (worktree-aware), keeping `Packages/manifest.json` and `Packages/packages-lock.json` untouched.

- Focus the Unity Editor once after the initial install so Unity imports the scripts.
- Reinstall / update after updating the Neovim plugin with `:Unity install --force`.
- Remove cleanly at any time with `:Unity uninstall`.

#### Option B: Unity Package Manager (UPM)

If you prefer tracking the package in `Packages/manifest.json`, use `Add package from git URL` in Unity Package Manager:

```text
https://github.com/hat0uma/UnityEditor.nvim.git?path=nvim.Unity/Assets/Neovim
```

### 3. External Script Editor (Optional)

To open scripts from Unity in Neovim and use built-in `.sln`/`.csproj` generation, select **Neovim** under `Edit > Preferences > External Tools > External Script Editor`.

> The RPC server also runs while another External Script Editor is selected by default (`Run Neovim server with other editors` in Unity Preferences).

## Commands

| Command | Description |
| --- | --- |
| `:Unity install [--force]` | Install (or update with `--force`) the bundled Unity Editor scripts locally |
| `:Unity uninstall` | Remove the locally installed scripts and `.git/info/exclude` block |
| `:Unity status` | Show installation mode, versions, and Unity connection/editor state |
| `:Unity connect` / `:Unity disconnect` | Connect to or disconnect from the running Unity Editor |
| `:Unity refresh` | Refresh Unity `AssetDatabase` and compile scripts |
| `:Unity generate_sln` | Regenerate `.sln` and `.csproj` files |
| `:Unity playmode [toggle\|enter\|exit\|pause]` | Control Unity Play Mode (default: `toggle`) |
| `:Unity autorefresh [toggle\|enable\|disable]` | Control auto-refresh on save (default: `toggle`) |
| `:Unity logs [open\|clear]` | Show Unity Console logs in quickfix (default: `open`) or clear them |

## Configuration

Default options passed to `require("unity-editor").setup(opts)`:

```lua
{
  -- Refresh Unity when saving matching files.
  -- Can also be a boolean (`true` / `false`).
  autorefresh = {
    enabled = true,
    debounce_ms = 300,
    extensions = { "cs", "asmdef", "asmref" },
  },

  -- Automatically connect when opening a buffer inside a running Unity project.
  auto_connect = true,

  -- Automatically reinstall local Unity scripts on version mismatch (`false` warns only).
  auto_update = false,

  open_file = {
    focus = true,
  },

  log = {
    print_level = vim.log.levels.INFO,
    file_level = vim.log.levels.DEBUG,
    max_file_size = 1 * 1024 * 1024,
    max_backups = 3,
  },
}
```

## Integrations & Events

### snacks.picker

When [snacks.nvim](https://github.com/folke/snacks.nvim) is installed, a `unity_logs` picker source is automatically registered (including when `snacks.nvim` is lazy-loaded):

```lua
Snacks.picker("unity_logs")
-- or
require("unity-editor.integrations.snacks").open()
```

Press `<C-p>` inside the picker to toggle the preview between stack trace details and source file.

### Statusline & Autocmds

Read the current Unity Editor state synchronously via `require("unity-editor").state()`:

```lua
local state = require("unity-editor").state()
-- {
--   connected = true,
--   is_playing = false,
--   is_compiling = false,
--   is_updating = false,
--   unity_version = "2022.3.x",
--   package_version = "0.2.0",
-- }
```

The following `User` autocmds are fired:

- `UnityEditorConnected`
- `UnityEditorDisconnected`
- `UnityEditorStateChanged`
- `UnityEditorRefreshCompleted`
- `UnityEditorSlnGenerated`
- `UnityEditorFileOpened`
- `UnityEditorRequestStarted`
- `UnityEditorRequestFinished`

## Security Model

- The Unity RPC server binds strictly to loopback (`127.0.0.1`) on an ephemeral port and requires a per-session 256-bit random token verified in constant time during the initial handshake.
- Connection discovery files (`unity-<pid>.json`) are stored in the OS user runtime directory (`%LOCALAPPDATA%\UnityEditorNvim\instances` on Windows, `~/Library/Caches/UnityEditorNvim/instances` on macOS, `$XDG_RUNTIME_DIR/unity-editor-nvim/instances` on Linux) with owner-only permissions (`0700`/`0600`) rather than inside the project tree.
- Unity Editor integration is shipped as auditable C# source files (Editor-only `.asmdef`) with no prebuilt binary downloads.
