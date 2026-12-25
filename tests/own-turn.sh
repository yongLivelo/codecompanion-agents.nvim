#!/bin/bash

# A turn Claude Code starts on its own (a background task it started ended), in headless Neovim:
# its messages, sent with no prompt open, go through the real patched request handler in
# lua/codecompanion_agents/init.lua and show in the chat as a turn (working, then done, saved in
# the chat's messages), ended by the result's usage_update (the one with a cost), or, for a turn
# that is only a banner and gets none, once the agent goes quiet. Another
# session's messages, another agent's, the last update of a tool call you stopped, and text still on
# its way when you stop a prompt (until that prompt is answered) start none.
# Then the turns a usage limit or a lost connection cuts off (fail.lua): Claude Code says so in a message of its
# own, not with an error, in the turns it starts and sometimes in one of yours. Each gets its "continue", once, and
# a wait for the reset is saved with the chat; an answer or a command's output about limits and connections gets
# none. One that hangs on a lost connection is restarted like one of yours, and a "continue" to a new process says
# that what ran in the background is gone.
# A fake connection, no agent.
# Runs with tests/init.lua.
# usage: tests/own-turn.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-own-turn-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/state"

cat >"$work/t.lua" <<'LUA'
vim.notify = function() end
local out = {}
vim.cmd("CodeCompanionChat adapter=opencode")
local chat = require("codecompanion").last_chat()
chat:add_buf_message({ role = "llm", content = "STARTED" })
local Connection = require("codecompanion.acp")
local conn = setmetatable({
  adapter = { name = "claude_code", formatted_name = "Claude Code", type = "acp" },
  chat = chat,
  session_id = "s1",
  _state = {},
  _config_options = {},
  subagents = { handle_session_update = function() return false end, is_known_session = function() return true end },
}, { __index = Connection })
chat.acp_connection = conn
local events = {}
vim.api.nvim_create_autocmd("User", {
  pattern = { "CodeCompanionRequestStarted", "CodeCompanionRequestFinished" },
  callback = function(ev) table.insert(events, (ev.match:gsub("CodeCompanionRequest", ""))) end,
})
local function update(u, sid)
  conn:handle_incoming_request_or_notification({ method = "session/update", params = { sessionId = sid or "s1", update = u } })
end
local function chunk(text, sid)
  update({ sessionUpdate = "agent_message_chunk", content = { type = "text", text = text } }, sid)
end
local function shown()
  return (table.concat(vim.api.nvim_buf_get_lines(chat.bufnr, 0, -1, false), "|"):gsub("^.*STARTED", "STARTED"))
end

update({ sessionUpdate = "usage_update", used = 10, size = 100, cost = { amount = 1, currency = "USD" } }) -- a placeholder result
chunk("hidden", "other-session")
table.insert(out, tostring(conn._active_prompt == nil))
chunk("BACKGROUND ")
chunk("FINISHED")
table.insert(out, tostring(chat.current_request ~= nil))
update({ sessionUpdate = "usage_update", used = 20, size = 100 }) -- mid-turn: no cost
table.insert(out, tostring(chat.current_request ~= nil))
update({ sessionUpdate = "usage_update", used = 30, size = 100, cost = { amount = 2, currency = "USD" } })
vim.wait(200)
table.insert(out, tostring(chat.current_request == nil and conn._active_prompt == nil))
table.insert(out, shown())
table.insert(out, chat.messages[#chat.messages].content)
table.insert(out, table.concat(events, ","))
-- another agent: nothing is known to end its turn, so none starts
conn.adapter.name = "opencode"
chunk("not shown")
table.insert(out, tostring(conn._active_prompt == nil))
-- a turn that is only a banner gets no usage_update with a cost: it ends once the agent goes quiet
-- (2 min, shortened here); a message meanwhile keeps it open
conn.adapter.name = "claude_code"
local defer_fn = vim.defer_fn
vim.defer_fn = function(fn, ms)
  return defer_fn(fn, ms == 120000 and 100 or ms)
end
chunk("Not logged in")
vim.wait(60)
chunk(" · Please run /login")
vim.wait(60)
table.insert(out, tostring(chat.current_request ~= nil))
table.insert(out, tostring(vim.wait(1000, function() return chat.current_request == nil and conn._active_prompt == nil end)))
-- Esc Esc during a tool call: Claude still sends that call's final "failed" once the turn is over
update({ sessionUpdate = "tool_call_update", toolCallId = "t1", status = "failed" })
table.insert(out, tostring(conn._active_prompt == nil and chat.current_request == nil))
-- Esc Esc on a prompt of yours: text already on its way starts no turn until the agent answers that
-- prompt (another request's answer doesn't count); a turn Claude starts after that shows
conn._state = { id_gen = require("codecompanion.utils.jsonrpc").IdGenerator.new() }
conn._pending_callbacks, conn.pending_responses, conn.methods = {}, {}, { encode = vim.json.encode, decode = vim.json.decode }
conn.write_message = function() return true end
local prompt = setmetatable({ connection = conn, handlers = {}, options = {}, messages = {} }, { __index = require("codecompanion.acp.prompt_builder") })
chat.current_request = prompt:send()
chat:stop()
vim.wait(200)
chunk("too late")
conn:handle_rpc_message(vim.json.encode({ jsonrpc = "2.0", id = prompt._request_id + 1, result = {} }))
chunk("too late")
table.insert(out, tostring(conn._active_prompt == nil and chat.current_request == nil))
conn:handle_rpc_message(vim.json.encode({ jsonrpc = "2.0", id = prompt._request_id, result = { stopReason = "cancelled" } }))
chunk("NEXT")
table.insert(out, tostring(chat.current_request ~= nil))
vim.fn.writefile(out, vim.env.OUT)
vim.cmd("qa!")
LUA

cat >"$work/fail.lua" <<'LUA'
local out = {}
vim.notify = function() end
local net = require("codecompanion_agents.network")
net.EVERY, net.AGAIN, net.SILENT, net.SILENT_TOOL, net.RETRIES = 20, 10, 200, 1500, { 20, 20, 20 }
local online = true
net.online = function(_, cb) vim.schedule(function() cb(online) end) end
-- the clock can jump past a reset; a wait for one looks at it every 20 ms, not every minute
local ahead, time, defer_fn = 0, os.time, vim.defer_fn
os.time = function(t) return t and time(t) or time() + ahead end
local waits = { [60000] = 20 }
vim.defer_fn = function(fn, ms) return defer_fn(fn, waits[ms] or ms) end
vim.cmd("CodeCompanionChat adapter=claude_code")
local chat = require("codecompanion").last_chat()
local conn = require("codecompanion.acp").new({ adapter = chat.adapter, chat = chat, session_id = "s1" })
local sent, prompt_id, killed = {}, nil, false
conn._state.handle = { -- the agent's process: notes the prompts it gets
  write = function(_, line)
    local msg = vim.json.decode(line)
    if msg.method == "session/prompt" then
      prompt_id = msg.id
      table.insert(sent, (msg.params.prompt[#msg.params.prompt].text:gsub("\n", " / ")))
    end
  end,
  kill = function()
    killed = true
    conn:handle_process_exit(0, 15)
  end,
}
conn._agent_info = { agentCapabilities = {} }
function conn:connect_and_authenticate()
  self.session_id, self._initialized, self._authenticated, self.adapter_modified = "s1", true, true, {}
  return true
end
conn:connect_and_authenticate()
chat.acp_connection = conn
local function receive(msg)
  msg.jsonrpc = "2.0"
  conn:handle_rpc_message(vim.json.encode(msg))
end
local function update(u) receive({ method = "session/update", params = { sessionId = "s1", update = u } }) end
local function says(text, id, parent) -- parent: the tool call of the subagent that says it
  local meta = { claudeCode = { parentToolUseId = parent } }
  update({ sessionUpdate = "agent_message_chunk", content = { type = "text", text = text }, messageId = id, _meta = meta })
end
local function calls_tool(parent)
  local meta = { claudeCode = { parentToolUseId = parent } }
  update({ sessionUpdate = "tool_call", toolCallId = "t1", title = "make", kind = "execute", status = "pending", _meta = meta })
end
local function result() update({ sessionUpdate = "usage_update", used = 1, size = 2, cost = { amount = 1, currency = "USD" } }) end
local function send(text) chat.ui.input:add_prompt(text); chat:submit() end
local function answer(stop) receive({ id = prompt_id, result = { stopReason = stop } }) end

local CLAUDE = "57fc1d43-352b-48c5-9c7c-926b5c6458e9" -- the id of a message by Claude Code itself; the model's: "msg_..."
local OFFLINE = "API Error: Can't reach the API server — check your internet or DNS (EAI_AGAIN)"
local function resets(text) return text .. " · resets " .. os.date("%I:%M%p", os.time() + 7200):lower() .. " (Asia/Manila)" end
local function banner() return resets("You've hit your 5-hour limit") end
-- the prompts the agent gets in `turn`, then (after a "|") by itself once the limit has reset and the internet is back
local function case(name, turn)
  sent, online = {}, false
  turn()
  local ended = vim.wait(3000, function() return not chat.current_request end, 10)
  vim.wait(100) -- nothing goes out before
  table.insert(sent, ended and "|" or "still working |")
  ahead, online = ahead + 3 * 3600, true
  if vim.wait(300, function() return vim.startswith(sent[#sent], "continue") end, 10) then
    says("Going on.", "msg_on")
    answer("end_turn")
    vim.wait(100) -- nor a second time
  end
  table.insert(out, name .. ": " .. table.concat(sent, " "))
  if chat.current_request then
    chat:stop()
    vim.wait(50)
  end
  update({ sessionUpdate = "tool_call_update", toolCallId = "t1", status = "failed" }) -- comes after a stop
  chat.ui.input:clear_prompt()
  chat._limit_wait, chat._net_wait, chat._net_tries, conn._stopped_prompt = nil, nil, nil, nil
end

case("banner", function() says(banner(), CLAUDE) end)
case("and its cost", function() says(banner(), CLAUDE); result() end) -- what Claude Code 2.1.357 sends
waits[1000] = 50 -- such a turn ends a second after the banner, soon enough here from now on
case("mid-turn", function()
  says("The first task is done.", "msg_1")
  update({ sessionUpdate = "usage_update", used = 1, size = 2 })
  says(banner(), CLAUDE)
  result()
end)
case("then a hook", function() says(banner(), CLAUDE); says("> Stop says: bye") end)
case("then a subagent", function() says(banner(), CLAUDE); calls_tool("t0"); says("Still here.", "msg_sub", "t0") end)
case("offline", function() says(OFFLINE, CLAUDE) end)
case("timeout", function() says("Request timed out. Check your internet connection and proxy settings", CLAUDE) end)
case("as an answer", function() send("go"); says("Two tasks run.", "msg_2"); says(banner(), CLAUDE); answer("end_turn") end)
case("and an error", function()
  send("go")
  local text = banner()
  says(text, CLAUDE)
  receive({ id = prompt_id, error = { code = -32603, message = "Internal error: " .. text } })
end)
case("queued", function()
  says(banner(), CLAUDE)
  chat:btw("mine")
  vim.wait(3000, function() return sent[1] ~= nil end, 10)
  local text = banner()
  says(text, CLAUDE)
  receive({ id = prompt_id, error = { code = -32603, message = "Internal error: " .. text } })
end)
-- none of these is a turn that failed
case("model", function() says(banner(), "msg_3"); result() end)
case("model offline", function() send("go"); says(OFFLINE, "msg_4"); answer("end_turn") end)
case("goes on", function() says(banner(), CLAUDE); says("Going on.", "msg_5"); result() end)
case("works on", function() says(OFFLINE, CLAUDE); calls_tool(); result() end)
case("subagent", function() send("go"); says("An agent runs.", "msg_7"); says(OFFLINE, CLAUDE, "t0"); answer("end_turn") end)
case("command", function()
  send("/usage")
  says(resets("5-hour limit: 96% used"), CLAUDE)
  answer("end_turn")
end)
case("server", function() send("/mcp"); says("Failed to reconnect: connection refused", CLAUDE); answer("end_turn") end)
case("other error", function() says("API Error: 500 Internal server error. This is a server-side issue", CLAUDE) end)
case("stopped", function() says(banner(), CLAUDE); chat:stop() end)
conn.adapter = vim.tbl_extend("force", conn.adapter, { name = "codex" })
case("another agent", function() send("go"); says(banner(), CLAUDE); answer("end_turn") end)
conn.adapter = chat.adapter
-- background tasks that end while a "continue" waits for the internet don't use up its tries
sent, online = {}, false
for _ = 1, 4 do
  says(OFFLINE, CLAUDE)
  vim.wait(3000, function() return not chat.current_request end, 10)
end
online = true
for i = 1, 2 do
  vim.wait(500, function() return #sent == i end, 10)
  online = i == 1
  receive({ id = prompt_id, error = { code = -32603, message = "Internal error: " .. OFFLINE } })
  vim.wait(500, function() return not chat.current_request end, 10)
end
table.insert(out, "tries: " .. table.concat(sent, " "))
chat._net_wait, chat._net_tries, online = nil, nil, true
-- the connection is lost in the middle of such a turn, for longer than its 2 quiet minutes
waits[120000] = 600
local function hangs(name, start)
  sent, killed = {}, false
  start()
  vim.wait(100)
  online = false
  vim.wait(1200)
  online = true
  vim.wait(600)
  local soon = killed and "at once" or "later"
  vim.wait(4000, function() return #sent > 0 end, 10)
  table.insert(out, ("%s: %s %s"):format(name, killed and "restarted " .. soon or "left alone", table.concat(sent, " ")))
  says("Going on.", "msg_on")
  answer("end_turn")
end
case("dies later", function()
  says(banner(), CLAUDE)
  vim.wait(3000, function() return not chat.current_request end, 10)
  conn:handle_process_exit(1, 0)
end)
hangs("hangs", function() says("Reading the results.", "msg_6") end)
hangs("hangs in a tool", calls_tool)
case("dies", function() says(banner(), CLAUDE); conn:handle_process_exit(1, 0) end)
conn:connect_and_authenticate()
-- quit while it waits for the reset
says(banner(), CLAUDE)
vim.wait(3000, function() return not chat.current_request end, 10)
vim.fn.writefile(out, vim.env.OUT)
vim.cmd("qa!")
LUA

# its own state and folder, and no $TMUX: never your saved chats or the real workmux window status
run() { # <script> <project>
  mkdir -p "$work/$2" && cd "$work/$2" || return
  XDG_STATE_HOME="$work/state" OUT="$work/$1.out" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/$1.lua" >"$work/$1.err" 2>&1
}
run t project &
run fail failing &
wait
mapfile -t got <"$work/t.out" 2>/dev/null
source "$repo/tests/lib.sh"
check "true" "${got[0]:-}" "a result's usage_update and another session's message start no turn"
check "true" "${got[1]:-}" 'a message with no prompt open starts a turn (working)'
check "true" "${got[2]:-}" 'a usage_update without a cost does not end it'
check "true" "${got[3]:-}" 'the result (usage_update with a cost) ends it'
check "STARTED||BACKGROUND FINISHED" "$(echo "${got[4]:-}" | sed 's/|*$//')" 'shown in the chat, on its own line'
check "BACKGROUND FINISHED" "${got[5]:-}" "saved in the chat's messages"
check "Started,Finished" "${got[6]:-}" 'reported as a request (spinner, alerts, status)'
check "true" "${got[7]:-}" "another agent's message starts no turn"
check "true" "${got[8]:-}" 'a turn with no cost update stays open while the agent still sends'
check "true" "${got[9]:-}" 'then ends once the agent goes quiet'
check "true" "${got[10]:-}" 'the last update of a stopped tool call starts no turn'
check "true" "${got[11]:-}" 'text still on its way when you stop a prompt starts no turn'
check "true" "${got[12]:-}" 'once that prompt is answered, a turn the agent starts shows again'
after() { sed -n "s/^$1: //p" "$work/fail.out" 2>/dev/null; }
gone='continue / Your process was restarted: the commands, monitors and timers you had running in the background are gone.'
check "| continue" "$(after banner)" 'a turn that is only the limit banner gets "continue" after the reset'
check "| continue" "$(after 'and its cost')" 'also when its cost follows at once'
check "| continue" "$(after mid-turn)" 'so does one the limit cuts off after real text'
check "| continue" "$(after 'then a hook')" "so does one with a hook's message after the banner"
check "| continue" "$(after 'then a subagent')" 'and one with a subagent still at work after it'
check "| continue" "$(after offline)" 'one that fails on a lost connection gets it once online'
check "| continue" "$(after timeout)" 'so does one that timed out'
check "go | continue" "$(after 'as an answer')" 'the banner as the answer to a prompt of yours counts too'
check "go | continue" "$(after 'and an error')" 'the banner and then an error: one "continue"'
check "mine | continue" "$(after queued)" 'a queued prompt goes out, hits the limit too: one "continue"'
check "|" "$(after model)" 'an answer that says what the banner says gets none'
check "go |" "$(after 'model offline')" 'nor does one that quotes a connection error'
check "|" "$(after 'goes on')" 'nor a turn that goes on after the banner'
check "|" "$(after 'works on')" 'nor one that goes on with a tool call'
check "go |" "$(after subagent)" 'nor one with a subagent that failed'
check "/usage |" "$(after command)" "nor a command's output about limits"
check "/mcp |" "$(after server)" "nor a command's output about another connection"
check "|" "$(after 'other error')" 'nor a turn that fails for another reason; it ends at once too'
check "|" "$(after stopped)" 'nor a turn you stop'
check "|" "$(after dies)" 'nor one whose agent dies'
check "go |" "$(after 'another agent')" "nor another agent's"
check "continue continue" "$(after tries)" 'failing while a "continue" waits uses up no try'
check "restarted at once $gone" "$(after hangs)" 'a turn that hangs on a lost connection is restarted and continued, and told so'
check "restarted later $gone" "$(after 'hangs in a tool')" 'one that began with a tool call, still open, gets the longer wait'
check "| $gone" "$(after 'dies later')" 'an agent that died while it waited for the reset is told so too'
saved=$(cat "$work/state/nvim/codecompanion-chats/"*failing.json 2>/dev/null)
[[ $saved == *'"limit_at":'* ]] || check "a saved limit_at" "$saved" 'the wait for the reset is saved with the chat'

[ "$fails" = 0 ] && echo "ok: codecompanion own turn"
exit "$fails"
