return {
  "e-ink-colorscheme/e-ink.nvim",
  priority = 1000,
  config = function()
    vim.opt.termguicolors = true
    vim.opt.background = "dark" -- or "light"
    require("e-ink").setup()
    vim.cmd.colorscheme("e-ink")
  end,
}
