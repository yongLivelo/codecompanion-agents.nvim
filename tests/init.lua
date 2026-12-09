-- Minimal Neovim config for the tests (`nvim --headless -u tests/init.lua`): this repo plus
-- CodeCompanion, plenary, nvim-treesitter and Snacks from the folder lazy.nvim installs plugins in
-- (LAZY_DIR, default stdpath("data")/lazy), with the keys the README suggests. Only OpenCode is set up.
local repo = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local lazy = vim.env.LAZY_DIR or (vim.fn.stdpath("data") .. "/lazy")
for _, name in ipairs({ "plenary.nvim", "nvim-treesitter", "snacks.nvim", "codecompanion.nvim" }) do
  if not vim.uv.fs_stat(lazy .. "/" .. name) then
    error("tests/init.lua: " .. name .. " not found in " .. lazy .. " (set LAZY_DIR)")
  end
  vim.opt.rtp:prepend(lazy .. "/" .. name)
end
vim.opt.rtp:prepend(repo)
vim.g.mapleader = " "

require("snacks").setup({ picker = { enabled = true }, notifier = { enabled = true } })
local agents = require("codecompanion_agents")
agents.setup({ agents = { { name = "opencode", label = "OpenCode" } } })
require("codecompanion").setup({
  adapters = {
    acp = {
      opts = { show_presets = false },
      opencode = function()
        return agents.adapter(require("codecompanion.adapters").extend("opencode", {}))
      end,
    },
    http = { opts = { show_presets = false } },
  },
  display = { chat = { window = { width = 0.6 }, input = { layout = "split" } } },
  rules = { opts = { chat = { enabled = false } } },
  opts = { triggers = { acp_slash_commands = "/", slash_commands = "\\", tools = "&" } },
  interactions = { chat = { adapter = "opencode", keymaps = agents.chat_keymaps }, inline = { adapter = "opencode" } },
})
agents.patch()

vim.keymap.set("n", "<leader>ac", agents.toggle)
vim.keymap.set("n", "<leader>as", function()
  agents.sessions(true)
end)
vim.keymap.set("n", "<leader>ao", function()
  agents.sessions(false)
end)
for n = 1, 9 do
  vim.keymap.set("n", "<leader>a" .. n, function()
    agents.jump(n)
  end)
end
