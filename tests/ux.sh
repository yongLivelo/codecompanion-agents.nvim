#!/bin/bash

# What you are told while an agent starts, or when it can't (lua/codecompanion_agents/init.lua):
# a toast while a chat's agent starts and once it is ready; an agent whose command isn't installed,
# or Codex logged out, is refused with why, before any chat or process; an agent that says it isn't
# logged in (auth/status_update "unauthenticated", or an auth_required -32000 error) gets a toast
# saying how to log in, and a -32000 that isn't about auth doesn't.
# And the chat pane keeps its chat: a file opened in the chat's window goes to the tab's file window,
# or, in the zoomed tab, to a new split.
# Runs a real OpenCode chat in headless Neovim. Runs with tests/init.lua.
# usage: tests/ux.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-ux-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/project" "$work/state" "$work/codex"
echo 'one' >"$work/project/one.txt"
echo 'two' >"$work/project/two.txt"

cat >"$work/t.lua" <<'LUA'
local out, toasts = {}, {}
vim.notify = function(msg)
  table.insert(toasts, tostring(msg))
end
local function said(pattern)
  return vim.iter(toasts):any(function(t)
    return t:find(pattern) ~= nil
  end)
end
local function wait_for(pattern)
  vim.wait(20000, function()
    return said(pattern)
  end, 50)
  return said(pattern)
end
local function put(what, ok)
  table.insert(out, what .. "=" .. tostring(ok))
end
local agents = require("codecompanion_agents")
local config = require("codecompanion.config")
config.adapters.acp.ghost = function()
  return require("codecompanion.adapters").extend("opencode", {
    name = "ghost",
    formatted_name = "Ghost",
    commands = { default = { "no-such-agent-cli", "acp" } },
  })
end

-- refused before anything starts
agents.new_chat("ghost")
put("missing_refused", said("ghost can't start: `no%-such%-agent%-cli` isn't installed"))
put("missing_no_chat", require("codecompanion").last_chat() == nil)
agents.new_chat("codex")
put("codex_logged_out", said("codex can't start: ") and (said("not logged in: run `codex login`") or said("isn't installed")))

-- a chat whose agent can't start says why once, without CodeCompanion's ENOENT error
vim.cmd("CodeCompanionChat adapter=ghost")
put("missing_toast", wait_for("Ghost can't start: `no%-such%-agent%-cli` isn't installed"))
put("no_enoent", not said("ENOENT"))
require("codecompanion").last_chat():close()

-- a real agent: starting, then ready
toasts = {}
vim.cmd("CodeCompanionChat adapter=opencode")
put("starting_toast", wait_for("^Starting OpenCode…$"))
put("ready_toast", wait_for("^OpenCode is ready$"))
local chat = require("codecompanion").last_chat()
local conn = chat.acp_connection

-- the agent says it isn't logged in
conn:handle_incoming_request_or_notification({ jsonrpc = "2.0", method = "auth/status_update", params = { state = "unauthenticated" } })
put("unauthenticated_toast", wait_for("OpenCode isn't logged in: run `opencode auth login`"))
toasts, conn._login_needed = {}, nil
conn:handle_rpc_message('{"jsonrpc":"2.0","id":999001,"error":{"code":-32000,"message":"Server busy"}}')
vim.wait(200)
put("other_32000_quiet", not said("isn't logged in"))
conn:handle_rpc_message('{"jsonrpc":"2.0","id":999002,"error":{"code":-32000,"message":"Authentication required"}}')
put("auth_required_toast", wait_for("OpenCode isn't logged in"))

-- the chat pane keeps its chat: a file goes to the file window
local file_win = vim.iter(vim.api.nvim_tabpage_list_wins(0)):find(function(w)
  return vim.bo[vim.api.nvim_win_get_buf(w)].buftype == ""
end)
vim.api.nvim_set_current_win(chat.ui.winnr)
vim.cmd("edit one.txt")
vim.wait(200)
put("pane_kept", vim.api.nvim_win_get_buf(chat.ui.winnr) == chat.bufnr)
put("file_in_file_window", vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(file_win)), ":t") == "one.txt")
put("cursor_in_file", vim.api.nvim_get_current_win() == file_win)

-- in the zoomed tab there is no file window: a new split
vim.cmd("CodeCompanionZoom")
vim.wait(200)
local zoom_tab = vim.api.nvim_get_current_tabpage()
vim.api.nvim_set_current_win(chat.ui.winnr)
local before = #vim.api.nvim_tabpage_list_wins(zoom_tab)
vim.cmd("edit two.txt")
vim.wait(200)
put("zoom_pane_kept", vim.api.nvim_win_get_buf(chat.ui.winnr) == chat.bufnr)
put("zoom_split", #vim.api.nvim_tabpage_list_wins(zoom_tab) == before + 1 and vim.fn.expand("%:t") == "two.txt")

vim.fn.writefile(out, vim.env.OUT)
vim.cmd("qa!")
LUA

# its own state and folder, and no $TMUX, so the throwaway chat never reaches your saved chats or workmux;
# CODEX_HOME empty: Codex logged out
cd "$work/project" || exit 1
CODEX_HOME="$work/codex" XDG_STATE_HOME="$work/state" OUT="$work/out" timeout 120 env -u TMUX nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/t.lua" >/dev/null 2>&1
declare -A got
while IFS='=' read -r k v; do got[$k]=$v; done <"$work/out" 2>/dev/null
source "$repo/tests/lib.sh"
check true "${got[missing_refused]:-}" 'an agent whose command is missing is refused, saying which command'
check true "${got[missing_no_chat]:-}" 'and no chat is made for it'
check true "${got[codex_logged_out]:-}" 'Codex without a login is refused (no browser login)'
check true "${got[missing_toast]:-}" 'a chat for a missing agent says why it cannot start'
check true "${got[no_enoent]:-}" 'without CodeCompanion ENOENT error'
check true "${got[starting_toast]:-}" 'a toast says the agent is starting'
check true "${got[ready_toast]:-}" 'and when it is ready'
check true "${got[unauthenticated_toast]:-}" 'an agent announcing it is unauthenticated gets a toast saying how to log in'
check true "${got[other_32000_quiet]:-}" 'a -32000 error that is not about auth says nothing about logging in'
check true "${got[auth_required_toast]:-}" 'an auth_required -32000 error gets the login toast'
check true "${got[pane_kept]:-}" 'a file opened in the chat window leaves the chat there'
check true "${got[file_in_file_window]:-}" 'the file opens in the tab file window'
check true "${got[cursor_in_file]:-}" 'with the cursor there'
check true "${got[zoom_pane_kept]:-}" 'in the zoomed tab the chat stays too'
check true "${got[zoom_split]:-}" 'and the file opens in a new split'

[ "$fails" = 0 ] && echo "ok: codecompanion ux"
exit "$fails"
