#!/bin/bash

# The agent gets the text you typed, whole and unchanged, and the chat shows it (lua/codecompanion_agents/init.lua),
# in headless Neovim with a fake agent (tests/agent.py) that writes down every prompt: headings (first, in the
# middle, in a code block), quotes, blank lines, a `\name` that is also a command of the agent's; prompts queued
# during a turn; under an answer that stops in a code block or ends in an image link; with a shared file in the
# chat; after a stopped turn, whose prompt is not sent again. Enter on an empty prompt sends nothing. The chat
# restored in the next Neovim shows the same text, <C-p> recalls it, and only the new prompt is sent there.
# Runs with tests/init.lua; needs python3, no real agent.
# usage: tests/text.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-text-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/project" "$work/state" "$work/store"

cat >"$work/common.lua" <<'LUA'
notes, out = {}, {}
vim.notify = function(msg) table.insert(notes, (tostring(msg):gsub("\n", "|"))) end
require("codecompanion.config").adapters.acp.opencode = function()
  return require("codecompanion.adapters").extend("opencode", { commands = { default = { "python3", vim.env.AGENT } } })
end
function put(name, value) table.insert(out, name .. "=" .. tostring(value):gsub("\n", "|")) end
-- the prompts the agent got so far, the blocks of each joined with "+"
function sent()
  local ok, lines = pcall(vim.fn.readfile, vim.env.PROMPTS)
  return vim.tbl_map(function(l) return table.concat(vim.json.decode(l), "+") end, ok and lines or {})
end
function submit(chat, text)
  chat.ui.input:add_prompt(text)
  chat:submit()
end
-- what the agent got for a prompt, once it has answered
function send(chat, text)
  local n = #sent()
  submit(chat, text)
  vim.wait(3000, function() return #sent() > n and not chat._turn_in_progress end)
  return sent()[n + 1]
end
function same(name, chat, text)
  local got = send(chat, text)
  put(name, got == text and "same" or got)
end
function shown(chat, edit)
  local text = table.concat(vim.api.nvim_buf_get_lines(chat.bufnr, 0, -1, false), "\n")
  vim.fn.writefile(vim.split(edit and edit(text) or text, "\n"), vim.env.SHOWN)
end
function finish()
  vim.fn.writefile(out, vim.env.OUT)
  vim.cmd("qa!")
end
LUA

cat >"$work/type.lua" <<'LUA'
local function new_chat()
  vim.cmd("CodeCompanionChat adapter=opencode")
  local chat = require("codecompanion").last_chat()
  vim.wait(10000, function() return chat.acp_connection and chat.acp_connection.session_id ~= nil end)
  return chat
end
vim.fn.writefile({ "x" }, "a.txt")
local png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
local file = io.open("shot.png", "wb")
file:write(vim.base64.decode(png))
file:close()

local chat = new_chat()
send(chat, "say look: !\\[shot\\](shot.png)")
same("answer_image", chat, "next")
send(chat, "say so:\n```lua\nlocal a")
put("answer_code", send(chat, "see [@a.txt](a.txt) and [@shot.png](shot.png)\n\n## Then"))
send(chat, "say ```\ndone")
require("codecompanion.interactions.shared.slash_commands.file")
  .new({ Chat = chat, config = require("codecompanion.config").interactions.chat.slash_commands.file })
  :output({ path = vim.fs.abspath("a.txt") })
send(chat, "the file")
same("shared_file", chat, "one\n\n> quoted\n\ntwo")
local before = #sent()
chat:submit()
vim.wait(500, function() return #sent() > before end)
put("nothing", #sent() - before)
chat:add_image_message({ path = "shot.png", mimetype = "image/png", base64 = png })
put("image_alone", send(chat, ""))

chat = new_chat()
same("first", chat, "## Task\n\ndo it")
same("middle", chat, "before\n\n## Heading\n\n\nafter\n# Title\nend")
same("code", chat, "look:\n```md\n# a\n## Me too\n\n\n- b\n```\n    ## code")
same("quote", chat, "> quoted\n\n> twice\n\nmy answer")
same("quote_only", chat, "> quoted")
require("codecompanion.interactions.chat.acp.commands").register_commands(
  chat.acp_connection.session_id,
  { { name = "review", description = "" }, { name = "test", description = "" } }
)
same("backslash", chat, "/review C:\\src\\review now, `a\\test`")
put("image", send(chat, "## Look\n\n[@shot.png](shot.png)"))
submit(chat, "quiet")
submit(chat, "queued\n## Heading\n\n\nmore")
submit(chat, "> quoted\n\n## Heading")
put("queued", #chat._queued)
vim.wait(5000, function() return #chat._queued == 0 and not chat._turn_in_progress end)
put("queue", sent()[#sent()])
-- a stopped turn, then a prompt; and one still without an answer when Neovim quits
submit(chat, "wait")
vim.wait(3000, function() return sent()[#sent()] == "wait" end)
chat:stop()
vim.wait(3000, function() return not chat._turn_in_progress end)
same("after_stop", chat, "## Other\n\nplan")
submit(chat, "wait")
vim.wait(3000, function() return sent()[#sent()] == "wait" end)
shown(chat, function(text) -- the agent got a path and an image for the link, so that is what its history shows
  return (text:gsub("## Look\n\n%[@shot%.png%]%(shot%.png%)", "[image]\n\n## Look\n\nshot.png"))
end)
finish()
LUA

cat >"$work/restore.lua" <<'LUA'
vim.api.nvim_exec_autocmds("User", { pattern = "PersistenceLoadPost" })
local open = require("codecompanion.interactions.chat").buf_get_chat
vim.wait(10000, function()
  local restored = vim.iter(notes):any(function(n) return vim.startswith(n, "Restored") end)
  return restored and not (open()[1].chat._loaded or open()[1].chat._drawing)
end)
local chat = open()[1].chat
shown(chat)
vim.api.nvim_set_current_win(chat.ui.input.winnr)
vim.cmd("stopinsert")
local recalled = {}
for _ = 1, 20 do
  vim.api.nvim_feedkeys(vim.keycode("<C-p>"), "mx", false)
  recalled[chat.ui.input:get_prompt()] = true
end
put("recalled", recalled["## Task\n\ndo it"] and recalled["> quoted\n\n> twice\n\nmy answer"] and recalled["> quoted"])
chat.ui.input:clear_prompt()
chat:submit()
vim.wait(1000, function() return #sent() > 0 end)
put("empty", #sent())
same("restored", chat, "go on\n\n## And")
finish()
LUA

# run <script>: both in the same folder, with the same state and agent sessions; no $TMUX
run() {
  (cd "$work/project" && env -u TMUX AGENT="$repo/tests/agent.py" AGENT_LOG="$work/log" AGENT_STORE="$work/store" \
    PROMPTS="$work/$1.prompts" SHOWN="$work/$1.shown" XDG_STATE_HOME="$work/state" OUT="$work/$1.out" timeout 60 \
    nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/common.lua" -c "luafile $work/$1.lua") >/dev/null 2>&1
}
run type
run restore

declare -A got
while IFS='=' read -r name value; do got[$name]=$value; done < <(cat "$work/type.out" "$work/restore.out" 2>/dev/null)
source "$repo/tests/lib.sh"
check same "${got[first]:-}" 'a prompt that starts with a heading, the first in its chat'
check 0 "${got[nothing]:-}" 'Enter on an empty prompt sends nothing'
check "[image]" "${got[image_alone]:-}" 'but an image you shared goes out without any text'
check same "${got[middle]:-}" 'headings in the middle, two blank lines'
check same "${got[code]:-}" 'headings in a code block, and an indented one'
check same "${got[quote]:-}" 'a prompt that starts with a quote'
check same "${got[quote_only]:-}" 'a prompt that is only a quote'
check same "${got[backslash]:-}" "a \\name in a path or code stays, also when the agent has a command of that name"
check "[image]+## Look||shot.png" "${got[image]:-}" 'a linked image is attached, the heading above it kept'
check "2 queued|## Heading|||more||> quoted||## Heading" "${got[queued]:-} ${got[queue]:-}" 'two prompts queued during a turn go out whole'
check same "${got[after_stop]:-}" 'the prompt after a stopped turn goes out without the stopped one'
check same "${got[answer_image]:-}" "an image the agent linked in its answer is not attached to your next prompt"
check "[image]+see a.txt and shot.png||## Then" "${got[answer_code]:-}" 'under an answer that stops in a code block: links still become paths, images are attached'
check same "${got[shared_file]:-}" 'a quote in a chat with a shared file'
check "" "$(diff "$work/type.shown" "$work/restore.shown" 2>&1)" 'the restored chat shows what the chat showed'
check "wait" "$(tail -1 "$work/restore.shown" 2>/dev/null)" 'up to the prompt that got no answer'
check true "${got[recalled]:-}" '<C-p> recalls whole prompts there, headings and quotes included'
check 0 "${got[empty]:-}" 'Enter on an empty prompt sends none of them again'
check same "${got[restored]:-}" 'and a new prompt goes out without them'

[ "$fails" = 0 ] && echo "ok: codecompanion prompt text"
exit "$fails"
