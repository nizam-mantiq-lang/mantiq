-- assets/nvim-icons.lua — Nizam & Mantiq icons for Neovim plugins.
--
-- Brand source: assets/nizam/Nizam_*.png (metallic N),
-- assets/mantiq/Mantiq_*.png (λ + golden orb).
--
-- Usage (init.lua):
--   require("nvim-icons").setup()          -- filetype icons (nvim-web-devicons)
--   local ic = require("nvim-icons")
--   ic.nizam.char                          -- "ℕ"
--   ic.mantiq.char                         -- "λ"
--   ic.nizam.text                          -- "Nizam" label
--
-- Drop this file somewhere on your runtimepath as lua/nvim-icons.lua,
-- e.g. ~/.config/nvim/lua/nvim-icons.lua

local M = {}

-- Glyph set. `char` is the default glyph (universally available in any
-- font that covers Greek / Letterlike Symbols); `alt` are alternatives
-- for other tastes (monogram, formal-logic, plain ASCII).
M.nizam = {
  name = "nizam",
  filetypes = { "nz" },
  char = "\u{2115}",   -- ℕ  (U+2115 DOUBLE-STRUCK CAPITAL N)
  text = "Nizam",
  color = "#a89f8c",   -- champagne/metallic N from the logo
  alt = {
    ascii = "N",
    script = "\u{1d4dd}", -- 𝓝  (U+1D4DD BOLD SCRIPT CAPITAL N)
    arabic = "\u{0646}",   -- ن  (Arabic noon)
  },
}

M.mantiq = {
  name = "mantiq",
  filetypes = { "mq" },
  char = "\u{03bb}",   -- λ  (U+03BB GREEK SMALL LETTER LAMDA)
  text = "Mantiq",
  color = "#9b59b6",   -- purple end of the λ gradient
  alt = {
    ascii = "L",
    capital = "\u{039b}",  -- Λ  (U+039B GREEK CAPITAL LETTER LAMDA)
    turnstile = "\u{22a2}",-- ⊢  (U+22A2 RIGHT TACK, formal logic)
    arabic = "\u{0645}",   -- م  (Arabic meem)
    orb = "\u{25cf}",      -- ●  (the golden orb)
  },
}

-- Optional highlight groups for statusline / tabline use.
function M.highlights()
  local set = vim.api.nvim_set_hl
  set(0, "NizamGold", { fg = M.nizam.color, bold = true })
  set(0, "MantiqPurple", { fg = M.mantiq.color, bold = true })
  set(0, "MantiqOrb", { fg = "#f1c40f", bold = true })
end

-- Register file-extension icons with nvim-web-devicons when it is
-- installed. Safe to call without the plugin (no-op then).
function M.setup()
  M.highlights()
  local ok, devicons = pcall(require, "nvim-web-devicons")
  if not ok then
    return
  end
  local current = devicons.get_icons() or {}
  for _, m in ipairs({ M.nizam, M.mantiq }) do
    for _, ext in ipairs(m.filetypes) do
      current[ext] = { icon = m.char, color = m.color, name = m.text }
    end
  end
  devicons.setup({ override = current })
end

return M
