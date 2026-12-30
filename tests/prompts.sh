#!/bin/bash

# CodeCompanion prompt navigation (lua/codecompanion_agents/init.lua) in headless
# Neovim: in the prompt input <C-p>/<C-n> recall earlier prompts (newest first, stop at the
# oldest, past the newest back to empty, never over your own draft); in the chat history they
# jump between answers. Every prompt queued during a turn shows in the prompt's bar,
# also after the chat was hidden meanwhile. Runs with tests/init.lua.
# usage: tests/prompts.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-prompts-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/project" "$work/state"

cat >"$work/t.lua" <<'LUA'
vim.notify = function() end
vim.o.columns = 200 -- room for the queue bar
local out = {}
vim.cmd("CodeCompanionChat adapter=opencode")
local chat = require("codecompanion").last_chat()
local input = chat.ui.input
-- write prompts the way sending does (no agent involved)
local function say(lines)
  vim.api.nvim_buf_set_lines(input.bufnr, 0, -1, false, lines)
  chat.prompt:_write_to_chat_buffer()
end
say({ "first question", "## Steps", "second line" })
chat:add_buf_message({ role = "llm", content = "answer one\n\n## Summary\n\nmore of answer one" })
say({ "second question" })
chat:add_buf_message({ role = "llm", content = "answer two" })
local function key(k) vim.api.nvim_feedkeys(vim.keycode(k), "mx", false) end
local function text() return table.concat(vim.api.nvim_buf_get_lines(input.bufnr, 0, -1, false), "|") end

vim.api.nvim_set_current_win(input.winnr)
vim.cmd("stopinsert")
for _, k in ipairs({ "<C-p>", "<C-p>", "<C-p>", "<C-n>", "<C-n>" }) do
  key(k)
  table.insert(out, text())
end
vim.api.nvim_buf_set_lines(input.bufnr, 0, -1, false, { "my draft" })
key("<C-p>")
table.insert(out, text())

vim.api.nvim_set_current_win(chat.ui.winnr)
vim.api.nvim_win_set_cursor(0, { vim.api.nvim_buf_line_count(chat.bufnr), 0 })
local jumps = {}
for _, k in ipairs({ "<C-p>", "<C-p>", "<C-n>" }) do
  key(k)
  table.insert(jumps, vim.fn.getline("."):match("^## CodeCompanion") and "answer" or vim.fn.getline("."))
end
table.insert(out, table.concat(jumps, ","))
-- a prompt that is only "---" (a horizontal rule) recalls nothing instead of an error
say({ "---" })
chat:add_buf_message({ role = "llm", content = "answer three" })
vim.api.nvim_set_current_win(input.winnr)
vim.api.nvim_buf_set_lines(input.bufnr, 0, -1, false, {})
chat._recall_index, chat._recalled = nil, nil
vim.v.errmsg = ""
key("<C-p>")
table.insert(out, text() .. ";" .. vim.v.errmsg)
-- an attached file's "> Context:" block above an empty prompt: <C-p> still recalls, below the block
vim.api.nvim_buf_set_lines(input.bufnr, 0, -1, false, {})
chat._recall_index, chat._recalled = nil, nil
input:add_context("> - <file>README.md</file>")
key("<C-p>")
local recalled = text()
key("<C-n>")
table.insert(out, recalled .. ";" .. text())
-- prompts queued during a turn all show in the prompt's bar, each cut to its share of it
local function bar() return vim.wo[input.winnr].winbar:gsub("%%#DiagnosticWarn#", ""):gsub("%%%*", "") .. "" end
chat:btw("fix 100% of it\nmore")
table.insert(out, bar())
chat:btw(("long "):rep(200))
chat:btw("third")
local all = bar()
local fits = vim.fn.strdisplaywidth((all:gsub("%%%%", "%%"))) <= vim.api.nvim_win_get_width(input.winnr)
table.insert(out, (all:gsub("long .*…", "long…")) .. ";" .. tostring(fits) .. ";" .. #chat._queued)
chat:_inject_btw()
chat:btw("next turn")
table.insert(out, bar() .. ";" .. #chat._queued)
chat:_inject_btw()
table.insert(out, "[" .. bar() .. "]")
-- a queue that changes while the chat is hidden (<leader>ac): the bar is right when it is shown again
local toggle = require("codecompanion_agents").toggle
chat:btw("one")
toggle()
chat:btw("two")
toggle()
local grown = bar()
toggle()
chat:_inject_btw()
toggle()
table.insert(out, grown .. ";[" .. bar() .. "]")
-- the chat closed while its prompt picker is open: picking a prompt then gives no error
require("codecompanion_agents").find_prompt()
local p
vim.wait(3000, function() p = Snacks.picker.get()[1]; return p ~= nil and #p:items() > 0 end)
chat:close()
vim.wait(300)
vim.v.errmsg = ""
local picked, err = pcall(p.action, p, "confirm")
vim.wait(100)
table.insert(out, tostring(picked) .. ";" .. vim.v.errmsg .. (picked and "" or tostring(err)))
vim.fn.writefile(out, vim.env.OUT)
vim.cmd("qa!")
LUA

# its own state and folder, and no $TMUX: quitting saves the test chat (it holds "my draft"), which
# must never land in your saved chats, nor touch the real workmux window status
cd "$work/project" || exit 1
XDG_STATE_HOME="$work/state" OUT="$work/out" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/t.lua" >/dev/null 2>&1
mapfile -t got <"$work/out" 2>/dev/null
source "$repo/tests/lib.sh"
check "second question" "${got[0]:-}" '<C-p> recalls the newest prompt'
check "first question|## Steps|second line" "${got[1]:-}" '<C-p> again recalls the older, multi-line prompt, a ## heading in it included'
check "first question|## Steps|second line" "${got[2]:-}" '<C-p> stops at the oldest'
check "second question" "${got[3]:-}" '<C-n> moves back to the newer prompt'
check "" "${got[4]-x}" '<C-n> past the newest clears the prompt'
check "my draft" "${got[5]:-}" 'a typed draft is never replaced'
check "answer,answer,answer" "${got[6]:-}" 'in the history <C-p>/<C-n> land on answer headers, not ## headings inside answers'
check "second question;" "${got[7]:-}" 'a prompt that was only --- is skipped, no error'
check "> Context:|> - <file>README.md</file>||second question;> Context:|> - <file>README.md</file>||" "${got[8]:-}" '<C-p>/<C-n> work under a context block and keep it'
check "⏳ Queued, sent when OpenCode finishes: fix 100%% of it" "${got[9]:-}" 'one queued prompt shows in the bar'
check "⏳ 3 queued: 1. fix 100%% of it 2. long… 3. third;true;3" "${got[10]:-}" 'every queued prompt shows, cut to fit'
check "⏳ Queued, sent when OpenCode finishes: next turn;1" "${got[11]:-}" 'sent prompts leave the list'
check "[]" "${got[12]:-}" 'an empty queue clears the bar'
check "⏳ 2 queued: 1. one 2. two;[]" "${got[13]:-}" 'a queue that changed while the chat was hidden shows right once it is shown again'
check "true;" "${got[14]:-}" 'picking a prompt after its chat closed gives no error'

[ "$fails" = 0 ] && echo "ok: codecompanion prompts"
exit "$fails"
