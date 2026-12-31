local common = require("common")
local sessions = require("sessions")
local M = {}
local opening = {}
local picker_limit = 2000
local label_limit = 128
local utf8_start = "[^\128-\191]"

local function state_path()
  return (os.getenv("XDG_STATE_HOME") or assert(os.getenv("HOME")) .. "/.local/state")
    .. "/rex/projects.json"
end

local invalid_registry = "Invalid Rex project registry"
local function registry(target)
  local text = common.read(target or state_path())
  if not text then
    return {}
  end
  local data, err = rex.json.decode(text)
  assert(type(data) == "table" and text:match("^%s*{"), err or invalid_registry)
  -- Rex's decoder drops null fields and collapses duplicate keys. Count the
  -- fields outside strings so neither case can be silently rewritten.
  local structure = text:gsub("\\.", ""):gsub('"[^"]*"', "")
  local _, fields = structure:gsub(":", "")
  for path, id in pairs(data) do
    assert(
      type(path) == "string"
        and path:sub(1, 1) == "/"
        and type(id) == "string"
        and id:match("^session:[%w-]+$"),
      invalid_registry
    )
    fields = fields - 1
  end
  assert(fields == 0, invalid_registry)
  return data
end

local function remember(path, id)
  local target = state_path()
  common.exec({ common.tool("mkdir"), "-p", target:match("^(.*)/") })
  local temporary = common
    .exec({ common.tool("mktemp"), target .. "." .. common.timestamp .. ".XXXXXX" })
    :gsub("\n$", "")
  local ok, err = pcall(function()
    -- Re-read after yielding subprocesses so other projects' writes survive.
    local data = registry(target)
    data[path] = id
    common.write(temporary, assert(rex.json.encode(data)))
    assert(os.rename(temporary, target))
  end)
  if not ok then
    os.remove(temporary)
    error(err, 0)
  end
end

local function names(paths, basenames_only)
  local defaults, records = {}, {}
  for i, path in ipairs(paths) do
    local name = path:match("([^/]+)$") or path
    defaults[i] = name
    if path:sub(1, 1) == "/" and not path:find("[%z\r\n\t]") then
      records[#records + 1] = path .. "\t" .. name .. "\n"
    end
  end
  if basenames_only or #records == 0 or #records ~= #paths then
    return defaults
  end
  local ok, output = pcall(function()
    return common.exec(
      { common.tool("terminal-session-name") },
      { stdin = table.concat(records), timeout = 3 }
    )
  end)
  if not ok or type(output) ~= "string" or output:sub(-1) ~= "\n" then
    return defaults
  end
  local labels = {}
  for label in output:gmatch("([^\n]*)\n") do
    if label == "" or label:find("%c") then
      return defaults
    end
    labels[#labels + 1] = label
  end
  -- A partial reply cannot safely be matched to directories.
  return #labels == #paths and labels or defaults
end

local function label_prefix(text, limit)
  -- Rex counts code points, not bytes; stop before a whole UTF-8 character.
  for start in text:gmatch("()" .. utf8_start) do
    if limit == 0 then
      return text:sub(1, start - 1)
    end
    limit = limit - 1
  end
  return text
end

local function session_label(name, path, sessions)
  local used = {}
  for _, session in ipairs(sessions) do
    if session.label then
      used[session.label] = true
    end
  end
  local label = label_prefix(name, label_limit)
  if not used[label] then
    return label
  end
  local full = name .. " — " .. path
  if not used[full] and label_prefix(full, label_limit) == full then
    return full
  end
  local parent = path:match("/([^/]+)/[^/]+$") or "/"
  local suffix = " — " .. label_prefix(parent, 24)
  local n = 1
  repeat
    local tail = suffix .. (n == 1 and "" or " #" .. n)
    local _, length = tail:gsub(utf8_start, "")
    label = label_prefix(name, label_limit - length) .. tail
    n = n + 1
  until not used[label]
  return label
end

-- Durable path -> full session ID survives renames and changing terminal cwds.
local function live_id(id, sessions)
  if not id then
    return
  end
  for _, session in ipairs(sessions) do
    if session.session_id == id then
      return id
    end
  end
end

local function opencode_layout(directory)
  return common.layout(directory, {
    common.tool("env"),
    "START_OPENCODE=1",
    common.tool("zsh"),
    "-il",
  })
end

local function link_path(path)
  path = common.expand(path)
  assert(path:sub(1, 1) == "/", "OpenCode link paths must be absolute")
  path = common.canonical(path)
  assert(path:sub(1, 1) == "/" and not path:find("%c"), "Invalid path")
  return path
end

local function running_opencode(id, block_id, directory)
  local args = { session_id = id, block_id = block_id, args = {} }
  local process = rex.call(common.creator .. ".process", args)
  local foreground = process and process.foreground
  if
    type(foreground) ~= "table"
    or (
      (foreground.argv0 or ""):match("[^/]+$") ~= "opencode"
      and foreground.name ~= ".opencode2-wrapped"
    )
  then
    return false
  end
  local ok, cwd = pcall(link_path, foreground.cwd)
  if not ok or cwd ~= directory then
    return false
  end
  -- The executable also runs non-interactive subcommands, which don't open
  -- the full-screen TUI.
  local modes = rex.call(common.creator .. ".modes", args)
  return modes and modes.screen == "alternate"
end

local function find_opencode(id, directory)
  local view = common.call("session.attach", { session_id = id }).view
  local host_id = common.call("server.status").host_id
  -- The view includes only blocks placed in windows, not detached blocks.
  for _, window in ipairs(view.windows or {}) do
    for _, layer in ipairs(window.layers or {}) do
      for _, block in ipairs(layer.blocks or {}) do
        if
          block.creator_name == common.creator
          and block.host_id == host_id
          and running_opencode(id, block.block_id, directory)
        then
          return {
            session_id = id,
            window_id = window.window_id,
            block_id = block.block_id,
            started = false,
          }
        end
      end
    end
  end
end

function M.open(ctx, path, directory)
  if directory then
    path, directory = link_path(path), link_path(directory)
    assert(
      path == "/" or directory == path or directory:sub(1, #path + 1) == path .. "/",
      "OpenCode directory must be inside the project"
    )
  else
    assert(type(path) == "string" and path ~= "", "Project path is required (pass path=...)")
    path = common.canonical(path)
  end
  assert(not opening[path], "This project is already opening; try again shortly")
  opening[path] = true
  local ok, result = pcall(function()
    local sessions = common.call("session.list").sessions or {}
    local id = live_id(registry()[path], sessions)
    local window
    if not id then
      local name = session_label(names({ path })[1], path, sessions)
      local windows = {
        { window_label = "OpenCode", layout = opencode_layout(directory or path) },
        { window_label = "Shell", layout = common.layout(path) },
      }
      local created = common.call("session.create", { label = name, initial_windows = windows })
      id = assert(created.session_id)
      remember(path, id)
      if directory then
        window = created.initial_windows[1]
      else
        common.call("session.attach", { session_id = id })
        common.call(
          "session.focus_window",
          { session_id = id, window_id = created.initial_windows[1].window_id }
        )
      end
    end
    if not directory then
      return { session_id = id, path = path }
    end
    if not window then
      local reused = find_opencode(id, directory)
      if reused then
        return reused
      end
      window = common.call("session.new_window", {
        session_id = id,
        window_label = "OpenCode",
        layout = opencode_layout(directory),
        focus = false,
      })
    end
    return {
      session_id = id,
      window_id = window.window_id,
      block_id = window.block_ids[1],
      started = true,
    }
  end)
  opening[path] = nil
  assert(ok, result)
  -- Queue outside pcall. A CLI caller forwards this to its selected app;
  -- ctx.client_id identifies that caller, not necessarily the app itself.
  if not directory and ctx.client_id then
    rex.client.queue("session.select", { session_id = result.session_id })
  end
  return result
end

local function display(text)
  return (text:gsub("[%c]", " "))
end

-- Compare only obvious spellings here. Resolving symlinks or ".." can wait
-- until a directory is selected and opened.
local function path_key(path)
  local parts = {}
  for part in path:gmatch("[^/]+") do
    if part ~= "." then
      parts[#parts + 1] = part
    end
  end
  return "/" .. table.concat(parts, "/")
end

function M.catalog(legacy)
  local items, targets, live, seen = {}, {}, {}, {}
  local function add(item, target)
    item.id = tostring(#items + 1)
    items[#items + 1] = item
    targets[item.id] = target
    return item
  end
  for _, session in ipairs(common.call("session.list").sessions or {}) do
    if #items == picker_limit then
      break
    end
    local id = session.session_id
    live[id] = add({
      title = display(session.label or id),
      icon = "terminal",
      detail = "Session",
    }, { session_id = id })
  end
  for path, id in pairs(legacy and {} or registry()) do
    if live[id] then
      live[id].subtitle = display(path)
      seen[path_key(path)] = true
    end
  end
  local session_count, paths = #items, {}
  local zoxide
  if #items < picker_limit then
    if legacy and type(rex.exec.session) == "function" then
      zoxide = rex.exec.session({ "zoxide", "query", "--list" }, { timeout = 3 })
    elseif not legacy then
      zoxide = rex.exec({ common.tool("zoxide"), "query", "--list" }, { timeout = 3 })
    end
  end
  if zoxide and zoxide.ok and not zoxide.truncated then
    for path in (zoxide.stdout or zoxide.output):gmatch("[^\n]+") do
      if #items == picker_limit then
        break
      end
      if path:sub(1, 1) == "/" and not path:find("[%z\r\t]") then
        local key = path_key(path)
        if not seen[key] then
          seen[key] = true
          paths[#paths + 1] = key
          add({ subtitle = display(path), icon = "folder" }, {
            path = path,
          })
        end
      end
    end
  end
  for i, name in ipairs(names(paths, legacy)) do
    items[session_count + i].title = display(name)
  end
  return { items = items, targets = targets }
end

local function cli(argv)
  local result, err = rex.exec(argv, { timeout = 15 })
  assert(result, err)
  assert(result.ok, result.stderr)
  assert(not result.truncated, "Rex project response was truncated")
  return assert(rex.json.decode(result.stdout))
end

-- Keep directory lookup, naming, and registry writes on the project host.
local function project(ctx, server, path)
  if not server and not ctx.server then
    if path then
      return M.open({}, path)
    end
    return M.catalog()
  end

  local args = {
    action = path and "project_open" or "project_catalog",
    args = path and { path = path } or nil,
  }
  if not server then
    -- rex.call still follows ctx.server. Ask the Mac's server directly,
    -- without needing an existing local session.
    local reply = cli({
      common.tool("rex"),
      "--autostart=false",
      "api",
      "call",
      "client.action",
      assert(rex.json.encode(args)),
    })
    return assert(reply.result, "Missing result from " .. args.action)
  end

  local call = rex.server(server).call
  local reply, err = call("client.action", args)
  if reply then
    return assert(reply.result, "Missing result from " .. args.action)
  end
  -- Older hosts need an existing session for rex.exec.session. Only fall
  -- back for a missing action; a timed-out create may have succeeded.
  assert(err and err:find('defines no action "' .. args.action .. '"', 1, true), err)
  local list = assert(call("session.list", {})).sessions or {}
  assert(list[1], "Load the project actions on " .. server .. " to use it without a session")
  local status = assert(call("server.status", {}))
  return cli({
    common.tool("rex"),
    "--autostart=false",
    "-S",
    server,
    "do",
    "-s",
    list[1].session_id,
    common.directory .. "/picker-host.lua",
    "--json",
    "--args",
    assert(rex.json.encode({ host_id = assert(status.host_id), path = path })),
  })
end

local function picker_hosts(ctx)
  local servers = rex.servers and rex.servers() or {}
  local aliases, current = {}
  local function alias(key, host)
    key = key:lower()
    if aliases[key] == nil then
      aliases[key] = host
    elseif aliases[key] ~= host then
      aliases[key] = false
    end
  end
  local function add(name, server)
    local host = { name = name, server = server }
    alias(name, host)
    alias(name:sub(1, 1), host)
    if server then
      alias(server, host)
    end
    if server == ctx.server then
      current = host
    end
  end
  local hostname = rex.servers and rex.exec({ common.tool("hostname"), "-s" }, { timeout = 1 })
  add(hostname and hostname.ok and hostname.stdout:match("%S+") or "local")
  for _, server in ipairs(servers) do
    local short = server:gsub("^ssh://", ""):gsub("^.-@", ""):match("^[^.:/]+")
    add(short or server, server)
  end
  assert(current, "The current server is no longer connected")
  return current, aliases, #servers > 0
end

local function picker(ctx)
  local host, aliases, multiple_hosts = picker_hosts(ctx)
  local choices, value, message
  while true do
    choices = choices or project(ctx, host.server)
    local choice, why, detail = rex.ui.pick({
      title = host.name,
      placeholder = message or "Filter by name or path",
      items = choices.items,
      value = value,
      allow_other = multiple_hosts,
    })
    if choice == nil then
      if why and why ~= "cancelled" then
        rex.log("warn", "Project picker: " .. why .. (detail and ": " .. detail or ""))
      end
      return
    end
    if type(choice) ~= "table" then
      local target = assert(choices.targets[choice], "Invalid project selection")
      if target.path then
        target = project(ctx, host.server, target.path)
      end
      sessions.select(host.server, target.session_id)
      return target
    end
    -- Rex returns typed text on submission. Reopen with just the query so
    -- Rex still does all the filtering and ranking.
    local prefix, query = choice.text:match("^([^:]+):(.*)$")
    local next_host = prefix and aliases[prefix:lower()]
    value, message = nil, nil
    if next_host then
      if next_host ~= host then
        host, choices = next_host, nil
      end
      value = query
    elseif prefix then
      message = next_host == false and "Ambiguous server name" or "Unknown server"
    else
      value = choice.text
    end
  end
end

function M.setup()
  rex.action({
    name = "project_catalog",
    title = "List projects and sessions",
    run = function(ctx)
      return project(ctx, ctx.server)
    end,
  })
  rex.action({
    name = "project_open",
    title = "Open project",
    args = { path = "string" },
    run = function(ctx, args)
      if ctx.server then
        assert(type(args.path) == "string" and args.path ~= "", "Project path is required")
        local target = project(ctx, ctx.server, args.path)
        sessions.select(ctx.server, target.session_id)
        return target
      end
      return M.open(ctx, args.path)
    end,
  })
  local conversation_id = "^ses_[A-Za-z0-9]+$"
  rex.action({
    name = "project_open_opencode",
    title = "Prepare OpenCode conversation",
    args = {
      type = "object",
      required = { "path", "directory", "conversation" },
      properties = {
        path = { type = "string" },
        directory = { type = "string" },
        conversation = { type = "string", pattern = conversation_id },
      },
    },
    run = function(ctx, args)
      -- Rex preview.22 does not enforce every schema constraint.
      assert(
        type(args.conversation) == "string" and args.conversation:match(conversation_id),
        "Invalid OpenCode conversation ID"
      )
      assert(type(args.directory) == "string", "Missing OpenCode directory")
      return M.open(ctx, args.path, args.directory)
    end,
  })
  rex.action({
    name = "project_picker",
    title = "Choose project…",
    run = picker,
  })
end

return M
