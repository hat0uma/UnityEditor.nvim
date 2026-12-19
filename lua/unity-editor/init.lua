--- @class UnityEditor.api
local M = {}

--- Projects already handled by auto-connect
---@type table<string, boolean>
local auto_connected = {}

--- Check the locally installed Unity package version, and warn or update it.
---@param project_root string
---@param auto_update boolean
local function check_installed_version(project_root, auto_update)
  local installer = require("unity-editor.installer")
  local mode, installed = installer.detect_install_mode(project_root)
  local bundled = installer.plugin_version()
  if mode ~= "local" or not bundled or installed == bundled then
    return
  end

  if auto_update then
    installer.install({ project_dir = project_root, force = true })
  else
    require("unity-editor.log").warn(
      "UnityEditor.nvim Unity package version mismatch (installed: %s, plugin: %s). Run `:Unity install --force` to update.",
      installed or "unknown",
      bundled
    )
  end
end

--- Try to connect to the running Unity Editor for the buffer.
---@param bufnr integer
local function try_auto_connect(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) or vim.bo[bufnr].buftype ~= "" then
    return
  end
  if vim.api.nvim_buf_get_name(bufnr) == "" then
    return
  end

  local api = require("unity-editor.api")
  local ok, project_root = pcall(api.find_project_root, bufnr)
  if not ok or not project_root then
    return
  end
  local key = vim.fs.normalize(project_root)
  if auto_connected[key] or not api.is_project_open_in_unity(project_root) then
    return
  end
  auto_connected[key] = true

  local config = require("unity-editor.config").get()
  pcall(check_installed_version, project_root, config.auto_update == true)

  -- connect silently (no noisy errors if the connection fails)
  local client = api.get_client({ project_dir = project_root })
  if client and type(client.connect) == "function" then
    pcall(client.connect, client)
  end
end

--- Setup auto-connect autocmds
local function setup_auto_connect()
  local group = vim.api.nvim_create_augroup("unity-editor-auto-connect", { clear = true })
  vim.api.nvim_create_autocmd({ "BufEnter", "FileType" }, {
    group = group,
    callback = function(ev)
      vim.schedule(function()
        try_auto_connect(ev.buf)
      end)
    end,
  })
end

---Setup
---@param opts? UnityEditor.Config
function M.setup(opts)
  -- setup commands
  require("unity-editor.commands").setup()

  -- setup config
  local config = require("unity-editor.config")
  opts = config.setup(opts)

  -- enable auto-refresh
  if config.get_autorefresh().enabled then
    require("unity-editor.autorefresh").enable()
  end

  -- auto-connect
  if opts.auto_connect then
    auto_connected = {}
    setup_auto_connect()
  else
    pcall(vim.api.nvim_del_augroup_by_name, "unity-editor-auto-connect")
  end

  -- snacks.picker source
  require("unity-editor.integrations.snacks").register()
end

return setmetatable(M, {
  __index = function(_, k)
    return require("unity-editor.api")[k]
  end,
})
