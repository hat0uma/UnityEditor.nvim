local api = require("unity-editor.api")
local discovery = require("unity-editor.discovery")
local join = vim.fs.joinpath
describe("Unity discovery", function()
  local root, original, info, path, instance
  before_each(function()
    original = vim.env.UNITY_EDITOR_NVIM_RUNTIME_DIR
    root = vim.fn.tempname()
    vim.env.UNITY_EDITOR_NVIM_RUNTIME_DIR = root
    vim.fn.mkdir(join(root, "Library"), "p")
    vim.fn.mkdir(join(root, "instances"), "p")
    local pid = vim.uv.os_getpid()
    instance = join(root, "Library", "EditorInstance.json")
    vim.fn.writefile({ vim.json.encode({ process_id = pid }) }, instance)
    path = join(root, "instances", "unity-" .. pid .. ".json")
    info = { pid = pid, port = 4567, protocol_version = 2, token = string.rep("a", 64), project_dir = root }
  end)
  after_each(function()
    vim.env.UNITY_EDITOR_NVIM_RUNTIME_DIR = original
    vim.fn.delete(root, "rf")
  end)
  it("resolves a live instance", function()
    vim.fn.writefile({ vim.json.encode(info) }, path)
    assert.is_true(discovery.is_project_open(root))
    assert.same(info, discovery.load_server_info(root))
  end)
  it("rejects invalid metadata", function()
    for key, value in pairs({
      port = 65536,
      token = string.rep("z", 64),
      protocol_version = 1,
      pid = 0,
      project_dir = root .. "-other",
    }) do
      local invalid = vim.tbl_extend("force", info, { [key] = value })
      vim.fn.writefile({ vim.json.encode(invalid) }, path)
      local result, err = discovery.load_server_info(root)
      assert.is_nil(result)
      assert.is_string(err)
    end
  end)
  it("rejects stale or corrupt editor instances", function()
    for _, body in ipairs({ "{", '{"process_id":-1}', '{"process_id":2147483647}' }) do
      vim.fn.writefile({ body }, instance)
      assert.is_false(api.is_project_open_in_unity(root))
    end
  end)
  it("requires a project version alongside Assets", function()
    vim.fn.mkdir(join(root, "Assets"), "p")
    local buf = vim.fn.bufadd(join(root, "Assets", "Test.cs"))
    assert.is_nil(api.find_project_root(buf))
    vim.fn.mkdir(join(root, "ProjectSettings"), "p")
    vim.fn.writefile({}, join(root, "ProjectSettings", "ProjectVersion.txt"))
    assert.equals(vim.fs.normalize(root), vim.fs.normalize(api.find_project_root(buf)))
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)
