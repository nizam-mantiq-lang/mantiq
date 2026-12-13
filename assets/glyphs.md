# Nizam & Mantiq — nvim glyphs

Brand-matched Unicode glyphs for the two marks, for use in Neovim
plugins (statusline, tabline, file icons, LSP labels). Both render in
any font that covers Greek / Letterlike Symbols (DejaVu, Noto,
JetBrains Mono, all Nerd Fonts).

## Default glyphs

| Mark | Glyph | Codepoint | Why | Accent color |
|---|---|---|---|---|
| Nizam | `ℕ` | U+2115 DOUBLE-STRUCK CAPITAL N | the metallic **N** from the logo | `#a89f8c` (champagne) |
| Mantiq | `λ` | U+03BB GREEK SMALL LETTER LAMDA | the **λ** from the logo | `#9b59b6` (gradient purple) |

## Alternatives

| Mark | Glyph | Codepoint | Notes |
|---|---|---|---|
| Nizam (ASCII) | `N` | U+004E | maximum compatibility |
| Nizam (script) | `𝓝` | U+1D4DD | ornate variant |
| Nizam (Arabic) | `ن` | U+0646 | noon — نِظام |
| Mantiq (ASCII) | `L` | U+004C | maximum compatibility |
| Mantiq (capital) | `Λ` | U+039B | heavier λ |
| Mantiq (logic) | `⊢` | U+22A2 | turnstile — the formal-logic mark |
| Mantiq (Arabic) | `م` | U+0645 | meem — مَنطق |
| Mantiq (orb) | `●` | U+25CF | the golden orb, color `#f1c40f` |

## Drop-in module

`assets/nvim-icons.lua` exports both glyph sets plus a `setup()` that
registers `.nz` / `.mq` icons with **nvim-web-devicons**. Put it on your
runtimepath as `lua/nvim-icons.lua`:

```lua
require("nvim-icons").setup()
local ic = require("nvim-icons")
-- ic.nizam.char  => "ℕ"
-- ic.mantiq.char => "λ"
```

It also defines highlight groups `NizamGold`, `MantiqPurple`, and
`MantiqOrb` for statusline components.

## Per-plugin examples

**nvim-web-devicons** (handled by `setup()`):

```lua
require("nvim-web-devicons").setup({
  override = {
    nz = { icon = "\u{2115}", color = "#a89f8c", name = "Nizam" },
    mq = { icon = "\u{03bb}", color = "#9b59b6", name = "Mantiq" },
  },
})
```

**lualine** (statusline component):

```lua
local ic = require("nvim-icons")
local nizam = {
  function() return ic.nizam.char .. " " .. ic.nizam.text end,
  color = "NizamGold",
}
-- add `nizam` to a lualine section, e.g. lualine_c
```

**mini.icons**:

```lua
require("mini.icons").setup({
  extension = {
    nz = { glyph = "\u{2115}", hl = "NizamGold" },
    mq = { glyph = "\u{03bb}", hl = "MantiqPurple" },
  },
})
```

**bufferline / tabby**: use `ic.nizam.char` / `ic.mantiq.char` in your
tab name formatter, e.g. `ic.mantiq.char .. " " .. bufname`.

## Source marks

- `assets/nizam/Nizam_{Dark,Light}.png` — metallic N
- `assets/mantiq/Mantiq_{Dark,Light}.png` — λ with purple→teal gradient
  and golden orb
