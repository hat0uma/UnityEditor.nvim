local discovery = require("unity-editor.discovery")
local log = require("unity-editor.log")
local protocol = require("unity-editor.protocol")

---@class UnityEditor.Client
---@field _project_dir string
---@field _socket? uv.uv_tcp_t
---@field _retry? uv.uv_timer_t
---@field _deadline? uv.uv_timer_t
---@field _pending table<integer,table>
---@field _state table
local Client = {}
Client.__index = Client

local function idle()
  return { connected = false, is_playing = false, is_compiling = false, is_updating = false }
end

---@param project_dir string
---@return UnityEditor.Client
function Client:new(project_dir)
  return setmetatable(
    { _project_dir = project_dir, _pending = {}, _queue = {}, _state = idle(), _id = 0, _attempt = 0 },
    self
  )
end

function Client:get_state()
  return vim.deepcopy(self._state)
end

function Client:is_connected()
  return self._state.connected
end

function Client:_emit(event, data)
  local args = vim.tbl_extend("force", {}, data or {}, { project_dir = self._project_dir })
  vim.schedule(function()
    vim.api.nvim_exec_autocmds("User", { pattern = "UnityEditor" .. event, data = args })
  end)
end

local function close(handle)
  if handle and not handle:is_closing() then
    handle:close()
  end
end

function Client:_finish(id, data, err)
  local item = self._pending[id]
  if not item then
    return
  end
  self._pending[id] = nil
  close(item.timer)
  self:_emit("RequestFinished", { method = item.method })
  vim.schedule(function()
    item.callback(data, err)
  end)
end

function Client:_reset(err, retry)
  close(self._socket)
  close(self._deadline)
  close(self._retry)
  self._socket, self._deadline, self._retry = nil, nil, nil
  self._queue = {}
  for id in pairs(self._pending) do
    self:_finish(id, nil, err)
  end
  if self:is_connected() then
    self:_emit("Disconnected", { reason = err })
  end
  self._state = idle()
  if retry and self._attempt < 20 and discovery.is_project_open(self._project_dir) then
    local delay = math.min(300 * 2 ^ self._attempt, 3000)
    self._attempt = self._attempt + 1
    local timer
    timer = vim.defer_fn(function()
      if self._retry ~= timer then
        return
      end
      self._retry = nil
      if discovery.is_project_open(self._project_dir) then
        self:connect()
      end
    end, delay)
    self._retry = timer
  end
end

function Client:disconnect()
  self:_reset("Disconnected", false)
  self._attempt = 0
end

function Client:_write(frame)
  local socket = self._socket
  local ok, err = socket:write(
    frame,
    vim.schedule_wrap(function(reason)
      if reason and self._socket == socket then
        self:_reset(reason, true)
      end
    end)
  )
  if not ok then
    self:_reset(err, true)
  end
end

local function report(_, err)
  if err then
    log.error("Unity request failed: %s", err)
  end
end

---@param method string
---@param params? table
---@param callback? fun(data?:any,err?:string)
---@param opts? {timeout_ms?:integer}
function Client:request(method, params, callback, opts)
  self._id = self._id + 1
  local id = self._id
  local item = { method = method, callback = callback or report }
  self._pending[id] = item
  self:_emit("RequestStarted", { method = method })
  local ok, frame = pcall(protocol.serialize_request, method, params, id)
  if not ok then
    return self:_finish(id, nil, tostring(frame))
  end
  item.timer = vim.defer_fn(function()
    self:_finish(id, nil, "Request timeout: " .. method)
  end, (opts and opts.timeout_ms) or 10000)
  if self:is_connected() then
    self:_write(frame)
  else
    item.frame = frame
    self._queue[#self._queue + 1] = id
    self:connect()
  end
end

function Client:_update(data)
  for _, key in ipairs({ "is_playing", "is_compiling", "is_updating" }) do
    if type(data[key]) == "boolean" then
      self._state[key] = data[key]
    end
  end
end

function Client:_notify(method, data)
  if type(data) ~= "table" then
    return
  end
  if method == "open_file" then
    if type(data.file) ~= "string" or data.file == "" or data.file:find("[%z\r\n]") then
      return
    end
    vim.schedule(function()
      local ok, err = pcall(vim.cmd.edit, vim.fn.fnameescape(data.file))
      if not ok then
        return log.warn("Cannot open Unity file: %s", err)
      end
      pcall(
        vim.api.nvim_win_set_cursor,
        0,
        { math.max(1, tonumber(data.line) or 1), math.max(0, (tonumber(data.column) or 1) - 1) }
      )
      self:_emit("FileOpened", data)
    end)
  elseif method == "state_changed" then
    self:_update(data)
    self:_emit("StateChanged", data)
  elseif method == "refresh_completed" then
    local write = data.ok and log.info or log.warn
    write("Unity refresh completed (%s errors, %s warnings)", data.error_count or 0, data.warning_count or 0)
    self:_emit("RefreshCompleted", data)
  elseif method == "sln_generated" then
    log.info("Unity solution generation completed (ok=%s)", tostring(data.ok))
    self:_emit("SlnGenerated", data)
  end
end

function Client:_receive(msg)
  if msg.type == "notification" and self:is_connected() then
    return self:_notify(msg.method, msg.data)
  end
  if msg.type ~= "response" then
    return
  end
  local err
  if not msg.ok then
    err = type(msg.error_message) == "string" and msg.error_message or "Unity RPC error " .. tostring(msg.error_code)
  end
  if self:is_connected() then
    if err then
      return self:_finish(msg.id, nil, err)
    end
    return self:_finish(msg.id, msg.data)
  end
  if msg.id ~= self._hello then
    return
  end
  if err or type(msg.data) ~= "table" then
    err = err or "Invalid Unity hello"
    self:_reset(err, false)
    log.warn("Unity handshake failed: %s", err)
    return
  end
  close(self._deadline)
  self._deadline = nil
  self._attempt = 0
  local state = msg.data.state or msg.data
  if type(state) ~= "table" then
    return self:_reset("Invalid Unity state", false)
  end
  self:_update(state)
  self._state.connected = true
  self._state.unity_version = msg.data.unity_version or state.unity_version
  self._state.package_version = msg.data.package_version or state.package_version or self._version
  self:_emit("Connected", self:get_state())
  local queue = self._queue
  self._queue = {}
  for _, id in ipairs(queue) do
    local item = self._pending[id]
    if item then
      self:_write(item.frame)
      item.frame = nil
    end
  end
  local version = self._state.package_version
  if version and version ~= protocol.PACKAGE_VERSION then
    if require("unity-editor.config").get().auto_update then
      local installer = require("unity-editor.installer")
      local mode, installed = installer.detect_install_mode(self._project_dir)
      if mode == "local" and installed ~= protocol.PACKAGE_VERSION then
        installer.install({ project_dir = self._project_dir, force = true })
        return
      end
    end
    log.warn("Unity package %s differs from expected %s", version, protocol.PACKAGE_VERSION)
  end
end

---All socket callbacks run on the main loop and ignore obsolete connections.
---@return boolean, string?
function Client:connect()
  if self._socket then
    return true
  end
  close(self._retry)
  self._retry = nil
  local info, err = discovery.load_server_info(self._project_dir)
  if not info then
    self:_reset(err, true)
    return false, err
  end
  local socket, reason = vim.uv.new_tcp()
  if not socket then
    self:_reset(reason, true)
    return false, reason
  end
  self._socket = socket
  self._version = info.package_version
  self._id = self._id + 1
  self._hello = self._id
  self._deadline = vim.defer_fn(function()
    if self._socket == socket and not self:is_connected() then
      self:_reset("Unity handshake timeout", true)
    end
  end, 3000)
  local decoder = protocol.FrameDecoder.new()
  local function read(read_err, chunk)
    if self._socket ~= socket then
      return
    end
    if not chunk or read_err then
      return self:_reset(read_err or "Unity connection closed", true)
    end
    local messages, decode_err = decoder:push(chunk)
    if not messages then
      return self:_reset(decode_err, true)
    end
    for _, msg in ipairs(messages) do
      if self._socket ~= socket then
        return
      end
      self:_receive(msg)
    end
  end
  local started, connect_err = socket:connect(
    "127.0.0.1",
    info.port,
    vim.schedule_wrap(function(failure)
      if self._socket ~= socket then
        return
      end
      if failure then
        return self:_reset(failure, true)
      end
      local reading, read_err = socket:read_start(vim.schedule_wrap(read))
      if not reading then
        return self:_reset(read_err, true)
      end
      self:_write(protocol.serialize_request("hello", {
        protocol_version = protocol.PROTOCOL_VERSION,
        token = info.token,
        client_pid = vim.uv.os_getpid(),
        servername = vim.v.servername,
      }, self._hello))
    end)
  )
  if not started then
    self:_reset(connect_err, true)
    return false, connect_err
  end
  return true
end

return Client
