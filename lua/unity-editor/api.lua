local Client = require("unity-editor.client")
local discovery = require("unity-editor.discovery")
local log = require("unity-editor.log")

---@class UnityEditor.api
local M = {}

--- @type table<string,UnityEditor.Client>
local clients = {}

local is_windows = vim.uv.os_uname().sysname:match("Windows") ~= nil

local function normalize_project_dir(path)
  return vim.fs.normalize(vim.fn.fnamemodify(path, ":p"), { expand_env = false })
end

local function project_key(path)
  local normalized = normalize_project_dir(path)
  return is_windows and normalized:lower() or normalized
end

--- Get client
---@param opts { project_dir?: string, bufnr?:integer }
---@return UnityEditor.Client? client, string? reason
function M.get_client(opts)
  -- if project_dir is not specified, find project root from buffer
  opts = opts or {}
  local project_dir = opts.project_dir
  if not project_dir then
    project_dir = M.find_project_root(opts.bufnr or vim.api.nvim_get_current_buf())
  end

  -- if project_dir is still not found, exit
  if not project_dir then
    return nil, "Current buffer is not in Unity project"
  end

  -- if project is not open in Unity Editor, exit
  if not M.is_project_open_in_unity(project_dir) then
    return nil, "This project is not open in Unity Editor"
  end

  local normalized = normalize_project_dir(project_dir)
  local key = project_key(normalized)
  local client = clients[key]
  if not client then
    client = Client:new(normalized)
    clients[key] = client
  end

  return client
end

---@param project_dir? string
---@return boolean
function M.connect(project_dir)
  local client, err = M.get_client({ project_dir = project_dir })
  if client then
    local ok, reason = client:connect()
    if ok then
      return true
    end
    err = reason
  end
  log.warn("%s", err)
  return false
end

function M.disconnect(project_dir)
  local root = project_dir or M.find_project_root(0)
  if not root then
    return
  end
  local key = project_key(root)
  if clients[key] then
    clients[key]:disconnect()
    clients[key] = nil
  end
end

function M.state(project_dir)
  local client = M.get_client({ project_dir = project_dir })
  if client then
    return client:get_state()
  end
  return { connected = false, is_playing = false, is_compiling = false, is_updating = false }
end

M.get_state = M.state

local function request(project_dir, method, params, callback)
  local client, err = M.get_client({ project_dir = project_dir })
  if not client then
    if callback then
      vim.schedule(function()
        callback(nil, err)
      end)
    else
      log.warn("%s", err)
    end
    return false
  end
  client:request(method, params, callback)
  return true
end

for _, method in ipairs({
  "refresh",
  "generate_sln",
  "playmode_enter",
  "playmode_exit",
  "playmode_toggle",
  "playmode_pause",
  "clear_logs",
}) do
  M[method] = function(project_dir)
    return request(project_dir, method, {})
  end
end

function M.is_project_open_in_unity(project_root)
  return discovery.is_project_open(project_root)
end

---@param bufnr integer
---@return string?
function M.find_project_root(bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name == "" then
    return nil
  end
  for root in vim.fs.parents(name) do
    local assets = vim.uv.fs_stat(vim.fs.joinpath(root, "Assets"))
    if assets and assets.type == "directory" then
      local version = vim.uv.fs_stat(vim.fs.joinpath(root, "ProjectSettings", "ProjectVersion.txt"))
      if version and version.type == "file" then
        return root
      end
    end
  end
end

---@class UnityEditor.LogEntry
---@field file string
---@field line integer
---@field column integer
---@field message string
---@field details string
---@field severity "error" | "warning" | "info"

---@class UnityEditor.LogsResponse
---@field items UnityEditor.LogEntry[]

--- Send logs to quickfix
---@param response UnityEditor.LogsResponse
local function send_to_qflist(response)
  local severity_map = {
    ["error"] = "E",
    ["warning"] = "W",
    ["info"] = "I",
  }

  local qf_items = {} ---@type vim.quickfix.entry[]
  for _, item in ipairs(response.items or {}) do
    qf_items[#qf_items + 1] = {
      filename = item.file,
      lnum = item.line,
      col = item.column,
      text = item.message,
      type = severity_map[item.severity],
    }
  end

  vim.fn.setqflist({}, " ", { title = "Unity Log", items = qf_items })
  if #qf_items > 0 then
    vim.cmd("copen")
  else
    vim.notify("No logs found", vim.log.levels.INFO)
  end
end

---@alias UnityEditor.LogHandler fun(response?:UnityEditor.LogsResponse,err?:string)
---@param project_dir? string
---@param opts_or_handler? UnityEditor.LogHandler|{limit?:integer,severities?:string[]}
---@param handler? UnityEditor.LogHandler
function M.logs(project_dir, opts_or_handler, handler)
  if type(opts_or_handler) == "function" then
    handler = opts_or_handler
    opts_or_handler = nil
  end
  return request(project_dir, "get_logs", opts_or_handler, function(data, err)
    if not err and type(data) ~= "table" then
      err = "Invalid logs response"
    end
    if err then
      if handler then
        return handler(nil, err)
      end
      return log.error("Failed to get logs: %s", err)
    end
    return (handler or send_to_qflist)(data)
  end)
end

for _, method in ipairs({ "install", "uninstall", "status" }) do
  M[method] = function(...)
    return require("unity-editor.installer")[method](...)
  end
end

M.autorefresh = require("unity-editor.autorefresh")

return M
