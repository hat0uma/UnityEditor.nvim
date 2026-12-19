local protocol = require("unity-editor.protocol")

describe("UNVM v2", function()
  it("sends empty parameters as a JSON object for Unity JsonUtility", function()
    assert.equals("{}", vim.json.decode(protocol.serialize_request("refresh", nil, 1):sub(9)).payload)
    assert.equals("{}", vim.json.decode(protocol.serialize_request("playmode_pause", {}, 2):sub(9)).payload)
  end)

  it("encodes byte lengths and nested JSON", function()
    local frame = protocol.serialize_request("test", { name = string.rep("文", 100) }, 17)
    local n = #frame - 8
    assert.equals("UNVM" .. string.char(n % 256, math.floor(n / 256), 0, 0), frame:sub(1, 8))
    local msg = vim.json.decode(frame:sub(9))
    assert.equals("request", msg.type)
    assert.equals(17, msg.id)
    assert.equals(string.rep("文", 100), vim.json.decode(msg.payload).name)
  end)

  it("handles partial headers and coalesced messages", function()
    local decoder = protocol.FrameDecoder.new()
    local frame = protocol.serialize_notification("test", { x = 1 })
    for i = 1, #frame - 1 do
      assert.same({}, decoder:push(frame:sub(i, i)))
    end
    local messages = decoder:push(frame:sub(-1) .. frame .. frame)
    assert.equals(3, #messages)
    assert.equals(1, messages[3].data.x)
  end)

  it("validates unsigned lengths and rejects malformed JSON", function()
    assert.equals(4194304, protocol.deserialize_header("UNVM" .. string.char(0, 0, 64, 0)))
    for _, header in ipairs({
      "bad",
      "FAIL1234",
      "UNVM" .. string.char(1, 0, 64, 0),
      "UNVM" .. string.rep(string.char(255), 4),
    }) do
      assert.is_nil(protocol.deserialize_header(header))
    end
    assert.is_nil(protocol.deserialize_envelope("{"))
    assert.is_nil(
      protocol.deserialize_envelope(vim.json.encode({ type = "response", id = 1, ok = true, payload = "{" }))
    )
  end)
end)
