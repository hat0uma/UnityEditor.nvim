local M = {}

--- Call `require("unity-editor.api")[name]()` lazily (command arguments are not forwarded).
--- Warns if the API is not available.
---@param name string
---@return fun(args: string[])
local function api_call(name)
  return function()
    local api = require("unity-editor.api")
    local fn = api[name]
    if type(fn) ~= "function" then
      vim.notify(string.format("[Unity] `%s` is not supported", name), vim.log.levels.WARN)
      return
    end
    fn()
  end
end

---@param name "install" | "uninstall" | "status"
---@return fun(args: string[])
local function installer_call(name)
  return function(args)
    local installer = require("unity-editor.installer")
    if name == "install" then
      installer.install({ force = vim.tbl_contains(args, "--force") })
    else
      installer[name]()
    end
  end
end

---@class UnityEditor.commands.SubCommand
---@field default? string default action
---@field actions? table<string, fun(args: string[])> actions
---@field run? fun(args: string[]) handler when the subcommand has no actions
---@field flags? string[] flags for completion

---@type table<string, UnityEditor.commands.SubCommand>
local commands = {
  refresh = { run = api_call("refresh") },
  generate_sln = { run = api_call("generate_sln") },
  connect = { run = api_call("connect") },
  disconnect = { run = api_call("disconnect") },
  playmode = {
    default = "toggle",
    actions = {
      toggle = api_call("playmode_toggle"),
      enter = api_call("playmode_enter"),
      exit = api_call("playmode_exit"),
      pause = api_call("playmode_pause"),
    },
  },
  autorefresh = {
    default = "toggle",
    actions = {
      toggle = function()
        require("unity-editor.autorefresh").toggle()
      end,
      enable = function()
        require("unity-editor.autorefresh").enable()
      end,
      disable = function()
        require("unity-editor.autorefresh").disable()
      end,
    },
  },
  logs = {
    default = "open",
    actions = {
      open = api_call("logs"),
      clear = api_call("clear_logs"),
    },
  },
  install = { run = installer_call("install"), flags = { "--force" } },
  uninstall = { run = installer_call("uninstall") },
  status = { run = installer_call("status") },
}

---@param list string[]
---@param lead string
---@return string[]
local function filter(list, lead)
  local ret = vim.tbl_filter(function(v)
    return vim.startswith(v, lead)
  end, list)
  table.sort(ret)
  return ret
end

--- get subcommand completions
---@param lead string
---@return string[]
local function subcommand_candidates(lead)
  return filter(vim.tbl_keys(commands), lead)
end

--- get action / flag completions
---@param subcommand_name string
---@param lead string
---@return string[]
local function action_candidates(subcommand_name, lead)
  local subcommand = commands[subcommand_name]
  if not subcommand then
    return {}
  end
  local candidates = subcommand.actions and vim.tbl_keys(subcommand.actions) or {}
  vim.list_extend(candidates, subcommand.flags or {})
  return filter(candidates, lead)
end

--- Execute `:Unity` command
---@param args string[]
function M.execute(args)
  -- If no subcommand is specified, show the list of subcommands
  if #args == 0 then
    vim.notify("Please specify: " .. table.concat(subcommand_candidates(""), ", "))
    return
  end

  -- If the specified subcommand does not exist, show an error message
  local command_name = args[1]
  local subcommand = commands[command_name]
  if not subcommand then
    vim.notify("Unknown subcommand: " .. command_name, vim.log.levels.WARN)
    return
  end

  local rest = vim.list_slice(args, 2)
  if subcommand.run then
    subcommand.run(rest)
    return
  end

  local actions = subcommand.actions or {}
  local action = rest[1] or subcommand.default
  if not action then
    vim.notify("Please specify: " .. table.concat(vim.tbl_keys(actions), ", "))
    return
  end

  -- If the specified action does not exist, show an error message
  if not actions[action] then
    vim.notify("Unknown action: " .. action, vim.log.levels.WARN)
    return
  end

  actions[action](vim.list_slice(rest, 2))
end

function M.setup()
  -- Create a command to manage Unity Editor
  vim.api.nvim_create_user_command("Unity", function(opts)
    M.execute(vim.split(opts.args, "%s+", { trimempty = true }))
  end, {
    desc = "[Unity] Manage Unity Editor",
    nargs = "*",
    complete = function(_, cmd_line, cursor_pos)
      -- "Unity   aa|" (| is cursor position)
      local line = cmd_line:sub(1, cursor_pos)
      local parts = vim.split(line, "%s+", { trimempty = false })
      if #parts == 2 then
        return subcommand_candidates(parts[2])
      elseif #parts == 3 then
        return action_candidates(parts[2], parts[3])
      else
        return {}
      end
    end,
  })
end

return M
