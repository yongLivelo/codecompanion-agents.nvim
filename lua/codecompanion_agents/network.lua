-- Is the internet there, and is an agent's error about it? Used by init.lua to go on with a turn that
-- a lost connection cut off. Times in ms (fields, so tests/network.sh can shorten them).
local M = {
  EVERY = 3000, -- between checks while a turn runs
  AGAIN = 500, -- before the second check when one failed: soon, so that it still sees a quick Wi-Fi switch
  -- silence after the connection is back before the agent counts as stuck: Claude first retries by itself
  SILENT = 60 * 1000,
  -- the same with a tool call open, which may be a long command: Claude lets one run for 10 min at most
  SILENT_TOOL = 11 * 60 * 1000,
  -- for a stopped agent to confirm it before it is restarted anyway, then to end before it is killed
  STOP = 10 * 1000,
  RETRIES = { 2000, 10000, 30000, 60000, 120000 }, -- wait before each "continue" in a row
}

-- each agent's own server, so nobody new is contacted (public DNS addresses are blocked on some networks)
local HOSTS = {
  opencode = "opencode.ai",
  claude_code = "api.anthropic.com",
  agy = "daily-cloudcode-pa.googleapis.com",
  codex = "chatgpt.com",
}

-- cb(true) when a connection to the agent's server opens within 3 s, cb(nil) when it can't tell yet.
-- shortcut: a network that only reaches it through a proxy always reads as offline, so nothing is
-- continued there; ask the proxy instead if someone needs it
local looking_up = false
function M.online(agent, cb)
  if looking_up then -- offline, a lookup can outlast the 3 s: don't fill libuv's few threads with them
    return vim.schedule(function()
      cb(nil)
    end)
  end
  local tcp, timer = assert(vim.uv.new_tcp()), assert(vim.uv.new_timer())
  local function done(ok)
    if timer:is_closing() then
      return
    end
    timer:close()
    tcp:close()
    vim.schedule(function()
      cb(ok)
    end)
  end
  timer:start(3000, 0, function()
    done(false)
  end)
  looking_up = true
  local started = vim.uv.getaddrinfo(HOSTS[agent] or "github.com", nil, { socktype = "stream" }, function(err, found)
    looking_up = false
    if timer:is_closing() then
      return
    end
    local connecting = not err
      and found[1]
      and tcp:connect(found[1].addr, 443, function(refused)
        done(refused == nil)
      end)
    if not connecting then
      done(false)
    end
  end)
  if not started then
    looking_up = false
    done(false)
  end
end

local LOST = {
  "can't reach the api",
  "check your internet connection", -- Claude: "Request timed out. Check your ..."
  "check the network connection", -- OpenCode: "Can't reach <host>. Check the ... (<any cause>)"
  "no internet route",
  "connection lost",
  "stream idle timeout",
  "unable to connect",
  "connection error",
  "connection reset",
  "connection refused",
  "connection closed",
  "connection timed out",
  "connection was closed",
  "network is unreachable",
  "network error",
  "no such host",
  "name resolution",
  "i/o timeout",
  "fetch failed",
  "stream disconnected",
  "error sending request",
  "eai_again",
  "enotfound",
  "enetunreach",
  "ehostunreach",
  "econnreset",
  "econnrefused",
  "etimedout",
}
function M.is_lost(err)
  local s = err:lower()
  return vim.iter(LOST):any(function(text)
    return s:find(text, 1, true) ~= nil
  end)
end

return M
