local protocol = require("unity-editor.protocol")
local M = {}
local uv, join = vim.uv, vim.fs.joinpath
local system = uv.os_uname().sysname

function M.get_instances_dir()
  local override = vim.env.UNITY_EDITOR_NVIM_RUNTIME_DIR
  if override and override ~= "" then
    return join(override, "instances")
  end
  if system:match("Windows") then
    return join(vim.env.LOCALAPPDATA or "", "UnityEditorNvim", "instances")
  end
  if system == "Darwin" then
    return join(uv.os_homedir(), "Library", "Caches", "UnityEditorNvim", "instances")
  end
  local runtime = vim.env.XDG_RUNTIME_DIR
  if runtime and runtime ~= "" then
    return join(runtime, "unity-editor-nvim", "instances")
  end
  return join("/tmp", "unity-editor-nvim-" .. tostring(uv.getuid()), "instances")
end

local function valid_pid(pid)
  return type(pid) == "number" and pid > 0 and pid <= 2147483647 and pid % 1 == 0
end

---@return boolean
function M.is_process_alive(pid)
  if not valid_pid(pid) then
    return false
  end
  local ok, err, code = uv.kill(pid, 0)
  return not not ok or code == "EPERM" or (err or ""):match("^EPERM") ~= nil
end

local function read_json(path)
  local file, err = uv.fs_open(path, "r", 0)
  if not file then
    return nil, err
  end
  local bytes = uv.fs_read(file, 65537, 0)
  uv.fs_close(file)
  if not bytes or #bytes > 65536 then
    return nil, "Invalid file size: " .. path
  end
  local ok, obj = pcall(vim.json.decode, (bytes:gsub("^\239\187\191", "")))
  if not ok or type(obj) ~= "table" then
    return nil, "Invalid JSON: " .. path
  end
  return obj
end

---@class UnityEditor.EditorInstance
---@field process_id integer
---@field version? string
---@field app_path? string
---@field app_contents_path? string

---@return UnityEditor.EditorInstance?, string?
function M.load_editor_instance(project_dir)
  local instance, err = read_json(join(project_dir, "Library", "EditorInstance.json"))
  if not instance then
    return nil, err
  end
  if not valid_pid(instance.process_id) then
    return nil, "Invalid EditorInstance process_id"
  end
  for _, key in ipairs({ "version", "app_path", "app_contents_path" }) do
    if instance[key] ~= nil and type(instance[key]) ~= "string" then
      return nil, "Invalid EditorInstance " .. key
    end
  end
  return instance
end

function M.is_project_open(project_dir)
  local instance = M.load_editor_instance(project_dir)
  return instance ~= nil and M.is_process_alive(instance.process_id)
end

local function normalized(path)
  local full = vim.fs.normalize(vim.fn.fnamemodify(path, ":p"), { expand_env = false })
  return system:match("Windows") and full:lower() or full
end

---@class UnityEditor.ServerInfo
---@field pid integer
---@field port integer
---@field token string
---@field protocol_version integer
---@field package_version? string
---@field project_dir? string

---@return UnityEditor.ServerInfo?, string?
function M.load_server_info(project_dir)
  local instance, err = M.load_editor_instance(project_dir)
  if not instance then
    return nil, err
  end
  local pid = instance.process_id
  if not M.is_process_alive(pid) then
    return nil, "Unity process is not running"
  end
  local info, reason = read_json(join(M.get_instances_dir(), string.format("unity-%d.json", pid)))
  if not info then
    return nil, reason
  end
  if info.pid ~= pid then
    return nil, "Unity PID mismatch"
  end
  if info.protocol_version ~= protocol.PROTOCOL_VERSION then
    return nil, "Unity protocol version mismatch"
  end
  if type(info.port) ~= "number" or info.port % 1 ~= 0 or info.port < 1 or info.port > 65535 then
    return nil, "Invalid Unity port"
  end
  if type(info.token) ~= "string" or #info.token ~= 64 or not info.token:match("^%x+$") then
    return nil, "Invalid Unity token"
  end
  if
    info.project_dir ~= nil
    and (
      type(info.project_dir) ~= "string"
      or info.project_dir == ""
      or normalized(info.project_dir) ~= normalized(project_dir)
    )
  then
    return nil, "Unity project mismatch"
  end
  return info
end

return M
