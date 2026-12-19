local M = {}
local log = require("unity-editor.log")

---@async
--- Wait for ms milliseconds
---@param ms integer milliseconds
function M.wait_for_milliseconds(ms)
  local thread = coroutine.running()
  vim.defer_fn(
    vim.schedule_wrap(function()
      coroutine.resume(thread)
    end),
    ms
  )
  coroutine.yield()
end

---@async
---@param label string
---@param max_retries integer
---@param interval integer
---@param fn async fun(): string?
---@return boolean ok
function M.run_with_retry(label, max_retries, interval, fn)
  for i = 1, max_retries do
    local err = fn()
    if not err then
      return true
    end

    log.debug("(%d/%d) %s Retrying... %s", i, max_retries, label, err or "")
    M.wait_for_milliseconds(interval)
  end

  return false
end

---@param project_dir string
---@return UnityEditor.EditorInstance
function M.load_editor_instance_json(project_dir)
  local instance, err = require("unity-editor.discovery").load_editor_instance(project_dir)
  if not instance then
    error(err)
  end
  return instance
end

return M
