-- lazy.nvim reads this file as this plugin's own spec: a full setup from just
-- `{ "yongLivelo/codecompanion-agents.nvim" }`. Your specs merge on top (opts and keys merge;
-- `{ "<leader>ac", false }` drops a key). blink.cmp, lualine and render-markdown are only
-- configured when you have them (optional = true).
local function agents()
  return require("codecompanion_agents")
end

return {
  {
    "yongLivelo/codecompanion-agents.nvim",
    main = "codecompanion_agents",
    lazy = false, -- its autocmds must be there before CodeCompanion's first events
    opts = {},
  },
  {
    "olimorris/codecompanion.nvim",
    version = "^20",
    dependencies = { "nvim-lua/plenary.nvim", "nvim-treesitter/nvim-treesitter" },
    cmd = { "CodeCompanion", "CodeCompanionChat", "CodeCompanionActions" },
    keys = {
      { "<leader>a", "", desc = "+ai", mode = { "n", "x" } },
      {
        "<leader>ac",
        function()
          agents().toggle()
        end,
        desc = "Toggle AI chat",
      },
      { "<leader>aa", "<cmd>CodeCompanionChat Add<cr>", mode = "x", desc = "Add selection to AI chat" },
      { "<leader>an", "<cmd>CodeCompanionChat<cr>", desc = "New AI chat" },
      {
        "<leader>ah",
        function()
          agents().new_chat_with_agent()
        end,
        desc = "New AI chat with agent…",
      },
      {
        "<leader>as",
        function()
          agents().sessions(true)
        end,
        desc = "AI sessions (open / close / delete)",
      },
      {
        "<leader>ao",
        function()
          agents().sessions(false)
        end,
        desc = "Open AI chats",
      },
      {
        "<leader>ab",
        function()
          agents().toggle_bar()
        end,
        desc = "Toggle AI agent bar",
      },
      {
        "<leader>af",
        function()
          agents().find_prompt()
        end,
        desc = "Find my prompt in the AI chat",
      },
      { "<leader>ap", "<cmd>CodeCompanionActions<cr>", mode = { "n", "x" }, desc = "AI action palette" },
      {
        "<leader>az",
        function()
          agents().zoom()
        end,
        desc = "Zoom AI chat (toggle)",
      },
      unpack(vim.tbl_map(function(n)
        return {
          "<leader>a" .. n,
          function()
            agents().jump(n)
          end,
          desc = "AI chat " .. n,
        }
      end, { 1, 2, 3, 4, 5, 6, 7, 8, 9 })),
    },
    -- your opts win, whichever order lazy.nvim merges them in
    opts = function(_, opts)
      return vim.tbl_deep_extend("force", agents().codecompanion_opts(), opts or {})
    end,
    config = function(_, opts)
      require("codecompanion").setup(opts)
      agents().patch()
    end,
  },
  {
    -- CodeCompanion lists commands and skills as "Function" items; without this, accepting one
    -- appends "()" (`/review()`). `@` in the prompt completes files and folders.
    "saghen/blink.cmp",
    optional = true,
    opts = {
      completion = {
        accept = { auto_brackets = { blocked_filetypes = { "codecompanion", "codecompanion_chat_input" } } },
      },
      sources = {
        providers = { ai_chat_files = { name = "Files", module = "codecompanion_agents.chat_files" } },
        per_filetype = { codecompanion_chat_input = { inherit_defaults = true, "ai_chat_files" } },
      },
    },
  },
  {
    -- agent, session and the folder the agent works in, for the chat in this tab
    "nvim-lualine/lualine.nvim",
    optional = true,
    -- config, not opts: lazy.nvim reads this file before LazyVim's specs, whose lualine opts
    -- build a fresh table, so a component added in opts here would be dropped
    config = function(_, opts)
      opts.sections = opts.sections or {}
      -- lualine replaces a section it is given, so start from its default, not an empty one
      opts.sections.lualine_x = opts.sections.lualine_x or require("lualine").get_config().sections.lualine_x
      table.insert(opts.sections.lualine_x, 1, {
        function()
          return agents().status()
        end,
        cond = function()
          return package.loaded["codecompanion_agents"] ~= nil and agents().status() ~= ""
        end,
      })
      require("lualine").setup(opts)
    end,
  },
  {
    -- yanky's history picker (LazyVim's <leader>p) pastes into snacks' main window, by default the
    -- last file window; the chat's prompt isn't a file, so the paste landed in another buffer
    "folke/snacks.nvim",
    optional = true,
    opts = { picker = { sources = { yanky = { main = { current = true } } } } },
  },
  {
    "MeanderingProgrammer/render-markdown.nvim",
    optional = true,
    opts = {
      file_types = { "markdown", "codecompanion" },
      -- In the read-only chat history, keep every table row a real, rendered line: wrapping wide
      -- tables draws them as virtual lines the cursor can't enter, and anti-conceal swaps the row
      -- under the cursor back to raw markdown; both made the cursor jump around in tables.
      overrides = {
        filetype = { codecompanion = { anti_conceal = { enabled = false }, pipe_table = { wrap = false } } },
      },
    },
  },
}
