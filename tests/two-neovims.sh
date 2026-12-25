#!/bin/bash

# Two Neovims with the same waiting chat, both restored from one saved record (continue_at, continue_online,
# end_wait in lua/codecompanion_agents/init.lua): one "continue" goes out, whichever sends it, and the other says why it
# doesn't. Also when the reset comes while the connection is lost, when both lost it in a turn, and in a third
# Neovim that restores the old record later. The one left still sends when the other quits first (Enter on an empty prompt
# doesn't end its wait); none does when you sent a prompt in the other, unless that hit the limit again.
# Headless Neovims with tests/init.lua and a fake agent (tests/agent.py); needs python3, no real agent.
# usage: tests/two-neovims.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-two-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT

# Files in the case's folder steer both Neovims: "reset" (the limit's reset has come), "offline" (no connection).
cat >"$work/t.lua" <<'LUA'
local dir, me = vim.env.DIR, vim.env.ME
local function is(name) return vim.uv.fs_stat(dir .. "/" .. name) ~= nil end
local function touch(name) vim.fn.writefile({}, dir .. "/" .. name) end
local notes = {}
vim.notify = function(msg) table.insert(notes, tostring(msg)) end
require("codecompanion.config").adapters.acp.opencode = function()
  return require("codecompanion.adapters").extend("opencode", { commands = { default = { "python3", vim.env.AGENT } } })
end
local net = require("codecompanion_agents.network")
net.EVERY, net.RETRIES = 20, { 200, 200, 200, 200, 200 }
net.online = function(_, cb) vim.schedule(function() cb(not is("offline")) end) end
local real_time, defer = os.time, vim.defer_fn
os.time = function(t) return t and real_time(t) or real_time() + (is("reset") and 3 * 3600 or 0) end
local acp = require("codecompanion.acp")
local load_session = acp.load_session
acp.load_session = function(...)
  vim.defer_fn = function(fn, ms) return defer(fn, ms == 60000 and 10 or ms) end -- the clock is read every minute
  return load_session(...)
end
local chat
local function prompts()
  return #vim.tbl_filter(function(l) return vim.startswith(l, "session/prompt ") end, vim.fn.readfile(vim.env.AGENT_LOG))
end
local function send(text)
  local n = prompts()
  chat.ui.input:add_prompt(text)
  chat:submit()
  vim.wait(5000, function() return prompts() > n and not chat.current_request end)
end
local function meet(name) -- wait until the other one is here too
  touch(name .. "." .. me)
  vim.wait(20000, function() return is(name .. ".a") and is(name .. ".b") end, 5)
end

vim.cmd("CodeCompanionRestore")
vim.wait(20000, function()
  return vim.iter(notes):any(function(n) return n:find("Restored 1", 1, true) end)
end)
chat = require("codecompanion").last_chat()
vim.wait(10000, function() return not (chat._loaded or chat._drawing) end)
if vim.env.ALONE == nil then meet("restored") end
local case = vim.env.CASE
if case == "quit" and me == "a" then
  vim.cmd("qa!")
elseif case == "quit" then
  vim.wait(5000, function() return is("a.quit") end)
  chat:submit() -- Enter on an empty prompt
elseif case == "mine" and me == "a" then send("mine")
elseif case == "limited" and me == "a" then send("limited")
elseif case == "offline" then touch("offline")
elseif case == "cut" then
  touch("offline")
  send("offline")
end
if vim.env.ALONE == nil and case ~= "quit" then meet("ready") end
touch("reset")
if case == "offline" or case == "cut" then
  vim.wait(700)
  vim.uv.fs_unlink(dir .. "/offline")
end
vim.wait(2000, function() return false end)
vim.fn.writefile({ table.concat(vim.tbl_filter(function(n) return n:find("another Neovim", 1, true) end, notes), "|") }, dir .. "/notes." .. me)
vim.cmd("qa!")
LUA

reset=$(($(date +%s) / 60 * 60 + 2 * 3600))
start() { # <case> <a or b> [VAR=value...]
  local dir=$work/$1 case=$1 me=$2
  shift 2
  (cd "$dir/project" && env -u TMUX "$@" CASE="$case" ME="$me" DIR="$dir" AGENT="$repo/tests/agent.py" AGENT_LOG="$dir/log" \
    AGENT_STORE="$dir/store" OFFLINE="$dir/offline" RESETS="$(date -d "@$reset" +%-I:%M%P)" XDG_STATE_HOME="$dir/state" timeout 60 \
    nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/t.lua") >"$dir/err.$me" 2>&1
  touch "$dir/$me.quit"
}
record() { # <case>: a chat that waits for its limit to reset, as a Neovim saved it
  echo "[{\"agent\":\"opencode\",\"sessionId\":\"ses_waiting\",\"title\":\"Waiting\",\"visible\":true,\"limit_at\":$((reset + 60))}]" \
    >"$work/$1/state/nvim/codecompanion-chats/$(printf %s "$work/$1/project" | tr / %).json"
}
run() {
  mkdir -p "$work/$1"/{project,store,state/nvim/codecompanion-chats}
  touch "$work/$1/log" "$work/$1/store/ses_waiting"
  record "$1"
  start "$1" a &
  start "$1" b &
  wait
}
marks=$work/both/state/nvim/codecompanion-chats/continued
mkdir -p "$marks/ses_old@1" "$marks/ses_new@1"
touch -d '100 days ago' "$marks/ses_old@1"
run both &
run quit &
run mine &
wait
run limited &
run offline &
run cut &
wait
cp "$work/both/log" "$work/both/log.two"
record both # as it was: the one that sent "continue" is still open, or was killed
start both c ALONE=1

source "$repo/tests/lib.sh"
sent() { grep -c '^session/prompt ses_waiting' "$work/$1"; }
said() { cat "$work/$1"/notes.[ab] | grep -c .; }
check "1 1" "$(sent both/log.two) $(said both)" 'the limit resets: one "continue", and the other Neovim says why it sends none'
check "1 1" "$(sent both/log) $(grep -c . "$work/both/notes.c")" 'none from a Neovim that restores the chat later'
check "no yes" "$(present "$marks/ses_old@1") $(present "$marks/ses_new@1")" 'what marks a wait as over is cleared away after 90 days'
check "1 0" "$(sent quit/log) $(said quit)" 'one quits while it waits: the other sends it, also after Enter on an empty prompt'
check "1 1" "$(sent mine/log) $(said mine)" 'you sent a prompt in one of them: no "continue" from the other'
check "2 1" "$(sent limited/log) $(said limited)" 'that prompt hit the limit too: one "continue" at the reset'
check "2 1" "$(sent offline/log) $(said offline)" 'no connection at the reset: only the one whose "continue" failed sends it again'
check "3 1" "$(sent cut/log) $(said cut)" 'both lost the connection in a turn: one "continue" once online'

[ "$fails" = 0 ] && echo "ok: codecompanion two neovims"
exit "$fails"
