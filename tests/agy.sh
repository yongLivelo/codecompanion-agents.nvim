#!/bin/bash

# Deleting an agy session (delete_session in lua/codecompanion_agents/init.lua, what the session
# picker's <C-d> runs), in a fake agy store under a temp $HOME: it removes what agy's own delete (F4)
# removes (the conversation's database, brain/ folder, annotations file and its rows in
# conversation_summaries.db) and keeps the other conversation; it refuses while a process has the
# conversation open and refuses an id that is not a UUID. Needs sqlite3.
# usage: tests/agy.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-agy-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT
A=11111111-2222-3333-4444-555555555555
B=66666666-7777-8888-9999-000000000000
store=$work/home/.gemini/antigravity-cli
mkdir -p "$store/conversations" "$store/annotations"
for id in $A $B; do
  for f in .db .db-wal .db-shm; do echo x >"$store/conversations/$id$f"; done
  mkdir -p "$store/brain/$id" && echo x >"$store/brain/$id/plan.md"
  echo x >"$store/annotations/$id.pbtxt"
done
sqlite3 "$store/conversation_summaries.db" "
CREATE TABLE conversation_summaries (conversation_id TEXT PRIMARY KEY, summary TEXT);
CREATE TABLE conversation_parents (conversation_id TEXT, parent_id TEXT);
CREATE VIRTUAL TABLE conversations_fts USING fts5(conversation_id, text);
INSERT INTO conversation_summaries VALUES ('$A', 'a'), ('$B', 'b');
INSERT INTO conversation_parents VALUES ('$A', '$B'), ('$B', '');
INSERT INTO conversations_fts VALUES ('$A', 'a'), ('$B', 'b');"

cat >"$work/t.lua" <<'LUA'
vim.env.HOME = vim.env.FAKE_HOME
local function up(f, name)
  for i = 1, 255 do
    local n, v = debug.getupvalue(f, i)
    if n == nil or n == name then return v end
  end
end
local delete = up(require("codecompanion_agents").sessions, "delete_session")
local out = {}
local held = io.open(vim.env.STORE .. "/conversations/" .. vim.env.A .. ".db-wal")
table.insert(out, delete("agy", vim.env.A))
held:close()
table.insert(out, delete("agy", "../" .. vim.env.A:sub(4)))
table.insert(out, delete("agy", vim.env.A))
vim.fn.writefile(out, vim.env.OUT)
vim.cmd("qa!")
LUA
FAKE_HOME="$work/home" STORE="$store" A=$A XDG_STATE_HOME="$work/state" OUT="$work/out" timeout 30 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/t.lua" >/dev/null 2>&1
mapfile -t got <"$work/out" 2>/dev/null
rows() { sqlite3 "$store/conversation_summaries.db" "SELECT count(*) FROM conversation_summaries WHERE conversation_id='$1'; SELECT count(*) FROM conversation_parents WHERE conversation_id='$1'; SELECT count(*) FROM conversations_fts WHERE conversation_id='$1';" | tr '\n' ' '; }
files() { for f in "conversations/$1.db" "conversations/$1.db-wal" "conversations/$1.db-shm" "brain/$1" "annotations/$1.pbtxt"; do present "$store/$f"; done | tr '\n' ' '; }
source "$repo/tests/lib.sh"
check "in_use" "${got[0]:-}" 'refused while a process has the conversation open'
check "failed" "${got[1]:-}" 'refused for an id that is not a UUID'
check "ok" "${got[2]:-}" 'deleted once nothing has it open'
check "no no no no no " "$(files $A)" 'its database, brain/ folder and annotations file are gone'
check "0 0 0 " "$(rows $A)" 'and its summary, parent link and search rows'
check "yes yes yes yes yes " "$(files $B)" 'the other conversation keeps its files'
check "1 1 1 " "$(rows $B)" 'and its rows'

[ "$fails" = 0 ] && echo "ok: codecompanion agy delete"
exit "$fails"
