--- Local source installer.
--- Copies the Unity Editor package bundled with this plugin (`nvim.Unity/Assets/Neovim`)
--- into `<project>/Assets/UnityEditorNvim` without touching `Packages/manifest.json`,
--- `Packages/packages-lock.json` or `.gitignore`.
--- The installed files are hidden from git via a managed block in `.git/info/exclude`.
local log = require("unity-editor.log")

---@class UnityEditor.installer
local M = {}

M.UPM_PACKAGE_NAME = "com.hat0uma.ide.neovim"
M.INSTALL_DIR_NAME = "UnityEditorNvim"
M.FOLDER_META_GUID = "7b4e9c2a1d8f4036b5a9e2c1d4f6a8b0"
M.VERSION_FILE_NAME = ".unity-editor-nvim.json"
M.EXCLUDE_BEGIN = "# BEGIN UnityEditor.nvim (managed automatically)"
M.EXCLUDE_END = "# END UnityEditor.nvim"

---@alias UnityEditor.InstallMode "local" | "upm" | "none"

------------------------------------------------------------------------
-- Paths
------------------------------------------------------------------------

--- Get the root directory of this plugin.
---@return string
function M.plugin_root()
  local source = debug.getinfo(1, "S").source
  if source:sub(1, 1) == "@" then
    source = source:sub(2)
  end
  local path = vim.fs.normalize(vim.fn.fnamemodify(source, ":p"))
  -- <root>/lua/unity-editor/installer.lua -> <root>
  return vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(path)))
end

--- Get the bundled Unity Editor package directory.
---@return string
function M.source_dir()
  return vim.fs.joinpath(M.plugin_root(), "nvim.Unity", "Assets", "Neovim")
end

--- Get the install target directory.
---@param project_dir string
---@return string
function M.target_dir(project_dir)
  return vim.fs.joinpath(project_dir, "Assets", M.INSTALL_DIR_NAME)
end

--- Get the folder meta file path of the install target directory.
---@param project_dir string
---@return string
function M.target_meta(project_dir)
  return vim.fs.joinpath(project_dir, "Assets", M.INSTALL_DIR_NAME .. ".meta")
end

------------------------------------------------------------------------
-- File helpers
------------------------------------------------------------------------

---@param path string
---@return boolean
local function exists(path)
  return vim.uv.fs_stat(path) ~= nil
end

---@param path string
---@return boolean
local function is_dir(path)
  local stat = vim.uv.fs_stat(path)
  return stat ~= nil and stat.type == "directory"
end

---@param path string
---@return string? content
local function read_file(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local content = f:read("*a")
  f:close()
  return content
end

---@param path string
---@param content string
---@return boolean ok, string? err
local function write_file(path, content)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f, err = io.open(path, "wb")
  if not f then
    return false, err
  end
  f:write(content)
  f:close()
  return true
end

--- Copy a directory recursively.
---@param src string
---@param dst string
---@return boolean ok, string? err
local function copy_dir(src, dst)
  vim.fn.mkdir(dst, "p")
  for name, type in vim.fs.dir(src) do
    local s = vim.fs.joinpath(src, name)
    local d = vim.fs.joinpath(dst, name)
    if type == "directory" then
      local ok, err = copy_dir(s, d)
      if not ok then
        return false, err
      end
    elseif type == "file" then
      local ok, err = vim.uv.fs_copyfile(s, d)
      if not ok then
        return false, string.format("failed to copy %s: %s", s, err)
      end
    end
  end
  return true
end

------------------------------------------------------------------------
-- Versions
------------------------------------------------------------------------

---@param path string
---@return string?
local function read_version(path)
  local content = read_file(path)
  if not content then
    return nil
  end
  local ok, json = pcall(vim.json.decode, content)
  if ok and type(json) == "table" and type(json.version) == "string" then
    return json.version
  end
  return nil
end

--- Get the version of the bundled Unity Editor package.
---@return string?
function M.plugin_version()
  return read_version(vim.fs.joinpath(M.source_dir(), "package.json"))
end

------------------------------------------------------------------------
-- Detection
------------------------------------------------------------------------

--- Check if the package is installed via UPM.
---@param project_dir string
---@return boolean
function M.is_upm_installed(project_dir)
  if exists(vim.fs.joinpath(project_dir, "Packages", M.UPM_PACKAGE_NAME)) then
    return true
  end
  local manifest = read_file(vim.fs.joinpath(project_dir, "Packages", "manifest.json"))
  return manifest ~= nil and manifest:find('"' .. M.UPM_PACKAGE_NAME .. '"', 1, true) ~= nil
end

--- Check if the package is installed locally by this installer.
---@param project_dir string
---@return boolean
function M.is_local_installed(project_dir)
  return is_dir(M.target_dir(project_dir))
end

--- Detect how the Unity Editor package is installed.
---@param project_dir string
---@return UnityEditor.InstallMode mode, string? installed_version
function M.detect_install_mode(project_dir)
  if M.is_local_installed(project_dir) then
    return "local", read_version(vim.fs.joinpath(M.target_dir(project_dir), M.VERSION_FILE_NAME))
  end
  if M.is_upm_installed(project_dir) then
    return "upm", nil
  end
  return "none", nil
end

------------------------------------------------------------------------
-- .git/info/exclude
------------------------------------------------------------------------

---@param args string[]
---@return string? stdout
local function git(args)
  if vim.fn.executable("git") ~= 1 then
    return nil
  end
  local ok, result = pcall(function()
    return vim.system(args, { text = true }):wait()
  end)
  if not ok or not result or result.code ~= 0 then
    return nil
  end
  return vim.trim(result.stdout or "")
end

--- Resolve the exclude file path and the project prefix in the git repository.
---@param project_dir string
---@return string? exclude_path, string? prefix
local function resolve_git_exclude(project_dir)
  local path = git({ "git", "-C", project_dir, "rev-parse", "--git-path", "info/exclude" })
  if not path or path == "" then
    return nil, nil
  end
  local prefix = git({ "git", "-C", project_dir, "rev-parse", "--show-prefix" }) or ""

  local is_absolute = path:match("^/") or path:match("^%a:[/\\]")
  if not is_absolute then
    path = vim.fs.joinpath(project_dir, path)
  end
  return vim.fs.normalize(path), prefix
end

---@param lines string[]
---@return string[]
local function remove_managed_block(lines)
  local ret = {} ---@type string[]
  local in_block = false
  for _, line in ipairs(lines) do
    local trimmed = vim.trim(line)
    if trimmed == M.EXCLUDE_BEGIN then
      in_block = true
    elseif in_block and trimmed == M.EXCLUDE_END then
      in_block = false
    elseif not in_block then
      ret[#ret + 1] = line
    end
  end
  return ret
end

---@param content string
---@return string[]
local function split_lines(content)
  local lines = vim.split(content:gsub("\r\n", "\n"), "\n", { plain = true })
  if lines[#lines] == "" then
    table.remove(lines)
  end
  return lines
end

--- Add (or replace) the managed block in the git exclude file.
---@param project_dir string
---@return boolean updated, string? exclude_path
function M.update_git_exclude(project_dir)
  local path, prefix = resolve_git_exclude(project_dir)
  if not path then
    return false, nil
  end

  local lines = remove_managed_block(split_lines(read_file(path) or ""))
  local base = "/" .. (prefix or "") .. "Assets/" .. M.INSTALL_DIR_NAME
  vim.list_extend(lines, {
    M.EXCLUDE_BEGIN,
    base .. "/",
    base .. ".meta",
    M.EXCLUDE_END,
  })
  local ok, err = write_file(path, table.concat(lines, "\n") .. "\n")
  if not ok then
    log.warn("Failed to update %s: %s", path, err or "")
    return false, path
  end
  return true, path
end

--- Remove the managed block from the git exclude file.
---@param project_dir string
---@return boolean updated, string? exclude_path
function M.remove_git_exclude(project_dir)
  local path = resolve_git_exclude(project_dir)
  if not path then
    return false, nil
  end
  local content = read_file(path)
  if not content then
    return false, path
  end
  local before = split_lines(content)
  local after = remove_managed_block(before)
  if #before == #after then
    return false, path
  end
  local text = #after > 0 and (table.concat(after, "\n") .. "\n") or ""
  local ok, err = write_file(path, text)
  if not ok then
    log.warn("Failed to update %s: %s", path, err or "")
    return false, path
  end
  return true, path
end

------------------------------------------------------------------------
-- API
------------------------------------------------------------------------

---@param project_dir? string
---@return string? project_dir, string? err
local function resolve_project_dir(project_dir)
  if not project_dir or project_dir == "" then
    project_dir = require("unity-editor.api").find_project_root(0)
  end
  if not project_dir then
    return nil, "Current buffer is not in a Unity project"
  end
  project_dir = vim.fs.normalize(vim.fn.fnamemodify(project_dir, ":p"))
  project_dir = project_dir:gsub("/$", "")
  if not is_dir(vim.fs.joinpath(project_dir, "Assets")) then
    return nil, string.format("%s is not a Unity project (Assets directory not found)", project_dir)
  end
  return project_dir
end

--- Contents of the deterministic folder meta for `Assets/UnityEditorNvim`.
---@return string
local function folder_meta()
  return table.concat({
    "fileFormatVersion: 2",
    "guid: " .. M.FOLDER_META_GUID,
    "folderAsset: yes",
    "DefaultImporter:",
    "  externalObjects: {}",
    "  userData: ",
    "  assetBundleName: ",
    "  assetBundleVariant: ",
    "",
  }, "\n")
end

---@param ok boolean
---@param message string
---@param silent? boolean
---@return boolean ok, string message
local function report(ok, message, silent)
  if not silent then
    if ok then
      log.info("%s", message)
    else
      log.warn("%s", message)
    end
  end
  return ok, message
end

---@class UnityEditor.installer.InstallOptions
---@field project_dir? string Unity project directory. Defaults to the project of the current buffer.
---@field force? boolean Reinstall even if already installed.
---@field silent? boolean Do not notify the result.

--- Install the bundled Unity Editor package into `<project>/Assets/UnityEditorNvim`.
---@param opts? UnityEditor.installer.InstallOptions
---@return boolean ok, string message
function M.install(opts)
  opts = opts or {}
  local project_dir, err = resolve_project_dir(opts.project_dir)
  if not project_dir then
    return report(false, err --[[@as string]], opts.silent)
  end

  if M.is_upm_installed(project_dir) then
    return report(
      false,
      string.format(
        "%s is already installed via UPM (Packages/manifest.json). "
          .. "Remove it from the Package Manager first to avoid duplicate assembly compile errors in Unity.",
        M.UPM_PACKAGE_NAME
      ),
      opts.silent
    )
  end

  local src = M.source_dir()
  if not is_dir(vim.fs.joinpath(src, "Editor")) then
    return report(false, "Bundled Unity package not found: " .. src, opts.silent)
  end

  local target = M.target_dir(project_dir)
  local version = M.plugin_version() or "unknown"
  if M.is_local_installed(project_dir) and not opts.force then
    local _, installed = M.detect_install_mode(project_dir)
    return report(
      true,
      string.format(
        "UnityEditor.nvim package is already installed (version %s) in %s. Use `:Unity install --force` to reinstall.",
        installed or "unknown",
        target
      ),
      opts.silent
    )
  end

  -- clean install
  if exists(target) then
    vim.fn.delete(target, "rf")
  end

  local ok, copy_err = copy_dir(vim.fs.joinpath(src, "Editor"), vim.fs.joinpath(target, "Editor"))
  if ok then
    ok, copy_err = vim.uv.fs_copyfile(vim.fs.joinpath(src, "Editor.meta"), vim.fs.joinpath(target, "Editor.meta"))
  end
  if ok then
    ok, copy_err = write_file(M.target_meta(project_dir), folder_meta())
  end
  if ok then
    ok, copy_err =
      write_file(vim.fs.joinpath(target, M.VERSION_FILE_NAME), vim.json.encode({ version = version }) .. "\n")
  end
  if not ok then
    return report(false, "Failed to install UnityEditor.nvim package: " .. tostring(copy_err), opts.silent)
  end

  local excluded = M.update_git_exclude(project_dir)
  if not excluded and not opts.silent then
    log.warn("Not inside a git repository (or git is unavailable); skipped updating .git/info/exclude")
  end

  -- let Unity import the updated scripts if the RPC server is already running
  local api = require("unity-editor.api")
  local discovery = require("unity-editor.discovery")
  local needs_focus = false
  if api.is_project_open_in_unity(project_dir) then
    if discovery.load_server_info(project_dir) then
      pcall(api.refresh, project_dir)
    else
      needs_focus = true
    end
  end

  local msg = string.format("Installed UnityEditor.nvim package (version %s) to %s", version, target)
  if needs_focus then
    msg = msg .. " (focus Unity Editor to import the scripts)"
  end
  return report(true, msg, opts.silent)
end

---@class UnityEditor.installer.UninstallOptions
---@field project_dir? string Unity project directory. Defaults to the project of the current buffer.
---@field silent? boolean Do not notify the result.

--- Uninstall the locally installed Unity Editor package.
---@param opts? UnityEditor.installer.UninstallOptions
---@return boolean ok, string message
function M.uninstall(opts)
  opts = opts or {}
  local project_dir, err = resolve_project_dir(opts.project_dir)
  if not project_dir then
    return report(false, err --[[@as string]], opts.silent)
  end

  local target = M.target_dir(project_dir)
  local meta = M.target_meta(project_dir)
  local removed = false
  if exists(target) then
    if vim.fn.delete(target, "rf") ~= 0 then
      return report(false, "Failed to delete " .. target, opts.silent)
    end
    removed = true
  end
  if exists(meta) then
    vim.fn.delete(meta)
    removed = true
  end
  M.remove_git_exclude(project_dir)

  if not removed then
    return report(true, "UnityEditor.nvim package is not installed locally in " .. project_dir, opts.silent)
  end
  return report(true, "Uninstalled UnityEditor.nvim package from " .. target, opts.silent)
end

---@class UnityEditor.installer.Status
---@field project_dir string
---@field install_mode UnityEditor.InstallMode
---@field installed_version? string
---@field plugin_version? string
---@field unity_open boolean
---@field state string

--- Get installation / connection status.
---@param opts? { project_dir?: string, silent?: boolean }
---@return UnityEditor.installer.Status? status, string? err
function M.status(opts)
  opts = opts or {}
  local project_dir, err = resolve_project_dir(opts.project_dir)
  if not project_dir then
    if not opts.silent then
      log.warn("%s", err --[[@as string]])
    end
    return nil, err
  end

  local api = require("unity-editor.api")
  local mode, installed_version = M.detect_install_mode(project_dir)
  local unity_open = api.is_project_open_in_unity(project_dir)
  local state = unity_open and "unity_open" or "unity_closed"
  if unity_open and type(api.state) == "function" then
    local ok, s = pcall(api.state, project_dir)
    if ok and type(s) == "table" then
      local flags = { s.connected and "connected" or "disconnected" }
      for _, flag in ipairs({ "is_playing", "is_compiling", "is_updating" }) do
        if s[flag] then
          flags[#flags + 1] = flag:gsub("^is_", "")
        end
      end
      state = table.concat(flags, ", ")
    elseif ok and type(s) == "string" then
      state = s
    end
  end

  ---@type UnityEditor.installer.Status
  local status = {
    project_dir = project_dir,
    install_mode = mode,
    installed_version = installed_version,
    plugin_version = M.plugin_version(),
    unity_open = unity_open,
    state = state,
  }

  if not opts.silent then
    local lines = {
      "UnityEditor.nvim status",
      "  project:        " .. status.project_dir,
      "  install mode:   " .. status.install_mode,
      "  installed ver:  " .. (status.installed_version or "-"),
      "  plugin ver:     " .. (status.plugin_version or "-"),
      "  unity open:     " .. tostring(status.unity_open),
      "  state:          " .. status.state,
    }
    if mode == "none" then
      lines[#lines + 1] = "  hint: run `:Unity install` to install the Unity Editor package"
    elseif
      mode == "local"
      and status.installed_version
      and status.plugin_version
      and status.installed_version ~= status.plugin_version
    then
      lines[#lines + 1] = "  hint: version mismatch, run `:Unity install --force` to update"
    end
    log.info("%s", table.concat(lines, "\n"))
  end
  return status
end

return M
