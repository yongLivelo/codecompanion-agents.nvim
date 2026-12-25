#!/bin/bash

# What must survive when things go wrong (lua/codecompanion_agents/init.lua), in headless Neovim with
# a fake agent (tests/agent.py): after the agent is killed the next prompt goes to the same session, in
# that session's folder, without drawing its history again, and a session it can't load again is said to
# be lost; a prompt queued during a turn is saved on quit, above the draft; the draft of a saved chat
# restored hidden keeps that chat from being replaced, and one typed over while its chat loads (or
# turns out to be gone, or Neovim quits meanwhile) stays above the typed text; a session picked in <leader>as that can't be
# loaded, or whose agent doesn't start, says so, and one opens although the agent never answers the
# delete of the new chat's empty session; a chat replaced while its agent starts reports no error,
# and that agent is still ended.
# Runs with tests/init.lua; needs python3, no real agent.
# usage: tests/recover.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-recover-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT

# the start of every script below: the fake agent in place of OpenCode, and helpers
cat >"$work/common.lua" <<'LUA'
notes, out = {}, {}
vim.notify = function(msg) table.insert(notes, (tostring(msg):gsub("\n", "|"))) end
require("codecompanion.config").adapters.acp.opencode = function()
  return require("codecompanion.adapters").extend("opencode", { commands = { default = { "python3", vim.env.AGENT } } })
end
function said(pattern)
  return vim.iter(notes):find(function(n) return n:find(pattern) ~= nil end)
end
function chat() return require("codecompanion").last_chat() end
function new_chat()
  vim.cmd("CodeCompanionChat adapter=opencode")
  vim.wait(10000, function() return chat().acp_connection and chat().acp_connection.session_id ~= nil end)
  return chat()
end
function send(text)
  chat().ui.input:add_prompt(text)
  chat():submit()
end
function log(method)
  return vim.tbl_filter(function(l) return vim.startswith(l, method .. " ") end, vim.fn.readfile(vim.env.AGENT_LOG))
end
function finish()
  vim.fn.writefile(out, vim.env.OUT)
  vim.cmd("qa!")
end
LUA

# LOST: the session is gone when the agent starts again
cat >"$work/crash.lua" <<'LUA'
local c = new_chat()
local conn, session, cwd = c.acp_connection, c.acp_connection.session_id, vim.fn.getcwd()
send("first")
vim.wait(5000, function() return #log("session/prompt") == 1 and not c.current_request end)
conn._state.handle:kill(9)
vim.wait(5000, function() return conn.adapter_modified == nil end)
if vim.env.LOST then vim.fn.delete(vim.env.AGENT_STORE .. "/" .. session) end
vim.cmd("cd ..") -- its session belongs to the folder it started in
send("second")
vim.wait(5000, function() return #log("session/prompt") == 2 and not c.current_request end)
local shown = table.concat(vim.api.nvim_buf_get_lines(c.bufnr, 0, -1, false), "\n")
table.insert(out, (log("session/prompt")[2] or ""):find(session, 1, true) and "same session" or "other session")
table.insert(out, log("session/load")[1] == ("session/load %s %s"):format(session, cwd) and conn._cwd == cwd and "its folder" or "other folder")
table.insert(out, (shown:find("old answer") or next(c.subagents)) and "drawn again" or "not drawn again")
table.insert(out, said("without the earlier messages") and "told" or "not told")
finish()
LUA

cat >"$work/queue.lua" <<'LUA'
new_chat()
send("wait")
vim.wait(5000, function() return #log("session/prompt") == 1 end)
send("queued prompt")
chat().ui.input:add_prompt("draft")
finish()
LUA

cat >"$work/hidden.lua" <<'LUA'
local open = require("codecompanion.interactions.chat").buf_get_chat
vim.api.nvim_exec_autocmds("User", { pattern = "PersistenceLoadPost" })
vim.wait(10000, function() return said("^Restored 1") ~= nil end)
local restored = open()[1].chat
require("codecompanion_agents").new_chat()
vim.wait(500)
table.insert(out, ("%d open, %s, %s"):format(#open(), open()[1].chat == restored and "kept" or "replaced", said("unsent prompt") or ""))
finish()
LUA

# SLOW: the step of the restoring chat's agent during which you type. QUIT: and then quit
cat >"$work/typed.lua" <<'LUA'
vim.api.nvim_exec_autocmds("User", { pattern = "PersistenceLoadPost" })
vim.wait(10000, function() return #log(vim.env.SLOW) > 0 end)
local c = require("codecompanion.interactions.chat").buf_get_chat()[1].chat
local win = c.ui.input.winnr
c.ui.input:add_prompt("typed ")
vim.api.nvim_win_set_cursor(win, { 1, 5 })
if vim.env.QUIT then finish() end
vim.wait(10000, function() return said("^Restored") ~= nil and not (c._loading or c._loaded or c._drawing) end)
vim.api.nvim_buf_set_text(c.ui.input.bufnr, 2, 6, 2, 6, { "on" }) -- as typing on does
table.insert(out, (c.ui.input:get_prompt():gsub("\n", "|")))
table.insert(out, table.concat(vim.api.nvim_win_get_cursor(win), ","))
finish()
LUA

# NO_START: the agent of the new chat never starts (its 60 s wait shortened). NO_DELETE_ANSWER: it never
# answers the delete of that chat's empty session (its 10 s wait shortened)
cat >"$work/pick.lua" <<'LUA'
vim.api.nvim_feedkeys(vim.keycode(" as"), "mx", false)
local p
vim.wait(10000, function() p = Snacks.picker.get()[1]; return p ~= nil and #p:items() == 1 end)
if vim.env.NO_START then
  local C, defer_fn = require("codecompanion.acp"), vim.defer_fn
  C.is_ready = function() return false end
  C.connect_and_authenticate = function() end
  vim.defer_fn = function(fn, ms) return defer_fn(fn, ms == 60000 and 100 or ms) end
end
p:action("confirm")
if vim.env.NO_DELETE_ANSWER then
  local defer_fn = vim.defer_fn
  vim.defer_fn = function(fn, ms) return defer_fn(fn, ms == 10000 and 100 or ms) end
  local opened = vim.wait(5000, function() return #log("session/delete") > 0 and not chat()._loading end)
  table.insert(out, opened and "opened" or "still loading")
  finish()
end
vim.wait(5000, function() return said("Couldn't open") ~= nil end)
table.insert(out, said("Couldn't open") or "no message")
finish()
LUA

# SLOW: the step the first chat's agent is in when a new chat replaces it
cat >"$work/replace.lua" <<'LUA'
vim.cmd("CodeCompanionChat adapter=opencode")
local first = chat()
vim.wait(5000, function() return #log(vim.env.SLOW) > 0 end)
local conn = first.acp_connection
new_chat()
vim.wait(5000, function() return conn.adapter_modified == nil end)
vim.wait(200) -- the log is written in the background
local logged = vim.fn.glob(vim.fn.stdpath("log") .. "/**/codecompanion.log")
local errors = logged ~= "" and table.concat(vim.fn.readfile(logged), " ") or "no error"
table.insert(out, chat() ~= first and chat().acp_connection:is_connected() and "new chat ready" or "new chat not ready")
table.insert(out, conn.adapter_modified == nil and "old agent ended" or "old agent left running")
table.insert(out, said("didn't start") or errors)
finish()
LUA

# run <name> <script> [VAR=value...]: its own folder, state, agent sessions and log; no $TMUX, so the
# test never touches your saved chats or the real workmux window status
run() {
  local dir=$work/$1 script=$2
  shift 2
  mkdir -p "$dir/project" "$dir/state" "$dir/store"
  touch "$dir/log"
  (cd "$dir/project" && env -u TMUX "$@" AGENT="$repo/tests/agent.py" AGENT_LOG="$dir/log" AGENT_STORE="$dir/store" \
    XDG_STATE_HOME="$dir/state" OUT="$dir/out" timeout 60 \
    nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/common.lua" -c "luafile $work/$script.lua") >/dev/null 2>&1
}
record() { echo "$work/$1/state/nvim/codecompanion-chats/$(printf %s "$work/$1/project" | tr / %).json"; }

mkdir -p "$work/hidden/store" "$work/hidden/state/nvim/codecompanion-chats" "$work/pick/store" "$work/nostart/store" "$work/nodelete/store"
touch "$work/hidden/store/ses_saved" "$work/pick/store/ses_saved" "$work/nostart/store/ses_saved" "$work/nodelete/store/ses_saved"
echo '[{"agent":"opencode","sessionId":"ses_saved","title":"Saved","visible":false,"draft":"saved draft"}]' >"$(record hidden)"
for name in typed-loaded typed-gone typed-quit; do
  mkdir -p "$work/$name/store" "$work/$name/state/nvim/codecompanion-chats"
  echo '[{"agent":"opencode","sessionId":"ses_saved","title":"Saved","visible":true,"draft":"saved draft"}]' >"$(record $name)"
done
touch "$work/typed-loaded/store/ses_saved" "$work/typed-quit/store/ses_saved"
run typed-loaded typed SLOW=session/load &
run typed-gone typed SLOW=session/list &
run typed-quit typed SLOW=session/load QUIT=1 &
run crash crash &
run lost crash LOST=1 &
run queue queue &
wait
run hidden hidden &
run pick pick LOAD_FAILS=1 &
run nostart pick NO_START=1 &
run nodelete pick NO_DELETE_ANSWER=1 &
run replace-init replace SLOW=initialize &
run replace-session replace SLOW=session/new &
wait

mapfile -t crash <"$work/crash/out" 2>/dev/null
mapfile -t lost <"$work/lost/out" 2>/dev/null
source "$repo/tests/lib.sh"
check "same session" "${crash[0]:-}" 'after the agent is killed the next prompt goes to the same session'
check "its folder" "${crash[1]:-}" "loaded in the session's own folder after a :cd"
check "not drawn again" "${crash[2]:-}" 'its history, subagents included, is not drawn a second time'
check "not told" "${crash[3]:-}" 'and nothing is said to be lost'
check "other session, told" "${lost[0]:-}, ${lost[3]:-}" "a session the agent can't load again is said to be lost"
check "queued prompt||draft" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[0].get("draft", "").replace("\n", "|"))' "$(record queue)" 2>/dev/null)" \
  'quitting saves the queued prompt above the draft'
check "1 open, kept, OpenCode has an unsent prompt: send or clear it first" "$(cat "$work/hidden/out" 2>/dev/null)" \
  "a restored hidden chat's draft keeps a new chat from replacing it"
for name in typed-loaded typed-gone; do
  check "saved draft||typed on, cursor 3,5" "$(paste -sd: "$work/$name/out" 2>/dev/null | sed 's/:/, cursor /')" \
    "text typed while a saved chat loads goes below its saved draft, with the cursor still in it ($name)"
  check "saved draft||typed on" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[0].get("draft", "").replace("\n", "|"))' "$(record $name)" 2>/dev/null)" \
    "and both are saved on quit ($name)"
done
check "ses_saved: saved draft||typed" "$(python3 -c 'import json,sys; e = json.load(open(sys.argv[1]))[0]; print(e.get("sessionId"), e.get("draft", "").replace("\n", "|"), sep=": ")' "$(record typed-quit)" 2>/dev/null)" \
  "quitting while the saved chat still loads keeps its session, its draft and what you typed"
check "Couldn't open Title ses_saved: the agent couldn't load it, so this is a new session" "$(cat "$work/pick/out" 2>/dev/null)" \
  "a picked session that can't be loaded says so"
check "Couldn't open Title ses_saved: the agent isn't running" "$(cat "$work/nostart/out" 2>/dev/null)" \
  "nor does an agent that never starts stay silent"
check "opened" "$(cat "$work/nodelete/out" 2>/dev/null)" \
  "a picked session opens although the agent never answers the delete of the chat's empty one"
for step in init session; do
  check "new chat ready,old agent ended,no error" "$(paste -sd, "$work/replace-$step/out" 2>/dev/null)" \
    "a chat replaced while its agent starts ($step) closes quietly"
done

[ "$fails" = 0 ] && echo "ok: codecompanion recover"
exit "$fails"
