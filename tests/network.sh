#!/bin/bash

# "continue" after a lost connection (continue_online, watch_network in lua/codecompanion_agents/init.lua),
# in headless Neovim with a fake agent (tests/agent.py), a faked network.online and short waits: a turn
# left hanging by a lost connection is stopped, its agent restarted (and told so), and gets "continue" in the same
# session once online, an unsent draft staying, also when the agent ignores SIGTERM;
# one is left alone when the connection was never lost (one failed check is no loss, two in a row are),
# never there, the agent speaks again, a tool call is open or it waits for your answer; a turn failing on a connection error gets "continue" once
# online, not before, not if you send a prompt first, and not forever.
# Runs with tests/init.lua; needs python3, no real agent and no internet.
# usage: tests/network.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-network-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT

cat >"$work/t.lua" <<'LUA'
vim.notify = function() end
require("codecompanion.config").adapters.acp.opencode = function()
  return require("codecompanion.adapters").extend("opencode", { commands = { default = { "python3", vim.env.AGENT } } })
end
local net = require("codecompanion_agents.network")
net.EVERY, net.AGAIN, net.SILENT, net.SILENT_TOOL, net.STOP, net.RETRIES = 20, 10, 300, 1500, 100, { 20, 20, 20 }
local online = vim.env.CASE ~= "blocked"
net.online = function(_, cb) vim.schedule(function() cb(online) end) end
vim.cmd("CodeCompanionChat adapter=opencode")
local chat = require("codecompanion").last_chat()
vim.wait(10000, function() return chat.acp_connection and chat.acp_connection.session_id ~= nil end)
local conn = chat.acp_connection
local function send(text) chat.ui.input:add_prompt(text); chat:submit() end
local function prompts()
  return #vim.tbl_filter(function(l) return vim.startswith(l, "session/prompt ") end, vim.fn.readfile(vim.env.AGENT_LOG))
end
local function drop() vim.wait(200); online = false; vim.wait(200); online = true end
local case, out = vim.env.CASE, nil
local function result(ms)
  vim.wait(ms, function() return prompts() > 1 and not chat.current_request end)
  local shown = table.concat(vim.api.nvim_buf_get_lines(chat.bufnr, 0, -1, false), "\n")
  return ("%d prompts, %s, %s"):format(prompts(), shown:find("\ncontinue\n") and "continue" or "none", chat.current_request and "working" or "idle")
end
-- does "continue" tell the agent that it is a new process
local function told()
  local shown = table.concat(vim.api.nvim_buf_get_lines(chat.bufnr, 0, -1, false), "\n")
  return shown:find("\ncontinue\nYour process was restarted: ", 1, true) and ", told so" or ", not told"
end
if case == "hang" then
  send("wait"); chat.ui.input:add_prompt("my draft"); drop()
  local session = conn.session_id
  out = result(3000) .. ", " .. chat.ui.input:get_prompt()
  local loaded = vim.iter(vim.fn.readfile(vim.env.AGENT_LOG)):any(function(l) return vim.startswith(l, "session/load " .. session) end)
  out = out .. (loaded and conn.session_id == session and ", restarted in its session" or ", not restarted") .. told()
elseif case == "stubborn" then send("wait"); drop(); out = result(3000)
elseif case == "steady" then send("wait"); out = result(900)
elseif case == "blocked" then send("wait"); vim.wait(200); online = true; out = result(900)
elseif case == "blip" then -- one check fails and the next two don't know (its lookup hangs); later one fails again
  send("wait"); vim.wait(200)
  local answers = { false, nil, nil, true, false }
  local asked = 0
  net.online = function(_, cb) asked = asked + 1; local n = asked; vim.schedule(function() cb(n > 5 or answers[n]) end) end
  out = result(900)
elseif case == "switch" then -- a new Wi-Fi: no connection for a moment, shorter than the time between two checks
  net.EVERY = 300
  send("wait"); vim.wait(100)
  local gone
  net.online = function(_, cb)
    gone = gone or vim.uv.now()
    local back = vim.uv.now() - gone > 100
    vim.schedule(function() cb(back) end)
  end
  out = result(4000)
elseif case == "speaks" then
  send("wait"); drop(); vim.wait(100)
  conn:handle_incoming_request_or_notification({ method = "session/update", params = { sessionId = conn.session_id, update = { sessionUpdate = "agent_message_chunk", content = { type = "text", text = "hi" } } } })
  out = result(900)
elseif case == "tool" then
  send("tool"); drop()
  out = result(900) .. "; " .. result(3000)
elseif case == "asks" then send("wait"); conn._pending_permissions.x = {}; drop(); out = result(900)
elseif case == "error" then
  online = false; send("offline"); vim.wait(400)
  local before = prompts(); online = true
  out = before .. " then " .. result(3000) .. told()
elseif case == "yours" then
  online = false; send("offline"); vim.wait(300); send("mine"); vim.wait(300); online = true
  out = result(100); vim.wait(400); out = prompts() .. " prompts"
elseif case == "forever" then send("offline"); vim.wait(1500); out = prompts() .. " prompts"
end
vim.fn.writefile({ out }, vim.env.OUT)
vim.cmd("qa!")
LUA

run() { # <case> [VAR=value...]
  local dir=$work/$1 case=$1
  shift
  mkdir -p "$dir/project" "$dir/state" "$dir/store"
  touch "$dir/log"
  (cd "$dir/project" && env -u TMUX "$@" CASE="$case" AGENT="$repo/tests/agent.py" AGENT_LOG="$dir/log" AGENT_STORE="$dir/store" \
    XDG_STATE_HOME="$dir/state" OUT="$dir/out" timeout 60 \
    nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/t.lua") >"$dir/err" 2>&1
}
for c in hang steady blocked speaks; do run $c & done
wait
for c in tool asks error yours; do run $c & done
for c in blip switch; do run $c & done
run forever OFFLINE=/ &
run stubborn IGNORE_TERM=1 &
wait

source "$repo/tests/lib.sh"
got() { cat "$work/$1/out" 2>/dev/null || tail -n 3 "$work/$1/err"; }
check "2 prompts, continue, idle, my draft, restarted in its session, told so" "$(got hang)" 'a turn hung by a lost connection is restarted, continued and told so, the draft stays'
check "2 prompts, continue, idle" "$(got stubborn)" 'so is one whose agent ignores being asked to end'
check "1 prompts, none, working" "$(got steady)" 'a silent turn whose connection was never lost is left alone'
check "1 prompts, none, working" "$(got blip)" 'nor is one failed check, also when its lookup hangs for a while'
check "2 prompts, continue, idle" "$(got switch)" 'but two in a row are, the second soon after the first, so a quick Wi-Fi switch counts'
check "1 prompts, none, working" "$(got blocked)" 'a check that never succeeded before is not a lost connection'
check "1 prompts, none, working" "$(got speaks)" 'an agent that speaks again is left alone'
check "1 prompts, none, working; 2 prompts, continue, idle" "$(got tool)" 'an open tool call gets the longer wait'
check "1 prompts, none, working" "$(got asks)" 'a turn waiting for your answer is left alone'
check "1 then 2 prompts, continue, idle, not told" "$(got error)" 'a connection error gets "continue" once online, not before, and in the same process no more than that'
check "2 prompts" "$(got yours)" 'a prompt you send first cancels it'
check "4 prompts" "$(got forever)" 'it gives up after as many retries as there are waits'

[ "$fails" = 0 ] && echo "ok: codecompanion network"
exit "$fails"
