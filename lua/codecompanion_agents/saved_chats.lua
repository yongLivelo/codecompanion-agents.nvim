-- Which AI chats to write on quit (used by save_chats in init.lua). Plain Lua on plain
-- tables, so tests/modules.sh checks the keep/drop rule without Neovim's plugins or an agent.
local M = {}

-- a saved entry's identity: its session, or for a draft-only chat its agent and draft
function M.key(entry)
  return entry.sessionId or ("draft:%s:%s"):format(entry.agent, entry.draft)
end

-- saved: the entries now in the file. chats: one record per chat open here: { agent, session (id or
-- nil), used, title, visible, draft ("" for none), restoring (still loading or its agent never
-- started), entry (the saved entry it was restored from), limit_at, cwd (the session's folder) }. restoring: the keys this Neovim reopened.
-- Returns the entries to write, and whether a restore is still pending (then an empty result must not
-- replace the file).
function M.merge(saved, chats, restoring)
  local here = {}
  for _, chat in ipairs(chats) do
    if chat.session then
      here[chat.session] = true
    end
  end
  -- keep the saved chats this Neovim never reopened: those of an agent that can't start now (Codex
  -- logged out), all of them when it restored nothing (a side chat opened before <leader>ac), and
  -- those another Neovim that restored the same folder added meanwhile
  local out = {}
  for _, entry in ipairs(saved) do
    if not restoring[M.key(entry)] and not here[entry.sessionId or ""] then
      table.insert(out, entry)
    end
  end
  local pending = false
  for _, chat in ipairs(chats) do
    local used = chat.session and chat.used
    local draft = chat.draft ~= "" and chat.draft or nil
    pending = pending or (chat.restoring and not used) or false
    local entry = chat.restoring and chat.entry
    if entry and not (used and chat.session == entry.sessionId) then
      -- still loading, or its agent never started or loaded it: keep the saved entry as it was, also
      -- when a prompt was sent in it meanwhile (that went to a new session, saved below)
      local kept = {}
      for k, v in pairs(entry) do
        kept[k] = v
      end
      if not used then
        kept.draft = draft or kept.draft -- nothing typed yet: the saved draft stays
      end
      table.insert(out, kept)
    end
    if used or (draft and not entry) then
      table.insert(out, {
        agent = chat.agent,
        sessionId = used and chat.session or nil, -- an unused chat's empty session is deleted on quit
        title = used and chat.title or nil,
        visible = chat.visible,
        draft = draft,
        limit_at = used and chat.limit_at or nil, -- when "continue" goes out after a usage limit
        cwd = used and chat.cwd or nil, -- agents list and load a session only in its own folder (:cd since)
      })
    end
  end
  return out, pending
end

return M
