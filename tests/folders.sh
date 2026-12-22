#!/bin/bash

# `@folder/` in the CodeCompanion prompt (attach_folders in lua/codecompanion_agents/init.lua):
# on send, a folder link attaches every text file under it (subfolders too, binaries left out) and
# becomes the folder's path; a folder over the size cap, or with too many files, attaches nothing and
# keeps its link.
# Runs the attach step in headless Neovim, no agent involved. Runs with
# tests/init.lua.
# usage: tests/folders.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-folders-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/project/src/sub" "$work/project/big" "$work/project/many" "$work/project/old (v1)" "$work/project/a]b" "$work/project/-notes" "$work/state"
echo 'print("a")' >"$work/project/src/a.lua"
echo 'nested' >"$work/project/src/sub/b.txt"
printf 'bin\0ary' >"$work/project/src/blob.dat"
echo 'old' >"$work/project/old (v1)/c.txt"
echo 'bracket' >"$work/project/a]b/d.txt"
echo 'dash' >"$work/project/-notes/e.txt"
head -c 500000 /dev/zero | tr '\0' x >"$work/project/big/huge.txt"
(cd "$work/project/many" && touch $(seq 1 2001))

cat >"$work/t.lua" <<'LUA'
vim.notify = function() return 1 end -- as Snacks returns the toast's id
vim.cmd("CodeCompanionChat adapter=opencode")
local chat = require("codecompanion").last_chat()
local message = { role = "user", content = "look at [@src/](src/) and [@big/](big/) and [@old (v1)/](<old (v1)/>) and [@a]b/](a]b/) and [@many/](many/) and [@-notes/](-notes/) please" }
require("codecompanion.interactions.chat.helpers.context_paths").attach({ chat = chat, message = message })
local attached = {}
for _, m in ipairs(chat.messages) do
  local path = m.context and m.context.path
  if path then
    table.insert(attached, vim.fn.fnamemodify(path, ":."))
  end
end
table.sort(attached)
vim.fn.writefile({ message.content, table.concat(attached, ",") }, vim.env.OUT)
vim.cmd("qa!")
LUA

# its own state and folder, and no $TMUX, so the throwaway chat never reaches your saved chats or workmux
cd "$work/project" || exit 1
XDG_STATE_HOME="$work/state" OUT="$work/out" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/t.lua" >/dev/null 2>&1
mapfile -t got <"$work/out" 2>/dev/null
source "$repo/tests/lib.sh"
check "look at src/ and [@big/](big/) and old (v1)/ and a]b/ and [@many/](many/) and -notes/ please" "${got[0]:-}" 'the attached folders become their paths (also with ( ) or ] in the name, or a leading -), the refused ones (too big, too many files) keep their links'
check "-notes/e.txt,a]b/d.txt,old (v1)/c.txt,src/a.lua,src/sub/b.txt" "${got[1]:-}" 'every text file under the folders is attached, subfolders included, the binary left out'

[ "$fails" = 0 ] && echo "ok: codecompanion folders"
exit "$fails"
