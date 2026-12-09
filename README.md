# codecompanion-agents.nvim

Extras for [CodeCompanion](https://github.com/olimorris/codecompanion.nvim) (v20) when you chat with ACP agents (OpenCode, Claude Code, Antigravity `agy`, Codex): several chats at once, one session picker for all agents, chats that survive a restart, popups for questions and permissions, and "continue" after a usage limit.

Needs Neovim 0.11+, CodeCompanion `^20`, [snacks.nvim](https://github.com/folke/snacks.nvim) (pickers and toasts) and `fd`. Optional: [blink.cmp](https://github.com/saghen/blink.cmp) for `@` file completion, lualine, persistence.nvim (LazyVim's sessions), workmux.

## Features

- **Session picker** (`sessions(true)`): every agent's sessions for `:pwd`, also ones started in the agent's own TUI, times in local time. Type to filter (agent, title, date, "open"), `<Tab>` selects several, `<CR>` opens them (the first is shown), `<C-x>` closes the open ones, `<C-d>` deletes them. `sessions(false)` lists only the open chats. Sessions load in the background, so Neovim stays usable while a long history is drawn.
- **Several chats**: with two or more open, a numbered agent bar on the chat window lists them (`●` while one works; `toggle_bar()` hides it). `jump(n)` shows chat n; in a chat, `<C-^>` flips to the previous chat and `]a`/`[a` cycle (chat buffers only). `zoom()` (`:CodeCompanionZoom`) puts the chat and its prompt alone in a tab, and back.
- **Prompt**: `<C-p>`/`<C-n>` jump between answers in the history, or recall your earlier prompts in an empty prompt. `find_prompt()` fuzzy-finds a prompt you sent. `Esc` `Esc` stops the agent. A prompt queued while the agent works shows in the prompt window's bar.
- **`@` files and folders** (blink.cmp source `codecompanion_agents.chat_files`): inserts `[@path](path)`. A folder link attaches every text file under it (fd, so `.gitignore` applies), refused over 2000 files or 400 KB.
- **Saved chats**: on quit (or with persistence.nvim's session), each used chat's agent, session and unsent draft go to `stdpath("state")/codecompanion-chats/<cwd>.json`. `toggle()` the first time, `:CodeCompanionRestore`, or loading the persistence session reopens them. A Neovim replaces only the entries it reopened itself, so a side chat, a `:cd` before quitting, or a second Neovim on the same folder never drops another's chats.
- **Questions and permissions**: agent `elicitation/create` questions open as popups (wrap each adapter in `adapter()` so agents know they can ask), and permission requests offer a popup next to CodeCompanion's `g1`..`g4` keys.
- **Usage limit**: a turn that fails on a usage limit gets "continue" a minute after the reset, unless you write in that chat first. The time is read from the error as local time (Claude's "…limit · resets 7pm" or "resets Dec 9, 3am", Codex's "…try again at 3:45 PM."); a limit that gives no time (agy's) is retried every 30 min.
- **Alerts**: a spinner toast while an agent works; when a turn ends or needs input and Neovim is not on screen (tmux-aware, an SSH client doesn't count), it runs `notify_cmd AGENT MESSAGE CWD`; in tmux with workmux installed it sets the window's workmux status.
- **Housekeeping**: an unused chat's empty session is deleted on quit and when `/resume` loads another; open buffers reload (`checktime`) when a turn finishes; `status()` is a lualine component (agent, session title, folder the agent works in).

## Install (lazy.nvim)

```lua
return {
  {
    "yongLivelo/codecompanion-agents.nvim",
    main = "codecompanion_agents",
    lazy = false, -- its autocmds must be there before CodeCompanion's first events
    opts = {
      -- defaults shown
      agents = {
        { name = "opencode", label = "OpenCode" },
        { name = "claude_code", label = "Claude Code" },
        { name = "agy", label = "Antigravity (agy)" },
        { name = "codex", label = "Codex" },
      },
      notify_cmd = "agent-notify", -- false: no desktop alerts
      workmux = true,
    },
  },
  {
    "olimorris/codecompanion.nvim",
    version = "^20",
    dependencies = { "nvim-lua/plenary.nvim", "nvim-treesitter/nvim-treesitter", "yongLivelo/codecompanion-agents.nvim" },
    cmd = { "CodeCompanion", "CodeCompanionChat", "CodeCompanionActions" },
    keys = {
      { "<leader>ac", function() require("codecompanion_agents").toggle() end, desc = "Toggle AI chat" },
      { "<leader>ah", function() require("codecompanion_agents").new_chat_with_agent() end, desc = "New AI chat with agent…" },
      { "<leader>as", function() require("codecompanion_agents").sessions(true) end, desc = "AI sessions" },
      { "<leader>ao", function() require("codecompanion_agents").sessions(false) end, desc = "Open AI chats" },
      { "<leader>ab", function() require("codecompanion_agents").toggle_bar() end, desc = "Toggle AI agent bar" },
      { "<leader>af", function() require("codecompanion_agents").find_prompt() end, desc = "Find my prompt" },
      { "<leader>az", function() require("codecompanion_agents").zoom() end, desc = "Zoom AI chat" },
      -- <leader>a1..9: require("codecompanion_agents").jump(n)
    },
    opts = function()
      local agents = require("codecompanion_agents")
      return {
        adapters = {
          acp = {
            opencode = function()
              return agents.adapter(require("codecompanion.adapters").extend("opencode", {}))
            end,
            -- the same for claude_code, codex, agy …
          },
        },
        display = { chat = { input = { layout = "split" } } }, -- the prompt in its own split
        -- `/` completes the agent's commands, so `@` is free for files
        opts = { triggers = { acp_slash_commands = "/", slash_commands = "\\", tools = "&" } },
        interactions = { chat = { adapter = "opencode", keymaps = agents.chat_keymaps } },
      }
    end,
    config = function(_, opts)
      require("codecompanion").setup(opts)
      require("codecompanion_agents").patch()
    end,
  },
}
```

`@` completion with blink.cmp:

```lua
sources = {
  providers = { ai_chat_files = { name = "Files", module = "codecompanion_agents.chat_files" } },
  per_filetype = { codecompanion_chat_input = { inherit_defaults = true, "ai_chat_files" } },
},
```

Codex is offered only once `~/.codex/auth.json` exists (its ChatGPT login would otherwise open a browser).

## API

| Function | What |
| --- | --- |
| `setup(opts)` | autocmds, `:CodeCompanionZoom`, `:CodeCompanionRestore`; call at startup |
| `patch()` | hooks into CodeCompanion; call right after `require("codecompanion").setup()` |
| `adapter(a)` | adds form/url elicitation to an ACP adapter (agents then ask questions as popups) |
| `toggle()` | toggle the chat; with none open, reopen this folder's saved chats (or a new one) |
| `new_chat_with_agent()` | pick an agent, open a new chat |
| `sessions(all)` | session picker: all agents' sessions (`true`) or the open chats (`false`) |
| `jump(n)`, `toggle_bar()`, `zoom()`, `find_prompt()` | see Features |
| `status()` | lualine component text |
| `chat_keymaps` | table for CodeCompanion's `interactions.chat.keymaps` |

## Tests

```sh
bash tests/modules.sh   # plain modules, no plugins or agent, under a second
bash tests/chats.sh     # …and the other tests/*.sh: end to end in headless Neovim
```

Each file starts with a comment listing what it checks and prints `ok: …`, or a `FAIL:` line per broken check and exits non-zero. The end-to-end ones run `nvim -u tests/init.lua`, a minimal config that loads this repo plus CodeCompanion, plenary, nvim-treesitter and snacks.nvim from your lazy.nvim folder (`LAZY_DIR`, default `~/.local/share/nvim/lazy`); `chats`, `limit` and `sessions` need `opencode` installed. They never touch real state: saved chats live in a temp `XDG_STATE_HOME`, and they run without `$TMUX`.

Lua is formatted with stylua (`stylua.toml`).
