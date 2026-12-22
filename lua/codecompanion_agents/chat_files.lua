-- blink.cmp source for the CodeCompanion prompt: `@` completes files and folders under the cwd and
-- inserts `[@path](path)`. On send, a file link attaches the file and a folder link every file under
-- it (attach_folders in init.lua).
-- Searched like Claude Code's `@`: everything typed after `@` (slashes and dots too) is fuzzy-matched
-- against whole paths by fzf, best first. blink itself filters only on the word after the last `/`
-- or `.`, so it gets fzf's ranked list and keeps that order.
local Source = {}

local MAX_ITEMS = 50
-- the listing is made again in the background once this old; the previous one answers meanwhile
local STALE_MS = 30000
-- per folder: the listing in a temp file (fd, so .gitignore is respected), so each keystroke's fzf
-- reads it off the main loop
local indexes = {}

local function with_index(root, on_ready)
  local index = indexes[root] or { file = vim.fn.tempname(), at = 0, waiting = {} }
  indexes[root] = index
  if index.at > 0 then
    on_ready(index.file)
  else
    table.insert(index.waiting, on_ready)
  end
  if index.building or vim.uv.now() - index.at < STALE_MS then
    return
  end
  index.building = true
  -- top-level entries first: they are what a bare `@` shows. .cache is never wanted (~/.cache alone
  -- is ~7k files under ~). Capped: a listing of / would never end.
  local fd = "fd --type f --type d --hidden --exclude .git --exclude .cache"
  local script = ('%s --max-depth 1 > "$1.tmp"; %s --min-depth 2 --max-results 500000 >> "$1.tmp"; mv "$1.tmp" "$1"'):format(
    fd,
    fd
  )
  vim.system({ "sh", "-c", script, "sh", index.file }, { cwd = root }, function()
    vim.schedule(function()
      index.building, index.at = false, vim.uv.now()
      local waiting = index.waiting
      index.waiting = {}
      for _, ready in ipairs(waiting) do
        ready(index.file)
      end
    end)
  end)
end

function Source.new()
  return setmetatable({}, { __index = Source })
end

function Source:enabled()
  return vim.bo.filetype == "codecompanion_chat_input"
end

function Source:get_trigger_characters()
  return { "@", "/" }
end

function Source:get_completions(ctx, callback)
  local none = { items = {}, is_incomplete_forward = false, is_incomplete_backward = false }
  local before = ctx.line:sub(1, ctx.cursor[2])
  -- an `@` that starts a word (not an e-mail address), followed by what has been typed of the path
  local at, typed = before:match("()@([^%s%[%]()]*)$")
  if not at or (at > 1 and before:sub(at - 1, at - 1):match("%S")) then
    return callback(none)
  end
  if vim.fn.executable("fzf") == 0 then
    vim.notify_once("codecompanion-agents: `@` file completion needs fzf on PATH", vim.log.levels.WARN)
    return callback(none)
  end
  local proc, cancelled
  with_index(vim.fn.getcwd(), function(file)
    if cancelled then
      return
    end
    local cmd = ('fzf --filter "$1" --scheme=path < "$2" | head -n %d'):format(MAX_ITEMS)
    proc = vim.system({ "sh", "-c", cmd, "sh", typed, file }, { text = true }, function(res)
      vim.schedule(function()
        if cancelled then
          return
        end
        local range = {
          start = { line = ctx.cursor[1] - 1, character = at - 1 },
          ["end"] = { line = ctx.cursor[1] - 1, character = ctx.cursor[2] },
        }
        local items = {}
        for i, path in ipairs(vim.split(res.stdout or "", "\n", { trimempty = true })) do
          items[i] = {
            label = "@" .. path,
            -- the typed text itself: blink's own filter then keeps every item, and sortText keeps fzf's order
            filterText = typed,
            sortText = ("%04d"):format(i),
            kind = vim.lsp.protocol.CompletionItemKind[path:sub(-1) == "/" and "Folder" or "File"],
            -- markdown links can't hold a bare space or bracket, so such paths go in <>
            textEdit = {
              newText = ("[@%s](%s)"):format(path, path:find("[%s()<>]") and "<" .. path .. ">" or path),
              range = range,
            },
          }
        end
        -- fzf ranks the whole typed path: ask again on every key, both ways
        callback({ items = items, is_incomplete_forward = true, is_incomplete_backward = true })
      end)
    end)
  end)
  return function()
    cancelled = true
    if proc then
      pcall(proc.kill, proc, "sigterm")
    end
  end
end

return Source
