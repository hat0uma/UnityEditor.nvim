local Client = require("unity-editor.client")
local api = require("unity-editor.api")
local log = require("unity-editor.log")
local protocol = require("unity-editor.protocol")
local join = vim.fs.joinpath
local pid = vim.uv.os_getpid()
local token = string.rep("b", 64)

local function wait(predicate)
  assert.is_true(vim.wait(2500, predicate, 10))
end

local function response(id, data, err)
  return protocol.encode_frame({
    type = "response",
    id = id,
    ok = not err,
    payload = vim.json.encode(data or {}),
    error_message = err,
    error_code = err and -1 or 0,
  })
end

describe("TCP Unity client", function()
  local original_info = log.info
  local compiling
  local root, original, server, peer, client, requests, info
  local function publish()
    vim.fn.writefile({ vim.json.encode(info) }, join(root, "instances", "unity-" .. pid .. ".json"))
  end
  local function start()
    server = assert(vim.uv.new_tcp())
    assert(server:bind("127.0.0.1", 0))
    info.port = server:getsockname().port
    publish()
    assert(server:listen(8, function()
      local socket = assert(vim.uv.new_tcp())
      assert(server:accept(socket))
      peer = socket
      local decoder = protocol.FrameDecoder.new()
      socket:read_start(function(_, chunk)
        if not chunk then
          return
        end
        for _, msg in ipairs(assert(decoder:push(chunk))) do
          requests[#requests + 1] = msg
          if msg.method == "hello" then
            if msg.data.token ~= token then
              socket:write(response(msg.id, nil, "Unauthorized"))
            else
              socket:write(
                response(msg.id, { package_version = "0.2.0", unity_version = "6000", is_compiling = compiling })
              )
            end
          elseif msg.method == "get_logs" then
            socket:write(response(msg.id, nil, "Logs unavailable"))
          end
        end
      end)
    end))
  end
  local function stop()
    server:close()
    if peer then
      peer:close()
      peer = nil
    end
  end
  before_each(function()
    original = vim.env.UNITY_EDITOR_NVIM_RUNTIME_DIR
    root = vim.fn.tempname()
    vim.env.UNITY_EDITOR_NVIM_RUNTIME_DIR = root
    vim.fn.mkdir(join(root, "Library"), "p")
    vim.fn.mkdir(join(root, "instances"), "p")
    vim.fn.writefile({ vim.json.encode({ process_id = pid }) }, join(root, "Library", "EditorInstance.json"))
    compiling = true
    requests = {}
    info = { pid = pid, protocol_version = 2, package_version = "0.2.0", project_dir = root, token = token }
    client = Client:new(root)
    start()
  end)
  after_each(function()
    log.info = original_info
    api.disconnect(root)
    client:disconnect()
    stop()
    vim.env.UNITY_EDITOR_NVIM_RUNTIME_DIR = original
    vim.fn.delete(root, "rf")
  end)
  local function connect()
    assert(client:connect())
    wait(function()
      return client:is_connected()
    end)
  end
  it("authenticates with the discovered token and records state", function()
    connect()
    assert.same(
      { protocol_version = 2, client_pid = pid, token = token, servername = vim.v.servername },
      requests[1].data
    )
    assert.is_true(client:get_state().is_compiling)
    assert.equals("6000", client:get_state().unity_version)
  end)
  it("fails queued work on authentication rejection", function()
    info.token = string.rep("c", 64)
    publish()
    local failure
    client:request("refresh", nil, function(_, err)
      failure = err
    end)
    wait(function()
      return failure ~= nil
    end)
    assert.is_false(client._refreshing)
    assert.is_nil(client._refresh_timer)
    assert.equals("Unauthorized", failure)
    assert.equals(1, #requests)
    assert.is_false(client:is_connected())
  end)
  local idle = protocol.serialize_notification("state_changed", { is_compiling = false })
  local completed = protocol.serialize_notification("refresh_completed", { ok = true })

  local function begin_refresh()
    connect()
    peer:write(idle)
    wait(function()
      return not client:get_state().is_compiling
    end)
    client:request("refresh", {})
    wait(function()
      return #requests == 2
    end)
    assert.equals("refresh", requests[2].method)
  end

  it("coalesces repeated saves and only logs the final completion", function()
    begin_refresh()
    local logs, results = {}, {}
    log.info = function(message)
      table.insert(logs, message)
    end
    for _ = 1, 3 do
      client:request("refresh", {}, function(data, err)
        table.insert(results, err or data)
      end)
    end
    wait(function()
      return #results == 3
    end)
    for _, result in ipairs(results) do
      assert.same({ accepted = true, coalesced = true }, result)
    end
    assert.equals(2, #requests)
    peer:write(response(requests[2].id, { accepted = true }) .. completed)
    wait(function()
      return #requests >= 3
    end)
    assert.equals("refresh", requests[3].method)
    assert.equals(0, #logs)
    peer:write(response(requests[3].id, { accepted = true }) .. completed)
    wait(function()
      return #logs > 0
    end)
    assert.equals(1, #logs)
    assert.equals(3, #requests)
    assert.is_nil(client._refresh_timer)
  end)

  it("defers saves across a reload that interrupts the refresh acknowledgement", function()
    begin_refresh()
    stop()
    vim.fn.delete(join(root, "instances", "unity-" .. pid .. ".json"))
    wait(function()
      return not client:is_connected()
    end)
    local result
    client:request("refresh", {}, function(data, err)
      result = err or data
    end)
    wait(function()
      return result ~= nil
    end)
    assert.same({ accepted = true, coalesced = true }, result)
    assert.is_true(client._refreshing)
    start()
    wait(function()
      return client:is_connected()
    end)
    assert.equals(3, #requests)
    peer:write(idle .. completed)
    wait(function()
      return #requests >= 4
    end)
    assert.equals("refresh", requests[4].method)
    peer:write(response(requests[4].id, { accepted = true }) .. completed)
    wait(function()
      return not client._refreshing
    end)
    assert.equals(4, #requests)
  end)

  it("flushes saves when an unrelated compile ends", function()
    connect()
    client:request("refresh", {})
    assert.is_true(client._pending_refresh)
    peer:write(idle)
    wait(function()
      return #requests == 2
    end)
    assert.equals("refresh", requests[2].method)
    peer:write(response(requests[2].id, { accepted = true }) .. completed)
    wait(function()
      return not client._refreshing
    end)
  end)
  it("flushes a pending save when the reconnect handshake reports idle", function()
    connect()
    client:request("refresh", {})
    stop()
    wait(function()
      return not client:is_connected()
    end)
    compiling = false
    start()
    wait(function()
      return #requests >= 3
    end)
    assert.equals("hello", requests[2].method)
    assert.equals("refresh", requests[3].method)
    peer:write(response(requests[3].id, { accepted = true }) .. completed)
    wait(function()
      return not client._refreshing
    end)
    assert.is_false(client._pending_refresh)
  end)

  it("matches concurrent requests answered in reverse order", function()
    local results = {}
    for i = 1, 2 do
      client:request("test", { index = i }, function(data)
        results[i] = data.index
      end)
    end
    wait(function()
      return #requests == 3
    end)
    peer:write(response(requests[3].id, requests[3].data) .. response(requests[2].id, requests[2].data))
    wait(function()
      return results[1] and results[2] ~= nil
    end)
    assert.same({ 1, 2 }, results)
  end)
  it("opens escaped filenames and positions the cursor", function()
    connect()
    local path = join(root, "A #100% [test].cs")
    vim.fn.writefile({ "first", "second" }, path)
    peer:write(protocol.serialize_notification("open_file", { file = path, line = 2, column = 3 }))
    wait(function()
      return vim.fs.normalize(vim.api.nvim_buf_get_name(0)) == vim.fs.normalize(path)
    end)
    assert.same({ 2, 2 }, vim.api.nvim_win_get_cursor(0))
    vim.api.nvim_buf_delete(0, { force = true })
  end)
  it("applies state changes", function()
    connect()
    peer:write(protocol.serialize_notification("state_changed", { is_playing = true, is_compiling = false }))
    wait(function()
      return client:get_state().is_playing
    end)
    assert.is_false(client:get_state().is_compiling)
  end)
  it("expires requests without closing the session", function()
    connect()
    local failure
    client:request("slow", nil, function(_, err)
      failure = err
    end, { timeout_ms = 50 })
    wait(function()
      return failure ~= nil
    end)
    assert.matches("timeout", failure)
    assert.is_true(client:is_connected())
  end)
  it("fails in-flight work and rediscovers Unity after restart", function()
    connect()
    local failures = {}
    client:request("slow", nil, function(_, err)
      table.insert(failures, err)
    end)
    wait(function()
      return #requests == 2
    end)
    stop()
    wait(function()
      return #failures == 1
    end)
    start()
    wait(function()
      return client:is_connected()
    end)
    assert.equals("hello", requests[3].method)
    assert.equals(1, #failures)
    client:disconnect()
    vim.wait(400, function()
      return client:is_connected()
    end)
    assert.equals(3, #requests)
  end)
  it("delivers both discovery and RPC errors to log handlers", function()
    local failures = {}
    local function collect(_, err)
      failures[#failures + 1] = err
    end
    api.logs(join(root, "missing"), collect)
    api.logs(root, { limit = 500, severities = { "error" } }, collect)
    wait(function()
      return #failures == 2
    end)
    assert.equals("Logs unavailable", failures[2])
    assert.equals(500, requests[2].data.limit)
  end)
end)
