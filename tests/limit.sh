#!/bin/bash

# Auto "continue" after a usage limit (continue_after_limit in
# lua/codecompanion_agents/init.lua), in headless Neovim with vim.defer_fn captured: a
# Claude-style "limit · resets 7pm (Asia/Manila)" error schedules "continue" a minute after the reset,
# checked against the clock a minute at a time (timers pause while the laptop sleeps); sending a
# prompt first cancels it, an unsent draft doesn't and stays; agy's quota error, which gives no time, is retried in 30 min; any other error
# schedules nothing; a chat busy with a turn the agent started itself waits on, then gets it; a new
# chat replacing a waiting one says its "continue" is cancelled; a saved chat whose reset passed while
# Neovim was closed gets its "continue" once restored.
# Reading the reset time itself (dates, Codex, DST) is in tests/modules.sh.
# Runs with tests/init.lua; needs `opencode` and `python3` installed.
# usage: tests/limit.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-limit-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/project" "$work/state"

cat >"$work/t.lua" <<'LUA'
local notes, timers, sent, out = {}, {}, {}, {}
vim.notify = function(msg) table.insert(notes, msg) end
vim.cmd("CodeCompanionChat adapter=opencode")
local chat = require("codecompanion").last_chat()
vim.wait(5000, function() return chat.acp_connection ~= nil end, 10)
chat.submit = function(self) -- not really sent
  table.insert(sent, (self.ui.input:get_prompt():gsub("\n", " / ")))
  self.ui.input:clear_prompt()
end
local defer, real_time = vim.defer_fn, os.time
vim.defer_fn = function(fn, ms) -- ours step a minute at a time; CodeCompanion sets short ones too
  if ms >= 60000 then table.insert(timers, { fn = fn, ms = ms }) else defer(fn, ms) end
end
local Handler = require("codecompanion.interactions.chat.acp.handler")
local function fail(msg)
  timers = {}
  chat.acp_connection._open_tools = {} -- as in a turn
  Handler.new(chat):handle_error(msg)
end
local reset = os.time() + 2 * 3600 -- the wait is the same whatever time the test runs
local resets = os.date("%I:%M%p", reset):lower()
local target = reset - reset % 60 + 60
-- 1: scheduled for a minute after the reset; before then a timer only waits again (a sleeping laptop pauses timers,
-- not the clock), then it sends "continue"
fail("Internal error: You've hit your 5-hour limit · resets " .. resets .. " (Asia/Manila)")
table.insert(out, notes[#notes]:match("goes out at (%d+:%d+)") == os.date("%H:%M", target) and "on time" or notes[#notes])
timers[1].fn() -- a minute later, long before the reset
table.insert(out, tostring(#timers == 2 and #sent == 0))
os.time = function(tt) return tt and real_time(tt) or target end -- the laptop wakes after the reset
timers[2].fn()
os.time = real_time
table.insert(out, sent[1] or "nothing sent")
-- 2: writing in the chat first cancels it
chat.ui.input:clear()
fail("You've hit your 5-hour limit · resets " .. resets .. " (Asia/Manila)")
require("codecompanion.interactions.chat").submit(chat) -- the class method: you pressed send
timers[1].fn()
table.insert(out, tostring(#sent))
-- 3: agy gives no time: tried again in 30 min
local before = os.time()
fail("You have exhausted your quota on this model.")
table.insert(out, tostring(notes[#notes]:match("goes out at (%d+:%d+)") == os.date("%H:%M", before + 1800)) .. " " .. #timers)
-- 4: any other error schedules nothing
local count = #notes
fail("Internal error: something broke")
local limit_notes = 0
for i = count + 1, #notes do
  limit_notes = limit_notes + (tostring(notes[i]):find("usage limit") and 1 or 0)
end
table.insert(out, #timers .. " " .. limit_notes)
-- 5: a turn the agent starts on its own (Claude's limit banner) keeps the chat busy: the wait goes
-- on, before the reset and at it, and "continue" goes out once that turn ends
chat.ui.input:clear()
sent = {}
fail("You've hit your 5-hour limit · resets " .. resets .. " (Asia/Manila)")
chat.current_request = {}
timers[1].fn() -- busy, long before the reset
local waited = #timers == 2
os.time = function(tt) return tt and real_time(tt) or target end
if timers[2] then timers[2].fn() end -- busy at the reset
vim.defer_fn(function() chat.current_request = nil end, 500) -- the agent's turn ends
vim.wait(3000, function() return #sent > 0 end)
os.time = real_time
table.insert(out, tostring(waited) .. " " .. (sent[1] or "nothing sent"))
-- 6: a draft you typed but didn't send: "continue" goes out alone, the draft and its cursor stay
sent = {}
fail("You've hit your 5-hour limit · resets " .. resets .. " (Asia/Manila)")
vim.api.nvim_buf_set_lines(chat.ui.input.bufnr, 0, -1, false, { "half a", " thought " })
vim.api.nvim_win_set_cursor(chat.ui.input.winnr, { 1, 3 })
os.time = function(tt) return tt and real_time(tt) or target end
timers[1].fn()
os.time = real_time
table.insert(out, table.concat(sent, ",") .. "|" .. table.concat(chat.ui.input:get_lines(), "/") .. "|" .. table.concat(vim.api.nvim_win_get_cursor(chat.ui.input.winnr), ","))
-- 7: a new chat replaces the waiting one: the toast says its "continue" goes with it
fail("You've hit your 5-hour limit · resets " .. resets .. " (Asia/Manila)")
chat.ui.input:clear()
table.insert(chat.messages, { role = "user", content = "sent" }) -- a used chat
vim.cmd("CodeCompanionChat adapter=opencode")
table.insert(out, vim.iter(notes):find(function(n) return tostring(n):find("^Closed ") end) or "no toast")
vim.fn.writefile(out, vim.env.OUT)
vim.cmd("qa!")
LUA

# a restored chat that was waiting when Neovim quit: "continue" goes out in its session. A fake agent:
# OpenCode sometimes fails to start when two do at once on a new database (the chat's and the picker's)
cat >"$work/restored.lua" <<'LUA'
vim.notify = function() end
local sent
require("codecompanion.config").adapters.acp.opencode = function()
  return require("codecompanion.adapters").extend("opencode", { commands = { default = { "python3", vim.env.AGENT } } })
end
local C = require("codecompanion.acp")
local load_session = C.load_session
C.load_session = function(...)
  local defer = vim.defer_fn
  vim.defer_fn = function(fn, ms) return defer(fn, ms == 60000 and 100 or ms) end -- the first check comes a minute later
  return load_session(...)
end
require("codecompanion.interactions.chat").submit = function(self)
  sent = self.acp_connection.session_id .. " " .. self.ui.input:get_prompt():gsub("\n", " / ")
end
vim.cmd("CodeCompanionRestore")
vim.wait(20000, function() return sent ~= nil end)
vim.fn.writefile({ sent or "nothing sent" }, vim.env.OUT)
vim.cmd("qa!")
LUA
mkdir -p "$work/restored" "$work/store" "$work/state/nvim/codecompanion-chats"
touch "$work/store/ses_waiting"
echo '[{"agent":"opencode","sessionId":"ses_waiting","title":"Waiting","visible":true,"limit_at":1000}]' \
  >"$work/state/nvim/codecompanion-chats/$(printf %s "$work/restored" | tr / %).json"
(cd "$work/restored" && AGENT="$repo/tests/agent.py" AGENT_LOG="$work/agent.log" AGENT_STORE="$work/store" \
  XDG_STATE_HOME="$work/state" OUT="$work/out2" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/restored.lua" >/dev/null 2>&1)

cd "$work/project" || exit 1
XDG_STATE_HOME="$work/state" OUT="$work/out" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/t.lua" >/dev/null 2>&1
mapfile -t got <"$work/out" 2>/dev/null
source "$repo/tests/lib.sh"
check "on time" "${got[0]:-}" '"continue" is announced for a minute after the reset'
check "true" "${got[1]:-}" 'before then a timer only waits again'
check "continue" "${got[2]:-}" '"continue" is sent when the timer fires'
check "1" "${got[3]:-}" 'writing in the chat first cancels it'
check "true 1" "${got[4]:-}" 'agy: a quota error without a time is tried again in 30 min'
check "0 0" "${got[5]:-}" 'any other error schedules nothing'
check "true continue" "${got[6]:-}" 'a chat busy with a turn the agent started waits on, then gets "continue"'
check "continue|half a/ thought |1,3" "${got[7]:-}" 'an unsent draft does not stop "continue", and stays with its cursor'
case ${got[8]:-} in
"Closed OpenCode · "*'its "continue" after the usage limit is cancelled'*) check yes yes 'a waiting chat replaced by a new one: the toast says "continue" is cancelled' ;;
*) check 'its "continue" … is cancelled' "${got[8]:-}" 'a waiting chat replaced by a new one: the toast says "continue" is cancelled' ;;
esac
gone='Your process was restarted: the commands, monitors and timers you had running in the background are gone.'
check "ses_waiting continue / $gone" "$(cat "$work/out2" 2>/dev/null)" 'a restored chat whose limit has reset gets "continue", which tells the new process so'

[ "$fails" = 0 ] && echo "ok: codecompanion limit"
exit "$fails"
