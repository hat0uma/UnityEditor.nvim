local M = {
  PROTOCOL_VERSION = 2,
  PACKAGE_VERSION = "0.2.0",
  MAGIC = "UNVM",
  HEADER_SIZE = 8,
  MAX_MESSAGE_SIZE = 4 * 1024 * 1024,
}

---@param envelope table
---@return string
function M.encode_frame(envelope)
  local body = vim.json.encode(envelope)
  local n = #body
  assert(n <= M.MAX_MESSAGE_SIZE, "Message too large")
  return M.MAGIC
    .. string.char(n % 256, math.floor(n / 256) % 256, math.floor(n / 65536) % 256, math.floor(n / 16777216))
    .. body
end

-- JsonUtility expects a JSON object even for parameterless methods.
local function encode_params(params)
  return vim.json.encode(params and next(params) and params or vim.empty_dict())
end

function M.serialize_request(method, params, id)
  return M.encode_frame({ type = "request", method = method, id = id, payload = encode_params(params) })
end

function M.serialize_notification(method, params)
  return M.encode_frame({ type = "notification", method = method, payload = encode_params(params) })
end

---@return integer?, string?
function M.deserialize_header(header)
  if #header ~= M.HEADER_SIZE or header:sub(1, 4) ~= M.MAGIC then
    return nil, "Invalid UNVM header"
  end
  local a, b, c, d = header:byte(5, 8)
  local n = a + 256 * (b + 256 * (c + 256 * d))
  if n == 0 or n > M.MAX_MESSAGE_SIZE then
    return nil, "Invalid frame length"
  end
  return n
end

---@return table?, string?
function M.deserialize_envelope(body)
  local ok, msg = pcall(vim.json.decode, body)
  if not ok or type(msg) ~= "table" then
    return nil, "Invalid envelope"
  end
  if msg.type == "response" then
    if type(msg.ok) ~= "boolean" then
      return nil, "Missing response status"
    end
  elseif msg.type == "notification" or msg.type == "request" then
    if type(msg.method) ~= "string" then
      return nil, "Missing method"
    end
  else
    return nil, "Unknown envelope type"
  end
  if msg.type ~= "notification" and type(msg.id) ~= "number" then
    return nil, "Invalid request id"
  end
  msg.data = nil
  if msg.payload ~= nil and msg.payload ~= "" and msg.payload ~= vim.NIL then
    if type(msg.payload) ~= "string" then
      return nil, "Invalid payload"
    end
    local valid, data = pcall(vim.json.decode, msg.payload)
    if not valid then
      return nil, "Invalid payload JSON"
    end
    msg.data = data
  end
  return msg
end

---@class UnityEditor.FrameDecoder
local FrameDecoder = {}
FrameDecoder.__index = FrameDecoder
M.FrameDecoder = FrameDecoder

function FrameDecoder.new()
  return setmetatable({ parts = {}, remaining = M.HEADER_SIZE, header = true }, FrameDecoder)
end

---Accumulate fragments and concatenate only once per complete header or body.
---@param chunk string
---@return table[]?, string?
function FrameDecoder:push(chunk)
  local messages, pos = {}, 1
  while pos <= #chunk do
    local count = math.min(self.remaining, #chunk - pos + 1)
    self.parts[#self.parts + 1] = chunk:sub(pos, pos + count - 1)
    pos = pos + count
    self.remaining = self.remaining - count
    if self.remaining == 0 then
      local bytes = table.concat(self.parts)
      self.parts = {}
      if self.header then
        local length, err = M.deserialize_header(bytes)
        if not length then
          return nil, err
        end
        self.remaining = length
      else
        local msg, err = M.deserialize_envelope(bytes)
        if not msg then
          return nil, err
        end
        messages[#messages + 1] = msg
        self.remaining = M.HEADER_SIZE
      end
      self.header = not self.header
    end
  end
  return messages
end

return M
