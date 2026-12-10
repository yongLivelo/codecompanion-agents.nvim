#!/bin/bash

# The AI session picker (session_picker in lua/codecompanion_agents/init.lua) in headless
# Neovim: <leader>ao lists the open chats numbered like the agent bar, <Tab> selects, <C-x> closes
# the selected chats and the picker comes back with the list rebuilt, <CR> shows a chat, and
# <C-d> on a new chat (no prompt sent, so no saved session) deletes it after the Yes/No popup.
# <leader>as with two saved sessions picked at once while an empty chat is open: each opens in a
# chat of its own and both survive (sharing that chat made the agent delete the first), and the
# picker shows their time in local time (agents send UTC). Codex logged in under $CODEX_HOME is listed.
# Runs with tests/init.lua; needs `opencode` installed.
# usage: tests/sessions.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-sessions-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/project" "$work/state"

cat >"$work/t.lua" <<'LUA'
local notes = {}
vim.notify = function(msg) table.insert(notes, msg) end
local out = {}
local function key(k) vim.api.nvim_feedkeys(vim.keycode(k), "mx", false) end
local function picker()
  local p
  vim.wait(3000, function()
    p = Snacks.picker.get()[1]
    return p ~= nil and #p:items() > 0
  end)
  return p
end
local function texts(p)
  return table.concat(vim.tbl_map(function(item) return item.text end, p:items()), " | ")
end
vim.cmd("CodeCompanionChat adapter=opencode")
local first = require("codecompanion").last_chat()
vim.cmd("CodeCompanionChat adapter=opencode")
local second = require("codecompanion").last_chat()
vim.cmd("wincmd t")
key(" ao")
local p = picker()
table.insert(out, texts(p))
-- select chat 1 (the list starts on it) and close it
p.list:select(p:items()[1])
p:action("close_chats")
vim.wait(500)
p = picker()
table.insert(out, #require("codecompanion.interactions.chat").buf_get_chat() .. " open; " .. texts(p))
-- <CR> shows the remaining chat
p:action("confirm")
vim.wait(300)
table.insert(out, tostring(second.ui:is_visible() and vim.api.nvim_win_get_buf(0) == second.bufnr))
-- a new chat (no prompt yet): <C-d> deletes it too, after the popup
local asked
vim.ui.select = function(choices, opts, cb) asked = opts.prompt; cb(choices[1]) end
key(" ao")
p = picker()
p:action("delete_sessions")
local function deleted()
  return vim.iter(notes):find(function(n) return n:match("^Deleted") end)
end
vim.wait(2000, deleted)
table.insert(out, #require("codecompanion.interactions.chat").buf_get_chat() .. " open; " .. tostring(asked) .. "; " .. (deleted() or ""))
-- two saved sessions picked together, with an empty chat open
vim.cmd("CodeCompanionChat adapter=opencode")
local empty = require("codecompanion").last_chat()
vim.wait(20000, function() return empty.acp_connection and empty.acp_connection.session_id ~= nil end)
vim.cmd("wincmd t")
key(" as")
vim.wait(15000, function() p = Snacks.picker.get()[1]; return p ~= nil and #p:items() >= 3 end)
local now, before = os.date("%Y-%m-%d %H:%M"), os.date("%Y-%m-%d %H:%M", os.time() - 60)
local times = "local"
for _, item in ipairs(p:items()) do
  if not item.bufnr then
    p.list:select(item)
    if not (item.text:find(now, 1, true) or item.text:find(before, 1, true)) then times = item.text end
  end
end
p:action("confirm")
local function loaded()
  local n = 0
  for _, c in ipairs(require("codecompanion.interactions.chat").buf_get_chat()) do
    local id = c.chat.acp_connection and c.chat.acp_connection.session_id
    n = n + ((id == vim.env.S1 or id == vim.env.S2) and 1 or 0)
  end
  return n
end
vim.wait(15000, function() return loaded() == 2 end)
-- ask the agent now: quitting closes the chats, and OpenCode drops a closed session never prompted
local listed
require("codecompanion.utils.async").sync(function()
  listed = require("codecompanion.acp")._raw_session_list(empty.acp_connection)
end)()
vim.wait(10000, function() return listed ~= nil end)
local alive = vim.tbl_map(function(sid)
  return vim.iter(listed or {}):any(function(x) return x.sessionId == sid end) and "yes" or "no"
end, { vim.env.S1, vim.env.S2 })
table.insert(out, loaded() .. " loaded; " .. times .. "; " .. table.concat(alive, " "))
vim.fn.writefile(out, vim.env.OUT)
vim.cmd("qa!")
LUA

# an agent that sends null for a session's title and time (codex-acp), and an agents entry that
# names no CodeCompanion adapter
cat >"$work/nulls.lua" <<'LUA'
local C = require("codecompanion.acp")
local rpc = C.send_rpc_request
C.send_rpc_request = function(self, o)
  if o.method ~= "session/list" then return rpc(self, o) end
  return { sessions = { { sessionId = "ses_null", cwd = o.params.cwd, title = vim.NIL, updatedAt = vim.NIL } }, nextCursor = vim.NIL }
end
require("codecompanion_agents").setup({ agents = { { name = "opencode", label = "OpenCode" }, { name = "typo", label = "Typo" } } })
vim.v.errmsg = ""
local start = vim.uv.now()
vim.api.nvim_feedkeys(vim.keycode(" as"), "mx", false)
local p
vim.wait(10000, function() p = Snacks.picker.get()[1]; return p ~= nil and #p:items() > 0 end)
local text = p and p:items()[1].text or "no picker"
local result = { text, vim.v.errmsg, (vim.uv.now() - start) < 4000 and "fast" or "waited" }
-- a new chat closed while <leader>ao lists it: picking it opens nothing (its session went with it)
if p then p:close() end
vim.cmd("CodeCompanionChat adapter=opencode")
local chat = require("codecompanion").last_chat()
vim.cmd("wincmd t")
vim.api.nvim_feedkeys(vim.keycode(" ao"), "mx", false)
vim.wait(3000, function() p = Snacks.picker.get()[1]; return p ~= nil and #p:items() > 0 end)
chat:close()
vim.wait(300)
vim.v.errmsg = ""
local picked = pcall(p.action, p, "confirm")
vim.wait(1000)
table.insert(result, ("%s %d open %s"):format(tostring(picked), #require("codecompanion.interactions.chat").buf_get_chat(), vim.v.errmsg))
vim.fn.writefile(result, vim.env.OUT)
vim.cmd("qa!")
LUA
# Codex logged in under $CODEX_HOME (no ~/.codex): its sessions are listed (agent stubbed, not started)
cat >"$work/codexhome.lua" <<'LUA'
local C = require("codecompanion.acp")
C.is_ready = function() return true end
C.connect_and_authenticate = function(self)
  self.adapter_modified = { defaults = {} }
  return self
end
C.send_rpc_request = function(_, o)
  if o.method == "session/list" then
    return { sessions = { { sessionId = "ses_codex", cwd = o.params.cwd, title = "Codex chat" } } }
  end
end
local home = vim.fn.tempname()
vim.fn.mkdir(home .. "/codex", "p")
vim.fn.writefile({ "{}" }, home .. "/codex/auth.json")
vim.env.HOME, vim.env.CODEX_HOME = home, home .. "/codex"
require("codecompanion_agents").setup({ agents = { { name = "codex", label = "Codex" } } })
require("codecompanion_agents").sessions(true)
local p
vim.wait(8000, function() p = Snacks.picker.get()[1]; return p ~= nil and #p:items() > 0 end)
vim.fn.writefile({ p and p:items()[1].text or "no picker" }, vim.env.OUT)
vim.fn.delete(home, "rf")
vim.cmd("qa!")
LUA
cd "$work/project" || exit 1
# raw ACP to opencode in this folder: acp <method> [params JSON...], one request each; prints replies
acp() {
  local method=$1 id=2
  shift
  {
    printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{}}}'
    sleep 3
    for params in "$@"; do
      printf '{"jsonrpc":"2.0","id":%d,"method":"%s","params":%s}\n' "$id" "$method" "$params"
      id=$((id + 1))
      sleep 2
    done
  } | AGENT_NOTIFY=off timeout 20 opencode acp 2>/dev/null
}
here=$(printf '{"cwd":"%s","mcpServers":[]}' "$PWD")
# two saved sessions (killed, not closed, so OpenCode keeps them although nothing was prompted)
mapfile -t ids < <(acp session/new "$here" "$here" | grep -o '"sessionId":"[^"]*"' | cut -d'"' -f4 | uniq)
S1=${ids[0]:-} S2=${ids[1]:-}
export S1 S2
XDG_STATE_HOME="$work/state" OUT="$work/out" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/t.lua" >/dev/null 2>&1
XDG_STATE_HOME="$work/state" OUT="$work/outnull" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/nulls.lua" >/dev/null 2>&1
XDG_STATE_HOME="$work/state" OUT="$work/outcodex" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/codexhome.lua" >/dev/null 2>&1
mapfile -t got <"$work/out" 2>/dev/null
mapfile -t nulls <"$work/outnull" 2>/dev/null
mapfile -t codex <"$work/outcodex" 2>/dev/null
source "$repo/tests/lib.sh"
check "open OpenCode new session  | open OpenCode new session " "${got[0]:-}" '<leader>ao lists both open chats'
check "1 open; open OpenCode new session " "${got[1]:-}" '<C-x> closes the selected chat and the list is rebuilt'
check "true" "${got[2]:-}" '<CR> shows the chat'
check "0 open; Delete 1 session(s)? OpenCode · new session; Deleted 1 new chat(s)" "${got[3]:-}" '<C-d> on a new chat asks, then deletes it'
check "2 loaded; local; yes yes" "${got[4]:-}" '<leader>as opens two picked sessions in two chats, both kept, times local'
check " OpenCode ses_null " "${nulls[0]:-}" 'a session with a null title and time lists under its id'
check "" "${nulls[1]-missing}" 'and gives no error, nor does an agents entry with no adapter'
check "fast" "${nulls[2]:-}" 'the picker does not wait out the 5 s for that agent'
check "true 0 open " "${nulls[3]:-}" 'picking a new chat closed since the picker opened opens nothing, no error'
check " Codex Codex chat " "${codex[0]:-}" 'Codex logged in under $CODEX_HOME is listed'
# every session made in this throwaway folder goes
mapfile -t left < <(acp session/list "$here" | grep -o '"sessionId":"[^"]*"' | cut -d'"' -f4 | sort -u)
if [ "${#left[@]}" -gt 0 ]; then
  mapfile -t params < <(printf '{"sessionId":"%s"}\n' "${left[@]}")
  acp session/delete "${params[@]}" >/dev/null
fi

[ "$fails" = 0 ] && echo "ok: codecompanion sessions"
exit "$fails"
