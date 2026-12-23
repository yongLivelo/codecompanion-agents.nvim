#!/bin/bash

# `@file` and `@folder/` links in the CodeCompanion prompt (links_to_paths in
# lua/codecompanion_agents/init.lua): on send each becomes its path, and nothing else is sent or listed
# as context; one that names nothing stays as typed. A file picked with /file is still shared.
# Runs the attach step in headless Neovim, no agent involved. Runs with
# tests/init.lua.
# usage: tests/folders.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-folders-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/project/src/sub" "$work/project/old (v1)" "$work/project/a]b" "$work/project/-notes" "$work/state"
echo 'print("a")' >"$work/project/src/a.lua"
echo 'nested' >"$work/project/src/sub/b.txt"

cat >"$work/t.lua" <<'LUA'
vim.cmd("CodeCompanionChat adapter=opencode")
local chat = require("codecompanion").last_chat()
local text = "look at [@src/](src/) and [@src/a.lua](src/a.lua) and [@old (v1)/](<old (v1)/>) and [@a]b/](a]b/) and [@-notes/](-notes/) and [@gone/](gone/) please"
vim.api.nvim_buf_set_lines(chat.ui.input.bufnr, 0, -1, false, { text })
chat.prompt:_write_to_chat_buffer()
local message = { role = "user", content = text }
require("codecompanion.interactions.chat.helpers.context_paths").attach({ chat = chat, message = message })
local function shared()
  return vim.iter(chat.messages):filter(function(m) return m.context and m.context.path end):totable()
end
local out = { message.content, #shared() .. " " .. #chat.context_items }
require("codecompanion.interactions.shared.slash_commands.file")
  .new({ Chat = chat, config = require("codecompanion.config").interactions.chat.slash_commands.file })
  :output({ path = vim.fs.abspath("src/a.lua") })
table.insert(out, tostring(#shared()))
vim.fn.writefile(out, vim.env.OUT)
vim.cmd("qa!")
LUA

# its own state and folder, and no $TMUX, so the throwaway chat never reaches your saved chats or workmux
cd "$work/project" || exit 1
XDG_STATE_HOME="$work/state" OUT="$work/out" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/t.lua" >"$work/log" 2>&1
mapfile -t got <"$work/out" 2>/dev/null
source "$repo/tests/lib.sh"
check "look at src/ and src/a.lua and old (v1)/ and a]b/ and -notes/ and [@gone/](gone/) please" "${got[0]:-}" 'links become their paths (also with ( ) or ] in the name, or a leading -), one to nothing stays'
check "0 0" "${got[1]:-}" 'no file is shared or listed as context'
check "1" "${got[2]:-}" 'a file picked with /file is still shared'

[ "$fails" = 0 ] && echo "ok: codecompanion folders"
exit "$fails"
