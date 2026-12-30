# codecompanion-agents.nvim

Extras for [CodeCompanion](https://github.com/olimorris/codecompanion.nvim) (v20) when you chat with ACP agents (OpenCode, Claude Code, Antigravity `agy`, Codex): one chat per Neovim, one session picker for all agents, chats that survive a restart, popups for questions and permissions, and "continue" after a usage limit.

Needs Neovim 0.11+, CodeCompanion `^20`, [snacks.nvim](https://github.com/folke/snacks.nvim) (pickers and toasts), `fd` and `fzf` (`@` file search). Optional: [blink.cmp](https://github.com/saghen/blink.cmp) for `@` file completion, lualine, render-markdown, persistence.nvim (LazyVim's sessions), workmux, `sqlite3` (deleting agy sessions). Set up for [lazy.nvim](https://github.com/folke/lazy.nvim).

Works on its own. [Agent Console](https://github.com/yongLivelo/agent-console), a separate phone app of mine, can list and drive these chats; the plugin doesn't need it. How my projects connect: [dotfiles](https://github.com/yongLivelo/dotfiles#how-my-projects-fit-together).

## Features

- **Session picker** (`sessions()`): every agent's sessions for `:pwd`, the open chat first, also ones started in the agent's own TUI, times in local time. Type to filter (agent, title, date, "open"), `<CR>` opens the one under the cursor (replacing the open chat), `<Tab>` selects several for `<C-x>` (close the open chat) and `<C-d>` (delete them). agy can't delete over ACP, so its sessions are deleted the way its own delete (F4 in its `/resume`) does it: the conversation's files in `~/.gemini/antigravity-cli` and its rows in `conversation_summaries.db` (needs `sqlite3`); refused while an agy process still has that session open. Sessions load in the background, so Neovim stays usable while a long history is drawn.
- **One chat per Neovim**: a new chat (`new_chat()`, `new_chat_with_agent()`, `:CodeCompanionChat`, the picker, a phone app through `open_session`) replaces the open one, whose session stays with its agent (the picker reopens it). It is refused, with a warning saying why, while the open chat is working, still loading its session, or holds an unsent prompt, so nothing is lost. A hidden new chat takes over a shown one's window without moving the cursor. Parallel work goes in another Neovim (a workmux worktree). `zoom()` (`:CodeCompanionZoom`) puts the chat and its prompt alone in a tab, and back. The chat pane keeps its chat: a file opened in it (`<leader>ff` with no file window to use, as in the zoomed tab; `:edit`; `gf`) goes to the tab's file window, or a new split on the left.
- **Prompt**: `<C-p>`/`<C-n>` jump between answers in the history, or recall your earlier prompts in an empty prompt. `find_prompt()` fuzzy-finds a prompt you sent. The agent gets a prompt as you typed it, markdown headings, quotes and code included (only `@` links change, see below). `Esc` `Esc` stops the agent. Prompts queued while the agent works all show in the prompt window's bar, numbered, each cut to its share of the width.
- **`@` files and folders** (blink.cmp source `codecompanion_agents.chat_files`): inserts `[@path](path)`. Searched like Claude Code's `@`: what you type after `@` (slashes included, e.g. `@cca/init`) is fuzzy-matched by fzf against whole paths under `:pwd`, best first (`.git` and `.cache` folders left out); a bare `@` lists the top level. On send, a file or folder link becomes its path, and the agent reads it itself: no line per file is added to the prompt. Images are attached.
- **Saved chats**: on quit (or with persistence.nvim's session), each used chat's agent, session and unsent draft go to `stdpath("state")/codecompanion-chats/<cwd>.json`. `toggle()` the first time, `:CodeCompanionRestore`, or loading the persistence session reopens one of them in a Neovim with no chat yet (the one that was shown, else one with a session); the others stay saved. A Neovim replaces only the entries it reopened itself, so a `:cd` before quitting or a second Neovim on the same folder never drops another's chats.
- **Questions and permissions**: agent `elicitation/create` questions open as popups (wrap each adapter in `adapter()` so agents know they can ask), and permission requests offer a popup next to CodeCompanion's `g1`..`g4` keys. A popup opens once you haven't pressed a key for a second, so what you are typing never answers it, and waits for another choice or input popup to close; `g1`..`g4` work meanwhile.
- **Usage limit**: a turn that fails on a usage limit gets "continue" a minute after the reset, unless you send a prompt in that chat first or another chat replaces it (the toast then says so); an unsent draft stays in the prompt; a saved chat restored after a restart still gets it. Restored in two Neovims, it gets one: the first to send "continue", or a prompt of yours, ends the wait in the other, which says so. The time is read from the error as local time (Claude's "…limit · resets 7pm" or "resets Dec 9, 3am", Codex's "…try again at 3:45 PM."); a limit that gives no time (agy's) is retried every 30 min.
- **Lost connection**: a turn cut off when the internet drops gets "continue" once it is back, unless you send a prompt in that chat first; an unsent draft stays in the prompt. That covers a turn that fails with a connection error, and one that hangs without any: when the connection was lost during a turn and the agent has sent nothing for a minute after it came back (11 minutes with a tool call open, which may be a long command; never while it waits for your answer), it is stopped and its process restarted in the same session first (a prompt sent to it as it is would hang too); that ends its background tasks and puts queued prompts back in the prompt, as `Esc` `Esc` does. After 5 in a row without a finished turn it gives up. Two Neovims waiting in the same session send one "continue", as after a usage limit. To notice the drop, Neovim opens a connection to the agent's own server (nothing is sent) every 3 seconds while it works, and once more half a second after one fails: only two failed in a row are a lost connection; behind a proxy that blocks this, nothing is continued.
- **Turns the agent starts**: when a background task Claude Code started ends, it answers on its own, with no prompt from you; that turn shows in the chat like one you sent (spinner, alerts, status), and a prompt you send meanwhile waits for it.
- **Starting an agent**: a toast while a chat's agent starts, and when it is ready. An agent that can't start says why instead: its command isn't installed (with the npm command for the ACP adapters), or it isn't logged in (Claude and Codex say so as they start, agy when its session is refused) and how to log in. `<leader>ah` lists every agent, marking those that can't start.
- **Alerts**: a spinner toast while an agent works; when a turn ends or needs input and Neovim is not on screen (tmux-aware, an SSH client doesn't count), it runs `notify_cmd AGENT MESSAGE CWD`; with `status = "workmux"` (the default), in tmux with workmux installed, it sets the window's workmux status; the agents then get a `workmux` first on their `PATH` that mutes their own workmux hooks' status calls (as `workmux setup` writes them), so they don't fight it. When Neovim moves to another tmux window while it runs (`:detach`, then `nvim --server … --remote-ui` there), status and alerts go by the terminal attached last (Linux only), and the window it left is cleared; with none attached, Neovim is not on screen.
- **Nothing lost on a crash or quit**: after an agent crash, the next prompt starts the agent again in the same session, so it keeps its context; if it can't load that session, a warning says the chat goes on without the earlier messages. A prompt still queued when Neovim quits is saved with the chat's draft. What the agent ran in the background (commands, monitors, timers) does end with its process: an automatic "continue" (after a usage limit or a lost connection) to a new process tells it so.
- **Housekeeping**: an unused chat's empty session is deleted on quit and when `/resume` loads another; open buffers reload (`checktime`) when a turn finishes; `status()` is a lualine component (agent, session title, `●` while it works, folder the agent works in; empty in a tab without a chat).

## Install (lazy.nvim)

```lua
{ "yongLivelo/codecompanion-agents.nvim" }
```

That is the whole setup: the plugin's `lazy.lua` brings CodeCompanion (`^20`) with adapters for the four agents, the keys below, the blink.cmp, lualine and render-markdown settings (those three only when you have them), and makes yanky's history picker (LazyVim's `<leader>p`) paste into the window it was opened from, so a pick lands in the chat's prompt instead of the last file window. Log in to each agent's CLI first (`opencode auth login`, `claude`, `agy`, `codex login`); Claude Code and Codex also need their ACP adapters (`claude-agent-acp`, `codex-acp`) on `PATH`. Both adapters run your installed `claude` and `codex` rather than the older copies they bundle, and OpenCode and agy are their own CLIs, so new models show in `ga` once the agent's CLI updates, without updating any adapter or this plugin.

| Key | What |
| --- | --- |
| `<leader>ac` | toggle the chat; the first time, reopen the chat last shown in this folder (or a new one) |
| `<leader>an` / `<leader>ah` | new chat / new chat with a chosen agent (replacing the open one) |
| `<leader>aa` (visual) | add the selection to the chat |
| `<leader>as` | session picker: all agents' sessions |
| `<leader>az` / `<leader>af` | zoom / find a prompt |
| `<leader>ap` | CodeCompanion's action palette |
| in a chat | `<C-p>`/`<C-n>` answers or earlier prompts, `Esc` `Esc` stop, `ga` the model (another agent: `<leader>ah`) |
| in the prompt | `/` the agent's commands and skills, `@` files and folders, `\` CodeCompanion's commands, `&` its tools |

### Options

```lua
{
  "yongLivelo/codecompanion-agents.nvim",
  opts = {
    -- defaults shown
    agents = { -- what the pickers offer; the first is the default chat agent
      { name = "opencode", label = "OpenCode" },
      { name = "claude_code", label = "Claude Code" },
      { name = "agy", label = "Antigravity (agy)" },
      { name = "codex", label = "Codex" },
    },
    notify_cmd = "agent-notify", -- run as `<cmd> AGENT MESSAGE CWD` when Neovim is unfocused; false: none
    status = "workmux", -- where the chat's working / waiting / done status goes; false: nowhere
    agent_env = {}, -- extra environment for every agent (strings or functions)
  },
}
```

### Changing the defaults

Add your own specs; lazy.nvim merges them over the plugin's (`opts` and `keys` merge, your values win):

```lua
{
  "olimorris/codecompanion.nvim",
  keys = { { "<leader>az", false } }, -- drop a key
  opts = { display = { chat = { window = { width = 0.5 } } } },
}
```

Don't replace CodeCompanion's `config`: it calls `require("codecompanion_agents").patch()` after setup. Your own ACP adapters should go through `require("codecompanion_agents").adapter(adapter)` so the agent can ask questions as popups.

lazy.nvim reads `lazy.lua` when it installs or updates the plugin. When you edit it in a local checkout, write it from a Neovim started in that folder: lazy.nvim then reads it again.

Codex counts as logged in once `auth.json` exists in `$CODEX_HOME` (default `~/.codex`); until then it is refused with how to log in, since its ChatGPT login would otherwise open a browser.

### Without lazy.nvim

Call `require("codecompanion_agents").setup(opts)` at startup, then
`require("codecompanion").setup(require("codecompanion_agents").codecompanion_opts())` and
`require("codecompanion_agents").patch()`, and map the functions below.

## API

| Function | What |
| --- | --- |
| `setup(opts)` | autocmds, `:CodeCompanionZoom`, `:CodeCompanionRestore`; call at startup |
| `patch()` | hooks into CodeCompanion; call right after `require("codecompanion").setup()` |
| `adapter(a)` | adds form/url elicitation, the workmux shim on `PATH` and `agent_env` to an ACP adapter |
| `codecompanion_opts()` | the default CodeCompanion options (four adapters, prompt split, triggers, chat keymaps) |
| `toggle()` | toggle the chat; with none open, reopen the chat last shown in this folder (or a new one) |
| `new_chat(adapter?)` / `new_chat_with_agent()` | a new chat (replacing the open one, or refused with why) / the same after picking an agent |
| `sessions()` | session picker: all agents' sessions for `:pwd` |
| `zoom()`, `find_prompt()` | see Features |
| `status()` | lualine component text |
| `chat_keymaps` | table for CodeCompanion's `interactions.chat.keymaps` |

## Tests

```sh
bash tests/modules.sh   # plain modules, no plugins or agent, under a second
bash tests/chats.sh     # …and the other tests/*.sh: end to end in headless Neovim
bash tests/attach.sh    # real terminals, in a tmux server of its own (needs tmux and python3)
```

Each file starts with a comment listing what it checks and prints `ok: …`, or a `FAIL:` line per broken check and exits non-zero. The end-to-end ones run `nvim -u tests/init.lua`, a minimal config that loads this repo plus CodeCompanion, plenary, nvim-treesitter and snacks.nvim from your lazy.nvim folder (`LAZY_DIR`, default `~/.local/share/nvim/lazy`); `chats`, `limit`, `sessions` and `ux` need `opencode` installed. `agy` needs `sqlite3` (a fake agy store, no agy); `agy`, `recover`, `limit`, `network`, `text` and `two-neovims` need `python3` (a fake agent, `tests/agent.py`). They never touch your real state or data: each runs its Neovims with a temp `XDG_STATE_HOME` (`tests/init.lua` refuses to start without one) and data folder, and without your `$TMUX`.

Lua is formatted with stylua (`stylua.toml`).
