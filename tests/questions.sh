#!/bin/bash

# CodeCompanion question popups end to end: an ACP elicitation/create (Claude-style form) goes
# through the real patched request handler in lua/codecompanion_agents/init.lua to
# lua/codecompanion_agents/questions.lua with scripted popups, and the answers reach the agent. The popup cases (own
# answer, cancel, every field skipped) are in tests/ai-modules.sh.
# And the permission popup: a session/request_permission is answered with what you pick; View and
# closing the popup answer nothing and leave the g1..g4 keys working, and a pick made after one of
# those keys is ignored.
# With real Snacks popups: none opens while you type or while another list or input is open (it opens
# after, and every question gets its answer), a permission popup closes when a key answers it, and a
# question still waiting when you stop the agent is cancelled.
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
local function permission_conn(sent)
  return setmetatable({
    adapter = chat.adapter,
    chat = chat,
    session_id = "s1",
    _pending_permissions = {},
    subagents = { handle_session_update = function() return false end, is_known_session = function() return true end },
    send_result = function(_, _, result)
      table.insert(sent, result.outcome.optionId or result.outcome.outcome)
    end,
  }, { __index = Connection })
end
local request = {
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
}
local function permission(steps)
  local sent, popup = {}, nil
  local conn = permission_conn(sent)
  vim.ui.select = function(items, _, cb) popup = { items = items, cb = cb } end
  conn:handle_incoming_request_or_notification(vim.deepcopy(request))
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

-- real popups from here on, called after the scripted ones above
local function real_popups()
  local seen = {}
  vim.ui.select, vim.ui.input = Snacks.picker.select, Snacks.input.input
  local function popup() return Snacks.picker.get({ source = "select" })[1] end
  local function shown(title, ms)
    vim.wait(ms or 3000, function() return popup() ~= nil and popup().title:find(title, 1, true) ~= nil end, 10)
    return popup() and popup().title or "none"
  end
  local function confirm()
    vim.wait(2000, function() return #popup():items() > 0 end, 10)
    popup():action("confirm")
  end
  local function press(keys_) vim.api.nvim_feedkeys(keys_, "tx", false) end

  -- a permission request while you type: no popup, then one, which a key pressed in the chat closes
  local sent = {}
  vim.api.nvim_set_current_win(chat.ui.winnr)
  press("l")
  permission_conn(sent):handle_incoming_request_or_notification(vim.deepcopy(request))
  local typing = shown("", 600)
  local after = shown("rm -rf build")
  vim.api.nvim_set_current_win(chat.ui.winnr)
  press(keys.reject)
  vim.wait(500, function() return popup() == nil end, 10)
  table.insert(seen, ("%s|%s|%s|%s"):format(typing, after:match("rm %-rf.*") or after, table.concat(sent, "+"), shown("", 100)))

  -- two questions while a list is open, then while an input is: each opens after what is open closes
  local answers = {}
  local conn = setmetatable({
    adapter = { formatted_name = "Claude Code" },
    send_result = function(_, id, result)
      table.insert(answers, id .. (result.content and result.content.q or result.action))
    end,
  }, { __index = Connection })
  local function ask(id)
    conn:handle_incoming_request_or_notification({ id = id, method = "elicitation/create", params = {
      mode = "form", message = "Q" .. id,
      requestedSchema = { type = "object", properties = { q = { type = "string", enum = { "A", "B" } } } },
    } })
  end
  vim.wait(1100) -- since the last key
  vim.ui.select({ "x" }, { prompt = "Mine" }, function() end)
  ask(1)
  ask(2)
  local titles = { shown("Q", 500) }
  popup():close()
  for _ = 1, 2 do
    table.insert(titles, shown("Q"))
    confirm()
    vim.wait(200)
  end
  table.sort(answers)
  table.insert(seen, table.concat(titles, ",") .. "|" .. table.concat(answers, ","))
  vim.ui.input({ prompt = "Mine" }, function() end)
  ask(3)
  local during = shown("Q", 500)
  vim.api.nvim_win_close(0, true)
  table.insert(seen, during .. "," .. shown("Q"))
  popup():close()
  vim.wait(200)

  -- stopped before the question could open
  answers = {}
  conn._active_prompt = { options = {} }
  press("l")
  ask(4)
  conn._active_prompt.options.status = "cancelled" -- as PromptBuilder:cancel sets it
  vim.wait(3000, function() return #answers > 0 end, 10)
  table.insert(seen, table.concat(answers, ",") .. "|" .. shown("", 100))
  return unpack(seen)
end
vim.fn.writefile({
  out.order,
  out.full,
  permission({ { pick = "Accept" } }),
  permission({ { pick = "Reject" } }),
  permission({ { pick = "View" }, { key = "reject" } }),
  permission({ { pick = nil }, { key = "accept" } }),
  permission({ { key = "reject" }, { pick = "Accept" } }),
  real_popups(),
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
check "none|rm -rf build|no|none" "${got[7]:-}" 'no permission popup while you type, one after; a key in the chat closes it'
check "Mine,Q1,Q2|1A,2A" "${got[8]:-}" 'two questions wait for an open list, then for each other, and both are answered'
check "none,Q3" "${got[9]:-}" 'a question waits for an open input'
check "4cancel|none" "${got[10]:-}" 'a question still waiting when you stop the agent is cancelled, without a popup'

[ "$fails" = 0 ] && echo "ok: codecompanion questions"
exit "$fails"
