-- codecompanion-agents.nvim: chat with ACP agents (OpenCode, Claude Code, Antigravity, Codex) in
-- CodeCompanion, one chat per Neovim. Each agent keeps its own sessions, so the session picker (or
-- `/resume` in a fresh chat) lists sessions started in the standalone TUIs too. README.md is the guide.
local M = {}

local config = {
  -- the agents the pickers offer and list sessions for: CodeCompanion adapter names
  agents = {
    { name = "opencode", label = "OpenCode" },
    { name = "claude_code", label = "Claude Code" },
    { name = "agy", label = "Antigravity (agy)" },
    { name = "codex", label = "Codex" },
  },
  -- desktop alert while Neovim is unfocused: run as `<cmd> AGENT MESSAGE CWD`; false turns it off
  notify_cmd = "agent-notify",
  -- where the chat's status (working / waiting / done) goes: "workmux" sets this tmux window's
  -- workmux status (when workmux is installed); false sends it nowhere
  status = "workmux",
  -- extra environment for every agent (CodeCompanion adapter env: values are strings or functions),
  -- e.g. to silence the agents' own notification hooks, since this plugin alerts for them
  agent_env = {},
}

-- setup's autocmds: setup again (:Lazy reload) clears them instead of adding a second set
local augroup = vim.api.nvim_create_augroup("codecompanion_agents", {})

-- how to log in to each agent, and what to install when an adapter's command is missing
local LOGIN = {
  opencode = "run `opencode auth login` in a terminal",
  claude_code = "run `claude` in a terminal and log in",
  agy = "run `agy` in a terminal and log in",
  codex = "run `codex login` in a terminal",
}
local INSTALL = {
  claude_code = "npm install -g @agentclientprotocol/claude-agent-acp",
  codex = "npm install -g @agentclientprotocol/codex-acp",
}

-- Why agent `name` can't start, or nil: its command isn't installed, or Codex isn't logged in (its
-- ChatGPT login would open a browser). `adapter`: its resolved adapter, when at hand.
local function unavailable(name, adapter)
  if not adapter then
    local ok, resolved = pcall(function()
      return require("codecompanion.adapters").resolve(name)
    end)
    adapter = ok and resolved or nil
  end
  local cmd = adapter and adapter.commands and (adapter.commands.selected or adapter.commands.default)
  local exe = type(cmd) == "table" and cmd[1]
  if type(exe) == "string" and vim.fn.executable(exe) == 0 then
    return ("`%s` isn't installed%s"):format(exe, INSTALL[name] and (" (" .. INSTALL[name] .. ")") or "")
  end
  local codex_home = vim.env.CODEX_HOME or vim.fn.expand("~/.codex") -- where Codex keeps its login
  if name == "codex" and not vim.uv.fs_stat(codex_home .. "/auth.json") then
    return "not logged in: " .. LOGIN.codex
  end
end

local function label(name)
  local agent = vim.iter(config.agents):find(function(a)
    return a.name == name
  end)
  return agent and agent.label or name
end

-- every agent, those that can't start marked with why; picking one of those says why instead
local function pick_agent(on_pick)
  vim.ui.select(config.agents, {
    prompt = "Agent",
    format_item = function(agent)
      local why = unavailable(agent.name)
      return agent.label .. (why and ("  ✗ " .. why) or "")
    end,
  }, function(agent)
    if agent then
      on_pick(agent.name)
    end
  end)
end

-- When the chat sets the window's workmux status itself (status = "workmux", in tmux, workmux
-- installed: the same check as workmux() below), shims/workmux goes first on the agents' PATH: it
-- mutes the status calls of their own workmux hooks, which would fight it
local shims = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h") .. "/shims"
local function agent_path()
  local muted = config.status == "workmux" and vim.env.TMUX and vim.fn.executable("workmux") == 1
  return muted and (shims .. ":" .. vim.env.PATH) or vim.env.PATH
end

-- Advertise form/url elicitation so agents ask their multiple-choice questions through
-- answer_elicitation() (Claude even disables AskUserQuestion without it), and add agent_path and
-- agent_env.
-- codecompanion_opts() wraps its adapters in this; wrap your own ACP adapters in it too.
function M.adapter(adapter)
  adapter.parameters = adapter.parameters or {}
  adapter.parameters.clientCapabilities = adapter.parameters.clientCapabilities or {}
  adapter.parameters.clientCapabilities.elicitation = { form = vim.empty_dict(), url = vim.empty_dict() }
  adapter.env = vim.tbl_extend("force", adapter.env or {}, { PATH = agent_path }, config.agent_env)
  return adapter
end

local function open_chats()
  if not package.loaded["codecompanion"] then
    return {}
  end
  return vim.tbl_map(function(entry)
    return entry.chat
  end, require("codecompanion.interactions.chat").buf_get_chat())
end

-- Alerts for chats in Neovim: a desktop notification through notify_cmd while Neovim is unfocused
-- (as OpenCode's TUI does), and the chat's status (working / waiting / done) to config.status, e.g.
-- workmux's sidebar and dashboard. Silence the agents' own notify hooks in agent_env (their workmux
-- status hooks are muted by agent_path()).
local focused, busy, registered = true, {}, false
local last_status -- kept while in no tmux window too: the next one gets it (follow_terminal)
-- status nil only registers this window as an agent (done when the first chat opens)
local function workmux(status)
  if status == "working" or status == "done" then
    -- by what runs, not by the event: a stop ends the turn before its open permission request
    status = next(busy) and "working" or "done"
  end
  last_status = status or last_status
  if not (vim.env.TMUX and vim.fn.executable("workmux") == 1) then
    return
  end
  if registered then
    return status and vim.system({ "workmux", "set-window-status", status })
  end
  registered = true
  -- registering wipes the window's status: send it after, the one it has by then
  vim.system(
    { "workmux", "register-agent" },
    {},
    vim.schedule_wrap(function()
      workmux(last_status)
    end)
  )
end

-- config.status names one of these; another multiplexer (herdr…) is one more function here
local status_targets = { workmux = workmux }
local function set_status(status)
  local target = config.status and status_targets[config.status]
  if target then
    target(status)
  end
end

-- a tmux client started over SSH (its process has an sshd ancestor)
local function over_ssh(pid)
  for _ = 1, 64 do
    local f = io.open("/proc/" .. pid .. "/stat")
    if not f then
      return false
    end
    local comm, ppid = (f:read("*l") or ""):match("^%d+ %((.*)%) %S+ (%d+)")
    f:close()
    if comm and comm:match("^sshd") then
      return true
    end
    if not ppid or ppid == "0" then
      return false
    end
    pid = ppid
  end
  return false
end

-- Is Neovim on screen here? tmux reports a pane focused while any client showing it is, and an
-- SSH client stays "focused" for good (a phone app in the background), so FocusLost never comes:
-- in tmux, also require a client on this machine that shows Neovim's window and has focus.
local function on_screen()
  if not focused then
    return false
  end
  local pane = vim.env.TMUX and vim.env.TMUX_PANE
  if not pane then
    return true
  end
  local fmt = "#{client_pid} #{window_id} #{client_flags}"
  local res = vim
    .system({ "tmux", "display", "-p", "-t", pane, "#{window_id}", ";", "list-clients", "-F", fmt }, { text = true })
    :wait(1000)
  local lines = res.code == 0 and vim.split(res.stdout or "", "\n", { trimempty = true }) or {}
  if #lines == 0 then
    return true -- tmux didn't answer: trust FocusLost alone
  end
  for i = 2, #lines do
    local pid, win, flags = lines[i]:match("^(%d+) (%S+) (%S+)")
    if win == lines[1] and (("," .. flags .. ","):find(",focused,", 1, true)) and not over_ssh(pid) then
      return true
    end
  end
  return false
end

-- $TMUX and $TMUX_PANE name the window Neovim was started in, but it can move while it runs (`:detach`, then
-- `nvim --server … --remote-ui` elsewhere). Take them over from the terminal attached last: status, alerts and
-- new agents go by them. A terminal outside tmux, or none attached, is no window.
local function follow_terminal(ev)
  local uis = vim.api.nvim_list_uis()
  if vim.v.exiting ~= vim.NIL or (#uis == 0 and ev.event ~= "UILeave") then
    return -- quitting, or headless
  end
  local environ = ""
  if #uis == 0 then
    focused = false -- nobody sees it
  else
    local info = vim.api.nvim_get_chan_info(uis[#uis].chan)
    local pid = vim.tbl_get(info, "client", "attributes", "pid")
    local f = pid and io.open("/proc/" .. pid .. "/environ")
    if not f then
      return -- it hasn't said which process it is yet (ChanInfo follows UIEnter), or isn't on this machine
    end
    environ = "\0" .. (f:read("*a") or "")
    f:close()
  end
  local tmux = environ:match("%zTMUX=([^%z]+)")
  local pane = tmux and environ:match("%zTMUX_PANE=([^%z]+)")
  if tmux == vim.env.TMUX and pane == vim.env.TMUX_PANE then
    return
  end
  if registered then
    vim.system({ "workmux", "set-window-status", "clear" }) -- the window it left
  end
  vim.env.TMUX, vim.env.TMUX_PANE = tmux, pane
  registered = false
  if #open_chats() > 0 then
    set_status()
  else
    last_status = nil
  end
end

local function alert(agent, message, status)
  set_status(status)
  if message and config.notify_cmd and vim.fn.executable(config.notify_cmd) == 1 and not on_screen() then
    vim.system({ config.notify_cmd, agent, message, vim.fn.getcwd() })
  end
end

local function can_delete(conn)
  local caps = conn._agent_info and conn._agent_info.agentCapabilities
  local session_caps = caps and caps.sessionCapabilities
  return type(session_caps) == "table" and type(session_caps.delete) == "table"
end

-- A chat counts as used once it has sent a prompt or loaded a session (loaded history is
-- rendered, not stored as messages); an unused chat only holds the empty session it connected with.
local function is_used(chat)
  return (chat.acp_connection and chat.acp_connection._loaded_session)
    or vim.iter(chat.messages or {}):any(function(m)
      return m.role == "user" and m.content ~= ""
    end)
end

-- Every open chat whose agent session exists, by session id
local function chats_by_session()
  local by_session = {}
  for _, chat in ipairs(open_chats()) do
    local conn = chat.acp_connection
    if conn and conn.session_id then
      by_session[conn.session_id] = chat
    end
  end
  return by_session
end

-- the agent's own list, before patch_connection() filters it
local function raw_session_list(conn, opts)
  local Connection = require("codecompanion.acp")
  return (Connection._raw_session_list or Connection.session_list)(conn, opts)
end

-- One session-less connection per agent, kept warm for listing sessions and handed to a new chat
-- when one is needed, so switching never waits for an agent to start. Call from a coroutine.
-- Each holds an agent process (agy ~370 MB, OpenCode ~290 MB), so one unused for 10 min is stopped;
-- the next picker starts it again (up to ~4 s for agy's first listing).
local LISTER_IDLE_MS = 10 * 60 * 1000
local listers, lister_used = {}, {}
local function get_lister(name)
  lister_used[name] = vim.uv.now()
  vim.defer_fn(function()
    local idle = listers[name]
    if idle and vim.uv.now() - lister_used[name] >= LISTER_IDLE_MS then
      listers[name] = nil
      pcall(idle.disconnect, idle) -- no session to close: it only ends the process
    end
  end, LISTER_IDLE_MS)
  -- an agents entry that names no CodeCompanion ACP adapter (a typo) lists nothing instead of erroring
  local made, conn = pcall(function()
    return listers[name]
      or require("codecompanion.acp").new({ adapter = require("codecompanion.adapters").resolve(name) })
  end)
  if not made then
    return
  end
  listers[name] = conn
  if conn:connect_and_authenticate() then
    return conn
  end
  if listers[name] == conn then
    listers[name] = nil
  end
end

-- agy can't delete over ACP. Its own delete (F4 in its /resume picker) removes the conversation's
-- database, brain/ folder and annotations file and its rows in conversation_summaries.db (summary,
-- parent link, search index), and keeps its presence lock and metadata cache entry: do the same.
-- Refused while an agy process has the conversation open (it would write it back).
-- shortcut: agy 1.5.7's store (~/.gemini/antigravity-cli); compare with what F4 removes if agy changes it.
local function delete_agy(id)
  if #id ~= 36 or not id:match("^%x+%-%x+%-%x+%-%x+%-%x+$") then -- a UUID: safe in the path and SQL
    return "failed"
  end
  local dir = vim.fs.normalize("~/.gemini/antigravity-cli")
  local db = dir .. "/conversations/" .. id .. ".db"
  for pid in vim.fs.dir("/proc") do
    if pid:match("^%d+$") then
      for fd in vim.fs.dir("/proc/" .. pid .. "/fd") do
        local target = vim.uv.fs_readlink("/proc/" .. pid .. "/fd/" .. fd)
        if target and vim.startswith(target, db) then
          return "in_use"
        end
      end
    end
  end
  local where = ("WHERE conversation_id = '%s'"):format(id)
  local sql = ("BEGIN; DELETE FROM conversation_summaries %s; DELETE FROM conversation_parents %s; DELETE FROM conversations_fts %s; COMMIT;"):format(
    where,
    where,
    where
  )
  local ok, r = pcall(function()
    return vim.system({ "sqlite3", "-cmd", ".timeout 5000", dir .. "/conversation_summaries.db", sql }):wait()
  end)
  if not ok or r.code ~= 0 then
    return "failed"
  end
  for _, f in ipairs({
    db,
    db .. "-wal",
    db .. "-shm",
    dir .. "/brain/" .. id,
    dir .. "/annotations/" .. id .. ".pbtxt",
  }) do
    vim.fs.rm(f, { recursive = true, force = true })
  end
  return "ok"
end

-- Delete a session: session/delete to its agent, or agy's files. Call from a coroutine.
-- "ok", "failed", "in_use" (agy has it open), "unsupported" (no delete over ACP) or "no_start".
local function delete_session(name, id)
  if name == "agy" then
    return delete_agy(id)
  end
  local conn = get_lister(name)
  if not conn then
    return "no_start"
  end
  if not can_delete(conn) then
    return "unsupported"
  end
  local done = conn:send_rpc_request({ method = "session/delete", params = { sessionId = id }, timeout = 10000 })
  return done ~= nil and "ok" or "failed"
end

local function warm_listers()
  for _, agent in ipairs(config.agents) do
    if not unavailable(agent.name) and not listers[agent.name] then
      require("codecompanion.utils.async").sync(function()
        local conn = get_lister(agent.name)
        if conn then
          raw_session_list(conn) -- an agent's first listing reads its store cold; do it now
        end
      end)()
    end
  end
end

-- All agents' sessions for the current :pwd (newest first), skipping the empty session of an
-- unused chat and any session the agent says is in another folder. Waits at most 5 s for a slow agent.
local function collect_sessions(on_done)
  local open = chats_by_session()
  local here = vim.fs.normalize(vim.fn.getcwd())
  local items, pending, finished = {}, 0, false
  local function finish()
    if finished then
      return
    end
    finished = true
    table.sort(items, function(a, b)
      return (a.session.updatedAt or "") > (b.session.updatedAt or "")
    end)
    vim.schedule(function()
      on_done(items)
    end)
  end
  for _, agent in ipairs(config.agents) do
    if not unavailable(agent.name) then
      pending = pending + 1
      require("codecompanion.utils.async").sync(function()
        local conn = get_lister(agent.name)
        for _, s in ipairs(conn and raw_session_list(conn) or {}) do
          for k, v in pairs(s) do
            if v == vim.NIL then -- JSON null (codex-acp's title and updatedAt): absent
              s[k] = nil
            end
          end
          local chat = open[s.sessionId]
          -- agy ignores session/list's cwd and sends every folder's sessions: keep only this folder's
          local elsewhere = type(s.cwd) == "string" and vim.fs.normalize(s.cwd) ~= here
          if not elsewhere and (not chat or is_used(chat)) then
            table.insert(items, { agent = agent, session = s, chat = chat })
          end
        end
        pending = pending - 1
        if pending == 0 then
          finish()
        end
      end)()
    end
  end
  if pending == 0 then
    finish()
  end
  vim.defer_fn(finish, 5000)
end

-- Show a chat in the chat pane of this tab, swapping out whichever chat is there (like `}`), or
-- open it if no chat is visible.
local function show_chat(chat)
  local registry = require("codecompanion.interactions.shared.registry")
  local tab = vim.api.nvim_get_current_tabpage()
  for _, other in ipairs(open_chats()) do
    if other.ui:is_visible() and vim.api.nvim_win_get_tabpage(other.ui.winnr) == tab then
      local win = other.ui.winnr
      if other ~= chat then
        registry.get(other.bufnr).hide({ keep_window = true })
        registry.get(chat.bufnr).open({ winnr = win })
      end
      return vim.api.nvim_set_current_win(win)
    end
  end
  registry.get(chat.bufnr).open()
end

-- The chat shown in this tab
local function tab_chat()
  local tab = vim.api.nvim_get_current_tabpage()
  for _, chat in ipairs(open_chats()) do
    if chat.ui:is_visible() and vim.api.nvim_win_get_tabpage(chat.ui.winnr) == tab then
      return chat
    end
  end
end

-- The chat shown in this tab, else the last one used, else the open one (hidden, opened from the phone)
local function current_chat()
  return tab_chat()
    or (package.loaded["codecompanion"] and require("codecompanion").last_chat() or nil)
    or open_chats()[1]
end

local function chat_by_bufnr(bufnr)
  return vim.iter(open_chats()):find(function(c)
    return c.bufnr == bufnr
  end)
end

local render_loaded -- defined with load_into below
local show_queue -- defined below user_prompts

-- What you wrote in a chat and the agent hasn't got: a prompt queued during a turn, then the draft
local function unsent(chat)
  local input = chat.ui.input
  -- a killed terminal unloads the prompt buffers before the chats are saved
  local draft = vim.api.nvim_buf_is_loaded(input.bufnr) and input:get_prompt() or chat._draft or ""
  -- a saved chat still loading or not drawn yet: its draft goes in above what you typed once it is
  local pending = chat._loaded or chat._drawing or (chat._loading and chat._restoring and chat._restore_entry)
  if pending then
    draft = vim.trim((pending.draft or "") .. "\n\n" .. draft)
  end
  return chat._btw and vim.trim(chat._btw .. "\n\n" .. draft) or draft
end

-- One chat per Neovim: a new chat replaces the open one (its session stays with the agent, so
-- <leader>as reopens it), unless that would lose something. Why the open chat can't make way for
-- `new` and that chat, or nil.
local function occupied(new)
  for _, chat in ipairs(open_chats()) do
    if chat ~= new and not chat._replaced then
      local name = chat.adapter.formatted_name
      if chat._loading then
        return name .. " is still loading its session: wait for it", chat
      end
      if chat.current_request or chat._turn_in_progress or chat.tool_orchestrator or chat._btw then
        return name .. " is still working: stop it first (Esc Esc)", chat
      end
      if unsent(chat) ~= "" then
        return name .. " has an unsent prompt: send or clear it first", chat
      end
    end
  end
end

-- A chat was just created (CodeCompanionChatCreated, whatever made it): close the others, or this
-- one when one of them can't make way. A hidden new chat (the phone's, a restore's) takes over the
-- window of a shown one, leaving the cursor where it was.
local function replace_chats(new)
  local registry = require("codecompanion.interactions.shared.registry")
  local why, kept = occupied(new)
  if why then
    vim.notify(why, vim.log.levels.WARN)
    return vim.schedule(function() -- still inside Chat.new: let it finish first
      -- a shown new chat took the kept one's window (CodeCompanion swaps them): give it back
      if new.ui:is_visible() and not kept.ui:is_visible() then
        local win = new.ui.winnr
        registry.get(new.bufnr).hide({ keep_window = true })
        registry.get(kept.bufnr).open({ winnr = win })
      end
      new:close()
    end)
  end
  for _, old in ipairs(open_chats()) do
    if old ~= new and not old._replaced then
      old._replaced = true
      if old.ui:is_visible() and not new.ui:is_visible() then
        local win, cursor = old.ui.winnr, vim.api.nvim_get_current_win()
        registry.get(old.bufnr).hide({ keep_window = true })
        registry.get(new.bufnr).open({ winnr = win })
        if vim.api.nvim_win_is_valid(cursor) then
          vim.api.nvim_set_current_win(cursor)
        end
      end
      if is_used(old) then
        vim.notify(
          ("Closed %s · %s (<leader>as reopens it)%s"):format(
            old.adapter.formatted_name,
            old.title or "chat",
            old._limit_wait and ': its "continue" after the usage limit is cancelled' or ""
          )
        )
      end
      -- closing waits up to 2 s for the agent's session/close; in a coroutine that wait yields
      require("codecompanion.utils.async").sync(function()
        old:close()
      end)()
    end
  end
end

-- A new chat (<leader>an; <leader>ah picks the agent first), refused while the open one can't make way
local function new_chat(adapter)
  local why = occupied()
  if why then
    return vim.notify(why, vim.log.levels.WARN)
  end
  local name = adapter or config.agents[1].name
  local cant = unavailable(name)
  if cant then
    return vim.notify(("%s can't start: %s"):format(label(name), cant), vim.log.levels.ERROR)
  end
  vim.cmd("CodeCompanionChat" .. (adapter and (" adapter=" .. adapter) or ""))
end

local function new_chat_with_agent()
  local why = occupied()
  if why then
    return vim.notify(why, vim.log.levels.WARN)
  end
  pick_agent(new_chat)
end

-- A chat loaded while hidden is drawn when it is first shown (a new chat buffer gets its filetype
-- only after it is shown, hence FileType too). Prompt buffers keep a copy of their text, because a
-- killed terminal (tmux kill-session) unloads them before the exit autocmds save the drafts.
local function track_chat_windows()
  vim.api.nvim_create_autocmd({ "BufWinEnter", "FileType" }, {
    group = augroup,
    callback = function(ev)
      local shown = chat_by_bufnr(ev.buf)
      if shown and shown._loaded then
        vim.schedule(function()
          if shown._loaded then
            render_loaded(shown)
          end
        end)
      end
    end,
  })
  -- CodeCompanion sets the filetype each time the prompt is shown: attach once per buffer
  local attached = {}
  vim.api.nvim_create_autocmd("FileType", {
    group = augroup,
    pattern = "codecompanion_chat_input",
    callback = function(ev)
      if attached[ev.buf] then
        return
      end
      attached[ev.buf] = true
      vim.api.nvim_buf_attach(ev.buf, false, {
        on_detach = function(_, buf)
          attached[buf] = nil
        end,
        on_lines = function(_, buf)
          vim.schedule(function() -- on_lines runs under textlock
            for _, chat in ipairs(open_chats()) do
              if chat.ui.input.bufnr == buf and vim.api.nvim_buf_is_loaded(buf) then
                chat._draft = chat.ui.input:get_prompt()
              end
            end
          end)
        end,
      })
    end,
  })
  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "CodeCompanionChatCreated", -- hidden chats count too
    callback = function(ev)
      set_status() -- list this window (in the workmux sidebar) from the first chat on
      local new = ev.data and chat_by_bufnr(ev.data.bufnr)
      if new then
        replace_chats(new)
      end
    end,
  })

  -- The chat pane keeps its chat: a file opened in the chat's or its prompt's window (a picker with
  -- no file window to use, as in the zoomed tab; :edit; gf) moves to another window of the tab, or a
  -- new split on the left when there is none. A chat hidden on purpose gives its window up.
  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = { "CodeCompanionChatHidden", "CodeCompanionChatOpened" },
    callback = function(ev)
      local chat = ev.data and chat_by_bufnr(ev.data.bufnr)
      if chat then
        chat._hidden = ev.match == "CodeCompanionChatHidden"
        if chat._queued and not chat._hidden then
          show_queue(chat) -- the bar it had when hidden comes back, the queue may have changed since
        end
      end
    end,
  })
  local function keep_pane(win, buf)
    if not (vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf) then
      return
    end
    for _, chat in ipairs(open_chats()) do
      local input = chat.ui.input
      local pane = (chat.ui.winnr == win and chat.bufnr) or (input and input.winnr == win and input.bufnr) or nil
      if pane and not chat._hidden and vim.api.nvim_buf_is_valid(pane) then
        local cursor = vim.api.nvim_win_get_cursor(win) -- where the picker put it (a grep match's line)
        vim.api.nvim_win_set_buf(win, pane)
        local target = vim.iter(vim.api.nvim_tabpage_list_wins(0)):find(function(w)
          return vim.api.nvim_win_get_config(w).relative == "" and vim.bo[vim.api.nvim_win_get_buf(w)].buftype == ""
        end)
        if target then
          vim.api.nvim_win_set_buf(target, buf)
          vim.api.nvim_set_current_win(target)
        else
          target = vim.api.nvim_open_win(buf, true, { split = "left", win = -1 })
        end
        pcall(vim.api.nvim_win_set_cursor, target, cursor)
        return
      end
    end
  end
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = augroup,
    callback = function(ev)
      if vim.bo[ev.buf].buftype == "" then -- a file (chat and prompt buffers are "nofile")
        local win = vim.api.nvim_get_current_win()
        vim.schedule(function() -- after the opener is done (it sets the cursor), and a hide's ChatHidden
          keep_pane(win, ev.buf)
        end)
      end
    end,
  })
end

-- Zoom: the chat (history and prompt) alone in a tab of its own; again goes back to its pane.
local function zoom_chat()
  local registry = require("codecompanion.interactions.shared.registry")
  local origin = vim.t.codecompanion_zoom
  if origin then
    if #vim.api.nvim_list_tabpages() == 1 then
      return vim.notify("The zoomed chat is the only tab", vim.log.levels.WARN)
    end
    local chat = current_chat()
    if chat and chat.ui:is_visible() then
      registry.get(chat.bufnr).hide({ keep_window = true })
    end
    vim.cmd("tabclose")
    if vim.api.nvim_tabpage_is_valid(origin) then
      vim.api.nvim_set_current_tabpage(origin)
    end
    return chat and show_chat(chat)
  end
  local chat = current_chat()
  if not chat then
    vim.cmd("CodeCompanionChat Toggle")
    chat = current_chat()
  end
  local tab = vim.api.nvim_get_current_tabpage()
  if chat.ui:is_visible() then
    local wins = #vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(chat.ui.winnr))
    if wins <= 2 then -- chat and its prompt are all there is: already full size
      return vim.api.nvim_set_current_win(chat.ui.winnr)
    end
    registry.get(chat.bufnr).hide()
  end
  vim.cmd("tabnew")
  vim.bo.bufhidden = "wipe"
  vim.t.codecompanion_zoom = tab
  registry.get(chat.bufnr).open({ winnr = vim.api.nvim_get_current_win() })
end

-- "user" / "llm" when a chat buffer line is one of CodeCompanion's role headers; a "## " heading
-- inside a message is not one
local function role_header(chat, line)
  local ui = chat.ui
  local llm = type(ui.roles.llm) == "function" and ui.roles.llm(ui.adapter) or ui.roles.llm
  return (line == ui:format_header(ui.roles.user) and "user") or (line == ui:format_header(llm) and "llm") or nil
end

-- Your prompts in a chat (resumed history included), oldest first: { line, lines }. A prompt is
-- what sits under a "## Me" header.
local function user_prompts(chat)
  local lines = vim.api.nvim_buf_get_lines(chat.bufnr, 0, -1, false)
  local prompts, i = {}, 1
  while i <= #lines do
    if role_header(chat, lines[i]) == "user" then
      local first, body = nil, {}
      i = i + 1
      while i <= #lines and not role_header(chat, lines[i]) do
        if first or lines[i] ~= "" then
          first = first or i
          table.insert(body, lines[i])
        end
        i = i + 1
      end
      while #body > 0 and (body[#body] == "" or body[#body] == "---") do
        table.remove(body)
      end
      if first and #body > 0 then -- a prompt that was only "---" has nothing to recall
        table.insert(prompts, { line = first, lines = body })
      end
    else
      i = i + 1
    end
  end
  return prompts
end

-- Fuzzy-find the prompts you sent in the current chat; picking one shows the chat and puts the
-- cursor on that prompt.
local function find_prompt()
  local chat = current_chat()
  if not chat then
    return vim.notify("No AI chat open", vim.log.levels.WARN)
  end
  local items = {}
  for _, prompt in ipairs(user_prompts(chat)) do
    local text = vim.tbl_map(vim.trim, prompt.lines)
    -- newest first; pos is {row, col} as Snacks previews and jumps expect
    table.insert(items, 1, { text = table.concat(text, " "), buf = chat.bufnr, pos = { prompt.line, 0 } })
  end
  if #items == 0 then
    return vim.notify("No prompts in this chat yet", vim.log.levels.INFO)
  end
  Snacks.picker.pick({
    title = "My prompts · " .. chat.adapter.formatted_name,
    items = items,
    format = "text",
    preview = "file",
    confirm = function(picker, item)
      picker:close()
      if item and chat_by_bufnr(chat.bufnr) then -- the chat may have closed since the picker opened
        show_chat(chat)
        vim.api.nvim_win_set_cursor(chat.ui.winnr, item.pos)
        vim.cmd("normal! zt")
      end
    end,
  })
end

-- <C-p>/<C-n>: in the chat history, jump to the previous/next answer; in an empty prompt (or one
-- holding a recalled prompt), cycle through your earlier prompts, newest first, past the newest
-- back to an empty prompt.
local function prompt_nav(chat, dir)
  if vim.api.nvim_get_current_buf() == chat.bufnr then
    local lines = vim.api.nvim_buf_get_lines(chat.bufnr, 0, -1, false)
    local i = vim.fn.line(".") + dir
    while i >= 1 and i <= #lines do
      if role_header(chat, lines[i]) == "llm" then
        vim.api.nvim_win_set_cursor(0, { i, 0 })
        return vim.cmd("normal! zt")
      end
      i = i + dir
    end
    return vim.notify(dir < 0 and "No earlier answer" or "No later answer", vim.log.levels.INFO)
  end

  local input = chat.ui.input
  if not input then
    return
  end
  -- get_prompt / clear_prompt skip the "> Context:" block CodeCompanion keeps above the prompt
  local text = input:get_prompt()
  if text ~= "" and text ~= chat._recalled then
    return vim.notify("Clear the prompt first to recall an earlier one", vim.log.levels.WARN)
  end
  local prompts = user_prompts(chat)
  if #prompts == 0 then
    return vim.notify("No earlier prompts in this chat", vim.log.levels.INFO)
  end
  local index = math.max(1, ((text ~= "" and chat._recall_index) or (#prompts + 1)) + dir)
  if index > #prompts then
    chat._recall_index, chat._recalled = nil, nil
    return input:clear_prompt()
  end
  input:clear_prompt()
  input:add_prompt(table.concat(prompts[index].lines, "\n"))
  chat._recall_index, chat._recalled = index, input:get_prompt()
  vim.api.nvim_win_set_cursor(0, { vim.api.nvim_buf_line_count(input.bufnr), 0 })
end

-- Prompts sent while the agent is busy are queued until the turn ends (CodeCompanion joins them in
-- chat._btw; chat._queued lists them one by one); show them all in the prompt window's bar, each
-- cut to its share of the width, so none is forgotten.
show_queue = function(chat)
  local input = chat.ui and chat.ui.input
  if not (input and input:is_visible()) then
    return
  end
  local queued = chat._btw and chat._queued or {}
  if #queued == 0 then
    vim.wo[input.winnr].winbar = ""
    return
  end
  local label = #queued == 1 and ("⏳ Queued, sent when %s finishes:"):format(chat.adapter.formatted_name)
    or ("⏳ %d queued:"):format(#queued)
  local share = math.floor((vim.api.nvim_win_get_width(input.winnr) - vim.fn.strdisplaywidth(label)) / #queued)
  local bar = "%#DiagnosticWarn#" .. label:gsub("%%", "%%%%") .. "%*"
  for i, text in ipairs(queued) do
    local item = (#queued > 1 and i .. ". " or "") .. vim.trim(text):match("[^\n]*")
    if vim.fn.strdisplaywidth(item) > share - 1 then
      item = vim.fn.strcharpart(item, 0, math.max(share - 2, 4)) .. "…"
    end
    bar = bar .. " " .. item:gsub("%%", "%%%%")
  end
  vim.wo[input.winnr].winbar = bar
end

-- A chat to load a session into: an unused connected chat for that agent, else a new hidden chat
-- that takes over the agent's warm lister connection (no new process, no wait) and replaces the
-- open chat. nil and why when the open chat can't make way (see occupied()).
local function chat_for(agent_name, lister)
  for _, chat in ipairs(open_chats()) do
    local conn = chat.acp_connection
    if
      chat.adapter.name == agent_name
      and conn
      and conn.session_id
      and not is_used(chat)
      and not chat._loading -- looks unused until its load ends; a second load would delete the first
      and not chat._replaced -- closing: a session loaded into it would go with it
      and chat.ui.input:get_prompt() == "" -- keep a chat holding a draft for that draft
    then
      return chat
    end
  end
  local why = occupied()
  if why then
    return nil, why
  end
  require("codecompanion") -- set up (lazy-loads) the plugin when called before any chat existed
  local chat = require("codecompanion.interactions.chat").new({
    adapter = agent_name,
    hidden = true,
    buffer_context = require("codecompanion.utils.context").get(vim.api.nvim_get_current_buf(), {}),
  })
  if lister and lister:is_ready() then
    listers[agent_name] = nil
    lister.chat = chat
    chat.acp_connection = lister
    require("codecompanion.interactions.shared.watch").enable()
  end
  return chat
end

-- Put an unsent prompt saved with the chat back into its input, above what you typed since
local function set_draft(chat, draft)
  local input = chat.ui.input
  if draft and draft ~= "" then
    if input:get_prompt() == "" then
      input:add_prompt(draft)
    else
      input:prepend_prompt(draft)
    end
    chat._draft = input:get_prompt() -- a killed terminal unloads the prompt buffer; save_chats then reads this copy
  end
end

-- Load a session into a chat without freezing Neovim: CodeCompanion's own /resume waits for the
-- agent with vim.wait, so no key reaches Neovim until the whole session is replayed; from a coroutine
-- the requests yield instead. The history is rendered as /resume does. opts.verify first checks the
-- agent still has the session (a saved one may be gone), so a vanished one is skipped quietly.
-- on_done(ok) runs on the main loop. Drawing a long history takes the main loop a while (seconds for
-- thousands of lines), so a chat that isn't on screen is drawn when it is first shown.
-- CodeCompanion's acp/render.lua restore_session, drawn a slice (~30 ms) at a time so keys and
-- redraws get through: each message costs the main loop ~25 ms, so a long session drawn in one go
-- froze Neovim for seconds. Same grouping of the replayed updates into messages, same order.
local function draw_history(chat, updates, on_done)
  local config = require("codecompanion.config")
  local extract_text = require("codecompanion.acp.prompt_builder").extract_text
  local steps, user, llm, message_id = {}, {}, {}, nil
  local function flush_user()
    if #user > 0 then
      local text = vim.trim(table.concat(user))
      table.insert(steps, function()
        -- force: a cleared chat already counts as the user's turn, so the first prompt got no
        -- "## Me" header and <C-p> (user_prompts) never found it
        chat:add_buf_message({ role = config.constants.USER_ROLE, content = text }, { force_role = true })
      end)
      user = {}
    end
  end
  local function flush_llm()
    if #llm > 0 then
      local text = table.concat(llm)
      table.insert(steps, function()
        chat:add_buf_message(
          { role = config.constants.LLM_ROLE, content = text },
          { type = chat.MESSAGE_TYPES.LLM_MESSAGE }
        )
      end)
      llm = {}
    end
  end
  for _, replayed in ipairs(updates) do
    local update, kind = replayed.update, replayed.update.sessionUpdate
    if replayed.session_id then
      if kind == "subagent_update" then
        flush_user()
        flush_llm()
      end
      table.insert(steps, function()
        chat.acp_connection.subagents:show(
          chat,
          { session_id = replayed.session_id, update = update, is_replayed = true }
        )
      end)
    elseif kind == "user_message_chunk" then
      flush_llm()
      if update.messageId ~= message_id then
        flush_user() -- the one before got no answer (you stopped it): they ran together
      end
      message_id = update.messageId
      local text = extract_text(update.content)
      if text and text ~= "" then
        -- "[image]" ran into the text next to it
        table.insert(user, update.content.type == "text" and text or ("\n\n%s\n\n"):format(text))
      end
    elseif kind == "agent_message_chunk" then
      flush_user()
      local text = extract_text(update.content)
      if text and text ~= "" then
        table.insert(llm, text)
      end
    elseif kind == "tool_call" or kind == "tool_call_update" then
      flush_user()
    end
  end
  flush_user()
  flush_llm()
  chat:clear()
  local i = 0
  local function slice()
    if not chat_by_bufnr(chat.bufnr) then
      return -- closed meanwhile
    end
    local start = vim.uv.hrtime()
    while i < #steps and vim.uv.hrtime() - start < 30e6 do
      i = i + 1
      steps[i]()
    end
    if i < #steps then
      return vim.defer_fn(slice, 1) -- a timer, not vim.schedule: pending keys are handled in between
    end
    chat.builder:flush()
    chat:ready_for_input()
    -- left at the top when the history ends with a prompt of yours: Enter on an empty prompt then sent every
    -- prompt in the chat again
    chat.prompt:set_header_line()
    on_done()
  end
  slice()
end

render_loaded = function(chat)
  local loaded = chat._loaded
  chat._loaded = nil
  -- the draw clears the input; keep what was typed meanwhile, and the cursor in it
  local input = chat.ui.input
  local context = input:_get_context_length()
  local typed = table.concat(vim.list_slice(input:get_lines(), context + 1), "\n")
  local cursor = input:is_visible() and vim.api.nvim_win_get_cursor(input.winnr)
  local function put_back()
    if input:get_prompt() == "" then
      set_draft(chat, typed)
      if cursor then
        pcall(vim.api.nvim_win_set_cursor, input.winnr, { cursor[1] - context, cursor[2] })
      end
    end
  end
  chat._drawing = loaded -- save_chats still finds the draft while it draws
  draw_history(chat, loaded.updates, function()
    chat._drawing = nil
    if loaded.title then
      chat:set_title(loaded.title)
    end
    require("codecompanion.utils").fire(
      "ACPChatRestored",
      { bufnr = chat.bufnr, id = chat.id, session_id = chat.acp_connection.session_id, title = chat.title }
    )
    put_back() -- a short history is drawn at once, before the call below
    set_draft(chat, loaded.draft)
  end)
  -- a long draw goes on for seconds: put the typed text back now, so typing on doesn't lose it
  put_back()
end

-- Neovim closes a dead agent's process handle at once, but CodeCompanion marks the connection down
-- only once its output pipes close too: a closed handle already means the agent is gone
local function alive(conn)
  local handle = conn and conn._state.handle
  return conn ~= nil and conn:is_ready() and not (handle and handle.is_closing and handle:is_closing())
end

local function load_into(chat, session, opts, on_done)
  chat._loading = true
  require("codecompanion.utils.async").sync(function()
    local conn = chat.acp_connection
    local ok = conn and conn:is_ready() and true or false
    local unsure = true -- no listing worked: a failed load can't tell a gone session from a passing failure
    if ok and opts.verify then
      -- session_list returns {} both for "none" and for a failed or timed-out request; only a
      -- listing that worked proves the session is gone (a failed load would pop an agent error).
      -- When the listing fails, try the load: the patched load_session fails safely.
      -- every page (a saved chat can be older than the newest 500; codex-acp sends null for no more):
      -- a page that fails leaves the listing unsure, as a first page that fails does
      local cursor, found, complete, asked = nil, false, false, {}
      repeat
        local page = conn:send_rpc_request({
          method = "session/list",
          params = { cwd = session.cwd or vim.fn.getcwd(), cursor = cursor },
          timeout = conn.adapter_modified.defaults.timeout or 20000, -- as session_list itself
        })
        found = found
          or vim.iter(page and page.sessions or {}):any(function(s)
            return s.sessionId == session.sessionId
          end)
        cursor = page and type(page.nextCursor) == "string" and page.nextCursor or nil
        complete = page ~= nil and not cursor
        -- an agent that sends a cursor again would be asked forever: the listing is then unsure
        local again = cursor ~= nil and asked[cursor]
        asked[cursor or ""] = true
      until found or not cursor or again or not conn:is_ready() -- died between pages: no next page to ask for
      -- only a full listing without it proves it gone; a listed one whose load fails is "unsure" too
      if complete and not found then
        ok, unsure = false, false
      end
    end
    local updates = {}
    -- closed during the listing: its agent is going away, and a load would only fail with an error
    -- (as when the agent died meanwhile)
    ok = ok and chat_by_bufnr(chat.bufnr) ~= nil and conn:is_ready()
    if ok then
      conn._load_cwd = session.cwd -- a saved chat's folder: the agent loads it only there (send_rpc_request)
      ok = conn:load_session(session.sessionId, {
        on_session_update = function(update, o)
          table.insert(updates, { update = update, session_id = o and o.session_id })
        end,
      })
      conn._load_cwd = nil
      conn._cwd = ok and session.cwd or conn._cwd
    end
    vim.schedule(function()
      chat._loading = nil
      ok = ok and chat_by_bufnr(chat.bufnr) ~= nil -- closed meanwhile: its buffer and metadata are gone
      if ok then
        require("codecompanion.interactions.chat.acp.commands").link_buffer_to_session(chat.bufnr, conn.session_id)
        chat._loaded = { updates = updates, title = session.title, draft = opts.draft }
        if chat.ui:is_visible() then
          render_loaded(chat)
        elseif session.title then -- a saved chat whose agent never named it has none (set_title asserts)
          chat:set_title(session.title) -- for the pickers until it is drawn
        end
      end
      if on_done then
        -- the agent died meanwhile ("no_start"), or the load failed with no listing to show the session
        -- is gone ("unsure"): not a session that is gone (the saved chat is kept for next time)
        on_done(ok, not ok and (not alive(conn) and "no_start" or unsure and "unsure") or nil)
      end
    end)
  end)()
end

-- Open a session in the chat pane: the chat it is already open in, or a chat that loads it.
-- opts: show = false keeps it hidden; draft = text for the input once loaded; verify (see load_into).
-- Returns the chat; on_done(ok) once loaded. When this Neovim's chat can't make way: nil and why,
-- and on_done is not called.
local function open_session(item, opts, on_done)
  opts = opts or {}
  if item.chat then
    if opts.show ~= false then
      show_chat(item.chat)
    end
    if on_done then
      vim.schedule(function()
        on_done(true)
      end)
    end
    return item.chat
  end
  local chat, why = chat_for(item.agent.name, listers[item.agent.name])
  if not chat then
    return nil, why
  end
  -- a prompt sent before the load starts would go to the empty session the load then deletes
  chat._loading = true
  if opts.show ~= false then
    show_chat(chat)
  end
  -- a chat closed while it loads kills its agent mid-request, and CodeCompanion's load may then never
  -- return: end at the close instead, once
  if on_done then
    local done, closed = on_done, nil
    on_done = function(...)
      if done then
        local finish = done
        done = nil
        pcall(vim.api.nvim_del_autocmd, closed)
        finish(...)
      end
    end
    closed = vim.api.nvim_create_autocmd("User", {
      pattern = "CodeCompanionChatClosed",
      callback = function(ev)
        if ev.data and ev.data.bufnr == chat.bufnr then
          vim.schedule(function()
            on_done(false)
          end)
        end
      end,
    })
  end
  local function load()
    load_into(chat, item.session, opts, on_done)
    warm_listers() -- replace the lister this chat may have taken
  end
  if chat.acp_connection and chat.acp_connection.session_id then
    load()
    return chat
  end
  -- a new chat gets its (empty) session right after it is created; load once it exists
  local waiting = true
  vim.api.nvim_create_autocmd("User", {
    pattern = "CodeCompanionACPSessionPost",
    callback = function()
      if not waiting then
        return true
      end
      if chat.acp_connection and chat.acp_connection.session_id then
        waiting = false
        vim.schedule(load)
        return true
      end
    end,
  })
  -- an agent that fails to start never sends that event: give up instead of waiting forever
  vim.defer_fn(function()
    if waiting then
      waiting = false
      chat._loading = nil
      if on_done then
        on_done(false, "no_start")
      end
    end
  end, 60000)
  return chat
end

-- Close the open chats among picker items, then on_done(). Closing a chat sends the agent
-- session/close and waits up to 2 s for it; from a coroutine that wait yields, so Neovim stays usable.
local function close_items(items, on_done)
  local async = require("codecompanion.utils.async")
  async.sync(function()
    for _, item in ipairs(items) do
      local chat = item.bufnr and chat_by_bufnr(item.bufnr)
      if chat then
        local handle = chat.adapter.name == "agy" and chat.acp_connection and chat.acp_connection._state.handle
        chat:close()
        -- agy has its conversation open until it has ended, and delete_agy refuses one that is: wait, 3 s at most
        for _ = 1, 60 do
          if not handle or handle:is_closing() then
            break
          end
          async.wait(function(step)
            vim.defer_fn(step, 50)
          end)
        end
      end
    end
    vim.schedule(on_done)
  end)()
end

-- One picker for AI sessions: every agent's sessions for this :pwd, the open chat first. Type to
-- filter (agent name, title, date, "open"), <CR> opens one (replacing the open chat), <Tab> selects
-- several for <C-x> (close the open chat) and <C-d> (delete them, closing first).
-- The list is rebuilt after each change, so it always matches what the agents and Neovim have.
local function session_picker()
  local function build(on_items)
    local items, seen = {}, {}
    for _, chat in ipairs(open_chats()) do
      local conn = chat.acp_connection
      local id = conn and (conn.session_id or conn._session)
      seen[id or ""] = true
      table.insert(items, {
        bufnr = chat.bufnr,
        agent = chat.adapter.name,
        label = chat.adapter.formatted_name,
        sessionId = is_used(chat) and id or nil,
        title = chat.title or "new session",
        working = chat.current_request or chat._turn_in_progress,
      })
    end
    collect_sessions(function(listed)
      for _, entry in ipairs(listed) do
        if not seen[entry.session.sessionId] then
          table.insert(items, {
            agent = entry.agent.name,
            label = entry.agent.label,
            sessionId = entry.session.sessionId,
            title = entry.session.title or entry.session.sessionId,
            updatedAt = entry.session.updatedAt,
          })
        end
      end
      on_items(items)
    end)
  end
  -- agents send UTC ("2026-12-09T13:05:06.824Z"); show local time
  local function when(item)
    local y, mo, d, h, mi, s = (item.updatedAt or ""):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
    if not y then
      return ""
    end
    local t = os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = s }) -- read as local
    -- the offset at that time, DST included ("!*t" alone says isdst=false: an hour off in summer)
    local utc = os.date("!*t", t)
    utc.isdst = os.date("*t", t).isdst
    return os.date("%Y-%m-%d %H:%M", t + (t - os.time(utc)))
  end
  local function act(picker, fn)
    local selected = picker:selected({ fallback = true })
    picker:close()
    fn(vim.tbl_filter(function(item)
      return item and item.agent
    end, selected))
  end
  build(function(items)
    if #items == 0 then
      return vim.notify("No AI sessions for " .. vim.fn.getcwd(), vim.log.levels.INFO)
    end
    for _, item in ipairs(items) do
      item.text = table.concat({ item.bufnr and "open" or "", item.label, item.title, when(item) }, " ")
    end
    Snacks.picker.pick({
      title = "AI sessions  <CR> open · <Tab> select · <C-x> close · <C-d> delete",
      items = items,
      layout = { preset = "select" },
      format = function(item)
        return {
          { item.bufnr and "● " or "  ", "DiagnosticOk" },
          { ("%-12s "):format(item.label), "Special" },
          { when(item) ~= "" and (when(item) .. "  ") or "", "Comment" },
          { item.title },
          { item.working and "  ⠿ working" or "", "DiagnosticWarn" },
        }
      end,
      confirm = function(picker)
        -- one chat per Neovim: the item under the cursor, whatever <Tab> selected
        local item = picker:current()
        picker:close()
        if not (item and item.agent) then
          return
        end
        local agent = vim.iter(config.agents):find(function(a)
          return a.name == item.agent
        end)
        local chat = item.bufnr and chat_by_bufnr(item.bufnr)
        -- an open chat closed since the picker opened: reopen its session, if it has one and its
        -- agent is one of `agents` (a new chat's session went with it)
        if chat or (agent and item.sessionId) then
          local opened, why
          opened, why = open_session(
            { agent = agent, chat = chat, session = { sessionId = item.sessionId, title = item.title } },
            nil,
            function(ok, failure)
              if not ok and chat_by_bufnr(opened.bufnr) then -- not one you closed while it loaded
                vim.notify(
                  ("Couldn't open %s: %s"):format(
                    item.title,
                    failure == "no_start" and "the agent isn't running"
                      or "the agent couldn't load it, so this is a new session"
                  ),
                  vim.log.levels.WARN
                )
              end
            end
          )
          if not opened then
            vim.notify(why, vim.log.levels.WARN)
          end
        end
      end,
      actions = {
        close_chats = function(picker)
          act(picker, function(selected)
            close_items(selected, function()
              session_picker()
            end)
          end)
        end,
        delete_sessions = function(picker)
          act(picker, function(selected)
            local doomed = vim.tbl_filter(function(item)
              return item.sessionId ~= nil
            end, selected)
            -- new chats (no prompt sent yet) have only their empty session, which the agent drops
            -- when the chat closes: closing them is deleting them
            local fresh = vim.tbl_filter(function(item)
              return item.sessionId == nil and item.bufnr ~= nil
            end, selected)
            local all_items = vim.list_extend(vim.list_extend({}, doomed), fresh)
            if #all_items == 0 then
              return vim.notify("Nothing to delete", vim.log.levels.INFO)
            end
            local names = table.concat(
              vim.tbl_map(function(item)
                return item.label .. " · " .. item.title
              end, all_items),
              ", "
            )
            -- a popup, not confirm(): that one waits in the command line and looks like a hang
            vim.ui.select({ "Yes, delete", "No" }, {
              prompt = ("Delete %d session(s)? %s"):format(#all_items, names),
            }, function(choice)
              if choice ~= "Yes, delete" then
                return
              end
              vim.notify(
                ("Deleting %d session(s)…"):format(#all_items),
                vim.log.levels.INFO,
                { id = "codecompanion_delete" }
              )
              close_items(all_items, function()
                if #doomed == 0 then
                  vim.notify(("Deleted %d new chat(s)"):format(#fresh), vim.log.levels.INFO, {
                    id = "codecompanion_delete",
                  })
                  return session_picker()
                end
                require("codecompanion.utils.async").sync(function()
                  local deleted, unsupported, in_use = 0, {}, {}
                  for _, item in ipairs(doomed) do
                    local result = delete_session(item.agent, item.sessionId)
                    if result == "ok" then
                      deleted = deleted + 1
                    elseif result == "unsupported" then
                      unsupported[item.agent] = item.label -- by agent: open chats and listed ones label it differently
                    elseif result == "in_use" then
                      table.insert(in_use, item.title)
                    end
                  end
                  vim.schedule(function()
                    local names = vim.tbl_values(unsupported)
                    local why = #names == 0 and ""
                      or ("\n%s can't delete sessions over ACP; delete them in its own TUI"):format(
                        table.concat(names, ", ")
                      )
                    if #in_use > 0 then
                      why = why .. ("\nagy still has %s open; quit it there first"):format(table.concat(in_use, ", "))
                    end
                    vim.notify(
                      ("Deleted %d of %d session(s)"):format(deleted + #fresh, #all_items) .. why,
                      deleted == #doomed and vim.log.levels.INFO or vim.log.levels.WARN,
                      { id = "codecompanion_delete" }
                    )
                    session_picker()
                  end)
                end)()
              end)
            end)
          end)
        end,
      },
      win = {
        input = {
          keys = {
            ["<c-x>"] = { "close_chats", mode = { "n", "i" } },
            ["<c-d>"] = { "delete_sessions", mode = { "n", "i" } },
          },
        },
        list = { keys = { ["<c-x>"] = "close_chats", ["<c-d>"] = "delete_sessions" } },
      },
    })
  end)
end

-- An agent's popup takes the keyboard, so it opens only once you haven't pressed a key for a second:
-- letters you were typing would filter its list and Enter would pick the match. It also waits for an
-- open vim.ui.select or input popup: Snacks closes an open select instead of opening a second one.
local POPUP_IDLE_MS = 1000
local last_key = 0 -- set by patch_connection's vim.on_key
local function when_free(open)
  local function try()
    local popup_open = vim.fn.mode() == "c" -- the command line, or an input() in it
      or #Snacks.picker.get({ source = "select" }) > 0
      or vim.iter(vim.api.nvim_tabpage_list_wins(0)):any(function(win)
        return vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "snacks_input"
      end)
    if popup_open or vim.uv.now() - last_key < POPUP_IDLE_MS then
      return vim.defer_fn(try, 100)
    end
    open()
  end
  vim.schedule(try)
end

-- Answer an agent's `elicitation/create` with popups (questions.lua)
local function answer_elicitation(conn, msg)
  alert(conn.adapter.formatted_name, "Has a question", "waiting")
  local turn = conn._active_prompt
  conn._asking = (conn._asking or 0) + 1
  local function reply(result)
    conn._asking = conn._asking - 1
    conn:send_result(msg.id, result)
    alert(nil, nil, "working")
  end
  when_free(function()
    if turn and turn.options and turn.options.status == "cancelled" then
      return reply({ action = "cancel" }) -- you stopped the agent before its question could open
    end
    require("codecompanion_agents.questions").answer(msg.params or {}, reply)
  end)
end

-- Esc twice (within a second) stops a running agent, like the agent TUIs; `q` still works too.
local esc_pressed_at = 0
-- Usage limit: a turn that fails on a subscription's usage limit gets "continue" sent in its chat a
-- minute after the reset, unless you send a prompt in that chat first. usage_limit.lua reads the
-- reset from the error; a limit that doesn't say when (agy's) is retried every 30 min.
local usage_limit = require("codecompanion_agents.usage_limit")
local LIMIT_RETRY = 30 * 60

-- A wait to send "continue": for a limit's reset (`at`, os.time) or, without one, for the connection. Another
-- Neovim can wait in the same session (both restored it): whoever sends there first leaves `mark`, an empty
-- folder only one of them can make, and the other's wait is over too.
local marks = vim.fn.stdpath("state") .. "/codecompanion-chats/continued/"
local function new_wait(chat, at, restored)
  local conn = chat.acp_connection
  local session = conn and (conn.session_id or conn._session) or ""
  local mark = marks .. session:gsub("[^%w_-]", "%%") .. "@" .. (at or "lost")
  if not restored then
    vim.uv.fs_rmdir(mark) -- on again: the prompt you sent meanwhile hit the same limit
  end
  return { at = at, mark = mark }
end

-- ends the wait `kind` ("_limit_wait" or "_net_wait"); false when another Neovim did so first
local function end_wait(chat, kind)
  local wait = chat[kind]
  chat[kind] = nil
  if not wait then
    return
  end
  pcall(vim.fn.mkdir, marks, "p")
  for name in vim.fs.dir(marks) do -- those of waits long over
    local stat = vim.uv.fs_stat(marks .. name)
    if stat and os.time() - stat.mtime.sec > 90 * 86400 then
      vim.uv.fs_rmdir(marks .. name)
    end
  end
  local _, _, err = vim.uv.fs_mkdir(wait.mark, 448)
  return err ~= "EEXIST"
end

-- text you typed and didn't send stays in the prompt, the cursor where it was
local function send_continue(chat, kind)
  if not end_wait(chat, kind) then
    return vim.notify(
      ('%s: this chat went on in another Neovim, so no "continue" goes out here'):format(chat.adapter.formatted_name),
      vim.log.levels.WARN
    )
  end
  local input = chat.ui.input
  local draft = vim.list_slice(input:get_lines(), input:_get_context_length() + 1)
  local cursor = input:is_visible() and vim.api.nvim_win_get_cursor(input.winnr)
  input:clear_prompt()
  input:add_prompt("continue")
  -- its process has ended (this prompt starts a new one) or is new and has run no turn yet (a restored chat;
  -- _open_tools is set when a turn starts): it would go on waiting for what the old one ran
  local conn = chat.acp_connection
  if not (conn and conn.adapter_modified and conn._open_tools) then
    input:add_prompt(
      "Your process was restarted: the commands, monitors and timers you had running in the background are gone."
    )
  end
  chat:submit()
  if vim.trim(table.concat(draft)) ~= "" then
    input:add_prompt(table.concat(draft, "\n"))
    if cursor and input:is_visible() then
      pcall(vim.api.nvim_win_set_cursor, input.winnr, cursor)
    end
  end
end

-- sends "continue" in `chat` at `at` (os.time) unless you send a prompt in it first. chat._limit_wait.at is
-- saved with the chat (save_chats), so a restored chat waits on (restore_chats)
local function continue_at(chat, at, restored)
  local token = new_wait(chat, at, restored)
  chat._limit_wait = token
  local function check()
    if chat._limit_wait ~= token or not chat_by_bufnr(chat.bufnr) then
      return -- you sent a prompt in it or closed it
    end
    -- a timer stops while the laptop sleeps and the clock doesn't: wait a minute at a time
    if os.time() < at then
      return vim.defer_fn(check, math.min(at - os.time(), 60) * 1000)
    end
    -- a restored chat whose history isn't drawn yet: "continue" would land in it and be wiped by the draw
    if chat._loaded then
      render_loaded(chat)
    end
    -- busy with a turn the agent started itself: wait on
    if chat._loading or chat._drawing or chat.current_request then
      return vim.defer_fn(check, 1000)
    end
    send_continue(chat, "_limit_wait")
  end
  vim.defer_fn(check, 60000)
end

local function continue_after_limit(chat, err)
  local now = os.time()
  local wait = usage_limit.reset_in(err, now)
  if not (wait or usage_limit.is_limit(err)) then
    return
  end
  local at = wait and now + wait + 60 or now + LIMIT_RETRY
  vim.notify(
    ('%s hit its usage limit%s: "continue" goes out at %s unless you send a prompt in this chat first'):format(
      chat.adapter.formatted_name,
      wait and "" or " without saying when it resets (tried every 30 min)",
      os.date(at - now > 86400 and "%b %d %H:%M" or "%H:%M", at)
    ),
    vim.log.levels.WARN
  )
  continue_at(chat, at)
end

-- Lost connection: a turn cut off by one gets "continue" once the internet is back, unless you send a
-- prompt in that chat first. Some turns fail with an error (Handler.handle_error calls this); others
-- hang on the dead connection without one, for good (watch_network). A hung agent would send "continue"
-- over that same connection, so it is ended first (`restart`): the prompt starts it again in its session.
local network = require("codecompanion_agents.network")
local function continue_online(chat, what, restart)
  local tries = (chat._net_tries or 0) + 1
  local name = chat.adapter.formatted_name
  if tries > #network.RETRIES then
    return vim.notify(name .. " keeps losing its connection: send a prompt to go on", vim.log.levels.ERROR)
  end
  local token = new_wait(chat)
  chat._net_wait, chat._net_tries = token, tries
  vim.notify(
    ('%s %s: "continue" goes out once you are online, unless you send a prompt in this chat first'):format(name, what),
    vim.log.levels.WARN
  )
  local started = vim.uv.now()
  local asked -- when the stuck agent was first asked to end
  local function check()
    network.online(chat.adapter.name, function(online)
      if chat._net_wait ~= token or not chat_by_bufnr(chat.bufnr) then
        return -- you sent a prompt in it or closed it
      end
      local conn = chat.acp_connection
      local stopping = conn and conn._stopped_prompt and vim.uv.now() - started < network.STOP
      if not online or stopping or chat._loading or chat._drawing or chat.current_request then
        return vim.defer_fn(check, network.EVERY)
      end
      if restart and conn and conn.adapter_modified then -- nil once its process has ended
        asked = asked or vim.uv.now()
        local signal = vim.uv.now() - asked < network.STOP and "sigterm" or "sigkill" -- it ignores the first
        pcall(conn._state.handle.kill, conn._state.handle, signal)
        return vim.defer_fn(check, network.EVERY)
      end
      send_continue(chat, "_net_wait")
      chat._net_tries = tries -- Chat.submit forgets them: for a prompt of yours
    end)
  end
  vim.defer_fn(check, network.RETRIES[tries])
end

-- While turn `id` runs: the connection was lost and came back, and the agent has been silent since, so
-- it still waits on the dead one. Stop it and go on.
local function watch_network(id, bufnr)
  local seen, failed, lost = false, false, nil -- lost: when the connection was last found down
  local since -- online again, nothing heard from the agent
  local function check()
    local chat = chat_by_bufnr(bufnr)
    if not busy[id] or not chat then
      return
    end
    busy[id] = lost and "lost" or true -- for end_when_quiet
    network.online(chat.adapter.name, function(online)
      local conn = chat.acp_connection
      if not busy[id] or not conn or not chat_by_bufnr(bufnr) then
        return
      end
      local now, wait = vim.uv.now(), network.EVERY
      if online == false and not failed then
        failed, wait = true, network.AGAIN -- one alone proves nothing (a lost packet, a busy Neovim)
      elseif online == false then
        lost, since = seen and now or nil, nil -- never online: the check can't get out here
      elseif online then
        seen, failed = true, false
        if lost and (conn._heard or 0) > lost then
          lost = nil -- it goes on by itself
        elseif lost and (not since or next(conn._pending_permissions) or (conn._asking or 0) > 0) then
          since = now -- just back, or it waits for your answer
        elseif lost and now - since >= (next(conn._open_tools or {}) and network.SILENT_TOOL or network.SILENT) then
          chat:stop()
          return continue_online(chat, "got stuck when the connection was lost, so it is restarted", true)
        end
      end
      vim.defer_fn(check, wait)
    end)
  end
  check()
end

local function esc_interrupt(chat)
  if vim.fn.mode() == "i" then
    vim.cmd("stopinsert")
  end
  if not (chat.current_request or chat.tool_orchestrator) then
    return vim.cmd("nohlsearch")
  end
  local now = vim.uv.now()
  if now - esc_pressed_at < 1000 then
    esc_pressed_at = 0
    return chat:stop()
  end
  esc_pressed_at = now
  vim.notify("Press Esc again to stop " .. chat.adapter.formatted_name, vim.log.levels.INFO)
end

-- A `[@path](path)` link from `@` completion (chat_files.lua) reaches the agent as its path: agents
-- read files and folders themselves. CodeCompanion never sends them a linked file's text, only a
-- "Sharing the following file as context" line for each, which filled the prompt.
-- Images are still attached.
local linking = nil -- the text its links are looked for in (patch_connection)
local function links_to_paths(attach_links, opts)
  linking = opts.message.content
  local ok, err = pcall(attach_links, opts)
  linking = nil
  if not ok then
    error(err, 0)
  end
  -- CodeCompanion leaves folder links alone; a path with spaces or ( ) comes wrapped in <>. %1 requires
  -- the same path in both halves, so a `]` or `(` inside the name can't end the match early
  opts.message.content = opts.message.content:gsub("%[@(.-/)%]%(<?%1>?%)", function(dir)
    return vim.fn.isdirectory(dir) == 1 and dir or nil
  end)
end

-- Claude Code starts a turn on its own (a background task it started ended) and streams it with no
-- prompt open; CodeCompanion drops what comes without one. Its first message or tool call opens a
-- turn in the chat, drawn and reported (spinner, alerts, status) like one you sent, that the turn's
-- result ends: the only usage_update that has a cost.
-- shortcut: Claude Code only, the one agent known to start turns and to mark their end; add another
-- agent's end marker when it does too
-- no tool_call_update: a turn never starts with one, but Claude sends a call you stopped its last one
local OWN_TURN_UPDATES = { agent_message_chunk = true, agent_thought_chunk = true, tool_call = true }
-- a turn that is only a banner (sign in) may get no usage_update with a cost, so it also ends once the
-- agent has sent nothing for this long (a running tool reports progress meanwhile)
local OWN_TURN_QUIET_MS = 2 * 60 * 1000
local function end_when_quiet(conn, turn)
  local heard = conn._own_turn_heard
  vim.defer_fn(function()
    if conn._own_turn ~= turn or conn._active_prompt ~= turn then
      return -- ended another way
    end
    local hangs = busy[turn.options.id] == "lost" and not turn._failure -- watch_network restarts it
    if conn._own_turn_heard ~= heard or hangs then
      return end_when_quiet(conn, turn) -- the agent spoke since: wait on
    end
    conn._own_turn = nil
    if chat_by_bufnr(turn.options.bufnr) then
      turn:handle_done("end_turn")
    end
  end, turn._failure and 1000 or OWN_TURN_QUIET_MS) -- nothing follows a failure
end
-- Claude Code says in a message of its own that a turn failed (usage limit, lost connection). In a turn it started
-- itself that is all there is, no error; a prompt of yours can end with it too, as if it were the answer. So the
-- last thing it does in a turn decides (PromptBuilder.handle_done reads _failure). Its messages have a UUID as
-- their id, the model's "msg_…"; the output of a command (/usage) has a UUID too, so the text must also start like
-- such an error.
local FAILURES = { "You've hit your ", "You've reached your ", "API Error", "Request timed out" }
local function note_failure(conn, turn, update)
  local id, text = update.messageId, tostring(vim.tbl_get(update, "content", "text"))
  if
    not OWN_TURN_UPDATES[update.sessionUpdate]
    or (update.sessionUpdate == "agent_message_chunk" and type(id) ~= "string") -- the adapter's (a hook's output)
    or type(vim.tbl_get(update, "_meta", "claudeCode", "parentToolUseId")) == "string" -- a subagent's
  then
    return
  end
  local failed = conn.adapter.name == "claude_code"
    and tostring(id):find("^%x+%-%x+%-%x+%-%x+%-%x+$")
    and vim.iter(FAILURES):any(function(start)
      return vim.startswith(text, start)
    end)
  turn._failure = failed and text or nil
  if failed and turn == conn._own_turn then
    end_when_quiet(conn, turn)
  end
end
local function start_own_turn(conn)
  local chat = conn.chat
  if
    conn.adapter.name ~= "claude_code"
    or conn._loading_session
    or conn._stopped_prompt -- the rest of a prompt you stopped, not a turn of its own
    or not chat
    or chat.acp_connection ~= conn
    or chat.current_request
    or chat._loading
    or chat._drawing
    or not vim.api.nvim_buf_is_valid(chat.bufnr)
  then
    return
  end
  local handler = require("codecompanion.interactions.chat.acp.handler").new(chat)
  local turn = setmetatable({ connection = conn, handlers = {}, options = {}, _sent = true }, {
    __index = require("codecompanion.acp.prompt_builder"),
  })
  turn
    :on_message_chunk(function(content)
      handler:handle_message_chunk(content)
    end)
    :on_thought_chunk(function(content)
      handler:handle_thought_chunk(content)
    end)
    :on_tool_call(function(tool_call)
      handler:process_tool_call(tool_call)
    end)
    :on_tool_update(function(tool_call)
      handler:process_tool_call(tool_call)
    end)
    :on_permission_request(function(request)
      chat.acp_permissions:push(request)
    end)
    :on_complete(function()
      handler:handle_complete()
    end)
    :on_error(function(err)
      handler:handle_error(err)
    end)
    :on_cancel(function()
      chat.acp_permissions:cancel_turn_requests()
    end)
    :with_options({
      bufnr = chat.bufnr,
      interaction = "chat",
      id = math.random(10000000),
      adapter = { name = conn.adapter.name, formatted_name = conn.adapter.formatted_name, type = conn.adapter.type },
    })
  conn._active_prompt, conn._own_turn = turn, turn
  -- no prompt of yours above it: keep it off the end of the last reply
  chat:add_buf_message({ role = require("codecompanion.config").constants.LLM_ROLE, content = "\n\n" })
  -- a prompt sent meanwhile is queued, as during any turn; <C-c> stops this one
  chat.current_request = {
    cancel = function()
      turn:cancel()
    end,
  }
  require("codecompanion.utils").fire("RequestStarted", turn.options)
  end_when_quiet(conn, turn)
end

-- Every chat creates an empty session as soon as it connects (the agent drops it again when the chat
-- closes). Hide sessions that are open in any chat from the pickers, and when `/resume` (only allowed
-- before the first message) loads another session, delete the chat's empty one, so resuming just switches.
local function patch_connection()
  vim.on_key(function(_, typed)
    if typed ~= "" then -- not keys a mapping or plugin feeds
      last_key = vim.uv.now()
    end
  end, vim.api.nvim_create_namespace("codecompanion_agents_last_key"))
  local Connection = require("codecompanion.acp")
  -- CodeCompanion keeps a dead agent's process handle and resumes requests waiting on it with nil
  -- before it marks the connection down; a request then written to it is never answered (session/load
  -- has no timeout), so the load or listing waiting on it never ends: refuse it
  local send_rpc_request = Connection.send_rpc_request
  function Connection:send_rpc_request(opts)
    local handle = self._state.handle
    if handle and handle.is_closing and handle:is_closing() then
      return nil
    end
    if self._load_cwd and opts.method == "session/load" then -- CodeCompanion always sends :pwd
      opts.params.cwd = self._load_cwd
    end
    return send_rpc_request(self, opts)
  end

  -- A chat's agent starting up (seconds for some): a toast says so until it is ready, or why it
  -- can't start (not installed, not logged in). Listers start quietly.
  local function start_toast(conn, msg, level, timeout)
    local id = "codecompanion_start_" .. conn.chat.bufnr
    vim.schedule(function()
      vim.notify(msg, level, { id = id, title = "CodeCompanion", timeout = timeout })
    end)
  end
  -- Claude and Codex announce "unauthenticated" as they start; agy refuses its session with ACP's
  -- auth_required error (-32000). OpenCode works logged out (free models).
  local function login_needed(conn)
    if conn.chat and not conn._login_needed then
      conn._login_needed = true
      local name = conn.adapter.name
      start_toast(
        conn,
        ("%s isn't logged in: %s, then start a new chat"):format(conn.adapter.formatted_name, LOGIN[name] or "log in"),
        vim.log.levels.ERROR,
        15000
      )
    end
  end
  local connect = Connection.connect_and_authenticate
  function Connection:connect_and_authenticate()
    if self:is_ready() or not self.chat then
      return connect(self)
    end
    local name = self.adapter.formatted_name
    local why = unavailable(self.adapter.name, self.adapter) -- adapter_modified is {} until it starts
    if why then
      start_toast(self, ("%s can't start: %s"):format(name, why), vim.log.levels.ERROR, 15000)
      -- a connection that never started can't be closed (CodeCompanion asserts its process): drop it,
      -- so the chat closes cleanly; a prompt sent in it makes a new one and says why again
      if self.chat.acp_connection == self then
        self.chat.acp_connection = nil
      end
      return nil
    end
    start_toast(self, ("Starting %s…"):format(name), vim.log.levels.INFO, false)
    local ok = connect(self)
    if self._closing then
      return nil -- its chat is gone: no session, no toast
    end
    if not self._login_needed then
      start_toast(
        self,
        ok and (name .. " is ready") or (name .. " didn't start (see :messages)"),
        ok and vim.log.levels.INFO or vim.log.levels.ERROR,
        ok and 1500 or 15000
      )
    end
    return ok
  end
  -- Closing a chat whose agent is still starting: killing it mid-request logs a false "Failed to
  -- create session", so end it once that step is over (or after 30 s, if it hangs). Not on exit.
  local disconnect = Connection.disconnect
  function Connection:disconnect()
    local _, step = next(self._in_flight)
    if not step or vim.v.exiting ~= vim.NIL then
      return disconnect(self)
    end
    if self._closing then
      return
    end
    self._closing = true
    if self.chat and self._in_flight.connect then -- replaces "Starting…", which stays until replaced
      start_toast(self, self.adapter.formatted_name .. " closed", vim.log.levels.INFO, 1500)
    end
    local ended = false
    local function finish()
      if not ended then
        ended = true
        require("codecompanion.utils.async").sync(function()
          pcall(disconnect, self) -- throws when the agent never started
        end)()
      end
    end
    table.insert(step.callbacks, finish)
    vim.defer_fn(finish, 30000)
  end
  local handle_rpc_message = Connection.handle_rpc_message
  function Connection:handle_rpc_message(line)
    if type(line) == "string" and line:find('"code":%s*%-32000') then -- cheap test before decoding
      local ok, msg = pcall(vim.json.decode, line)
      local err = ok and type(msg) == "table" and msg.error
      -- JSON-RPC also uses -32000 for other server errors: only one that names auth
      if type(err) == "table" and err.code == -32000 and tostring(err.message):lower():find("auth") then
        login_needed(self)
      end
    end
    return handle_rpc_message(self, line)
  end

  local session_list = Connection.session_list
  Connection._raw_session_list = session_list
  function Connection:session_list(opts)
    local open = chats_by_session()
    return vim.tbl_filter(function(s)
      return not open[s.sessionId] and s.sessionId ~= self.session_id
    end, session_list(self, opts))
  end
  -- Permission requests (accept / always accept / reject / cancel) are answered with keys typed in
  -- the chat (g1..g4); also offer the same choices as a popup (when_free). Whichever is used first wins.
  local approval = require("codecompanion.interactions.chat.helpers.approval_prompt")
  local request = approval.request
  function approval.request(chat, opts)
    local on_done = request(chat, opts) -- also prepends the "view" choice to opts.choices
    local answered, popup = false, nil
    alert(chat.adapter.formatted_name, "Needs your approval", "waiting")
    vim.api.nvim_create_autocmd("User", {
      pattern = "CodeCompanionToolApprovalFinished",
      callback = function(ev)
        if ev.data and ev.data.bufnr == chat.bufnr then
          answered = true
          if popup and not popup.closed then
            popup:close() -- answered with a key, or the agent was stopped
          end
          alert(nil, nil, "working")
          return true
        end
      end,
    })
    -- first line of the request as plain text: drop markdown emphasis and backslash escapes
    local what = vim.trim(((opts.prompt or ""):gsub("[`*]", ""):gsub("\\(%p)", "%1")):match("[^\n]*"))
    when_free(function()
      if answered then
        return
      end
      popup = vim.ui.select(opts.choices, {
        prompt = (opts.title or "Permission") .. (what ~= "" and (": " .. what) or ""),
        format_item = function(choice)
          return ("%s  (%s)"):format(choice.label, choice.keymap)
        end,
      }, function(choice)
        if not choice or answered then
          return
        end
        if not choice.preview then
          on_done(choice.label)
        end
        choice.callback()
      end)
    end)
    return on_done
  end

  -- CodeCompanion drops requests it doesn't know (leaving the agent waiting); answer questions here
  local handle = Connection.handle_incoming_request_or_notification
  function Connection:handle_incoming_request_or_notification(msg)
    if type(msg) == "table" and msg.method == "elicitation/create" and msg.id ~= nil then
      return vim.schedule(function()
        answer_elicitation(self, msg)
      end)
    end
    if
      type(msg) == "table"
      and msg.method == "auth/status_update"
      and type(msg.params) == "table"
      and msg.params.state == "unauthenticated"
    then
      login_needed(self)
    end
    local update = type(msg) == "table"
      and msg.method == "session/update"
      and type(msg.params) == "table"
      and msg.params.sessionId == self.session_id
      and msg.params.update
    self._heard = vim.uv.now()
    local turn = self._own_turn
    -- any session's update counts: a subagent's come under its own session id
    if turn and type(msg) == "table" and msg.method == "session/update" then
      self._own_turn_heard = (self._own_turn_heard or 0) + 1
    end
    if turn and self._active_prompt ~= turn then
      self._own_turn = nil -- ended another way (stop, the agent died)
    elseif not self._active_prompt and type(update) == "table" and OWN_TURN_UPDATES[update.sessionUpdate] then
      start_own_turn(self)
    end
    -- after start_own_turn, which empties the list: such a turn mostly starts with a tool call
    local any = type(msg) == "table"
      and msg.method == "session/update"
      and type(msg.params) == "table"
      and msg.params.update
    if type(any) == "table" and any.toolCallId and self._open_tools then
      if any.status == "completed" or any.status == "failed" then
        self._open_tools[any.toolCallId] = nil
      elseif any.sessionUpdate == "tool_call" then
        self._open_tools[any.toolCallId] = true
      end
    end
    if self._active_prompt and type(update) == "table" then
      note_failure(self, self._active_prompt, update)
    end
    local result = handle(self, msg)
    if
      turn
      and self._own_turn == turn
      and type(update) == "table"
      and update.sessionUpdate == "usage_update"
      and update.cost
    then
      self._own_turn = nil
      turn:handle_done("end_turn")
    end
    return result
  end
  -- a prompt you stop still sends what was on its way until the agent answers it: see start_own_turn
  -- shortcut: a turn the agent started has no answer to wait for, so stopping one isn't covered;
  -- needs an end marker from the agent
  local PromptBuilder = require("codecompanion.acp.prompt_builder")
  local cancel = PromptBuilder.cancel
  function PromptBuilder:cancel()
    self.connection._stopped_prompt = self._request_id or self.connection._stopped_prompt
    if self._request_id and self.connection.chat then
      -- the agent has it in its session: CodeCompanion would send it again, in front of your next one
      self.connection.chat:label_sent_items()
    end
    return cancel(self)
  end
  local store_rpc_response = Connection.store_rpc_response
  function Connection:store_rpc_response(response)
    if response.id == self._stopped_prompt then
      self._stopped_prompt = nil
    end
    return store_rpc_response(self, response)
  end
  -- a turn that only said it failed (note_failure) ends like one that did
  local handle_done = PromptBuilder.handle_done
  function PromptBuilder:handle_done(stop_reason)
    if self._failure and stop_reason == "end_turn" then
      return self:handle_error(self._failure)
    end
    return handle_done(self, stop_reason)
  end
  -- keep the queued-prompt bar in step with the queue
  local Chat = require("codecompanion.interactions.chat")
  local btw, inject_btw = Chat.btw, Chat._inject_btw
  function Chat:btw(content)
    if not self._btw then
      self._queued = {}
    end
    btw(self, content)
    if content and content ~= "" then
      table.insert(self._queued, content)
    end
    show_queue(self)
  end
  function Chat:_inject_btw()
    if self._btw then
      self.builder.state.last_role = nil -- always a "## Me" of its own: it ran on from a prompt that got no answer
    end
    inject_btw(self)
    show_queue(self)
  end
  -- CodeCompanion turns every `\name` of an agent's command into `/name`, in code and paths too: it looks for a
  -- `\` whatever the trigger is. Told the one in use ("/", see codecompanion_opts), it changes nothing.
  local cc = require("codecompanion.config")
  local acp_commands = vim.tbl_get(cc.interactions.chat.slash_commands, "opts", "acp") or {}
  acp_commands.trigger = cc.opts.triggers.acp_slash_commands
  local ContextPaths = require("codecompanion.interactions.chat.helpers.context_paths")
  local attach_links = ContextPaths.attach
  function ContextPaths.attach(opts)
    links_to_paths(attach_links, opts)
  end
  local File = require("codecompanion.interactions.shared.slash_commands.file")
  local output_text = File.output_text
  function File:output_text(...)
    return linking ~= nil or output_text(self, ...) -- a link's file: say it is attached, so the link becomes its path
  end
  local parser = require("codecompanion.interactions.chat.parser")
  local submit = Chat.submit
  function Chat:submit(opts)
    -- the history still loads or draws: the prompt would land inside it; it stays in the input
    if self._loading or self._drawing then
      return vim.notify("Wait until the chat's history is shown, then send", vim.log.levels.WARN)
    end
    -- Enter on an empty prompt sent the agent an empty one. A file or image you shared goes out without any text, and a
    -- workflow writes its prompt in the chat
    local shared = vim.iter(self.messages):any(function(m)
      return m.role == "user" and m.content ~= "" and m._meta and not m._meta.sent
    end)
    if not opts and not shared and self.ui.input:get_prompt() == "" and not parser.messages(self, self.header_line) then
      return vim.notify("Nothing to send: the prompt is empty", vim.log.levels.WARN)
    end
    end_wait(self, "_limit_wait") -- you sent a prompt: no automatic "continue"
    end_wait(self, "_net_wait")
    self._net_tries = nil
    return submit(self, opts)
  end
  -- gx empties the messages is_used() looks for, but the agent's session still holds the conversation:
  -- mark it as a real one, so it is never deleted as an unused chat's empty session
  local clear = Chat.clear
  function Chat:clear()
    if self.acp_connection and is_used(self) then
      self.acp_connection._loaded_session = true
    end
    return clear(self)
  end
  local Handler = require("codecompanion.interactions.chat.acp.handler")
  local handle_error = Handler.handle_error
  function Handler:handle_error(err)
    handle_error(self, err)
    if not network.is_lost(tostring(err)) then
      continue_after_limit(self.chat, tostring(err))
    elseif not (self.chat.current_request or self.chat._net_wait) then
      -- else a queued prompt went out: that one goes on; or a "continue" waits already
      continue_online(self.chat, "lost its connection")
    end
  end
  local SplitPrompt = require("codecompanion.interactions.chat.prompt.split")
  local restore_queued = SplitPrompt.restore_queued
  function SplitPrompt:restore_queued()
    restore_queued(self)
    show_queue(self.chat)
  end
  -- CodeCompanion reads your prompt back from the chat buffer, as markdown, before it sends it: a "# " or
  -- "## " line in it looked like the next message, so the agent got only what stood above it (nothing when
  -- it came first), a quote at its start was dropped and blank lines changed. Send it as you typed it.
  local write_to_chat = SplitPrompt._write_to_chat_buffer
  function SplitPrompt:_write_to_chat_buffer()
    local prompt = self.input:get_prompt()
    write_to_chat(self)
    if prompt ~= "" and self.unsent then
      self.unsent.prompt = prompt
    end
  end
  local read_back = parser.messages
  function parser.messages(chat, ...)
    local prompt = chat.prompt.unsent and chat.prompt.unsent.prompt
    return prompt and { content = prompt } or read_back(chat, ...)
  end
  -- its links likewise: under an answer that stops in a code block they read as code (an image wasn't
  -- attached), and one on the answer's last line counted as yours (a web page was fetched)
  local context_paths = parser.context_paths
  function parser.context_paths(chat, opts)
    if not linking then
      return context_paths(chat, opts)
    end
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(linking, "\n", { plain = true }))
    local prompt = { bufnr = buf, parsers = { markdown = vim.treesitter.get_parser(buf, "markdown") } }
    local links = context_paths(prompt, { start_range = 1 })
    vim.api.nvim_buf_delete(buf, { force = true })
    return links
  end
  -- with a file or image attached, it also took a quote of yours for the list of those, and blanked it; that
  -- list is above the input, never in the prompt
  local Context = require("codecompanion.interactions.chat.context")
  local remove_context = Context.remove
  function Context:remove(message)
    return self.Chat.prompt.unsent and message or remove_context(self, message)
  end

  -- the folder the agent works in: the cwd when its session was created or loaded (lualine)
  local establish_session = Connection._establish_session
  function Connection:_establish_session()
    local cwd = vim.fn.getcwd()
    -- the agent died in a used chat and was started again for the prompt just sent (hence > 1): go on
    -- in the same session, not in an empty one under the old history
    local lost = not self.session_id
      and self.chat
      and (self._loaded_session or #user_prompts(self.chat) > 1)
      and self._session
    if lost then
      -- the history it replays is already in the chat: drop it (without a callback, subagents would show)
      self.session_id, self._load_cwd, self._loading_session = lost, self._cwd, true
      self._on_session_update = function() end
    end
    local ok = establish_session(self)
    if lost then
      self._load_cwd, self._loading_session, self._on_session_update = nil, nil, nil
      if not ok then
        self.session_id = nil -- not loaded: the next prompt tries again
      elseif self.session_id == lost then
        cwd = self._cwd
      else
        vim.notify(
          self.adapter.formatted_name
            .. " couldn't load this chat's session again: it goes on in a new one, without the earlier messages",
          vim.log.levels.WARN
        )
      end
    end
    if ok then
      self._stopped_prompt = nil -- a restarted agent answers no earlier prompt
      self._cwd = cwd
      self._session = self.session_id -- kept when the agent dies (tmux kill), so the chat is still saved
    end
    return ok and not self._closing -- closed meanwhile: don't go on to set the session up
  end

  local load_session = Connection.load_session
  function Connection:load_session(session_id, opts)
    -- only the session a chat connected with is empty; a session it loaded before is real
    local empty = not self._loaded_session and self.session_id
    -- a failed session/load leaves the agent on a new session instead: that is not the one asked for
    local ok = load_session(self, session_id, opts) and self.session_id == session_id
    self._loaded_session = self._loaded_session or ok
    if empty and empty ~= self.session_id and can_delete(self) then
      -- an agent that never answers must not leave the chat "still loading"
      self:send_rpc_request({ method = "session/delete", params = { sessionId = empty }, timeout = 10000 })
    end
    return ok
  end
end

-- Chats survive LazyVim's session (persistence.nvim): on save, remember each used chat's agent and
-- session for this cwd and close the chat windows (mksession would keep them as empty windows); on
-- load, reopen those sessions as chats, showing the one that was visible.
local function chats_file()
  local cwd = vim.fn.getcwd()
  -- separators become "%": a folder whose name has "%" (or, outside Windows, "\" or ":") gets a hash
  -- too, else a%b and a/b would share one record
  local own = cwd:find(vim.fn.has("win32") == 1 and "%%" or "[%%\\:]")
  local name = cwd:gsub("[/\\:]", "%%") .. (own and ("-" .. vim.fn.sha256(cwd):sub(1, 16)) or "")
  return vim.fn.stdpath("state") .. "/codecompanion-chats/" .. name .. ".json"
end

-- the saved entries, and whether the file is there but unreadable (cut off, edited by hand)
local function read_chats()
  local file = chats_file()
  local ok, saved = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(file), ""), { luanil = { object = true } })
  end)
  if ok and type(saved) == "table" then
    -- an entry that isn't an object (a null typed in by hand) would make the save on quit fail
    local entries = {}
    for _, entry in ipairs(saved) do
      if type(entry) == "table" then
        table.insert(entries, entry)
      end
    end
    return entries
  end
  return {}, vim.uv.fs_stat(file) ~= nil
end

-- the saved entries this Neovim reopened (or is reopening), by restore_key
local restoring = {}
local restore_key = require("codecompanion_agents.saved_chats").key
-- the record this Neovim reopened: only that one may be emptied on quit (after a :cd, the new
-- folder's record holds chats this Neovim never saw)
local restored_file
local function save_chats()
  local file = chats_file()
  local restored = restored_file == file
  -- Neovims quitting together (tmux kill-session) must not each read the old record and write over
  -- the other's: hold a lock folder from the read to the rename. One older than 1 s is left by a crash.
  vim.fn.mkdir(vim.fs.dirname(file), "p")
  local lock = file .. ".lock"
  local locked = false
  for _ = 1, 100 do
    locked = vim.uv.fs_mkdir(lock, 448) == true
    if locked then
      break
    end
    vim.uv.sleep(10)
  end
  if not locked then
    vim.uv.fs_rmdir(lock)
    locked = vim.uv.fs_mkdir(lock, 448) == true
  end
  -- each open chat as plain data; saved_chats.lua decides what is written
  local chats = {}
  for _, chat in ipairs(open_chats()) do
    local conn = chat.acp_connection
    local session = conn and (conn.session_id or conn._session) -- a killed terminal ends the agents first
    table.insert(chats, {
      agent = chat.adapter.name,
      session = session,
      used = session and is_used(chat) and true or false,
      title = chat.title,
      visible = chat.ui:is_visible(),
      draft = unsent(chat),
      restoring = chat._restoring,
      entry = chat._restore_entry,
      limit_at = chat._limit_wait and chat._limit_wait.at,
      cwd = conn and conn._cwd,
    })
  end
  local old, broken = read_chats()
  local saved, pending = require("codecompanion_agents.saved_chats").merge(old, chats, restoring)
  -- nothing to save: forget the record only if this Neovim reopened it (and the restore finished);
  -- a throwaway chat in a Neovim that never restored leaves the previous record alone
  if #saved > 0 or (restored and not pending) then
    -- write aside, then rename: a write cut off (full disk, crash) must not leave a broken record
    local tmp = ("%s.tmp.%d"):format(file, vim.fn.getpid())
    if broken then -- its chats can't be merged in: keep the file aside rather than overwrite them
      vim.uv.fs_copyfile(file, file .. ".bak")
    end
    if vim.fn.writefile({ vim.json.encode(saved) }, tmp) == 0 and vim.uv.fs_rename(tmp, file) then
      tmp = nil
    end
    if tmp then
      vim.fn.delete(tmp)
    end
  end
  if locked then
    vim.uv.fs_rmdir(lock)
  end
  local registry = require("codecompanion.interactions.shared.registry")
  for _, chat in ipairs(open_chats()) do
    if chat.ui:is_visible() and #vim.api.nvim_tabpage_list_wins(0) > 1 then
      pcall(registry.get(chat.bufnr).hide)
    end
  end
end

-- Snacks keeps a toast on the row it was first drawn on and only ever moves it down, so a long-lived
-- toast pushed down by another stays mid-screen after that one closes. Forget the row before
-- updating toast `id` so Snacks redraws it in the highest free slot.
local function float_up(id)
  if not package.loaded["snacks.notifier"] then -- not loaded: Snacks isn't the notifier (or nothing shown yet)
    return
  end
  for _, n in
    ipairs(Snacks.notifier.get_history({
      filter = function(n)
        return n.id == id
      end,
    }))
  do
    if n.layout then
      n.layout.top = nil
    end
  end
end

local function restore_chats(open_default)
  local saved, broken = read_chats()
  if broken then
    vim.notify(
      ("Can't read the saved AI chats in %s (a copy is kept as .bak before it is replaced)"):format(chats_file()),
      vim.log.levels.WARN
    )
  end
  local open = chats_by_session()
  -- one chat per Neovim: reopen one saved chat, only into a Neovim with none yet; the one that was
  -- shown first, then one with a session. The others stay saved (another Neovim on this folder
  -- saved them, or they date from several chats per Neovim) and <leader>as lists their sessions.
  local function rank(entry)
    return (entry.visible and 2 or 0) + (entry.sessionId and 1 or 0)
  end
  local ordered = {} -- by rank, else the last saved first (table.sort isn't stable)
  for r = 3, 0, -1 do
    for i = #saved, 1, -1 do
      if rank(saved[i]) == r then
        table.insert(ordered, saved[i])
      end
    end
  end
  saved = ordered
  local first = #open_chats() == 0
  -- a toast while the sessions load (in the background: Neovim stays usable)
  local loading, restored, gone, failed, unloaded = 0, 0, 0, 0, 0
  local function progress()
    local done = loading == 0
    local msg = done and ("Restored %d AI chat(s)"):format(restored) or ("Restoring %d AI chat(s)…"):format(loading)
    if gone > 0 then
      msg = msg .. ("\n%d saved session(s) no longer exist, skipped"):format(gone)
    end
    if failed > 0 then
      msg = msg .. ("\n%d chat(s) not restored: the agent didn't start (kept for next time)"):format(failed)
    end
    if unloaded > 0 then
      msg = msg .. ("\n%d chat(s) not restored: the agent couldn't load them (kept for next time)"):format(unloaded)
    end
    float_up("codecompanion_restore")
    vim.notify(msg, vim.log.levels.INFO, {
      id = "codecompanion_restore",
      title = "CodeCompanion",
      icon = done and "✓" or "󰚩",
      timeout = done and 3000 or false,
    })
  end
  for _, entry in ipairs(saved) do
    local agent = vim.iter(config.agents):find(function(a)
      return a.name == entry.agent
    end)
    local key = restore_key(entry)
    if first and agent and not unavailable(agent.name) and not open[entry.sessionId or ""] and not restoring[key] then
      first = false
      restoring[key] = true
      restored_file = chats_file()
      if entry.sessionId then
        loading = loading + 1
        local chat
        chat = open_session(
          { agent = agent, session = { sessionId = entry.sessionId, title = entry.title, cwd = entry.cwd } },
          { show = entry.visible, draft = entry.draft, verify = true },
          function(ok, why)
            loading = loading - 1
            if not chat_by_bufnr(chat.bufnr) then -- closed while it loaded: nothing to restore into
              return progress()
            end
            restored = restored + (ok and 1 or 0)
            if why then -- keep _restoring: the record must survive an agent that didn't start or load it
              failed = failed + (why == "no_start" and 1 or 0)
              unloaded = unloaded + (why == "unsure" and 1 or 0)
              -- closing that chat must not drop it either: no longer reopened here, the entry is kept
              vim.api.nvim_create_autocmd("User", {
                pattern = "CodeCompanionChatClosed",
                callback = function(ev)
                  if ev.data and ev.data.bufnr == chat.bufnr then
                    restoring[key] = nil
                    return true
                  end
                end,
              })
            else
              chat._restoring = nil
              gone = gone + (ok and 0 or 1)
            end
            if not ok then
              set_draft(chat, entry.draft) -- the unsent prompt survives even if its session is gone
            elseif entry.limit_at then -- quit while waiting for a usage-limit reset: wait on
              continue_at(chat, entry.limit_at, true)
            end
            progress()
          end
        )
        chat._restoring = true -- save_chats keeps the old record while this still loads
        chat._restore_entry = entry
      else
        local chat = chat_for(agent.name, listers[agent.name])
        set_draft(chat, entry.draft)
        if entry.visible then
          show_chat(chat)
        end
      end
    end
  end
  if loading > 0 then
    progress()
  end
  local chats = open_chats()
  if open_default and not vim.iter(chats):any(function(c)
    return c.ui:is_visible()
  end) then
    -- chats saved while hidden (the pane closed before quitting) reopen hidden: show one, since
    -- CodeCompanion's Toggle would open a new empty chat beside it and its draft looks lost
    if chats[1] then
      show_chat(chats[1])
    else
      vim.cmd("CodeCompanionChat Toggle")
    end
  end
end

-- Lualine: agent, session and working folder of the chat shown in this tab (nothing in a tab
-- without one: another tab's chat there reads as this tab's), ● while it works,
-- e.g. "󰚩 Claude Code · Fix the parser ●  󰉋 ~/dotfiles"
local function chat_status()
  local chat = tab_chat()
  if not chat then
    return ""
  end
  local cwd = chat.acp_connection and chat.acp_connection._cwd
  local dir = cwd and ("  󰉋 %s"):format(vim.fn.fnamemodify(cwd, ":~")) or ""
  local working = (chat.current_request or chat._turn_in_progress) and " ●" or ""
  return ("󰚩 %s · %s%s%s"):format(chat.adapter.formatted_name, chat.title or "new session", working, dir)
end

-- Spinner notification while an agent works on a prompt (from <C-s> until the reply ends), plus
-- alert() for the desktop and the status.
local function show_progress()
  local frames = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
  local timers = {}
  local function name(data)
    return data.adapter and data.adapter.formatted_name or "Agent"
  end
  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "CodeCompanionRequestStarted",
    callback = function(ev)
      local data = ev.data or {}
      if not data.id then
        return
      end
      local frame, timer = 0, assert(vim.uv.new_timer())
      timers[data.id] = timer
      busy[data.id] = true
      local chat = data.bufnr and chat_by_bufnr(data.bufnr)
      if chat and chat.acp_connection then
        chat.acp_connection._open_tools = {}
        watch_network(data.id, data.bufnr)
      end
      alert(nil, nil, "working")
      timer:start(
        0,
        120,
        vim.schedule_wrap(function()
          if timers[data.id] ~= timer then
            return
          end
          frame = frame % #frames + 1
          float_up("codecompanion_" .. data.id)
          vim.notify(name(data) .. " is working…", vim.log.levels.INFO, {
            id = "codecompanion_" .. data.id,
            title = "CodeCompanion",
            icon = frames[frame],
            timeout = false,
          })
        end)
      )
    end,
  })
  -- a toast's float lives in the tab it was drawn in, and Snacks only moves it when its size changes:
  -- close the running ones on a tab change (zoom) so the next frame draws them in the new tab
  vim.api.nvim_create_autocmd("TabEnter", {
    group = augroup,
    callback = function()
      for id in pairs(timers) do
        if _G.Snacks then
          Snacks.notifier.hide("codecompanion_" .. id)
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "CodeCompanionRequestFinished",
    callback = function(ev)
      local data = ev.data or {}
      local timer = data.id and timers[data.id]
      if not timer then
        return
      end
      timers[data.id] = nil
      busy[data.id] = nil
      local chat = data.status == "success" and data.bufnr and chat_by_bufnr(data.bufnr)
      if chat then
        chat._net_tries = nil
      end
      timer:stop()
      timer:close()
      local failed = data.status == "error"
      local cancelled = data.status == "cancelled"
      alert(name(data), not cancelled and (failed and "Failed" or "Turn finished") or nil, "done")
      vim.notify(
        name(data) .. (cancelled and " cancelled" or failed and " failed" or " done"),
        failed and vim.log.levels.ERROR or vim.log.levels.INFO,
        { id = "codecompanion_" .. data.id, title = "CodeCompanion", icon = failed and "✗" or "✓", timeout = 2000 }
      )
    end,
  })
end

-- CodeCompanion options for the four agents (the defaults lazy.lua passes; your opts merge on top):
-- their adapters, the prompt in a split, `/` for the agent's commands and `@` for files, and the
-- chat keymaps. The first agent in `agents` is the default.
function M.codecompanion_opts()
  local function extend(name, args)
    return function()
      return M.adapter(require("codecompanion.adapters").extend(name, args or {}))
    end
  end
  return {
    adapters = {
      acp = {
        opts = { show_presets = false },
        opencode = extend("opencode"),
        claude_code = function() -- `claude-agent-acp` reuses the `claude` login
          local adapter = M.adapter(require("codecompanion.adapters").extend("claude_code", {}))
          -- Claude's `/resume` hides sessions marked `sdk-*`, which the SDK sets when this is unset
          -- ("cli" would be turned into "sdk-cli"), so any other value lists these chats there too.
          adapter.env.CLAUDE_CODE_ENTRYPOINT = function()
            return "nvim-acp"
          end
          -- your `claude`, which updates itself, not the copy bundled in claude-agent-acp, which lags
          -- (new models showed only after an npm update); "" (none installed) uses the bundled one.
          -- OpenCode and agy need nothing: `opencode acp` and `agy acp` are the CLIs themselves.
          adapter.env.CLAUDE_CODE_EXECUTABLE = function()
            return vim.fn.exepath("claude")
          end
          return adapter
        end,
        codex = extend("codex", {
          defaults = { auth_method = "chat-gpt" }, -- the `codex login` login
          -- your `codex`, not the older one bundled in codex-acp (as CLAUDE_CODE_EXECUTABLE above)
          env = {
            CODEX_PATH = function()
              return vim.fn.exepath("codex")
            end,
          },
        }),
        agy = function()
          return M.adapter({
            name = "agy",
            formatted_name = "Antigravity",
            type = "acp",
            roles = { llm = "assistant", user = "user" },
            opts = { vision = true },
            commands = { default = { "agy", "acp" } },
            defaults = { mcpServers = {}, timeout = 20000 },
            parameters = {
              protocolVersion = 1,
              clientCapabilities = { fs = { readTextFile = true, writeTextFile = true } },
              clientInfo = { name = "CodeCompanion.nvim", version = "1.0.0" },
            },
            handlers = {
              lifecycle = {
                setup = function()
                  return true
                end,
                -- agy reuses the `agy` CLI login, so skip ACP's authenticate call
                auth = function()
                  return true
                end,
              },
              request = { build_messages = require("codecompanion.adapters.acp.helpers").build_messages },
            },
          })
        end,
      },
      http = { opts = { show_presets = false } },
    },
    -- prompt in its own split under the chat; the history above stays read-only
    display = { chat = { window = { width = 0.6 }, input = { layout = "split" } } },
    -- the agents load AGENTS.md/CLAUDE.md themselves; CodeCompanion's rules would paste them again
    rules = { opts = { chat = { enabled = false } } },
    -- `/` completes the agent's own commands, skills and MCP prompts (as in the agent TUIs);
    -- CodeCompanion's own slash commands (/file, /buffer, /resume…) move to `\`, and its `@`
    -- tools (unused by ACP agents) to `&`, so `@` completes files (chat_files.lua)
    opts = { triggers = { acp_slash_commands = "/", slash_commands = "\\", tools = "&" } },
    interactions = {
      chat = { adapter = config.agents[1].name, keymaps = M.chat_keymaps },
      inline = { adapter = config.agents[1].name },
    },
  }
end

-- Call right after require("codecompanion").setup(): hooks this plugin into CodeCompanion.
M.patch = patch_connection

-- Toggle the chat; the first time (no chat open), reopen this project's saved chats, else a new one.
function M.toggle()
  local chats = open_chats()
  if #chats == 0 then
    restore_chats(true)
  elseif not require("codecompanion").last_chat() then
    -- a hidden chat that replaced the last one (opened from the phone): CodeCompanion's Toggle
    -- knows only its last chat and would make a new one, replacing this
    show_chat(chats[1])
  else
    vim.cmd("CodeCompanionChat Toggle")
  end
end

M.new_chat = new_chat
M.new_chat_with_agent = new_chat_with_agent
-- every agent's sessions for :pwd
M.sessions = session_picker
M.find_prompt = find_prompt
M.zoom = zoom_chat
-- lualine component: agent, session, ● while working and folder of the chat shown in this tab
M.status = chat_status

-- For CodeCompanion's interactions.chat.keymaps: Esc Esc stops the agent, <C-p>/<C-n> walk the
-- answers or recall prompts.
M.chat_keymaps = {
  esc_interrupt = {
    modes = { n = "<Esc>", i = "<Esc>" },
    callback = esc_interrupt,
    description = "Esc Esc stops the agent",
  },
  prompt_previous = {
    modes = { n = "<C-p>" },
    callback = function(chat)
      prompt_nav(chat, -1)
    end,
    description = "Previous answer (history) / recall previous prompt (empty input)",
  },
  prompt_next = {
    modes = { n = "<C-n>" },
    callback = function(chat)
      prompt_nav(chat, 1)
    end,
    description = "Next answer (history) / recall next prompt (input)",
  },
  -- CodeCompanion's ga also swaps the agent in place, which starts an empty session under the old
  -- history; <leader>ah does that as a new chat, so ga only changes the model in this session
  change_adapter = {
    modes = { n = "ga" },
    callback = function(chat)
      local models = chat.acp_connection and chat.acp_connection:get_models()
      require("codecompanion.adapters.ui").select_model({
        adapter = chat.adapter,
        acp_models = models,
        on_choice = function(model_id)
          if model_id then
            chat:change_model({ model = model_id })
          elseif not (models and models.availableModels and #models.availableModels > 1) then
            vim.notify("codecompanion-agents: this agent offers no other model", vim.log.levels.INFO)
          end
        end,
      })
    end,
    description = "Change model (<leader>ah for another agent)",
  },
}

-- Call at startup, before CodeCompanion loads: the autocmds must catch its first events.
function M.setup(opts)
  config = vim.tbl_extend("force", config, opts or {})
  vim.api.nvim_create_augroup("codecompanion_agents", { clear = true })
  if config.status and not status_targets[config.status] then
    vim.notify(
      ('codecompanion-agents: unknown status %q (use "workmux" or false)'):format(tostring(config.status)),
      vim.log.levels.WARN
    )
  end
  show_progress()
  vim.api.nvim_create_autocmd({ "FocusGained", "FocusLost", "UIEnter" }, {
    group = augroup,
    callback = function(ev)
      focused = ev.event ~= "FocusLost"
    end,
  })
  -- ChanInfo: a terminal attached with --remote-ui says which process it is only after UIEnter
  vim.api.nvim_create_autocmd({ "UIEnter", "UILeave", "ChanInfo" }, { group = augroup, callback = follow_terminal })
  -- save the chats with persistence.nvim's session (before mksession), or on quit when no session
  -- is active (persistence.nvim starts with the first file); once per quit
  local quit_saved = false
  local function save()
    if package.loaded["codecompanion"] and not quit_saved then
      quit_saved = vim.v.exiting ~= vim.NIL
      save_chats()
    end
  end
  vim.api.nvim_create_autocmd("User", { group = augroup, pattern = "PersistenceSavePre", callback = save })
  vim.api.nvim_create_autocmd("VimLeavePre", { group = augroup, callback = save })
  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "PersistenceLoadPost",
    callback = function()
      if vim.uv.fs_stat(chats_file()) then
        vim.schedule(function()
          restore_chats(false)
        end)
      end
    end,
  })
  track_chat_windows()
  vim.api.nvim_create_user_command("CodeCompanionZoom", zoom_chat, { desc = "Zoom the AI chat (toggle)" })
  vim.api.nvim_create_user_command("CodeCompanionRestore", function()
    restore_chats(true)
  end, { desc = "Reopen this project's saved AI chats (or a new chat)" })
  -- Quitting doesn't close chats, so the agent never drops an unused chat's empty session
  -- (closing a chat does); delete those on the way out. A session still loading (a restore replaying)
  -- already holds the real session's id but doesn't count as used yet: never delete that one.
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = augroup,
    callback = function()
      for _, chat in ipairs(open_chats()) do
        local conn = chat.acp_connection
        if
          conn
          and conn.session_id
          and conn:is_ready()
          and not conn._loading_session
          and not is_used(chat)
          and can_delete(conn)
        then
          pcall(conn.send_rpc_request, conn, {
            method = "session/delete",
            params = { sessionId = conn.session_id },
            timeout = 1000,
          })
        end
      end
    end,
  })
  -- start the session listers once the first chat opens, so the session picker never waits
  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "CodeCompanionChatOpened",
    once = true,
    callback = function()
      vim.schedule(warm_listers)
    end,
  })
  -- Agents edit files on disk; reload open buffers (and gitsigns) when a turn finishes.
  vim.api.nvim_create_autocmd("User", {
    group = augroup,
    pattern = "CodeCompanionChatDone",
    callback = function()
      vim.cmd("silent! checktime")
    end,
  })
end

return M
