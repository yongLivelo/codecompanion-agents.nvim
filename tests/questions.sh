#!/bin/bash

# CodeCompanion question popups end to end: an ACP elicitation/create (Claude-style form) goes
# through the real patched request handler in lua/codecompanion_agents/init.lua to
# lua/codecompanion_agents/questions.lua with scripted popups, and the answers reach the agent. The popup cases (own
# answer, cancel, every field skipped) are in tests/ai-modules.sh.
# And the permission popup: a session/request_permission is answered with what you pick; View and
# closing the popup answer nothing and leave the g1..g4 keys working, and a pick made after one of
# those keys is ignored.
# Runs with tests/init.lua.
# usage: tests/questions.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-questions-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/project" "$work/state"

cat >"$work/t.lua" <<'LUA'
require("codecompanion") -- loads the plugin and its patches
local Connection = require("codecompanion.acp")
local out = {}
local function run(answers, schema)
  local sent, asked = nil, {}
  local conn = setmetatable({
    adapter = { formatted_name = "Claude Code" },
    send_result = function(_, _, result) sent = result end,
  }, { __index = Connection })
  local function next_answer(prompt)
    table.insert(asked, prompt)
    return table.remove(answers, 1)
  end
  vim.ui.select = function(items, opts, cb)
    local want = next_answer(opts.prompt)
    for i, item in ipairs(items) do
      if want and opts.format_item(item):find(want, 1, true) then
        return cb(item, i)
      end
    end
    cb(nil)
  end
  vim.ui.input = function(opts, cb)
    cb(next_answer(opts.prompt))
  end
  conn:handle_incoming_request_or_notification({
    id = 7,
    method = "elicitation/create",
    params = {
      mode = "form",
      message = "Please answer the following questions.",
      requestedSchema = schema or {
        type = "object",
        required = { "question_2" },
        properties = {
          question_10 = { type = "array", title = "Pick", description = "Which ones?", items = { anyOf = { { const = "A", title = "A" }, { const = "B", title = "B" }, { const = "C", title = "C" } } } },
          question_10_custom = { type = "string", title = "Other" },
          question_0 = { type = "string", title = "Color", description = "Which color?", oneOf = { { const = "Red", title = "Red" }, { const = "Green", title = "Green" } } },
          question_0_custom = { type = "string", title = "Other" },
          question_2 = { type = "integer", description = "How many?" },
        },
      },
    },
  })
  vim.wait(2000, function() return sent ~= nil end, 10)
  return sent, asked
end

local sent, asked = run({ "Green", "three", "3", "[ ] A", "[ ] C", "Done" })
out.order = table.concat(vim.tbl_map(function(p) return p:match("^(%w+)") end, asked), ",")
out.full = vim.json.encode(sent)

-- permission requests: `pick` is the popup's choice (nil closes it), `key` one pressed in the chat
-- before or after that; returns what the agent got after each step
vim.cmd("CodeCompanionChat adapter=opencode")
local chat = require("codecompanion").last_chat()
local keys = require("codecompanion.interactions.chat.tools.labels").keymaps()
local function permission(steps)
  local sent, popup = {}, nil
  local conn = setmetatable({
    adapter = chat.adapter,
    chat = chat,
    session_id = "s1",
    _pending_permissions = {},
    subagents = { handle_session_update = function() return false end, is_known_session = function() return true end },
    send_result = function(_, _, result)
      table.insert(sent, result.outcome.optionId or result.outcome.outcome)
    end,
  }, { __index = Connection })
  vim.ui.select = function(items, _, cb) popup = { items = items, cb = cb } end
  conn:handle_incoming_request_or_notification({
    id = 8,
    method = "session/request_permission",
    params = {
      sessionId = "s1",
      toolCall = { toolCallId = "t1", title = "rm -rf build", kind = "execute", status = "pending" },
      options = {
        { optionId = "yes", kind = "allow_once", name = "Allow" },
        { optionId = "no", kind = "reject_once", name = "Reject" },
      },
    },
  })
  vim.wait(2000, function() return popup ~= nil end, 10)
  local seen = {}
  for _, step in ipairs(steps) do
    if step.key then
      vim.api.nvim_set_current_win(chat.ui.winnr)
      vim.api.nvim_feedkeys(keys[step.key], "mx", false)
    else
      popup.cb(vim.iter(popup.items):find(function(item) return item.label == step.pick end))
    end
    table.insert(seen, #sent == 0 and "nothing" or table.concat(sent, "+"))
  end
  return table.concat(seen, ",")
end
vim.fn.writefile({
  out.order,
  out.full,
  permission({ { pick = "Accept" } }),
  permission({ { pick = "Reject" } }),
  permission({ { pick = "View" }, { key = "reject" } }),
  permission({ { pick = nil }, { key = "accept" } }),
  permission({ { key = "reject" }, { pick = "Accept" } }),
}, vim.env.OUT)
vim.cmd("qa!")
LUA

# its own state and folder, and no $TMUX: quitting runs the chat saving (CodeCompanion is loaded),
# which must never touch your saved chats, nor the real workmux window status
cd "$work/project" || exit 1
XDG_STATE_HOME="$work/state" OUT="$work/out" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/t.lua" >/dev/null 2>&1
mapfile -t got <"$work/out" 2>/dev/null
source "$repo/tests/lib.sh"
check "Color,How,How,Pick,Pick,Pick" "${got[0]:-}" 'fields asked in natural order, a non-number asked again'
check '{"action":"accept","content":{"question_0":"Green","question_10":["A","C"],"question_2":3}}' \
  "$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(json.dumps(d, sort_keys=True, separators=(",", ":")))' "${got[1]:-null}")" 'answers sent back'
check "yes" "${got[2]:-}" 'Accept in the permission popup accepts'
check "no" "${got[3]:-}" 'Reject rejects'
check "nothing,no" "${got[4]:-}" 'View answers nothing, and the keys in the chat still answer'
check "nothing,yes" "${got[5]:-}" 'closing the popup answers nothing, and the keys in the chat still answer'
check "no,no" "${got[6]:-}" 'a pick made after a key already answered is ignored'

[ "$fails" = 0 ] && echo "ok: codecompanion questions"
exit "$fails"
