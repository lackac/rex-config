-- Run from the repository root: luajit tests/servers.lua
package.path = "./?.lua;" .. package.path

local carbon, boron = "carbon.example.net", "boron.example.net"
local connected = { carbon, boron }
local here = { client_id = "client:mac", session_id = "session:local", origin = "key" }
local away = { client_id = here.client_id, session_id = "session:remote", server = carbon }
local actions, bindings, queued, selected = {}, {}, {}, {}
local calls, prompts, recent = {}, {}, 0
local legacy, open_error, selection_error, selected_window
local directory = "/home/user/a 'quoted' directory"
local function catalog(name)
  return {
    items = {
      { id = "1", title = name, detail = "Session" },
      { id = "2", title = "rex-config", subtitle = directory },
    },
    targets = { ["1"] = { session_id = "session:same" }, ["2"] = { path = directory } },
  }
end

local function call(server, method, args)
  if method == "client.action" then
    table.insert(calls, server .. ":" .. args.action)
    if legacy then
      return nil, 'the configuration file defines no action "' .. args.action .. '"'
    end
    if args.action == "project_catalog" then
      return { result = catalog(server) }
    end
    assert(args.action == "project_open" and args.args.path == directory)
    if open_error then
      return nil, open_error
    end
    return { result = { session_id = "session:new" } }
  elseif method == "session.attach" then
    return { view = { session_id = args.session_id }, client_id = "client:" .. server }
  elseif method == "client.perform" then
    assert(args.client_id == "client:" .. server and args.action == "session.select")
    if selection_error then
      return nil, selection_error
    end
    selected_window = args.args.window_id
    table.insert(selected, server .. "/" .. args.args.session_id)
    return { performed_by = args.client_id }
  elseif method == "session.list" then
    return { sessions = { { label = server, session_id = "session:anchor" } } }
  elseif method == "server.status" then
    return { host_id = server }
  end
  error("Unexpected API: " .. method)
end

-- Pass tables through the CLI mock as-is so we can inspect routing arguments.
local function identity(value)
  return value
end
local exec = setmetatable({}, {
  __call = function(_, argv)
    if argv[1] == "/tools/hostname" then
      return { ok = true, stdout = "lithium\n" }
    elseif argv[1] == "/tools/zoxide" then
      return { ok = false }
    elseif argv[1] == "/tools/hs" then
      assert(argv[3]:match("sessions%-mac.lua$") and argv[4] == "recent")
      recent = recent + 1
      return { ok = true, stdout = "ok\n" }
    elseif argv[1] == "/tools/rex" then
      assert(argv[2] == "--autostart=false")
      local args = argv[#argv]
      if argv[3] == "-S" then
        assert(argv[#argv - 3]:match("picker%-host.lua$") and argv[#argv - 1] == "--args")
        assert(legacy and args.host_id == carbon and argv[4] == carbon)
        assert(argv[6] == "-s" and argv[7] == "session:anchor")
        return { ok = true, stdout = catalog(carbon) }
      end
      assert(argv[3] == "api" and argv[4] == "call" and argv[5] == "client.action")
      if args.action == "project_catalog" then
        return { ok = true, stdout = { result = catalog("lithium") } }
      end
      assert(args.action == "project_open" and args.args.path == directory)
      return { ok = true, stdout = { result = { session_id = "session:home" } } }
    end
    error("Unexpected local command: " .. argv[1])
  end,
})
rex = {
  args = {},
  action = function(action)
    actions[action.name] = action.run
  end,
  bind = function(key, name)
    bindings[key] = name
  end,
  mode = function() end,
  exec = exec,
  json = { encode = identity, decode = identity },
  servers = function()
    return connected
  end,
  server = function(server)
    assert(server == carbon or server == boron)
    return {
      call = function(method, args)
        return call(server, method, args)
      end,
    }
  end,
  client = {
    queue = function(action, args)
      assert(action == "session.select")
      table.insert(queued, args.session_id)
    end,
  },
  ui = {
    pick = function(opts)
      local prompt = assert(table.remove(prompts, 1), "Extra prompt")
      assert(opts.title == prompt[1] and opts.allow_other)
      assert(opts.items[1].title == prompt[2] and #opts.items == 2)
      assert((opts.value or "") == (prompt.value or ""))
      assert(opts.placeholder == (prompt.message or "Filter by name or path"))
      if prompt.text then
        return { text = prompt.text }
      end
      return prompt.id, "cancelled"
    end,
  },
  call = function()
    error("Implicit API call could target the wrong host")
  end,
}
local common = require("common")
common.tool = function(name)
  return "/tools/" .. name
end
common.read = function()
  error("Remote picker read the Mac registry")
end
require("projects").setup()
require("keys").setup()
local pick = actions[bindings["ctrl+a>k"]]
assert(pick == actions[bindings["cmd+k"]] and pick == actions[bindings["ctrl+a>;"]])

-- Changing the server only changes the prompt. The selected ID and path
-- must be interpreted with the catalog that supplied the final row.
prompts = {
  { "carbon", carbon, text = "B:rxcfg" },
  { "boron", boron, value = "rxcfg", id = "2" },
}
assert(pick(away).session_id == "session:new")
assert(
  table.concat(calls, ",")
    == carbon .. ":project_catalog," .. boron .. ":project_catalog," .. boron .. ":project_open"
)
assert(selected[1] == boron .. "/session:new" and #queued == 0 and recent == 0)

prompts = {
  { "carbon", carbon, text = "lithium:" },
  { "lithium", "lithium", text = "BORON:" },
  { "boron", boron, text = "C:" },
  { "carbon", carbon, id = "1" },
}
assert(pick(away).session_id == "session:same")
assert(selected[2] == carbon .. "/session:same" and #queued == 0)
prompts = { { "carbon", carbon, text = "l:" }, { "lithium", "lithium", id = "1" } }
assert(pick(away).session_id == "session:same" and queued[1] == "session:same")

-- Never mistake arbitrary text or an ambiguous initial for a path or ID.
connected[3] = "copper.example.net"
prompts = {
  { "carbon", carbon, text = "c:" },
  { "carbon", carbon, message = "Ambiguous server name", text = "offline:" },
  { "carbon", carbon, message = "Unknown server", text = "/missing" },
  { "carbon", carbon, value = "/missing", text = "carbon:cfg" },
  { "carbon", carbon, value = "cfg" },
}
local before = #calls
assert(pick(away) == nil and #prompts == 0 and #calls == before + 1)
assert(#selected == 2 and #queued == 1)
connected[3] = nil

legacy = true
prompts = { { "carbon", carbon, id = "1" } }
assert(pick(away).session_id == "session:same" and selected[3] == carbon .. "/session:same")
legacy = false
open_error = "Timed out"
prompts = { { "carbon", carbon, id = "2" } }
before = #calls
local ok, err = pcall(pick, away)
assert(not ok and err:find(open_error, 1, true) and #calls == before + 2)
open_error, selection_error = nil, "Remote Control disabled"
prompts = { { "carbon", carbon, id = "1" } }
ok, err = pcall(pick, away)
assert(not ok and err:find(selection_error, 1, true))
assert(#selected == 3 and #queued == 1)

for _, key in ipairs({ "ctrl+a>ctrl+e", "cmd+e" }) do
  actions[bindings[key]](away)
  actions[bindings[key]](here)
end
assert(recent == 4)

-- A picker started at home can visit a remote. A directory chosen back
-- home from a remote session must use the local connection.
selection_error = nil
local read = common.read
common.read = function()
  return nil
end
rex.call = function(method)
  assert(method == "session.list")
  return {
    sessions = {
      { session_id = "session:local", label = "lithium" },
      { session_id = "session:other", label = "other" },
    },
  }
end
prompts = {
  { "lithium", "lithium", text = "boron.example.net:" },
  { "boron", boron, id = "1" },
}
assert(pick(here).session_id == "session:same" and selected[4] == boron .. "/session:same")
common.read = read
prompts = { { "carbon", carbon, text = "L:" }, { "lithium", "lithium", id = "2" } }
assert(pick(away).session_id == "session:home" and queued[2] == "session:home")
assert(#prompts == 0 and recent == 4)

-- Without the Mac helper the app should still select the previous session
-- on the current server, including its previously focused tab.
local tool = common.tool
common.tool = function(name)
  return name == "hs" and name or tool(name)
end
rex.call = function(method, args)
  assert(method == "focus_history.reverse" and args.not_session_id == away.session_id)
  return { reversed = true, session_id = "session:old", window_id = "window:old" }
end
actions.recent_session(away)
assert(selected[5] == carbon .. "/session:old" and selected_window == "window:old")
common.tool = tool

-- Older hosts read zoxide through their session and never use the Mac's
-- naming rules or registry. Refuse a CLI connection to a different host.
rex.call = rex.server(carbon).call
rex.args = { host_id = carbon }
exec.session = function(argv)
  assert(table.concat(argv, " ") == "zoxide query --list")
  return { ok = true, output = "/home/user/repo" }
end
local result = dofile("./picker-host.lua")
assert(result.items[2].title == "repo" and result.targets["2"].path == "/home/user/repo")
rex.args.host_id = boron
ok, err = pcall(dofile, "./picker-host.lua")
assert(not ok and err:find("host changed"))
print("Server picker tests passed")
