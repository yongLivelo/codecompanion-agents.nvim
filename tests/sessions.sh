#!/bin/bash

# The AI session picker (session_picker in lua/codecompanion_agents/init.lua) in headless
# Neovim: <leader>as lists the open chat first, <C-x> closes it and the picker comes back with the
# list rebuilt, and <C-d> on a new chat (no prompt sent, so no saved session) deletes it after the
# Yes/No popup. Two saved sessions selected with <Tab> while an empty chat is open: <CR> opens only
# the one under the cursor, replacing that chat, and both sessions survive (sharing a chat made the
# agent delete the first); their times show in local time (agents send UTC). A session opened
# hidden (as Agent Console does) replaces the shown chat in its window without moving the cursor,
# and is refused while that chat holds an unsent prompt. Codex logged in under $CODEX_HOME is listed.
# A session the agent puts in another folder is left out (agy sends every folder's).
# Runs with tests/init.lua; needs `opencode` installed.
# usage: tests/sessions.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-sessions-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/project" "$work/state"
export OPENCODE_DB="$work/state/opencode.db" # as tests/init.lua sets it: the sessions made below are for that Neovim

cat >"$work/t.lua" <<'LUA'
local notes = {}
vim.notify = function(msg) table.insert(notes, msg) end
-- the picker waits 5 s for an agent: on a busy computer OpenCode takes longer to start
local defer = vim.defer_fn
vim.defer_fn = function(fn, ms) return defer(fn, ms == 5000 and 20000 or ms) end
local out = {}
local function key(k) vim.api.nvim_feedkeys(vim.keycode(k), "mx", false) end
local function open() return require("codecompanion.interactions.chat").buf_get_chat() end
local function picker(n)
  local p
  vim.wait(15000, function()
    p = Snacks.picker.get()[1]
    return p ~= nil and #p:items() >= (n or 1)
  end)
  return p
end
local function opened(p)
  return #vim.tbl_filter(function(item) return item.bufnr ~= nil end, p:items())
end
-- the open chat is listed first, with the saved sessions
vim.cmd("CodeCompanionChat adapter=opencode")
vim.cmd("wincmd t")
key(" as")
local p = picker(3)
table.insert(out, ("%s; %d items"):format(p:items()[1].text, #p:items()))
-- <C-x> on it closes it and the list is rebuilt
p.list:select(p:items()[1])
p:action("close_chats")
vim.wait(500)
p = picker(2)
table.insert(out, ("%d open; %d listed open"):format(#open(), opened(p)))
p:close()
-- a new chat (no prompt yet): <C-d> deletes it too, after the popup
local asked
vim.ui.select = function(choices, opts, cb) asked = opts.prompt; cb(choices[1]) end
vim.cmd("CodeCompanionChat adapter=opencode")
vim.cmd("wincmd t")
key(" as")
p = picker(3)
p.list:select(p:items()[1])
p:action("delete_sessions")
local function deleted()
  return vim.iter(notes):find(function(n) return n:match("^Deleted") end)
end
vim.wait(2000, deleted)
table.insert(out, #open() .. " open; " .. tostring(asked) .. "; " .. (deleted() or ""))
vim.wait(15000, function() return Snacks.picker.get()[1] ~= nil end)
for _, q in ipairs(Snacks.picker.get()) do q:close() end
-- both saved sessions selected with <Tab>, <CR> on the second: only that one opens, replacing the
-- empty chat, and both sessions survive (sharing a chat made the agent delete the first)
vim.cmd("CodeCompanionChat adapter=opencode")
local empty = require("codecompanion").last_chat()
vim.wait(20000, function() return empty.acp_connection and empty.acp_connection.session_id ~= nil end)
vim.cmd("wincmd t")
key(" as")
p = picker(3)
local now, before = os.date("%Y-%m-%d %H:%M"), os.date("%Y-%m-%d %H:%M", os.time() - 60)
local times, last = "local", nil
for i, item in ipairs(p:items()) do
  if not item.bufnr then
    p.list:select(item)
    last = i
    if not (item.text:find(now, 1, true) or item.text:find(before, 1, true)) then times = item.text end
  end
end
p.list:move(last, true)
local want = p:items()[last].sessionId
p:action("confirm")
local function session(c) return c.acp_connection and c.acp_connection.session_id end
vim.wait(15000, function() return #open() == 1 and session(open()[1].chat) == want and not open()[1].chat._loading end)
local loaded = open()[1].chat
-- ask the agent now: quitting closes the chats, and OpenCode drops a closed session never prompted
local listed
require("codecompanion.utils.async").sync(function()
  listed = require("codecompanion.acp")._raw_session_list(loaded.acp_connection)
end)()
vim.wait(10000, function() return listed ~= nil end)
local alive = vim.tbl_map(function(sid)
  return vim.iter(listed or {}):any(function(x) return x.sessionId == sid end) and "yes" or "no"
end, { vim.env.S1, vim.env.S2 })
table.insert(out, ("%d open; %s; %s; %s"):format(#open(), session(loaded) == want and "that one" or "other", times, table.concat(alive, " ")))
-- the phone opens the other session hidden: it replaces the shown chat in its window, the cursor
-- stays in the code window
local open_session
for i = 1, 255 do
  local n, v = debug.getupvalue(require("codecompanion_agents").sessions, i)
  if n == nil then break end
  if n == "open_session" then open_session = v end
end
local other = want == vim.env.S1 and vim.env.S2 or vim.env.S1
vim.cmd("wincmd t")
local code = vim.api.nvim_get_current_win()
local agent = { name = "opencode", label = "OpenCode" }
local done
local hidden = open_session({ agent = agent, session = { sessionId = other } }, { show = false }, function(ok) done = ok end)
vim.wait(15000, function() return done ~= nil and #open() == 1 end)
table.insert(out, ("%s %d open; %s; %s; %s"):format(tostring(done), #open(), open()[1] and open()[1].chat == hidden and "replaced" or "kept",
  hidden.ui:is_visible() and "shown" or "hidden", vim.api.nvim_get_current_win() == code and "cursor kept" or "cursor moved"))
-- with an unsent prompt in it, opening another session is refused and nothing changes
vim.api.nvim_buf_set_lines(hidden.ui.input.bufnr, 0, -1, false, { "draft" })
local none, why = open_session({ agent = agent, session = { sessionId = want } }, { show = false })
table.insert(out, ("%s %d open; %s"):format(tostring(none), #open(), tostring(why)))
vim.fn.writefile(out, vim.env.OUT)
vim.cmd("qa!")
LUA

# an agent that sends null for a session's title and time (codex-acp), and an agents entry that
# names no CodeCompanion adapter
cat >"$work/nulls.lua" <<'LUA'
local defer = vim.defer_fn
vim.defer_fn = function(fn, ms) return defer(fn, ms == 5000 and 20000 or ms) end -- as above
local C = require("codecompanion.acp")
local rpc = C.send_rpc_request
C.send_rpc_request = function(self, o)
  if o.method ~= "session/list" then return rpc(self, o) end
  return { sessions = {
    { sessionId = "ses_null", cwd = o.params.cwd, title = vim.NIL, updatedAt = vim.NIL },
    { sessionId = "ses_elsewhere", cwd = "/elsewhere", title = "Other folder" }, -- agy sends every folder's
  }, nextCursor = vim.NIL }
end
require("codecompanion_agents").setup({ agents = { { name = "opencode", label = "OpenCode" }, { name = "typo", label = "Typo" } } })
vim.v.errmsg = ""
local start = vim.uv.now()
vim.api.nvim_feedkeys(vim.keycode(" as"), "mx", false)
local p
vim.wait(15000, function() p = Snacks.picker.get()[1]; return p ~= nil and #p:items() > 0 end)
local text = p and p:items()[1].text or "no picker"
local result = { text, vim.v.errmsg, (vim.uv.now() - start) < 15000 and "fast" or "waited", p and #p:items() or 0 }
-- a new chat closed while <leader>as lists it: picking it opens nothing (its session went with it)
if p then p:close() end
vim.cmd("CodeCompanionChat adapter=opencode")
local chat = require("codecompanion").last_chat()
vim.cmd("wincmd t")
vim.api.nvim_feedkeys(vim.keycode(" as"), "mx", false)
vim.wait(10000, function() p = Snacks.picker.get()[1]; return p ~= nil and #p:items() > 0 and p:items()[1].bufnr ~= nil end)
chat:close()
vim.wait(300)
vim.v.errmsg = ""
local picked = pcall(p.action, p, "confirm")
vim.wait(1000)
result[5] = ("%s %d open %s"):format(tostring(picked), #require("codecompanion.interactions.chat").buf_get_chat(), vim.v.errmsg)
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
# raw ACP to opencode in this folder: acp <method> [params JSON...], one request each; prints the replies. It waits
# for each one: on a busy computer OpenCode takes many seconds to start
acp() {
  local method=$1 id=1 params reply
  shift
  coproc agent { AGENT_NOTIFY=off XDG_DATA_HOME="$work/state/data" timeout 60 opencode acp 2>/dev/null; }
  local pid=$agent_PID
  for params in '{"protocolVersion":1,"clientCapabilities":{}}' "$@"; do
    printf '{"jsonrpc":"2.0","id":%d,"method":"%s","params":%s}\n' \
      "$id" "$([ "$id" = 1 ] && echo initialize || echo "$method")" "$params" >&"${agent[1]}"
    while IFS= read -r -t 30 -u "${agent[0]}" reply; do
      [[ $reply == *"\"id\":$id"[,}]* ]] && printf '%s\n' "$reply" && break
    done
    id=$((id + 1))
  done
  kill "$pid"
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
check "open OpenCode new session ; 3 items" "${got[0]:-}" '<leader>as lists the open chat first, then the saved sessions'
check "0 open; 0 listed open" "${got[1]:-}" '<C-x> closes the open chat and the list is rebuilt'
check "0 open; Delete 1 session(s)? OpenCode · new session; Deleted 1 new chat(s)" "${got[2]:-}" '<C-d> on a new chat asks, then deletes it'
check "1 open; that one; local; yes yes" "${got[3]:-}" \
  '<CR> with two selected opens only the one under the cursor, replacing the empty chat; both kept, times local'
check "true 1 open; replaced; shown; cursor kept" "${got[4]:-}" \
  'a session opened hidden replaces the shown chat in its window, the cursor stays'
check "nil 1 open; OpenCode has an unsent prompt: send or clear it first" "${got[5]:-}" \
  'opening a session is refused while the chat holds an unsent prompt'
check " OpenCode ses_null " "${nulls[0]:-}" 'a session with a null title and time lists under its id'
check "" "${nulls[1]-missing}" 'and gives no error, nor does an agents entry with no adapter'
check "fast" "${nulls[2]:-}" 'the picker does not wait out the 5 s for that agent'
check "1" "${nulls[3]:-}" 'a session the agent says is in another folder is not listed'
check "true 0 open " "${nulls[4]:-}" 'picking a new chat closed since the picker opened opens nothing, no error'
check " Codex Codex chat " "${codex[0]:-}" 'Codex logged in under $CODEX_HOME is listed'
# every session made in this throwaway folder goes
mapfile -t left < <(acp session/list "$here" | grep -o '"sessionId":"[^"]*"' | cut -d'"' -f4 | sort -u)
if [ "${#left[@]}" -gt 0 ]; then
  mapfile -t params < <(printf '{"sessionId":"%s"}\n' "${left[@]}")
  acp session/delete "${params[@]}" >/dev/null
fi

[ "$fails" = 0 ] && echo "ok: codecompanion sessions"
exit "$fails"
