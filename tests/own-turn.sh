#!/bin/bash

# A turn Claude Code starts on its own (a background task it started ended), in headless Neovim:
# its messages, sent with no prompt open, go through the real patched request handler in
# lua/codecompanion_agents/init.lua and show in the chat as a turn (working, then done, saved in
# the chat's messages), ended by the result's usage_update (the one with a cost), or, for a turn
# that is only a banner and gets none, once the agent goes quiet. Another
# session's messages, another agent's, the last update of a tool call you stopped, and text still on
# its way when you stop a prompt (until that prompt is answered) start none.
# A fake connection, no agent.
# Runs with tests/init.lua.
# usage: tests/own-turn.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-own-turn-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/project" "$work/state"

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
chunk("You've hit your limit · resets 7pm")
vim.wait(60)
chunk(" (Asia/Manila)")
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

# its own state and folder, and no $TMUX: never your saved chats or the real workmux window status
cd "$work/project" || exit 1
XDG_STATE_HOME="$work/state" OUT="$work/out" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/t.lua" >/dev/null 2>&1
mapfile -t got <"$work/out" 2>/dev/null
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

[ "$fails" = 0 ] && echo "ok: codecompanion own turn"
exit "$fails"
