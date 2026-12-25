#!/bin/bash

# A Neovim that moves into, between and out of tmux windows while it runs (follow_terminal in
# lua/codecompanion_agents/init.lua): terminals attach to it (`nvim --server … --remote-ui`) in the windows of
# a tmux server of the test's own, and a fake `workmux` logs each call with the window it was made for. The
# chat's status goes at once to the window of the terminal attached last, also when that is one still there
# after the last one left, and the window it left is cleared. A terminal outside tmux means no window, and so
# does none attached: nothing is reported then, and a turn that ends raises an alert, since nobody sees it.
# Without a chat a move reports nothing.
# Runs with tests/init.lua; needs tmux and python3 (a fake agent, tests/agent.py).
# usage: tests/attach.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/cc-attach-test.XXXXXX") || exit 1
export TMUX_TMPDIR="$work" XDG_STATE_HOME="$work/state" PATH="$work/bin:$PATH"
unset TMUX TMUX_PANE
T() { tmux -L attach -f /dev/null "$@"; }
trap 'T kill-server 2>/dev/null; kill "$nvim" 2>/dev/null; wait 2>/dev/null; rm -rf -- "$work"' EXIT
mkdir -p "$work/bin" "$work/project" "$work/state" "$work/store"
touch "$work/log" "$work/calls" "$work/alerts"
printf '#!/bin/sh\necho "$TMUX_PANE $*" >>"%s/calls"\n' "$work" >"$work/bin/workmux"
printf '#!/bin/sh\necho "$*" >>"%s/alerts"\n' "$work" >"$work/bin/agent-notify"
chmod +x "$work/bin/workmux" "$work/bin/agent-notify"

cat >"$work/t.lua" <<'LUA'
vim.notify = function() end
vim.ui.select = function() end -- a popup would take the keys
require("codecompanion.config").adapters.acp.opencode = function()
  return require("codecompanion.adapters").extend("opencode", { commands = { default = { "python3", vim.env.AGENT } } })
end
function chat() return require("codecompanion").last_chat() end
function new_chat()
  vim.cmd("CodeCompanionChat adapter=opencode")
  vim.wait(10000, function() return chat().acp_connection and chat().acp_connection.session_id ~= nil end)
end
function send(text)
  chat().ui.input:add_prompt(text)
  chat():submit()
end
function ask() -- a permission request
  answer = require("codecompanion.interactions.chat.helpers.approval_prompt").request(chat(), { id = 1, choices = {} })
end
function finish_turn()
  local conn = chat().acp_connection
  local result = { jsonrpc = "2.0", id = conn._active_prompt._request_id, result = { stopReason = "end_turn" } }
  conn:handle_rpc_message(vim.json.encode(result))
end
LUA

source "$repo/tests/lib.sh"
run() { nvim --server "$work/nvim.sock" --remote-expr "luaeval('(function() $1 end)()')" >/dev/null 2>&1; }
# attach <window> [command before nvim]: a terminal attached in a new window, which stays when it leaves
attach() { T new-window -d -t t: -n "$1" "${2:-} nvim --server $work/nvim.sock --remote-ui; sleep 100"; }
# told <window> <calls> <what>: the calls made for a window so far, within 5 s
told() {
  local pane got
  pane=$(T list-panes -a -F '#{window_name} #{pane_id}' | sed -n "s/^$1 //p")
  for _ in $(seq 50); do
    got=$(sed -n "s/^$pane \(set-window-status \)\?//p" "$work/calls" | paste -sd' ')
    [ "$got" = "$2" ] && break
    sleep 0.1
  done
  check "$2" "$got" "$3"
}

cd "$work/project" || exit 1
AGENT="$repo/tests/agent.py" AGENT_LOG="$work/log" AGENT_STORE="$work/store" \
  nvim --headless --listen "$work/nvim.sock" -u "$repo/tests/init.lua" -c "luafile $work/t.lua" >/dev/null 2>&1 &
nvim=$!
T new-session -d -s t -x 120 -y 30 "sleep 100"
for _ in $(seq 50); do [ -S "$work/nvim.sock" ] && break; sleep 0.1; done

run 'new_chat() send("wait")'
attach A
told A "register-agent working" 'a Neovim started outside tmux is listed in the window it moves to, working'
check "" "$(grep '^ ' "$work/calls")" 'and reported nothing before'
run 'ask()'
told A "register-agent working waiting" 'and what comes next goes there'
attach B
told B "register-agent waiting" 'a second terminal takes over, with what the chat waits for'
told A "register-agent working waiting clear" 'and the first window is cleared'
attach outside "env -u TMUX -u TMUX_PANE"
told B "register-agent waiting clear" 'one outside tmux means no window'
run 'answer("cancelled")'
T kill-window -t t:outside
told B "register-agent waiting clear register-agent working" 'once that one leaves, the last one still there counts again'
T send-keys -t t:B 'C-\' 'C-n' ':detach' Enter
told B "register-agent waiting clear register-agent working clear" ':detach clears its window'
told A "register-agent working waiting clear register-agent working" 'and the one before it takes over'
T send-keys -t t:A 'C-\' 'C-n' ':detach' Enter
told A "register-agent working waiting clear register-agent working clear" 'the last one to leave clears its window'
run 'finish_turn()'
attach C
told C "register-agent done" 'a turn that ended with no terminal attached is reported in the next one'
told A "register-agent working waiting clear register-agent working clear" 'not in the window it left'
check "OpenCode Turn finished $work/project" "$(tail -n 1 "$work/alerts")" 'and raised an alert: nobody was looking'
run 'chat():close()'
attach D
told C "register-agent done clear" 'without a chat the old window is still cleared'
run 'new_chat()'
told D "register-agent" 'and the new one is listed with the next chat, which has no status yet'
T send-keys -t t:D 'C-\' 'C-n' ':qa!' Enter
wait "$nvim" && sleep 0.3
told C "register-agent done clear" 'quitting is no move to the terminal that closes last'

[ "$fails" = 0 ] && echo "ok: codecompanion attach"
exit "$fails"
