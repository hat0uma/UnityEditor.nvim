local installer = require("unity-editor.installer")

---@param args string[]
---@param cwd? string
---@return vim.SystemCompleted
local function run(args, cwd)
  local result = vim.system(args, { text = true, cwd = cwd }):wait()
  assert(result.code == 0, table.concat(args, " ") .. " failed: " .. (result.stderr or ""))
  return result
end

---@param path string
---@return string?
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
local function write_file(path, content)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write(content)
  f:close()
end

---@param path string
---@return boolean
local function exists(path)
  return vim.uv.fs_stat(path) ~= nil
end

---@param s string
---@param pattern string
---@return integer
local function count(s, pattern)
  local n = 0
  for _ in s:gmatch(pattern) do
    n = n + 1
  end
  return n
end

--- Create a Unity project directory.
---@param dir string
---@return string
local function make_project(dir)
  vim.fn.mkdir(vim.fs.joinpath(dir, "Assets"), "p")
  vim.fn.mkdir(vim.fs.joinpath(dir, "Packages"), "p")
  write_file(vim.fs.joinpath(dir, "Packages", "manifest.json"), '{ "dependencies": {} }\n')
  return vim.fs.normalize(dir)
end

---@param dir string
local function git_init(dir)
  run({ "git", "init", "-q", dir })
end

---@param project string
---@return string
local function exclude_path(project)
  local path = vim.trim(run({ "git", "-C", project, "rev-parse", "--git-path", "info/exclude" }).stdout)
  if not (path:match("^/") or path:match("^%a:[/\\]")) then
    path = vim.fs.joinpath(project, path)
  end
  return vim.fs.normalize(path)
end

local BEGIN_PATTERN = "# BEGIN UnityEditor%.nvim"

describe("installer", function()
  local tmp ---@type string

  before_each(function()
    tmp = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(tmp, "p")
  end)

  after_each(function()
    -- worktrees must be pruned by deleting everything
    vim.fn.delete(tmp, "rf")
  end)

  it("resolves the bundled package source", function()
    assert.is_true(exists(vim.fs.joinpath(installer.source_dir(), "Editor")))
    assert.is_truthy(installer.plugin_version())
  end)

  it("installs files and writes the managed exclude block", function()
    local project = make_project(tmp)
    git_init(project)

    local ok, msg = installer.install({ project_dir = project, silent = true })
    assert.is_true(ok, msg)

    local target = vim.fs.joinpath(project, "Assets", "UnityEditorNvim")
    assert.is_true(exists(vim.fs.joinpath(target, "Editor.meta")))
    assert.is_true(exists(vim.fs.joinpath(target, "Editor", "com.hat0uma.ide.neovim.asmdef")))
    assert.is_true(exists(vim.fs.joinpath(target, "Editor", "com.hat0uma.ide.neovim.asmdef.meta")))
    assert.is_true(exists(vim.fs.joinpath(target, "Editor", "NeovimIntegration.meta")))

    -- every file of the bundled Editor/ directory is copied (recursively)
    local src_editor = vim.fs.joinpath(installer.source_dir(), "Editor")
    local copied = 0
    for name, type in vim.fs.dir(src_editor, { depth = 10 }) do
      if type == "file" then
        assert.is_true(exists(vim.fs.joinpath(target, "Editor", name)), name)
        copied = copied + 1
      end
    end
    assert.is_true(copied > 0)

    local meta = read_file(vim.fs.joinpath(project, "Assets", "UnityEditorNvim.meta")) or ""
    assert.is_truthy(meta:find("guid: 7b4e9c2a1d8f4036b5a9e2c1d4f6a8b0", 1, true))
    assert.is_truthy(meta:find("folderAsset: yes", 1, true))

    local version_json = vim.json.decode(read_file(vim.fs.joinpath(target, ".unity-editor-nvim.json")) or "{}")
    assert.are.equal(installer.plugin_version(), version_json.version)

    local mode, version = installer.detect_install_mode(project)
    assert.are.equal("local", mode)
    assert.are.equal(installer.plugin_version(), version)

    local exclude = read_file(exclude_path(project)) or ""
    assert.are.equal(1, count(exclude, BEGIN_PATTERN))
    assert.is_truthy(exclude:find("/Assets/UnityEditorNvim/\n", 1, true))
    assert.is_truthy(exclude:find("/Assets/UnityEditorNvim.meta\n", 1, true))
    assert.is_truthy(exclude:find("# END UnityEditor.nvim", 1, true))

    -- files must be ignored by git
    local status = run({ "git", "-C", project, "status", "--porcelain", "--untracked-files=all" }).stdout
    assert.is_nil(status:find("UnityEditorNvim", 1, true))
  end)

  it("is a no-op without force, and reinstalls cleanly with force", function()
    local project = make_project(tmp)
    git_init(project)
    assert.is_true((installer.install({ project_dir = project, silent = true })))

    local target = vim.fs.joinpath(project, "Assets", "UnityEditorNvim")
    local stale = vim.fs.joinpath(target, "Editor", "Stale.cs")
    write_file(stale, "// stale")

    local ok, msg = installer.install({ project_dir = project, silent = true })
    assert.is_true(ok)
    assert.is_truthy(msg:find("already installed", 1, true))
    assert.is_truthy(msg:find("--force", 1, true))
    assert.is_true(exists(stale))

    ok, msg = installer.install({ project_dir = project, force = true, silent = true })
    assert.is_true(ok, msg)
    assert.is_false(exists(stale))
    assert.is_true(exists(vim.fs.joinpath(target, "Editor", "NeovimCommand.cs")))

    ok = installer.install({ project_dir = project, force = true, silent = true })
    assert.is_true(ok)

    local exclude = read_file(exclude_path(project)) or ""
    assert.are.equal(1, count(exclude, BEGIN_PATTERN))
    assert.are.equal(1, count(exclude, "/Assets/UnityEditorNvim/\n"))
  end)

  it("uninstall removes files and only the managed exclude block", function()
    local project = make_project(tmp)
    git_init(project)
    local exclude_file = exclude_path(project)
    local original = read_file(exclude_file) or ""
    write_file(exclude_file, original .. "my-local-file.txt\n/Build/\n")

    assert.is_true((installer.install({ project_dir = project, silent = true })))
    local ok, msg = installer.uninstall({ project_dir = project, silent = true })
    assert.is_true(ok, msg)

    assert.is_false(exists(vim.fs.joinpath(project, "Assets", "UnityEditorNvim")))
    assert.is_false(exists(vim.fs.joinpath(project, "Assets", "UnityEditorNvim.meta")))
    assert.are.equal("none", (installer.detect_install_mode(project)))

    local exclude = read_file(exclude_file) or ""
    assert.are.equal(0, count(exclude, BEGIN_PATTERN))
    assert.is_nil(exclude:find("UnityEditorNvim", 1, true))
    assert.are.equal(original .. "my-local-file.txt\n/Build/\n", exclude)
  end)

  it("updates the shared exclude file inside a git worktree", function()
    local main = vim.fs.joinpath(tmp, "main")
    local worktree = vim.fs.joinpath(tmp, "wt")
    vim.fn.mkdir(main, "p")
    git_init(main)
    write_file(vim.fs.joinpath(main, "README.md"), "readme\n")
    run({ "git", "-C", main, "add", "." })
    run({ "git", "-C", main, "-c", "user.name=test", "-c", "user.email=test@example.com", "commit", "-q", "-m", "init" })
    run({ "git", "-C", main, "worktree", "add", "-q", worktree })

    local project = make_project(worktree)
    local ok, msg = installer.install({ project_dir = project, silent = true })
    assert.is_true(ok, msg)

    -- the exclude file must not be written as a regular file inside the worktree
    assert.is_false(vim.fn.isdirectory(vim.fs.joinpath(project, ".git")) == 1)
    local exclude_file = exclude_path(project)
    local exclude = read_file(exclude_file) or ""
    assert.are.equal(1, count(exclude, BEGIN_PATTERN))

    local status = run({ "git", "-C", project, "status", "--porcelain", "--untracked-files=all" }).stdout
    assert.is_nil(status:find("UnityEditorNvim", 1, true))

    ok = installer.uninstall({ project_dir = project, silent = true })
    assert.is_true(ok)
    assert.are.equal(0, count(read_file(exclude_file) or "", BEGIN_PATTERN))
  end)

  it("uses the project prefix when the Unity project is a subdirectory of the repository", function()
    git_init(tmp)
    local project = make_project(vim.fs.joinpath(tmp, "UnityProject"))
    assert.is_true((installer.install({ project_dir = project, silent = true })))

    local exclude = read_file(exclude_path(project)) or ""
    assert.is_truthy(exclude:find("/UnityProject/Assets/UnityEditorNvim/\n", 1, true))
    local status = run({ "git", "-C", tmp, "status", "--porcelain", "--untracked-files=all" }).stdout
    assert.is_nil(status:find("UnityEditorNvim", 1, true))
  end)

  it("refuses to install when the UPM package is present", function()
    local project = make_project(tmp)
    git_init(project)
    write_file(
      vim.fs.joinpath(project, "Packages", "manifest.json"),
      '{ "dependencies": { "com.hat0uma.ide.neovim": "https://github.com/hat0uma/UnityEditor.nvim.git" } }\n'
    )

    assert.are.equal("upm", (installer.detect_install_mode(project)))
    local ok, msg = installer.install({ project_dir = project, force = true, silent = true })
    assert.is_false(ok)
    assert.is_truthy(msg:find("com.hat0uma.ide.neovim", 1, true))
    assert.is_truthy(msg:find("UPM", 1, true))
    assert.is_false(exists(vim.fs.joinpath(project, "Assets", "UnityEditorNvim")))
    assert.are.equal(0, count(read_file(exclude_path(project)) or "", BEGIN_PATTERN))
  end)

  it("refuses to install when an embedded UPM package exists", function()
    local project = make_project(tmp)
    vim.fn.mkdir(vim.fs.joinpath(project, "Packages", "com.hat0uma.ide.neovim"), "p")
    local ok = installer.install({ project_dir = project, silent = true })
    assert.is_false(ok)
  end)

  it("installs outside a git repository without touching exclude", function()
    local project = make_project(tmp)
    -- make sure tmp is not inside a git repository
    local inside = vim.system({ "git", "-C", project, "rev-parse", "--git-dir" }, { text = true }):wait()
    if inside.code == 0 then
      -- temp dir is inside a git repository; nothing to verify here
      return
    end
    local ok, msg = installer.install({ project_dir = project, silent = true })
    assert.is_true(ok, msg)
    assert.is_true(exists(vim.fs.joinpath(project, "Assets", "UnityEditorNvim", "Editor.meta")))
  end)

  it("reports status", function()
    local project = make_project(tmp)
    local status = assert(installer.status({ project_dir = project, silent = true }))
    assert.are.equal("none", status.install_mode)
    assert.are.equal(installer.plugin_version(), status.plugin_version)
    assert.is_false(status.unity_open)
  end)

  it("fails for non Unity project directories", function()
    local ok = installer.install({ project_dir = tmp, silent = true })
    assert.is_false(ok)
  end)
end)
