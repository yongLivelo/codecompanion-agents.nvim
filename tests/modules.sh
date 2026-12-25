#!/bin/bash

# The AI chat's plain modules, without the plugins or any agent (`nvim -l`, under a second):
# lua/codecompanion_agents/usage_limit.lua reads Claude's "resets 7pm (Asia/Manila)" / "7:30am" / "resets <date>, 3am",
# Codex's "try again at 8:15 PM." (also with a date), nothing from another error, a reset across a
# DST change in the right hour, one just past as due now, and tells a limit without a time (agy's) from other errors;
# lua/codecompanion_agents/network.lua tells a lost connection from a limit and a server error;
# lua/codecompanion_agents/questions.lua answers a form with scripted popups: fields in natural order (question_2
# before question_10), a non-number (or a fraction for an integer) asked again, multi-select,
# "Type my own answer" landing in the <key>_custom field (Esc there cancels), cancel, every field skipped sending an empty object (not []), and JSON nulls
# in the form read as absent, and a long answer shown in full in the popup's preview, and a form it
# can't read (a field that isn't an object) cancelled instead of an error;
# lua/codecompanion_agents/saved_chats.lua keeps the saved chats this Neovim never reopened, writes open ones fresh,
# drops a restored chat that was closed, keeps a still-loading chat's entry and draft, and saves a
# pending usage-limit "continue" and the session's folder;
# lua/codecompanion_agents/chat_files.lua finds files for `@` in a temp folder (needs fd and fzf);
# lua/codecompanion_agents/init.lua's setup, called twice, doesn't double its autocmds.
# usage: tests/modules.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/ai-modules-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT

cat >"$work/t.lua" <<'LUA'
package.path = vim.env.LUA_DIR .. "/?.lua;" .. vim.env.LUA_DIR .. "/?/init.lua;" .. package.path
local out = {}
local function put(v) table.insert(out, tostring(v)) end

-- usage limit: the minute "continue" would go out (reset + 60 s), as the chat shows it
local limit = require("codecompanion_agents.usage_limit")
local now = os.time({ year = 2026, month = 12, day = 9, hour = 12, min = 0, sec = 0 })
local function at(text, t)
  local wait = limit.reset_in(text, t or now)
  return wait and os.date("%b %d %H:%M", (t or now) + wait + 60) or "nil"
end
put(at("Internal error: You've hit your 5-hour limit · resets 7pm (Asia/Manila)"))
put(at("You've hit your 5-hour limit · resets 7:30am (Asia/Manila)")) -- past today: tomorrow
put(at("You've hit your weekly limit · resets Dec 12, 3am (Asia/Manila)"))
put(at("You've hit your weekly limit · resets Jan 2, 3am (Asia/Manila)")) -- next year's
put(at("You've hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/settings/usage to purchase more credits or try again at 8:15 PM."))
put(at("You've hit your usage limit. Upgrade to Pro or try again at Dec 10th, 2026 3:45 PM."))
put(at("Internal error: connection reset"))
-- DST ends Nov 1, 2026 (the test runs in America/Los_Angeles): 7pm on Nov 2 is 19:00 standard time
put(at("You've hit your weekly limit · resets Nov 2, 7pm (America/Los_Angeles)",
  os.time({ year = 2026, month = 10, day = 31, hour = 12, min = 0, sec = 0 })))
-- just past: that reset, not tomorrow's (also across midnight); 10 minutes past: tomorrow
local late = {}
for _, r in ipairs({ { "12pm", 0 }, { "12pm", 20 }, { "12pm", 600 }, { "11:59pm", 12 * 3600 + 30 } }) do
  table.insert(late, limit.reset_in("You've hit your 5-hour limit · resets " .. r[1] .. " (Asia/Manila)", now + r[2]))
end
local just_past = table.concat(late, " ")
put(tostring(limit.is_limit("You have exhausted your quota on this model.")) .. " "
  .. tostring(limit.is_limit("Internal error: connection reset")))

-- questions: popups answered from a script; returns what goes back to the agent and the prompts asked
local questions = require("codecompanion_agents.questions")
local function run(answers, schema)
  local sent, asked = nil, {}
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
  questions.answer({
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
  }, function(result) sent = result end)
  return sent, asked
end
local esc_own = {}
local sent, asked = run({ "Green", "three", "3.5", "3", "[ ] A", "[ ] C", "Done" })
put(table.concat(vim.tbl_map(function(p) return p:match("^(%w+)") end, asked), ","))
put(vim.json.encode(sent))
sent = run({ "Type my own", "Purple", "3", "Done" })
put(vim.json.encode(sent.content))
sent = run({})
put(sent.action)
-- Esc in "Type my own answer" on the last question, picked from a single choice and from a multi-select
for _, answers in ipairs({ { "Type my own" }, { "[ ] A", "Type my own" } }) do
  local field = { type = answers[2] and "array" or "string", description = "Which?" }
  field[answers[2] and "items" or "oneOf"] = answers[2] and { anyOf = { { const = "A", title = "A" } } } or { { const = "A", title = "A" } }
  sent = run(answers, { type = "object", required = { "q" }, properties = { q = field, q_custom = { type = "string" } } })
  table.insert(esc_own, vim.json.encode(sent))
end
sent = run({ "" }, { type = "object", properties = { note = { type = "string", description = "Anything else?" } } })
put(sent.action .. " " .. vim.json.encode(sent.content))
-- JSON null for the message (vim.NIL) and an array field without items: asked, not an error
vim.ui.input = function(_, cb) cb("x") end
local ok, err = pcall(questions.answer, {
  mode = "form",
  message = vim.NIL,
  requestedSchema = { type = "object", properties = { tags = { type = "array" } } },
}, function(result) sent = result end)
put(ok and sent.action or tostring(err))

-- saved chats: which entries are written on quit
local saved_chats = require("codecompanion_agents.saved_chats")
local function ids(list)
  return table.concat(vim.tbl_map(function(e) return e.sessionId or ("draft=" .. tostring(e.draft)) end, list), ",")
end
local file = {
  { agent = "claude_code", sessionId = "mine" }, -- restored here, then closed: dropped
  { agent = "codex", sessionId = "codex-out" }, -- never reopened (Codex logged out): kept
  { agent = "opencode", sessionId = "other-nvim" }, -- added by another Neovim: kept
  { agent = "opencode", sessionId = "open-here" }, -- open here: written fresh, not twice
  { agent = "agy", sessionId = "slow", draft = "saved draft" }, -- still loading here
}
local kept, pending = saved_chats.merge(file, {
  { agent = "opencode", session = "open-here", used = true, title = "T", visible = true, draft = "" },
  { agent = "opencode", session = "empty", used = false, draft = "" }, -- unused: not saved
  { agent = "claude_code", session = "fresh", used = false, draft = "typed" }, -- draft only
  { agent = "agy", session = "slow-new", used = false, draft = "", restoring = true, entry = file[5] },
}, { mine = true, ["open-here"] = true, slow = true })
put(ids(kept) .. " " .. tostring(pending))
put(kept[#kept].draft) -- the loading chat keeps its saved draft while nothing is typed
put(ids((saved_chats.merge(file, {}, {})))) -- restored nothing: the whole record stays
-- a restored chat whose agent didn't start, then a prompt sent in it (a new session): both are kept
put(ids((saved_chats.merge({ { agent = "codex", sessionId = "nostart", draft = "d" } }, {
  { agent = "codex", session = "new", used = true, draft = "", restoring = true, entry = { agent = "codex", sessionId = "nostart", draft = "d" } },
}, { nostart = true }))))
-- setup called again (:Lazy reload) replaces its autocmds instead of adding a second set
local agents = require("codecompanion_agents")
agents.setup({ status = false })
local once = #vim.api.nvim_get_autocmds({})
agents.setup({ status = false })
put(#vim.api.nvim_get_autocmds({}) - once)
-- adapter() on your own ACP adapter that sets no clientCapabilities
local made, adapter = pcall(agents.adapter, { name = "mine", type = "acp", parameters = {} })
put(made and tostring(adapter.parameters.clientCapabilities.elicitation ~= nil) or tostring(adapter))
-- JSON null anywhere in a form (a field's title and description, `required`, an option's title): asked, no error
vim.ui.select = function(items, _, cb) cb(items[1], 1) end
sent = nil
ok, err = pcall(questions.answer, vim.json.decode([[{"mode":"form","message":"Q","requestedSchema":{"type":"object",
  "required":null,"properties":{"c":{"type":"string","title":null,"description":null,"oneOf":[{"const":"A","title":null}]}}}}]]),
  function(result) sent = result end)
put(ok and vim.json.encode(sent and sent.content) or tostring(err))
-- a long answer is shown in full in snacks' preview pane; short ones keep the plain list
local shown = {}
vim.ui.select = function(items, opts, cb)
  table.insert(shown, (opts.snacks and opts.snacks.preview or "none") .. ":" .. tostring(items[1].preview and items[1].preview.text))
  cb(items[1], 1)
end
for _, desc in ipairs({ "short", string.rep("long ", 20) }) do
  questions.answer({ mode = "form", message = "Q", requestedSchema = { type = "object", properties = {
    c = { type = "string", description = "Which?", oneOf = { { const = "a", title = "A", description = desc } } } } } }, function() end)
end
put(table.concat(vim.tbl_map(vim.trim, shown), "|"))
-- a form the popups can't read (a field that isn't an object, fields sent as a list): cancelled, no error
local answers = {}
for _, schema in ipairs({ { properties = { q = 5 } }, { properties = { { type = "string" } } }, { properties = { a = { type = "string" }, b = true } } }) do
  vim.ui.input = function(_, cb) cb("x") end
  ok, err = pcall(questions.answer, { mode = "form", requestedSchema = schema }, function(result) table.insert(answers, result.action) end)
  if not ok then table.insert(answers, tostring(err)) end
end
put(table.concat(answers, ","))
put(saved_chats.merge({}, { { agent = "claude_code", session = "s", used = true, draft = "", limit_at = 1700000000 } }, {})[1].limit_at)
put(saved_chats.merge({}, { { agent = "opencode", session = "s", used = true, draft = "", cwd = "/origin" } }, {})[1].cwd)
put(table.concat(esc_own, " "))
put(just_past)
-- `@` file search: the link each typed text gets first (or how many items), and the columns it replaces
vim.fn.chdir(vim.env.FILES)
local source = require("codecompanion_agents.chat_files").new()
for _, line in ipairs({ "see @src/init", "@my note", "@mynote", "a@b" }) do
  local result
  source:get_completions({ line = line .. " tail", cursor = { 3, #line } }, function(r) result = r end)
  vim.wait(5000, function() return result ~= nil end, 10)
  local edit = result and result.items[1] and result.items[1].textEdit
  put(edit and ("%s %d:%d-%d:%d"):format(edit.newText, edit.range.start.line, edit.range.start.character,
    edit.range["end"].line, edit.range["end"].character) or result and #result.items or "no answer")
end
-- Claude adds the year to a reset in the next one: hours from Dec 9, 12:00 to Jan 2, 3:00
put((limit.reset_in("You've hit your weekly limit · resets Jan 2, 2027, 3am (Asia/Manila)", now) or 0) / 3600)

-- lost connection: errors of Claude and OpenCode that are one, and some that are not
local is_lost = require("codecompanion_agents.network").is_lost
local lost = {}
for _, err in ipairs({
  "Internal error: API Error: Connection lost while your computer was asleep",
  "Internal error: Request timed out. Check your internet connection and proxy settings",
  "Internal error: API Error: Stream idle timeout - partial response received",
  "Can't reach opencode.ai. Check the network connection. (The operation timed out.)",
  "Internal error: You've hit your 5-hour limit · resets 7pm (Asia/Manila)",
  "Internal error: API Error: 500 Internal server error",
}) do
  table.insert(lost, tostring(is_lost(err)))
end
put(table.concat(lost, " "))
-- a check while an earlier one's lookup still hangs
vim.uv.getaddrinfo = function() return true end
local network, online = require("codecompanion_agents.network"), "no answer"
network.online("opencode", function() end)
network.online("opencode", function(ok) online = ok end)
vim.wait(500, function() return online ~= "no answer" end)
put(online)
vim.fn.writefile(out, vim.env.OUT)
LUA
mkdir -p "$work/files/src" && touch "$work/files/src/init.lua" "$work/files/src/other.lua" "$work/files/my note.txt" "$work/files/b.txt"

TZ=America/Los_Angeles LUA_DIR="$repo/lua" FILES="$work/files" XDG_STATE_HOME="$work/state" OUT="$work/out" timeout 30 nvim -l "$work/t.lua" >/dev/null 2>&1
mapfile -t got <"$work/out" 2>/dev/null
source "$repo/tests/lib.sh"
sorted() { python3 -c 'import json,sys; print(json.dumps(json.loads(sys.argv[1]), sort_keys=True, separators=(",", ":")))' "${1:-null}"; }
check "Dec 09 19:01" "${got[0]:-}" 'resets 7pm: continue at 19:01'
check "Dec 10 07:31" "${got[1]:-}" 'resets 7:30am, already past: tomorrow'
check "Dec 12 03:01" "${got[2]:-}" 'a reset with a date'
check "Jan 02 03:01" "${got[3]:-}" 'a January date read in December is next year'"'"'s'
check "Dec 09 20:16" "${got[4]:-}" 'Codex: "try again at 8:15 PM."'
check "Dec 10 15:46" "${got[5]:-}" 'Codex: "try again at <date> 3:45 PM."'
check "nil" "${got[6]:-}" 'another error gives no reset'
check "Nov 02 19:01" "${got[7]:-}" 'a reset across a DST change lands on the right hour'
check "true false" "${got[8]:-}" 'agy'"'"'s quota error is a limit, a connection error is not'
check "Color,How,How,How,Pick,Pick,Pick" "${got[9]:-}" 'fields asked in natural order, a non-number or a fraction for an integer asked again'
check '{"action":"accept","content":{"question_0":"Green","question_10":["A","C"],"question_2":3}}' "$(sorted "${got[10]:-}")" 'answers sent back'
check '{"question_0_custom":"Purple","question_10":[],"question_2":3}' "$(sorted "${got[11]:-}")" 'own answer goes to the _custom field'
check cancel "${got[12]:-}" 'closing a popup cancels'
check "accept {}" "${got[13]:-}" 'every field skipped: content is an empty object'
check "accept" "${got[14]:-}" 'a null message and an array field without items are asked, no error'
check "codex-out,other-nvim,open-here,draft=typed,slow true" "${got[15]:-}" 'saved chats: kept, written fresh and dropped entries'
check "saved draft" "${got[16]:-}" 'a chat still loading keeps its saved draft'
check "mine,codex-out,other-nvim,open-here,slow" "${got[17]:-}" 'a Neovim that restored nothing keeps the whole record'
check "nostart,new" "${got[18]:-}" 'a prompt sent in a restored chat whose agent did not start keeps the saved session too'
check "0" "${got[19]:-}" 'a second setup adds no autocmds'
check "true" "${got[20]:-}" 'adapter() on an adapter without clientCapabilities adds elicitation'
check '{"c":"A"}' "${got[21]:-}" 'JSON null for a title, description or required list in a question form is read as absent'
check "none:nil|preview:A  — long long long long long long long long long long long long long long long long long long long long" "${got[22]:-}" 'a long answer shows in full in the popup preview, a short one has none'
check "cancel,cancel,cancel" "${got[23]:-}" 'a question form with a field that is not an object is cancelled, not an error that leaves the agent waiting'
check "1700000000" "${got[24]:-}" 'a chat waiting for a usage-limit reset saves when "continue" goes out'
check "/origin" "${got[25]:-}" 'a used chat saves the folder its session belongs to'
check '{"action":"cancel"} {"action":"cancel"}' "${got[26]:-}" 'Esc in "Type my own answer" cancels, from a single choice and a multi-select'
check "0 0 85800 0" "${got[27]:-}" 'a reset less than 10 min past is due now, also across midnight; later it means tomorrow'
check "[@src/init.lua](src/init.lua) 2:4-2:13" "${got[28]:-}" '@ search: the best match replaces the typed text from the @ to the cursor'
check "0" "${got[29]:-}" '@ search: a space ends what is searched'
check "[@my note.txt](<my note.txt>) 2:0-2:7" "${got[30]:-}" '@ search: a path with a space goes in <>'
check "0" "${got[31]:-}" '@ search: an @ inside a word finds nothing'
check "567" "${got[32]:-}" 'a reset with the year ("Jan 2, 2027, 3am") is read, in the right year'
check "true true true true false false" "${got[33]:-}" 'a lost connection is told from a limit and a server error'
check "nil" "${got[34]:-}" 'a check while an earlier lookup still hangs does not know, instead of saying offline'

[ "$fails" = 0 ] && echo "ok: ai modules"
exit "$fails"
