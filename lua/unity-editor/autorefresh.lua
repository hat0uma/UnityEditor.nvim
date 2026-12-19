local M = {}

local AUGROUP_NAME = "unity-editor-auto-refresh"

local globalstate = {
  enabled = false,
  --- pending debounce timers per project root
  ---@type table<string, uv.uv_timer_t>
  timers = {},
}

--- Stop and close a timer
---@param timer uv.uv_timer_t
local function close_timer(timer)
  if not timer:is_closing() then
    timer:stop()
    timer:close()
  end
end

--- Stop all pending timers
local function clear_timers()
  for key, timer in pairs(globalstate.timers) do
    close_timer(timer)
    globalstate.timers[key] = nil
  end
end

--- Check if the path has one of the specified extensions (case-insensitive)
---@param path string
---@param extensions string[]
---@return boolean
local function has_extension(path, extensions)
  local ext = path:match("%.([^%./\\]+)$")
  if not ext then
    return false
  end
  ext = ext:lower()
  for _, e in ipairs(extensions) do
    if ext == e:lower() then
      return true
    end
  end
  return false
end

--- Schedule refresh for the project (debounced)
---@param project_root string
---@param debounce_ms integer
local function schedule_refresh(project_root, debounce_ms)
  local key = vim.fs.normalize(project_root)
  local timer = globalstate.timers[key]
  if timer then
    close_timer(timer)
  end

  local new_timer = vim.uv.new_timer()
  if not new_timer then
    require("unity-editor.api").refresh(project_root)
    return
  end
  globalstate.timers[key] = new_timer
  new_timer:start(
    debounce_ms,
    0,
    vim.schedule_wrap(function()
      if globalstate.timers[key] == new_timer then
        globalstate.timers[key] = nil
      end
      close_timer(new_timer)

      if not M.is_enabled() then
        return
      end
      local api = require("unity-editor.api")
      if api.is_project_open_in_unity(project_root) then
        api.refresh(project_root)
      end
    end)
  )
end

--- Handle BufWritePost event
--- This will refresh the Unity project when saving a C# (or configured) file
---@param args vim.api.keyset.create_autocmd.callback_args
local function handle_buf_write_post(args)
  local api = require("unity-editor.api")
  local config = require("unity-editor.config").get_autorefresh()

  -- check auto-refresh is enabled
  if not M.is_enabled() then
    return
  end

  local bufnr = args.buf
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end

  -- check the file extension
  local path = vim.api.nvim_buf_get_name(bufnr)
  if not has_extension(path, config.extensions) then
    return
  end

  -- check if the current codebase is unity project and open in unity editor
  local project_root = api.find_project_root(bufnr)
  if not project_root or not api.is_project_open_in_unity(project_root) then
    return
  end

  -- refresh the Unity project
  schedule_refresh(project_root, config.debounce_ms)
end

--- Enable auto-refresh feature
--- This will refresh the Unity project when saving a C# file
function M.enable()
  globalstate.enabled = true
  vim.api.nvim_create_autocmd("BufWritePost", {
    callback = handle_buf_write_post,
    group = vim.api.nvim_create_augroup(AUGROUP_NAME, { clear = true }),
  })
end

--- Disable auto-refresh feature
function M.disable()
  globalstate.enabled = false
  pcall(vim.api.nvim_clear_autocmds, { group = AUGROUP_NAME })
  clear_timers()
end

--- Toggle auto-refresh feature
function M.toggle()
  if M.is_enabled() then
    M.disable()
  else
    M.enable()
  end
end

--- Check if auto-refresh feature is enabled
---@return boolean
function M.is_enabled()
  return globalstate.enabled
end

return M
