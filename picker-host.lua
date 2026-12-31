-- Run by the Mac's CLI for hosts without loaded project actions. Use an
-- existing session for zoxide or the project's on-disk checkout.
local status = assert(rex.call("server.status"))
assert(rex.args.host_id and status.host_id == rex.args.host_id, "The project host changed")
if not rex.args.path then
  local root = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)/") or "."
  package.path = root .. "/?.lua;" .. package.path
  return require("projects").catalog(true)
end
assert(type(rex.exec.session) == "function", "Load the project_open action on the server")
local result = assert(rex.exec.session({
  "rex",
  "--autostart=false",
  "do",
  "-e",
  [[
    local config = os.getenv("XDG_CONFIG_HOME") or os.getenv("HOME") .. "/.config"
    package.path = config .. "/rex/?.lua;" .. package.path
    assert(rex.call("server.status").host_id == rex.args.host_id, "The project host changed")
    return require("projects").open({}, rex.args.path)
  ]],
  "--args",
  assert(rex.json.encode(rex.args)),
}, { timeout = 10 }))
assert(result.ok and not result.truncated, result.output)
return assert(rex.json.decode(result.output))
