local M = {}

M.LOG_FILE_PATH = vim.fs.joinpath(vim.fn.stdpath("log"), "unity-editor.log")

---@class UnityEditor.Config.AutoRefresh
---@field enabled? boolean Enable auto-refresh. (default: true)
---@field debounce_ms? integer Debounce time in milliseconds. (default: 300)
---@field extensions? string[] File extensions that trigger refresh. (default: { "cs", "asmdef", "asmref" })

---@class UnityEditor.Config.AutoRefresh.Normalized
---@field enabled boolean
---@field debounce_ms integer
---@field extensions string[]

---@type UnityEditor.Config.AutoRefresh.Normalized
local autorefresh_defaults = {
  enabled = true,
  debounce_ms = 300,
  extensions = { "cs", "asmdef", "asmref" },
}

---@class UnityEditor.Config
local defaults = {
  --- Refresh Unity asset database when saving files.
  --- `true`/`false`, or a table. see `UnityEditor.Config.AutoRefresh`.
  ---@type boolean|UnityEditor.Config.AutoRefresh
  autorefresh = true,

  --- Automatically connect to the running Unity Editor when opening a buffer in a Unity project.
  auto_connect = true,

  --- When a version mismatch of the Unity package is detected on connect,
  --- update the local install automatically (`true`) or just warn (`false`).
  auto_update = false,

  --- @class UnityEditor.Config.OpenFile
  open_file = {
    --- Focus Neovim when Unity requests to open a file.
    focus = true,
  },

  --- @class UnityEditor.Config.Log
  log = {
    --- The log levels to print. see `vim.log.levels`.
    print_level = vim.log.levels.INFO,

    --- The log levels to write to the log file. see `vim.log.levels`.
    file_level = vim.log.levels.DEBUG,

    --- The maximum size of the log file in bytes.
    --- If 0, it does not output.
    max_file_size = 1 * 1024 * 1024,

    --- The maximum number of log files to keep.
    max_backups = 3,
  },
}

--- Setup log handlers
---@param opts UnityEditor.Config
local function setup_logs(opts)
  local log = require("unity-editor.log")
  local logger = log.new_logger()
  logger.add_notify_handler(opts.log.print_level, { title = "unity-editor" })
  logger.add_file_handler(opts.log.file_level, {
    file_path = M.LOG_FILE_PATH,
    max_backups = opts.log.max_backups,
    max_file_size = opts.log.max_file_size,
  })
  log.set_default(logger)
end

---@type UnityEditor.Config
local options

--- Setup config
---@param opts? UnityEditor.Config
---@return UnityEditor.Config
function M.setup(opts)
  ---@type UnityEditor.Config
  options = vim.tbl_deep_extend("force", {}, defaults, opts or {})
  setup_logs(options)
  return options
end

--- Get config
---@param opts? UnityEditor.Config
---@return UnityEditor.Config
function M.get(opts)
  if not options then
    M.setup()
  end
  return vim.tbl_deep_extend("force", options, opts or {})
end

--- Get normalized auto-refresh config.
--- Accepts both `autorefresh = boolean` and `autorefresh = { ... }`.
---@return UnityEditor.Config.AutoRefresh.Normalized
function M.get_autorefresh()
  local value = M.get().autorefresh
  local ret = vim.deepcopy(autorefresh_defaults)
  if type(value) == "boolean" then
    ret.enabled = value
  elseif type(value) == "table" then
    if value.enabled ~= nil then
      ret.enabled = value.enabled == true
    end
    if type(value.debounce_ms) == "number" and value.debounce_ms >= 0 then
      ret.debounce_ms = math.floor(value.debounce_ms)
    end
    if type(value.extensions) == "table" then
      ret.extensions = {}
      for _, ext in ipairs(value.extensions) do
        if type(ext) == "string" then
          ret.extensions[#ret.extensions + 1] = ext:gsub("^%.", ""):lower()
        end
      end
    end
  end
  return ret
end

return M
