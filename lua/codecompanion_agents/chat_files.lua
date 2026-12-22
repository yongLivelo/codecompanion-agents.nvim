-- blink.cmp source for the CodeCompanion prompt: `@` completes files and folders under the cwd (fd,
-- so .gitignore is respected) and inserts `[@path](path)`. On send, a file link attaches the file and
-- a folder link every file under it (attach_folders in init.lua).
local Source = {}

local cache = { cwd = nil, at = 0, files = {} }

local function list_files(on_done)
  local cwd = vim.fn.getcwd()
  if cache.cwd == cwd and vim.uv.now() - cache.at < 10000 then
    return on_done(cache.files)
  end
  -- capped: building a menu entry per file runs on the main loop (~4 s for the 400k files under ~)
  -- folders come out with a trailing "/"; .cache (~/.cache alone filled most of the cap under ~) is never wanted
  local cmd = {
    "fd",
    "--type",
    "f",
    "--type",
    "d",
    "--hidden",
    "--exclude",
    ".git",
    "--exclude",
    ".cache",
    "--max-results",
    "10000",
  }
  vim.system(cmd, { cwd = cwd, text = true }, function(res)
    local files = res.code == 0 and vim.split(res.stdout, "\n", { trimempty = true }) or {}
    cache = { cwd = cwd, at = vim.uv.now(), files = files }
    vim.schedule(function()
      on_done(files)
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
  return { "@" }
end

function Source:get_completions(ctx, callback)
  local before = ctx.line:sub(1, ctx.cursor[2])
  -- an `@` that starts a word (not an e-mail address), followed by what has been typed of the path
  local at = before:match("()@[^%s%[%]()]*$")
  if not at or (at > 1 and before:sub(at - 1, at - 1):match("%S")) then
    return callback({ items = {}, is_incomplete_forward = false, is_incomplete_backward = false })
  end
  list_files(function(files)
    local range = {
      start = { line = ctx.cursor[1] - 1, character = at - 1 },
      ["end"] = { line = ctx.cursor[1] - 1, character = ctx.cursor[2] },
    }
    local items = {}
    for _, file in ipairs(files) do
      table.insert(items, {
        label = "@" .. file,
        filterText = file,
        kind = vim.lsp.protocol.CompletionItemKind[file:sub(-1) == "/" and "Folder" or "File"],
        -- markdown links can't hold a bare space or bracket, so such paths go in <>
        textEdit = {
          newText = ("[@%s](%s)"):format(file, file:find("[%s()<>]") and "<" .. file .. ">" or file),
          range = range,
        },
      })
    end
    callback({ items = items, is_incomplete_forward = false, is_incomplete_backward = false })
  end)
end

return Source
