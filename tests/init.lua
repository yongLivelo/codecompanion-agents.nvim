-- Minimal Neovim config for the tests (`nvim --headless -u tests/init.lua`): this repo plus
-- CodeCompanion, plenary, nvim-treesitter and Snacks from the folder lazy.nvim installs plugins in
-- (LAZY_DIR, default stdpath("data")/lazy), with the plugin's default CodeCompanion options and keys
-- (as lazy.lua sets them). Only OpenCode is offered.
local repo = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local lazy = vim.env.LAZY_DIR or (vim.fn.stdpath("data") .. "/lazy")
for _, name in ipairs({ "plenary.nvim", "nvim-treesitter", "snacks.nvim", "codecompanion.nvim" }) do
  if not vim.uv.fs_stat(lazy .. "/" .. name) then
    error("tests/init.lua: " .. name .. " not found in " .. lazy .. " (set LAZY_DIR)")
  end
  vim.opt.rtp:prepend(lazy .. "/" .. name)
end
vim.opt.rtp:prepend(repo)
-- OpenCode saves its sessions in the test's own folder: they would pile up in your real store
local store = vim.env.XDG_STATE_HOME or vim.fn.tempname()
vim.fn.mkdir(store, "p")
vim.env.OPENCODE_DB = store .. "/opencode.db"
vim.g.mapleader = " "

require("snacks").setup({ picker = { enabled = true }, notifier = { enabled = true } })
local agents = require("codecompanion_agents")
-- STATUS overrides the status option ("off" for false), for tests/alerts.sh
local status = vim.env.STATUS
agents.setup({
  agents = { { name = "opencode", label = "OpenCode" } },
  status = status == "off" and false or status,
})
require("codecompanion").setup(agents.codecompanion_opts())
agents.patch()

vim.keymap.set("n", "<leader>ac", agents.toggle)
vim.keymap.set("n", "<leader>an", agents.new_chat)
vim.keymap.set("n", "<leader>as", agents.sessions)
