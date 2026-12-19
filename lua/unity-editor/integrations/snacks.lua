---@class UnityEditor.picker
local M = {}

local INITIAL_PREVIEW_MODE = "details"

local severity_icons = {
  error = { icon = "󰅚 ", hl = "DiagnosticError" },
  warning = { icon = "󰀪 ", hl = "DiagnosticWarn" },
  info = { icon = "󰋽 ", hl = "DiagnosticInfo" },
}

--- Highlight filepaths
---@param ctx snacks.picker.preview.ctx
---@param lines string[]
local function highlight_filepaths(ctx, lines)
  for i, line in ipairs(lines) do
    local s, e = line:find("[%w_/\\%.%-]+%.cs:%d+")
    if s then
      vim.api.nvim_buf_set_extmark(ctx.preview.win.buf, ctx.preview:ns(), i - 1, s - 1, {
        end_col = e,
        hl_group = "Directory",
      })
    end
  end
end

--- Preview function that switches between details and file
---@param ctx snacks.picker.preview.ctx
---@return boolean | nil
function M.preview(ctx)
  local mode = ctx.picker.preview_mode or INITIAL_PREVIEW_MODE
  if mode == "file" then
    -- Use built-in file preview
    ctx.preview:wo({ wrap = false })
    return require("snacks").picker.preview.file(ctx)
  else
    -- Show details (stack trace)
    ctx.preview:wo({ wrap = true })
    local lines = vim.split(ctx.item.details or "", "\n")
    ctx.preview:set_lines(lines)
    highlight_filepaths(ctx, lines)
    return
  end
end

--- Toggle preview mode action
---@param picker snacks.Picker
function M.toggle_preview_mode(picker)
  local current = picker.preview_mode or INITIAL_PREVIEW_MODE
  picker.preview_mode = current == "details" and "file" or "details"

  -- Update title to show current mode
  local title = picker.preview_mode == "details" and " Details " or " Source "
  if picker.preview.win:valid() then
    vim.api.nvim_win_set_config(picker.preview.win.win, { title = title })
  end

  -- Clear cache and refresh preview
  picker.preview.item = nil
  picker.preview:reset()
  picker.preview:show(picker)
end

--- Format picker item for display
---@param item snacks.picker.Item
---@param picker snacks.Picker
---@return snacks.picker.Highlight[]
function M.format(item, picker)
  local sev = severity_icons[item.severity] or severity_icons.info
  local ret = {}

  -- Severity icon
  table.insert(ret, { sev.icon, sev.hl })
  table.insert(ret, { " " })

  -- Message (first line only)
  table.insert(ret, { item.text or "" })

  -- Highlight
  require("snacks").picker.highlight.highlight(ret, {
    ["^%[%d%d:%d%d:%d%d%]"] = "Comment", -- timestamp
    ["[%w_/\\%.%-]+%.cs"] = "Directory", -- File path
    ["%(%d+,%d+%)"] = "Comment", -- position (line,col)
    ["error"] = "DiagnosticError",
    ["warning"] = "DiagnosticWarn",
    ["CS%d+"] = "Special", -- code like CS0000
  })
  return ret
end

--- Max time to wait for the logs response before giving up (ms)
local FIND_TIMEOUT_MS = 10000

---@type snacks.picker.finder
function M.find(opts, ctx)
  local items = {} ---@type snacks.picker.finder.Item[]
  local done = false
  local suspended = false
  local timer ---@type uv.uv_timer_t?

  -- Finish the request. Always resumes the finder, so it never hangs.
  local function finish()
    if done then
      return
    end
    done = true
    if timer and not timer:is_closing() then
      timer:stop()
      timer:close()
    end
    if suspended then
      ctx.async:resume()
    end
  end

  local api = require("unity-editor.api")
  local client = api.get_client({})
  if not client then
    -- not in a Unity project / Unity is not open
    done = true
  else
    local ok, started = pcall(api.logs, nil, function(response, err)
      if not err and type(response) == "table" then
        for i, entry in ipairs(response.items or {}) do
          local col = (entry.column or -1) == -1 and 0 or entry.column - 1
          items[i] = {
            idx = i,
            text = entry.message,
            details = entry.details,
            file = entry.file,
            pos = { entry.line, col },
            severity = entry.severity,
          }
        end
      end
      finish()
    end)
    if not ok or started == false then
      done = true
    elseif not done then
      -- safety net: some error paths never invoke the handler
      timer = vim.uv.new_timer()
      if timer then
        timer:start(FIND_TIMEOUT_MS, 0, vim.schedule_wrap(finish))
      end
    end
  end

  --- @async
  --- @type snacks.picker.finder.async
  return function(cb)
    if not done then
      suspended = true
      ctx.async:suspend()
    end
    for _, item in ipairs(items) do
      cb(item)
    end
  end
end

--- @type snacks.picker.Config
M.source = {
  source = "unity_logs",
  title = "Unity Logs",
  finder = M.find,
  format = M.format,
  preview = M.preview,
  actions = {
    toggle_preview_mode = M.toggle_preview_mode,
  },
  win = {
    preview = {
      title = " Details ",
    },
    input = {
      keys = {
        ["<C-p>"] = { "toggle_preview_mode", mode = { "i", "n" }, desc = "Toggle preview (Details/Source)" },
      },
    },
    list = {
      keys = {
        ["<C-p>"] = { "toggle_preview_mode", mode = { "n" }, desc = "Toggle preview (Details/Source)" },
      },
    },
  },
}

--- Register `unity_logs` source to snacks.picker now.
---@return boolean registered
local function register_source()
  local ok, snacks = pcall(require, "snacks")
  if not ok or type(snacks) ~= "table" or not pcall(require, "snacks.picker") then
    return false
  end
  local picker = snacks.picker
  if type(picker) ~= "table" or type(picker.sources) ~= "table" then
    return false
  end
  picker.sources.unity_logs = M.source
  return true
end

--- Register `Snacks.picker.sources.unity_logs`.
--- Registers immediately if snacks is already loaded, otherwise when snacks.nvim is lazy-loaded.
function M.register()
  if package.loaded["snacks"] and register_source() then
    return
  end
  vim.api.nvim_create_autocmd("User", {
    pattern = "LazyLoad",
    group = vim.api.nvim_create_augroup("unity-editor-snacks", { clear = true }),
    callback = function(ev)
      if ev.data == "snacks.nvim" then
        register_source()
        return true -- delete autocmd
      end
    end,
  })
end

--- Show logs using snacks.picker
---@param opts? snacks.picker.Config|{}
function M.open(opts)
  if not register_source() then
    vim.notify("snacks.nvim is not available", vim.log.levels.WARN)
    return
  end
  require("snacks").picker("unity_logs", opts)
end

return M
