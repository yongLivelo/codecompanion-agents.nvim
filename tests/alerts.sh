#!/bin/bash

# CodeCompanion alerts (alert() and show_progress in lua/codecompanion_agents/init.lua):
# fake `workmux` and `agent-notify` first on PATH log their arguments while headless Neovim fires
# the request events. Checks register-agent once, "done" held back while another request still
# runs, "done" kept when a permission request is cancelled after its turn, a desktop alert only while
# Neovim is unfocused, none for a cancelled turn, the working toast following a tab change
# (zoom), and in tmux (fake `tmux` listing the clients) an alert even without FocusLost when
# the only focused client is an SSH one or shows another window. With
# status = false nothing reaches workmux; an unknown status warns at setup.
# Runs with tests/init.lua.
# usage: tests/alerts.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-alerts-test.XXXXXX") || exit 1
mkdir -p "$work/bin" "$work/project"
for tool in workmux agent-notify; do
  printf '#!/bin/sh\necho "$*" >>"%s/%s.log"\n' "$work" "$tool" >"$work/bin/$tool"
  chmod +x "$work/bin/$tool"
done
# fake tmux: prints tmux.out (Neovim's window, then one "pid window flags" line per client), or fails
printf '#!/bin/sh\ncat "%s/tmux.out" 2>/dev/null\n' "$work" >"$work/bin/tmux"
chmod +x "$work/bin/tmux"
# a process named like sshd stands in for an SSH client; pid 1 for a client on this machine
cp "$(command -v sleep)" "$work/sshd-session"
"$work/sshd-session" 60 &
sshpid=$!
trap 'kill "$sshpid" 2>/dev/null; rm -rf -- "$work"' EXIT

cat >"$work/t.lua" <<'LUA'
vim.notify = function() end
local log = vim.env.WORK .. "/workmux.log"
local function logged(act)
  local before = #(vim.uv.fs_stat(log) and vim.fn.readfile(log) or {})
  act()
  -- one status call per event (two for the first: register-agent too); wait so the log stays in order
  vim.wait(3000, function()
    return #(vim.uv.fs_stat(log) and vim.fn.readfile(log) or {}) > before + (before == 0 and 1 or 0)
  end)
end
local function fire(event, data)
  data.adapter = { formatted_name = data.name or "OpenCode" }
  logged(function()
    vim.api.nvim_exec_autocmds("User", { pattern = "CodeCompanionRequest" .. event, data = data })
  end)
end
fire("Started", { id = 1 })
fire("Started", { id = 2 })
fire("Finished", { id = 1, status = "success" }) -- focused, and request 2 still runs
vim.api.nvim_exec_autocmds("FocusLost", {})
fire("Finished", { id = 2, status = "success" })
fire("Started", { id = 3 })
fire("Finished", { id = 3, status = "cancelled" })
-- in tmux, Neovim may never get FocusLost (an attached SSH client counts as focused): tmux decides
vim.api.nvim_exec_autocmds("FocusGained", {})
local function clients(...)
  vim.fn.writefile({ "@1", ... }, vim.env.WORK .. "/tmux.out")
end
clients(vim.env.SSHPID .. " @1 attached,focused,UTF-8", "1 @1 attached,UTF-8")
fire("Started", { id = 5 })
fire("Finished", { id = 5, status = "success", name = "SSH" })
clients("1 @1 attached,focused,UTF-8")
fire("Started", { id = 6 })
fire("Finished", { id = 6, status = "success", name = "Local" })
clients("1 @2 attached,focused,UTF-8")
fire("Started", { id = 7 })
fire("Finished", { id = 7, status = "success", name = "Elsewhere" })
-- stopped during a permission request: CodeCompanion ends the turn first, then the request
clients("1 @1 attached,focused,UTF-8")
vim.ui.select = function() end
local chat = {
  bufnr = vim.api.nvim_get_current_buf(),
  adapter = { formatted_name = "OpenCode" },
  add_buf_message = function() end,
  prompt = { get_bufnrs = function() return {} end },
}
fire("Started", { id = 8 })
local on_done
logged(function()
  on_done = require("codecompanion.interactions.chat.helpers.approval_prompt").request(chat, { id = 1, choices = {} })
end)
fire("Finished", { id = 8, status = "cancelled" })
logged(function() on_done("cancelled") end)
vim.wait(500)
-- the spinner toast follows a tab change (zoom): its float must be in the new tab
vim.notify = Snacks.notifier.notify
vim.api.nvim_exec_autocmds("User", { pattern = "CodeCompanionRequestStarted", data = { id = 4 } })
vim.wait(300)
vim.cmd("tabnew")
local toast = false
vim.wait(1000, function()
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    toast = toast or vim.bo[vim.api.nvim_win_get_buf(w)].filetype == "snacks_notif"
  end
  return toast
end)
vim.fn.writefile({ tostring(toast) }, vim.env.WORK .. "/toast")
vim.cmd("qa!")
LUA

cd "$work/project" || exit 1
export XDG_STATE_HOME="$work/state"
WORK="$work" SSHPID="$sshpid" TMUX=/tmp/fake,1,0 TMUX_PANE=%9 PATH="$work/bin:$PATH" timeout 60 nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/t.lua" >/dev/null 2>&1
# status = false: the same events never reach workmux; an unknown status warns at setup
for tool in workmux agent-notify; do mv "$work/$tool.log" "$work/$tool.main.log" 2>/dev/null; done
mkdir -p "$work/off"
cat >"$work/off.lua" <<'LUA'
for id = 1, 2 do
  vim.api.nvim_exec_autocmds("User", { pattern = "CodeCompanionRequestStarted", data = { id = id } })
  vim.api.nvim_exec_autocmds("User", { pattern = "CodeCompanionRequestFinished", data = { id = id, status = "success" } })
end
vim.wait(500)
local seen = {}
for _, n in ipairs(Snacks.notifier.get_history()) do
  table.insert(seen, n.msg)
end
vim.fn.writefile(seen, vim.env.WORK .. "/messages")
vim.cmd("qa!")
LUA
(cd "$work/off" && WORK="$work/off" STATUS=off TMUX=/tmp/fake,1,0 TMUX_PANE=%9 PATH="$work/bin:$PATH" timeout 60 nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/off.lua" >/dev/null 2>&1)
(cd "$work/off" && WORK="$work/off" STATUS=herdr TMUX=/tmp/fake,1,0 TMUX_PANE=%9 PATH="$work/bin:$PATH" timeout 60 nvim --headless -u "$repo/tests/init.lua" -c "luafile $work/off.lua" >/dev/null 2>&1)
source "$repo/tests/lib.sh"
check "register-agent|set-window-status working|set-window-status working|set-window-status working|set-window-status done|set-window-status working|set-window-status done|set-window-status working|set-window-status done|set-window-status working|set-window-status done|set-window-status working|set-window-status done|set-window-status working|set-window-status waiting|set-window-status done|set-window-status done|set-window-status working" \
  "$(paste -sd'|' "$work/workmux.main.log" 2>/dev/null)" 'workmux: registered once, "done" only when no request runs, and still "done" after a stop during a permission request'
check "OpenCode Turn finished $work/project|SSH Turn finished $work/project|Elsewhere Turn finished $work/project" \
  "$(paste -sd'|' "$work/agent-notify.main.log" 2>/dev/null)" \
  'alerts: unfocused (not when cancelled), and in tmux when only an SSH client or another window has focus'
check "true" "$(cat "$work/toast" 2>/dev/null)" 'the working toast shows in a new tab (zoom)'
check "no" "$(present "$work/workmux.log")" 'status = false (and an unknown one): nothing reaches workmux'
check "yes" "$(grep -q 'unknown status "herdr"' "$work/off/messages" 2>/dev/null && echo yes || echo no)" 'an unknown status warns at setup'

[ "$fails" = 0 ] && echo "ok: codecompanion alerts"
exit "$fails"
