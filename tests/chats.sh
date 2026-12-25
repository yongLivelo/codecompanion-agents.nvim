#!/bin/bash

# CodeCompanion chats (lua/codecompanion_agents/init.lua) in headless Neovim: one chat per Neovim
# (a new chat replaces an unused one in its window, no bar; one with an unsent prompt or a turn in
# progress refuses it), the zoom tab (:CodeCompanionZoom in and out), a saved session the agent no
# longer has (skipped without an error, its draft kept; still loaded when the session listing
# fails; kept, not called gone, when it is listed but its load fails), and an unsent prompt saved on quit and put back by <leader>ac in a fresh Neovim, also
# after a side chat with its own unsent prompt in a Neovim that never restored (the side one, saved
# last, comes back, the first one stays saved), and that a :cd before quitting leaves
# the other folder's saved chats alone, and that a chat another Neovim (which restored the same
# folder too) saved meanwhile is kept, also when both quit at the same moment, and that quitting
# while a saved session still loads doesn't delete it as an unused chat's empty session, nor does
# quitting or loading another session after gx cleared a used chat, and that
# closing a chat while its saved session still loads gives no error and the restore toast finishes,
# and that text typed in a restoring chat's prompt survives typing on while its history is drawn,
# and that a hidden saved chat without a title (its agent never named it) restores without an error,
# and that an agent dying while a saved session is looked up or replayed ends the restore toast and
# keeps the saved chat for next time, and that a prompt sent in a restoring chat before its agent
# session exists is refused too, that a later listing page that fails keeps the saved chat instead of
# calling it gone (as does an agent repeating a page's cursor, not asked forever), and that closing the empty chat of an agent that didn't start keeps it too, and
# that an agent dying between listing pages ends the restore toast without an error, and that a
# null entry in the saved-chats file (edited by hand) neither stops the save on quit nor drops the rest,
# and folders pct/x and pct%x keep separate records,
# and a draft chat saved while hidden is shown by <leader>ac and keeps its draft after a killed terminal,
# and a chat saved after a :cd is looked up and loaded in its session's own folder, not :pwd.
# Runs with tests/init.lua; needs `opencode` installed.
# usage: tests/chats.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-chats-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/project" "$work/state"

cat >"$work/switch.lua" <<'LUA'
local warns = {}
vim.notify = function(msg, level)
  if level == vim.log.levels.WARN then table.insert(warns, msg) end
end
local out = {}
local function key(k) vim.api.nvim_feedkeys(vim.keycode(k), "mx", false) end
local function open() return require("codecompanion.interactions.chat").buf_get_chat() end
vim.cmd("vsplit") -- a code window beside the chat, as in normal use
vim.cmd("CodeCompanionChat adapter=opencode")
local first = require("codecompanion").last_chat()
-- a second chat replaces an unused one, in its window, with no bar
vim.cmd("CodeCompanionChat adapter=opencode")
local second = require("codecompanion").last_chat()
vim.wait(3000, function() return #open() == 1 end)
table.insert(out, ("%d open, %s, [%s]"):format(#open(), open()[1] and open()[1].chat == second and "second" or "first",
  second.ui:is_visible() and vim.wo[second.ui.winnr].winbar or "hidden"))
-- an unsent prompt keeps the chat: a new one (from any command) is refused
vim.api.nvim_buf_set_lines(second.ui.input.bufnr, 0, -1, false, { "half-written", "question" })
vim.cmd("CodeCompanionChat adapter=opencode")
vim.wait(3000, function() return #open() == 1 end)
table.insert(out, ("%d open, %s, %s"):format(#open(), open()[1] and open()[1].chat == second and "second" or "other", warns[#warns] or ""))
-- a turn in progress keeps it too: <leader>an refuses before making a chat
warns = {}
second._turn_in_progress = true
vim.cmd("wincmd t")
key(" an")
table.insert(out, ("%d open, %s"):format(#open(), warns[#warns] or ""))
second._turn_in_progress = nil
local function shown()
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(w) == second.bufnr then return "second" end
  end
  return "none"
end
vim.api.nvim_set_current_win(second.ui.winnr)
-- zoom in: the chat alone in a new tab; zoom out: back in the first tab's pane
vim.cmd("CodeCompanionZoom")
table.insert(out, ("%d tabs, %d windows, %s"):format(#vim.api.nvim_list_tabpages(), #vim.api.nvim_tabpage_list_wins(0), shown()))
vim.cmd("CodeCompanionZoom")
table.insert(out, ("%d tabs, %d windows, %s"):format(#vim.api.nvim_list_tabpages(), #vim.api.nvim_tabpage_list_wins(0), shown()))
-- the unsent prompt in the shown chat is saved on quit (no LazyVim session is active here)
vim.fn.writefile(out, vim.env.OUT)
vim.cmd("qa!")
LUA

# a side chat with its own unsent prompt, in a Neovim that never restored the saved chats: quitting
# must keep the saved ones and add this one
cat >"$work/throwaway.lua" <<'LUA'
vim.notify = function() end
vim.cmd("CodeCompanionChat adapter=opencode")
local chat = require("codecompanion").last_chat()
vim.api.nvim_buf_set_lines(chat.ui.input.bufnr, 0, -1, false, { "side question" })
vim.cmd("qa!")
LUA

cat >"$work/restore.lua" <<'LUA'
vim.notify = function() end
vim.api.nvim_feedkeys(vim.keycode(" ac"), "mx", false) -- no chat open yet: restores a saved one
-- the unsent prompts of the open chats (sorted), and how many chats are shown
local function drafts()
  local list, shown = {}, 0
  local open = package.loaded["codecompanion"] and require("codecompanion.interactions.chat").buf_get_chat() or {}
  for _, entry in ipairs(open) do
    local prompt = entry.chat.ui.input:get_prompt()
    if prompt ~= "" then
      table.insert(list, (prompt:gsub("\n", "|")))
    end
    shown = shown + (entry.chat.ui:is_visible() and 1 or 0)
  end
  table.sort(list)
  return list, shown
end
vim.wait(3000, function()
  return #drafts() == 1
end)
local list, shown = drafts()
vim.fn.writefile({ table.concat(list, ";"), tostring(shown) }, vim.env.OUT)
vim.cmd("qa!")
LUA

# a saved session the agent no longer has: skipped without an error, its draft kept, and dropped
# from the record on quit
cat >"$work/vanished.lua" <<'LUA'
local errors = {}
vim.notify = function(msg, level)
  if level == vim.log.levels.ERROR then table.insert(errors, msg) end
end
vim.cmd("CodeCompanionRestore")
vim.wait(20000, function()
  local chat = package.loaded["codecompanion"] and require("codecompanion").last_chat()
  return chat and chat.ui.input:get_prompt() ~= "" and (vim.env.FAIL_PAGE or not chat._restoring)
end)
local chat = require("codecompanion").last_chat()
vim.fn.writefile({ tostring(#errors), chat and chat.ui.input:get_prompt() or "" }, vim.env.OUT)
vim.cmd("qa!")
LUA
# a session listing that fails (timeout) proves nothing: the saved session is still loaded, and when
# that load fails too, kept for next time rather than dropped as gone. LISTED: the listing works and
# names the session, so only the load fails (an agent error): kept too
cat >"$work/listfail.lua" <<'LUA'
local loads, msgs = 0, {}
vim.notify = function(msg, level, o)
  if o and o.id == "codecompanion_restore" then table.insert(msgs, (msg:gsub("\n", "|"))) end
end
require("codecompanion")
local C = require("codecompanion.acp")
local rpc, load = C.send_rpc_request, C.load_session
C.send_rpc_request = function(self, o)
  if o.method == "session/list" then
    return vim.env.LISTED and { sessions = { { sessionId = "ses_doesnotexist" } } } or nil
  end
  return rpc(self, o)
end
C.load_session = function(...) loads = loads + 1; return load(...) end
vim.cmd("CodeCompanionRestore")
vim.wait(20000, function() return msgs[#msgs] and msgs[#msgs]:find("^Restored") ~= nil end)
vim.fn.writefile({ tostring(loads), msgs[#msgs] or "" }, vim.env.OUT)
vim.cmd("qa!")
LUA
# closing a chat while its saved session still loads: no error, and the restore toast still says done.
# CLOSE_AT: the request the close lands in. A listing that then fails (as on a dying agent) must not
# go on to load; a load whose agent is killed mid-replay (a long session) may never return.
cat >"$work/closemid.lua" <<'LUA'
local msgs, errors = {}, {}
vim.notify = function(msg, level, o)
  if o and o.id == "codecompanion_restore" then table.insert(msgs, (msg:gsub("\n", "|"))) end
  if level == vim.log.levels.ERROR then table.insert(errors, msg) end
end
vim.v.errmsg = ""
require("codecompanion")
local C = require("codecompanion.acp")
local rpc = C.send_rpc_request
C.send_rpc_request = function(self, o)
  if o.method == "session/list" or o.method == "session/load" then
    local chat = require("codecompanion").last_chat()
    if o.method == vim.env.CLOSE_AT and chat and chat.acp_connection == self then
      -- the load: never answered (a long replay); the listing: fails, as on a dying agent
      require("codecompanion.utils.async").wait(function(resume)
        vim.schedule(function()
          chat:close()
          if o.method == "session/list" then resume() end
        end)
      end)
    end
    if o.method == "session/list" then return nil end -- (also so the load is tried)
  end
  return rpc(self, o)
end
vim.cmd("CodeCompanionRestore")
vim.wait(8000, function() return msgs[#msgs] and msgs[#msgs]:find("^Restored") ~= nil end)
vim.fn.writefile({ vim.v.errmsg .. table.concat(errors, "|"), msgs[#msgs] or "" }, vim.env.OUT)
vim.cmd("qa!")
LUA
# text typed in a restoring chat's prompt before its history is drawn survives typing on while a long
# history is drawn (the draw clears the prompt)
cat >"$work/typed.lua" <<'LUA'
vim.notify = function() end
require("codecompanion")
local C = require("codecompanion.acp")
local async = require("codecompanion.utils.async")
local rpc = C.send_rpc_request
C.send_rpc_request = function(self, o)
  if o.method == "session/list" then return nil end -- so the load is tried
  return rpc(self, o)
end
C.load_session = function(self, id, opts) -- a long session: many messages to draw
  async.wait(function(resume) vim.defer_fn(resume, 500) end)
  for i = 1, 300 do
    opts.on_session_update({ sessionUpdate = "user_message_chunk", content = { type = "text", text = "q" .. i } })
    opts.on_session_update({ sessionUpdate = "agent_message_chunk", content = { type = "text", text = "a" .. i } })
  end
  self.session_id, self._loaded_session = id, true
  return true
end
-- each message takes a while to draw, as in a real UI: headless, all 600 fit in one slice and the
-- draw was over before this script could see it
local Chat = require("codecompanion.interactions.chat")
local add = Chat.add_buf_message
Chat.add_buf_message = function(...) vim.uv.sleep(1); return add(...) end
vim.cmd("CodeCompanionRestore")
local function chat() return require("codecompanion").last_chat() end
vim.wait(20000, function() return chat() and chat()._loading end, 1)
vim.api.nvim_buf_set_lines(chat().ui.input.bufnr, 0, -1, false, { "early" })
local drawing = vim.wait(20000, function() return chat()._drawing ~= nil end, 1)
vim.api.nvim_buf_set_lines(chat().ui.input.bufnr, -1, -1, false, { "late" })
chat():submit() -- sent mid-draw, it would land inside the history still being drawn: refused
vim.wait(20000, function() return chat()._drawing == nil end)
local sent = vim.tbl_contains(vim.api.nvim_buf_get_lines(chat().bufnr, 0, -1, false), "late")
vim.fn.writefile({ tostring(drawing), (chat().ui.input:get_prompt():gsub("\n", "|")), tostring(sent) }, vim.env.OUT)
vim.cmd("qa!")
LUA
# a prompt sent in a restoring chat before its agent has even made its session: it would go to the
# empty session the load then deletes; refused like one sent while the history draws
cat >"$work/presession.lua" <<'LUA'
vim.notify = function() end
vim.cmd("CodeCompanionRestore")
local chat = require("codecompanion").last_chat()
local before = chat.acp_connection and chat.acp_connection.session_id or "none"
chat.ui.input:add_prompt("too early")
chat:submit()
vim.wait(15000, function() return not chat._restoring end)
local sent = vim.iter(chat.messages or {}):any(function(m) return m.role == "user" end)
vim.fn.writefile({ before, (chat.ui.input:get_prompt():gsub("\n", "|")), tostring(sent) }, vim.env.OUT)
vim.cmd("qa!")
LUA
# a hidden saved chat without a title (its agent never sent one) restores: no error, the toast finishes
cat >"$work/notitle.lua" <<'LUA'
local msgs = {}
vim.notify = function(msg, level, o)
  if o and o.id == "codecompanion_restore" then table.insert(msgs, (msg:gsub("\n", "|"))) end
end
vim.v.errmsg = ""
require("codecompanion")
local C = require("codecompanion.acp")
local rpc = C.send_rpc_request
C.send_rpc_request = function(self, o)
  if o.method == "session/list" then return nil end -- so the load is tried
  return rpc(self, o)
end
C.load_session = function(self, id)
  self.session_id, self._loaded_session = id, true
  return true
end
vim.cmd("CodeCompanionRestore")
vim.wait(15000, function() return msgs[#msgs] and msgs[#msgs]:find("^Restored") ~= nil end)
vim.fn.writefile({ vim.v.errmsg, msgs[#msgs] or "" }, vim.env.OUT)
if vim.env.CLOSE then -- you close the empty chat the agent didn't start in
  require("codecompanion").last_chat():close()
  vim.wait(3000, function() return #require("codecompanion.interactions.chat").buf_get_chat() == 0 end)
end
vim.cmd("qa!")
LUA
# the agent dies (crash, OOM) while the saved session is looked up or replayed: CodeCompanion resumes
# the waiting request with nothing, and a request written to the dead agent then waits forever
cat >"$work/crash.lua" <<'LUA'
local msgs = {}
vim.notify = function(msg, level, o)
  if o and o.id == "codecompanion_restore" then table.insert(msgs, (msg:gsub("\n", "|"))) end
end
vim.v.errmsg = ""
require("codecompanion")
local C = require("codecompanion.acp")
local rpc = C.send_rpc_request
local killed = false
C.send_rpc_request = function(self, o)
  if vim.env.KILL_AT == "page" and o.method == "session/list" and self.chat then -- dies between pages
    self._state.handle:kill(9)
    vim.wait(5000, function() return self.adapter_modified == nil end)
    return { sessions = {}, nextCursor = "p1" }
  end
  local closing = vim.env.KILL_AT == "closing" -- died, but its exit isn't processed yet (pipes still open)
  if o.method == (closing and "session/load" or vim.env.KILL_AT) and not killed and self.chat then
    killed = true
    if closing then
      self._state.handle.is_closing = function() return true end
      return rpc(self, o)
    end
    -- an agent that can delete sessions (as Claude Code): the failed load then deletes the empty one
    self._agent_info.agentCapabilities.sessionCapabilities = { delete = {} }
    self._state.handle:kill(9)
  end
  if o.method == "session/list" and vim.env.KILL_AT ~= "session/list" then return nil end -- so the load is tried
  return rpc(self, o)
end
vim.cmd("CodeCompanionRestore")
vim.wait(15000, function() return msgs[#msgs] and msgs[#msgs]:find("^Restored") ~= nil end)
vim.fn.writefile({ vim.v.errmsg, msgs[#msgs] or "" }, vim.env.OUT)
if vim.env.CLOSE then -- you close the empty chat the agent didn't start in
  require("codecompanion").last_chat():close()
  vim.wait(3000, function() return #require("codecompanion.interactions.chat").buf_get_chat() == 0 end)
end
vim.cmd("qa!")
LUA
# a saved session open again (as from <leader>as) in a Neovim that never restored is saved once, with
# its new draft, not kept twice with the old one
cat >"$work/reopen.lua" <<'LUA'
vim.notify = function() end
vim.cmd("CodeCompanionChat adapter=opencode")
local chat = require("codecompanion").last_chat()
vim.wait(20000, function()
  return chat.acp_connection and chat.acp_connection.session_id ~= nil
end)
local conn = chat.acp_connection
-- drop the empty session it connected with, then stand in for the saved one being loaded
pcall(conn.send_rpc_request, conn, { method = "session/delete", params = { sessionId = conn.session_id }, timeout = 5000 })
conn.session_id, conn._loaded_session = "ses_saved", true
vim.api.nvim_buf_set_lines(chat.ui.input.bufnr, 0, -1, false, { "new draft" })
vim.cmd("qa!")
LUA
# quitting while a saved session still loads (CodeCompanion's load_session has switched to its id)
# must not delete that session as an unused chat's empty one
cat >"$work/quitload.lua" <<'LUA'
vim.notify = function() end
vim.cmd("CodeCompanionChat adapter=opencode")
local chat = require("codecompanion").last_chat()
vim.wait(20000, function()
  return chat.acp_connection and chat.acp_connection.session_id ~= nil
end)
local conn = chat.acp_connection
pcall(conn.send_rpc_request, conn, { method = "session/delete", params = { sessionId = conn.session_id }, timeout = 5000 })
local deleted = {}
local C = require("codecompanion.acp")
local rpc = C.send_rpc_request
C.send_rpc_request = function(self, o)
  if o.method == "session/delete" then table.insert(deleted, o.params.sessionId) end
  return rpc(self, o)
end
conn.session_id, conn._loading_session = "ses_being_loaded", true
vim.api.nvim_create_autocmd("VimLeavePre", { callback = function() -- runs after the plugin's
  vim.fn.writefile({ table.concat(deleted, ",") }, vim.env.OUT)
end })
vim.cmd("qa!")
LUA
# gx empties a chat's messages, but its session is still the real conversation: neither quitting nor
# loading another session deletes it. MODE: unused (its empty session is deleted), quit or load
cat >"$work/cleared.lua" <<'LUA'
vim.notify = function() end
vim.cmd("CodeCompanionChat adapter=opencode")
local chat = require("codecompanion").last_chat()
vim.wait(20000, function()
  return chat.acp_connection and chat.acp_connection.session_id ~= nil
end)
local conn = chat.acp_connection
pcall(conn.send_rpc_request, conn, { method = "session/delete", params = { sessionId = conn.session_id }, timeout = 5000 })
local deleted = {}
local C = require("codecompanion.acp")
local rpc = C.send_rpc_request
C.send_rpc_request = function(self, o)
  if o.method == "session/delete" then return table.insert(deleted, o.params.sessionId) end
  if o.method == "session/load" then return {} end
  return rpc(self, o)
end
conn.session_id = "ses_real"
conn._agent_info.agentCapabilities.sessionCapabilities = { delete = {} } -- as Claude Code
local function prompts()
  return #vim.tbl_filter(function(m) return m.role == "user" end, chat.messages)
end
local before = 0
if vim.env.MODE ~= "unused" then
  chat:add_message({ role = "user", content = "a long conversation" })
  before = prompts()
  vim.api.nvim_set_current_win(chat.ui.winnr)
  vim.api.nvim_feedkeys("gx", "mx", false)
end
local after, loaded = prompts(), nil
if vim.env.MODE == "load" then
  require("codecompanion.utils.async").sync(function()
    loaded = conn:load_session("ses_next", { on_session_update = function() end })
  end)()
  vim.wait(5000, function() return loaded ~= nil end)
end
vim.api.nvim_create_autocmd("VimLeavePre", { callback = function() -- runs after the plugin's
  vim.fn.writefile({ ("%d %d %s [%s]"):format(before, after, tostring(loaded), table.concat(deleted, ",")) }, vim.env.OUT)
end })
vim.cmd("qa!")
LUA
# restore here, then :cd into a folder with its own saved chats and quit: that folder's record must
# keep its chats (this Neovim restored another folder's record, not that one)
cat >"$work/cdquit.lua" <<'LUA'
vim.notify = function() end
vim.api.nvim_feedkeys(vim.keycode(" ac"), "mx", false)
vim.wait(3000, function()
  local chat = package.loaded["codecompanion"] and require("codecompanion").last_chat()
  return chat and chat.ui.input:get_prompt() ~= ""
end)
vim.cmd("cd " .. vim.fn.fnameescape(vim.env.SUB))
vim.cmd("qa!")
LUA
# restore here; meanwhile another Neovim that restored this folder too quits and saves a chat it
# opened: quitting here must keep that chat
cat >"$work/twin.lua" <<'LUA'
vim.notify = function() end
vim.api.nvim_feedkeys(vim.keycode(" ac"), "mx", false)
vim.wait(3000, function()
  local chat = package.loaded["codecompanion"] and require("codecompanion").last_chat()
  return chat and chat.ui.input:get_prompt() ~= ""
end)
local saved = vim.json.decode(table.concat(vim.fn.readfile(vim.env.RECORD), ""))
table.insert(saved, { agent = "opencode", draft = "other nvim chat" })
vim.fn.writefile({ vim.json.encode(saved) }, vim.env.RECORD)
vim.cmd("qa!")
LUA
# restore here, change the unsent prompt, then quit while another Neovim is in the middle of saving
# this folder (it holds the lock, then writes what it read before): both must end up in the record
cat >"$work/lock.lua" <<'LUA'
vim.notify = function() end
vim.api.nvim_feedkeys(vim.keycode(" ac"), "mx", false)
vim.wait(3000, function()
  local chat = package.loaded["codecompanion"] and require("codecompanion").last_chat()
  return chat and chat.ui.input:get_prompt() ~= ""
end)
local chat = require("codecompanion").last_chat()
vim.api.nvim_buf_set_lines(chat.ui.input.bufnr, 0, -1, false, { "changed draft" })
vim.fn.writefile({}, vim.env.QUITTING)
vim.cmd("qa!")
LUA
# a draft-only chat saved while hidden (its pane closed before quitting): <leader>ac shows it rather
# than a new empty chat (HIDDEN=ac), and one restored hidden by persistence.nvim's session, never
# shown, keeps its draft on a quit that unloads its prompt buffer first (a killed tmux session)
cat >"$work/hidden.lua" <<'LUA'
vim.notify = function() end
if vim.env.HIDDEN == "ac" then
  vim.api.nvim_feedkeys(vim.keycode(" ac"), "mx", false)
else
  vim.api.nvim_exec_autocmds("User", { pattern = "PersistenceLoadPost" })
end
local chat
vim.wait(5000, function()
  local entry = package.loaded["codecompanion"] and require("codecompanion.interactions.chat").buf_get_chat()[1]
  chat = entry and entry.chat -- last_chat() skips hidden chats
  return chat ~= nil and chat.ui.input:get_prompt() ~= ""
end)
local open = require("codecompanion.interactions.chat").buf_get_chat()
vim.fn.writefile({ #open .. " " .. tostring(chat and chat.ui:is_visible()) }, vim.env.OUT)
if chat then
  vim.api.nvim_buf_delete(chat.ui.input.bufnr, { unload = true })
end
vim.cmd("qa!")
LUA
mkdir -p "$work/crash" "$work/notitle" "$work/gone" "$work/reopen" "$work/sub" "$work/twin" "$work/lock" "$work/state/nvim/codecompanion-chats"
sub_record="$work/state/nvim/codecompanion-chats/$(printf %s "$work/sub" | tr '/' '%').json"
echo '[{"agent":"opencode","visible":true,"draft":"sub draft"}]' >"$sub_record"
twin_record="$work/state/nvim/codecompanion-chats/$(printf %s "$work/twin" | tr '/' '%').json"
echo '[{"agent":"opencode","visible":true,"draft":"twin draft"}]' >"$twin_record"
gone_record="$work/state/nvim/codecompanion-chats/$(printf %s "$work/gone" | tr '/' '%').json"
echo '[{"agent":"opencode","sessionId":"ses_doesnotexist","title":"Gone","visible":true,"draft":"keep me"}]' >"$gone_record"
lock_record="$work/state/nvim/codecompanion-chats/$(printf %s "$work/lock" | tr '/' '%').json"
echo '[{"agent":"opencode","visible":true,"draft":"lock draft"}]' >"$lock_record"
notitle_record="$work/state/nvim/codecompanion-chats/$(printf %s "$work/notitle" | tr '/' '%').json"
echo '[{"agent":"opencode","sessionId":"ses_untitled","visible":false}]' >"$notitle_record"
crash_record="$work/state/nvim/codecompanion-chats/$(printf %s "$work/crash" | tr '/' '%').json"
project_record="$work/state/nvim/codecompanion-chats/$(printf %s "$work/project" | tr '/' '%').json"
reopen_record="$work/state/nvim/codecompanion-chats/$(printf %s "$work/reopen" | tr '/' '%').json"
echo '[{"agent":"opencode","sessionId":"ses_saved","title":"Saved","visible":true,"draft":"old draft"}]' >"$reopen_record"

cd "$work/project" || exit 1
export XDG_STATE_HOME="$work/state"
# no $TMUX, so the test never sets the real workmux window status
OUT="$work/out" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/switch.lua" >/dev/null 2>&1
timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/throwaway.lua" >/dev/null 2>&1
OUT="$work/out2" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/restore.lua" >/dev/null 2>&1
SUB="$work/sub" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/cdquit.lua" >/dev/null 2>&1
(cd "$work/gone" && OUT="$work/out3" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/vanished.lua" >/dev/null 2>&1)
cp "$gone_record" "$work/out3.record"
echo '[{"agent":"opencode","sessionId":"ses_doesnotexist","title":"Gone","visible":true,"draft":"keep me"}]' >"$gone_record"
for at in session/list session/load; do
  (cd "$work/gone" && CLOSE_AT=$at OUT="$work/out6${at#session/}" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/closemid.lua" >/dev/null 2>&1)
  echo '[{"agent":"opencode","sessionId":"ses_doesnotexist","title":"Gone","visible":true,"draft":"keep me"}]' >"$gone_record"
done
(cd "$work/gone" && OUT="$work/out7" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/typed.lua" >/dev/null 2>&1)
echo '[{"agent":"opencode","sessionId":"ses_doesnotexist","title":"Gone","visible":true,"draft":"keep me"}]' >"$gone_record"
(cd "$work/gone" && OUT="$work/out11" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/presession.lua" >/dev/null 2>&1)
echo '[{"agent":"opencode","sessionId":"ses_doesnotexist","title":"Gone","visible":true,"draft":"keep me"}]' >"$gone_record"
(cd "$work/notitle" && OUT="$work/out8" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/notitle.lua" >/dev/null 2>&1)
for at in session/list session/load closing page; do
  echo '[{"agent":"opencode","sessionId":"ses_crash","title":"Crash","visible":true}]' >"$crash_record"
  (cd "$work/crash" && KILL_AT=$at OUT="$work/out9${at#session/}" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/crash.lua" >/dev/null 2>&1)
  cp "$crash_record" "$work/out9${at#session/}.record"
done
echo '[{"agent":"opencode","sessionId":"ses_crash","title":"Crash","visible":true}]' >"$crash_record"
(cd "$work/crash" && KILL_AT=session/list CLOSE=1 OUT="$work/out9close" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/crash.lua" >/dev/null 2>&1)
cp "$crash_record" "$work/out9close.record"
(cd "$work/gone" && OUT="$work/out4" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/listfail.lua" >/dev/null 2>&1)
cp "$gone_record" "$work/out4.record"
echo '[{"agent":"opencode","sessionId":"ses_doesnotexist","title":"Gone","visible":true,"draft":"keep me"}]' >"$gone_record"
(cd "$work/gone" && LISTED=1 OUT="$work/out4listed" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/listfail.lua" >/dev/null 2>&1)
cp "$gone_record" "$work/out4listed.record"
# a saved-chats file that doesn't parse (cut off, edited by hand): quitting with a chat open keeps a copy
mkdir -p "$work/broken"
broken_record="$work/state/nvim/codecompanion-chats/$(printf %s "$work/broken" | tr '/' '%').json"
echo '[{"agent":"opencode","sessionId":"ses_' >"$broken_record"
(cd "$work/broken" && timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/throwaway.lua" >/dev/null 2>&1)
# a saved-chats file with a null entry (edited by hand): quitting still saves, keeping the other entries
mkdir -p "$work/nulls"
nulls_record="$work/state/nvim/codecompanion-chats/$(printf %s "$work/nulls" | tr '/' '%').json"
echo '[null,{"agent":"opencode","sessionId":null,"draft":"older draft"}]' >"$nulls_record"
(cd "$work/nulls" && timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/throwaway.lua" >/dev/null 2>&1)
# folders pct/x and pct%x: quitting in pct%x must not write into pct/x's record
mkdir -p "$work/pct/x" "$work/pct%x"
nested_record="$work/state/nvim/codecompanion-chats/$(printf %s "$work/pct/x" | tr '/' '%').json"
echo '[{"agent":"opencode","draft":"nested draft"}]' >"$nested_record"
(cd "$work/pct%x" && timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/throwaway.lua" >/dev/null 2>&1)
# a saved session older than the agent's newest 500 for the folder: listed on a later page
cat >"$work/paged.lua" <<'LUA'
local loads, lists = 0, 0
require("codecompanion")
local C = require("codecompanion.acp")
local rpc, load = C.send_rpc_request, C.load_session
C.send_rpc_request = function(self, o)
  if o.method ~= "session/list" or not self.chat then return rpc(self, o) end
  lists = lists + 1
  local page = tonumber((o.params.cursor or "p0"):sub(2))
  if page == tonumber(vim.env.FAIL_PAGE or "") then return nil end -- a later page times out
  local sessions = {}
  for i = 1, 100 do
    table.insert(sessions, { sessionId = ("ses_old%d_%d"):format(page, i), cwd = o.params.cwd })
  end
  if page == 5 then
    table.insert(sessions, { sessionId = "ses_doesnotexist", cwd = o.params.cwd })
  end
  if vim.env.SAME_CURSOR then return { sessions = sessions, nextCursor = "p1" } end -- a buggy agent's endless "next page"
  return { sessions = sessions, nextCursor = page < 5 and ("p" .. (page + 1)) or vim.NIL } -- codex-acp sends null
end
C.load_session = function(...) loads = loads + 1; return load(...) end
vim.cmd("CodeCompanionRestore")
vim.wait(20000, function()
  local chat = require("codecompanion").last_chat()
  return chat and chat.ui.input:get_prompt() ~= "" and (vim.env.FAIL_PAGE or not chat._restoring)
end)
vim.fn.writefile({ tostring(loads), tostring(lists) }, vim.env.OUT)
vim.cmd("qa!")
LUA
echo '[{"agent":"opencode","sessionId":"ses_doesnotexist","title":"Gone","visible":true,"draft":"keep me"}]' >"$gone_record"
(cd "$work/gone" && OUT="$work/out10" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/paged.lua" >/dev/null 2>&1)
echo '[{"agent":"opencode","sessionId":"ses_doesnotexist","title":"Gone","visible":true,"draft":"keep me"}]' >"$gone_record"
(cd "$work/gone" && FAIL_PAGE=3 OUT="$work/out12" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/paged.lua" >/dev/null 2>&1)
cp "$gone_record" "$work/out12.record"
echo '[{"agent":"opencode","sessionId":"ses_doesnotexist","title":"Gone","visible":true,"draft":"keep me"}]' >"$gone_record"
(cd "$work/gone" && SAME_CURSOR=1 FAIL_PAGE=99 OUT="$work/out16" timeout -k 5 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/paged.lua" >/dev/null 2>&1)
# a chat started in origin/ and saved after `:cd moved/`: the agents list and load a session only in
# its own folder, so it is looked up and loaded there, and still in the record after the next quit
cat >"$work/moved.lua" <<'LUA'
local cwds = {}
require("codecompanion")
local C = require("codecompanion.acp")
local rpc = C.send_rpc_request
C.send_rpc_request = function(self, o)
  if not self.chat or (o.method ~= "session/list" and o.method ~= "session/load") then return rpc(self, o) end
  if o.method == "session/load" then
    rpc(self, o) -- the real agent fails it; the plugin sets the folder on the way
    table.insert(cwds, o.method .. "=" .. o.params.cwd)
    return {} -- the agent has it
  end
  table.insert(cwds, o.method .. "=" .. o.params.cwd)
  return { sessions = o.params.cwd == vim.env.ORIGIN and { { sessionId = "ses_moved", cwd = o.params.cwd } } or {} }
end
vim.cmd("CodeCompanionRestore")
vim.wait(20000, function()
  local chat = require("codecompanion").last_chat()
  return chat and not chat._restoring
end)
vim.fn.writefile({ (table.concat(cwds, " "):gsub(vim.pesc(vim.env.ORIGIN), "ORIGIN")) }, vim.env.OUT)
vim.cmd("qa!")
LUA
mkdir -p "$work/moved"
moved_record="$work/state/nvim/codecompanion-chats/$(printf %s "$work/moved" | tr '/' '%').json"
echo '[{"agent":"opencode","sessionId":"ses_moved","title":"Moved","visible":true,"cwd":"'"$work/origin"'"}]' >"$moved_record"
(cd "$work/moved" && ORIGIN="$work/origin" OUT="$work/out15" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/moved.lua" >/dev/null 2>&1)
(cd "$work/twin" && RECORD="$twin_record" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/twin.lua" >/dev/null 2>&1)
# the other Neovim is saving: it holds the lock and has read the record (before this one quits)
mkdir "$lock_record.lock"
other=$(sed 's/]$/,{"agent":"opencode","draft":"other quitter"}]/' "$lock_record")
(cd "$work/lock" && QUITTING="$work/quitting" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/lock.lua" >/dev/null 2>&1) &
for _ in $(seq 100); do [ -e "$work/quitting" ] && break; sleep 0.1; done
sleep 0.3
printf '%s\n' "$other" >"$lock_record"
rmdir "$lock_record.lock"
wait
mkdir -p "$work/hidden"
hidden_record="$work/state/nvim/codecompanion-chats/$(printf %s "$work/hidden" | tr '/' '%').json"
echo '[{"agent":"opencode","visible":false,"draft":"hidden draft"}]' >"$hidden_record"
(cd "$work/hidden" && HIDDEN=ac OUT="$work/out13" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/hidden.lua" >/dev/null 2>&1)
echo '[{"agent":"opencode","visible":false,"draft":"hidden draft"}]' >"$hidden_record"
(cd "$work/hidden" && OUT="$work/out14" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/hidden.lua" >/dev/null 2>&1)
(cd "$work/reopen" && OUT="$work/out5" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/quitload.lua" >/dev/null 2>&1)
mkdir -p "$work/cleared"
for mode in unused quit load; do
  (cd "$work/cleared" && MODE=$mode OUT="$work/out17$mode" timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/cleared.lua" >/dev/null 2>&1)
done
(cd "$work/reopen" && timeout 60 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/reopen.lua" >/dev/null 2>&1)
mapfile -t gone <"$work/out3" 2>/dev/null
mapfile -t listfail <"$work/out4" 2>/dev/null
mapfile -t paged <"$work/out10" 2>/dev/null
mapfile -t quitload <"$work/out5" 2>/dev/null
mapfile -t closelist <"$work/out6list" 2>/dev/null
mapfile -t closeload <"$work/out6load" 2>/dev/null
mapfile -t typed <"$work/out7" 2>/dev/null
mapfile -t presession <"$work/out11" 2>/dev/null
mapfile -t notitle <"$work/out8" 2>/dev/null
mapfile -t crashlist <"$work/out9list" 2>/dev/null
mapfile -t crashload <"$work/out9load" 2>/dev/null
mapfile -t crashclosing <"$work/out9closing" 2>/dev/null
mapfile -t crashpage <"$work/out9page" 2>/dev/null
mapfile -t got <"$work/out" 2>/dev/null
mapfile -t again <"$work/out2" 2>/dev/null
source "$repo/tests/lib.sh"
check "1 open, second, []" "${got[0]:-}" 'a new chat replaces an unused one, in its window, with no bar'
check "1 open, second, OpenCode has an unsent prompt: send or clear it first" "${got[1]:-}" \
  'a chat with an unsent prompt refuses a new one (made by any command)'
check "1 open, OpenCode is still working: stop it first (Esc Esc)" "${got[2]:-}" \
  'a turn in progress refuses <leader>an before a chat is made'
check "2 tabs, 2 windows, second" "${got[3]:-}" 'zoom puts the chat and its prompt alone in a new tab'
check "1 tabs, 4 windows, second" "${got[4]:-}" 'zoom again closes that tab and shows the chat in its pane'
check "side question" "${again[0]:-}" \
  'one chat per Neovim: of two chats saved while shown, the last one is back after a restart'
check "1" "${again[1]:-}" 'and its chat is shown'
case $(cat "$project_record" 2>/dev/null) in
*'"side question"'*'"half-written\nquestion"'* | *'"half-written\nquestion"'*'"side question"'*) check yes yes 'the side chat from a Neovim that never restored and the first chat are both saved' ;;
*) check yes no 'the side chat from a Neovim that never restored and the first chat are both saved' ;;
esac

case $(cat "$sub_record" 2>/dev/null) in
*'"sub draft"'*) check yes yes ':cd then quit keeps the other folder'"'"'s saved chats' ;;
*) check yes no ':cd then quit keeps the other folder'"'"'s saved chats' ;;
esac

check "0" "${gone[0]:-}" 'a vanished saved session gives no error'
check "keep me" "${gone[1]:-}" 'its unsent prompt is still put back'
check '[{"agent":"opencode","draft":"keep me","visible":true}]' "$(python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1])), sort_keys=True, separators=(",", ":")))' "$work/out3.record" 2>/dev/null)" 'the record keeps the draft and drops the session'
check "" "${closelist[0]-missing}" 'closing a chat while its saved session is looked up gives no error'
check "Restored 0 AI chat(s)" "${closelist[1]:-}" 'and the restore toast still finishes'
check "" "${closeload[0]-missing}" 'closing a chat while its saved session replays gives no error'
check "Restored 0 AI chat(s)" "${closeload[1]:-}" 'and the restore toast finishes although the load never returns'
check "true" "${typed[0]:-}" 'a long restored history is drawn in slices'
check "keep me||early|late" "${typed[1]:-}" 'text typed before it is drawn survives typing on while it draws, below the saved draft'
check "false" "${typed[2]:-}" 'a prompt sent while it draws is not put inside the history'
check "none|keep me||too early|false" "${presession[0]:-}|${presession[1]:-}|${presession[2]:-}" \
  'a prompt sent before the restoring chat has a session is refused and stays in the prompt'
check "" "${notitle[0]-missing}" 'a hidden saved chat without a title restores without an error'
check "Restored 1 AI chat(s)" "${notitle[1]:-}" 'and the restore toast finishes'
crashed="Restored 0 AI chat(s)|1 chat(s) not restored: the agent didn't start (kept for next time)"
check "" "${crashlist[0]-missing}" 'the agent dying while a saved session is looked up gives no error'
check "$crashed" "${crashlist[1]:-}" 'and the restore toast finishes instead of waiting forever'
check "" "${crashload[0]-missing}" 'the agent dying while a saved session replays gives no error'
check "$crashed" "${crashload[1]:-}" 'and the restore toast finishes, not calling the session gone'
check "$crashed" "${crashclosing[1]:-}" 'an agent dead but not yet marked down during the replay: not counted gone'
check "|$crashed" "${crashpage[0]-missing}|${crashpage[1]:-}" 'the agent dying between listing pages gives no error and the restore toast finishes'
for at in list load closing page; do
  case $(cat "$work/out9$at.record" 2>/dev/null) in
  *'"ses_crash"'*) check yes yes "the agent dying during the $at keeps the saved chat for next time" ;;
  *) check yes no "the agent dying during the $at keeps the saved chat for next time" ;;
  esac
done
check "1" "${listfail[0]:-}" 'a failed session listing still tries the load instead of dropping the session'
check "Restored 0 AI chat(s)|1 chat(s) not restored: the agent couldn't load them (kept for next time)" "${listfail[1]:-}" \
  'a failed listing and load: the toast says the chat is kept, not gone'
case $(cat "$work/out4.record" 2>/dev/null) in
*'"ses_doesnotexist"'*) check yes yes 'a failed listing and load keep the saved chat for next time' ;;
*) check yes no 'a failed listing and load keep the saved chat for next time' ;;
esac
check "Restored 0 AI chat(s)|1 chat(s) not restored: the agent couldn't load them (kept for next time)" \
  "$(sed -n 2p "$work/out4listed" 2>/dev/null)" 'a listed session whose load fails: the toast says the chat is kept, not gone'
case $(cat "$work/out4listed.record" 2>/dev/null) in
*'"ses_doesnotexist"'*) check yes yes 'a listed session whose load fails keeps the saved chat for next time' ;;
*) check yes no 'a listed session whose load fails keeps the saved chat for next time' ;;
esac
check '[{"agent":"opencode","sessionId":"ses_' "$(cat "$broken_record.bak" 2>/dev/null)" \
  'a saved-chats file that does not parse is kept as .bak before it is replaced'
case $(cat "$broken_record" 2>/dev/null) in
*'"side question"'*) check yes yes 'and the new record is written' ;;
*) check yes no 'and the new record is written' ;;
esac
case $(cat "$nulls_record" 2>/dev/null) in
*'"side question"'*'"older draft"'* | *'"older draft"'*'"side question"'*) check yes yes 'a null entry in the saved chats neither stops the save nor drops the others' ;;
*) check yes no 'a null entry in the saved chats neither stops the save nor drops the others' ;;
esac
check '[{"agent":"opencode","draft":"nested draft"}]' "$(cat "$nested_record" 2>/dev/null)" \
  'a folder named pct%x has its own record, not the one of pct/x'
check "1" "$(grep -l '"side question"' "$work/state/nvim/codecompanion-chats/"*pct%x-*.json 2>/dev/null | wc -l)" \
  'and its chats are saved there'
check "1 true" "$(cat "$work/out13" 2>/dev/null)" '<leader>ac shows a draft chat saved while hidden, no new empty chat beside it'
check "1 false" "$(cat "$work/out14" 2>/dev/null)" 'persistence.nvim restores a draft chat hidden'
case $(cat "$hidden_record" 2>/dev/null) in
*'"hidden draft"'*) check yes yes 'a restored draft never shown survives a quit that unloads its prompt buffer' ;;
*) check yes no 'a restored draft never shown survives a quit that unloads its prompt buffer' ;;
esac
check "1" "${paged[0]:-}" 'a saved session past the newest 500 is still found and loaded'
mapfile -t pagefail <"$work/out12" 2>/dev/null
check "1" "${pagefail[0]:-}" 'a later listing page that fails still tries the load instead of calling the session gone'
case $(cat "$work/out12.record" 2>/dev/null) in
*'"ses_doesnotexist"'*) check yes yes 'and the saved chat is kept for next time' ;;
*) check yes no 'and the saved chat is kept for next time' ;;
esac
mapfile -t samecursor <"$work/out16" 2>/dev/null
check "1 2" "${samecursor[0]:-} ${samecursor[1]:-}" 'an agent that repeats a listing cursor is not asked forever: the load is tried'
case $(cat "$work/out9close.record" 2>/dev/null) in
*'"ses_crash"'*) check yes yes 'closing the chat whose agent did not start keeps the saved chat for next time' ;;
*) check yes no 'closing the chat whose agent did not start keeps the saved chat for next time' ;;
esac
check "" "${quitload[0]-missing}" 'quitting while a saved session loads does not delete that session'
check "0 0 nil [ses_real]" "$(cat "$work/out17unused" 2>/dev/null)" "quitting deletes an unused chat's empty session"
check "1 0 nil []" "$(cat "$work/out17quit" 2>/dev/null)" 'quitting after gx cleared a used chat does not delete its session'
check "1 0 true []" "$(cat "$work/out17load" 2>/dev/null)" 'nor does loading another session after gx'
check '[["ses_saved","new draft"]]' "$(python3 -c 'import json,sys; print(json.dumps([[e.get("sessionId"), e.get("draft")] for e in json.load(open(sys.argv[1]))], separators=(",", ":")))' "$reopen_record" 2>/dev/null)" \
  'a saved session open again in a Neovim that never restored is saved once, with its new draft'

check '["other nvim chat","twin draft"]' "$(python3 -c 'import json,sys; print(json.dumps(sorted(e.get("draft") for e in json.load(open(sys.argv[1]))), separators=(",", ":")))' "$twin_record" 2>/dev/null)" \
  'a chat another Neovim that restored the same folder saved meanwhile is kept on quit'

check '["changed draft","other quitter"]' "$(python3 -c 'import json,sys; print(json.dumps(sorted(e.get("draft") for e in json.load(open(sys.argv[1]))), separators=(",", ":")))' "$lock_record" 2>/dev/null)" \
  'two Neovims quitting at once: neither overwrites the chats the other saved'

check "session/list=ORIGIN session/load=ORIGIN" "$(cat "$work/out15" 2>/dev/null)" \
  'a chat saved after a :cd is looked up and loaded in its own folder'
check '[["ses_moved","'"$work/origin"'"]]' "$(python3 -c 'import json,sys; print(json.dumps([[e.get("sessionId"), e.get("cwd")] for e in json.load(open(sys.argv[1]))], separators=(",", ":")))' "$moved_record" 2>/dev/null)" \
  'and stays in the record, with its folder, after the next quit'

[ "$fails" = 0 ] && echo "ok: codecompanion chats"
exit "$fails"
