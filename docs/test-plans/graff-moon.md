# Codegraff Dark (Flame robin)

Codegraff Dark is the default dark: Flame robin orange on true black, warm text, a brighter orange caret and the shared 1px focus edge at 55%, and tinted warm inline chips. Saved `codegraff-dark` preferences keep working because the id is unchanged. A saved `graff-moon` id aliases to this default; the picker lists one dark Codegraff entry named Codegraff Dark. Exploratory candidates (A, Moon, Indigo Dusk, Ember, OLED, birds) stay out of the picker.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CD-1 | Opens the bundled catalog | Defaults stay `codegraff-light` / `codegraff-dark`; no Graff Moon row | rule | `every built-in variant is offered, Codegraff among them` |
| CD-2 | Reads Codegraff Dark | True black `#000000`, warm text `#E6E1D8`, faint `#9E948A`, orange send `#ED8723`, caret `#F78B2C` | rule | `Codegraff Dark is Flame robin orange on true black and the default dark` |
| CD-3 | Measures Codegraff Dark contrast | Text ≥ 15:1, muted ≥ 9:1, chip text ≥ 9:1 on the warm wash; selection text ≥ 9:1; 2px focus ≥ 3:1; border ≥ 2.4:1 | rule | `Codegraff Dark is Flame robin orange on true black and the default dark` |
| CD-4 | Resolves a saved `graff-moon` id | `find` and `themeId` return `codegraff-dark` | rule | `a saved graff-moon id aliases to Codegraff Dark` |
| HL-1 | Reads any bundled theme | Selection wash is present; the selected row uses that wash | rule | `every bundled theme has a tinted selection wash and Light's text stays readable on it` |
| CD-5 | Renders inline code in Codegraff Light | Accent on the accent wash | rule | `inline code is accent on the accent wash and list markers are accent; task boxes muted and success` |
| CD-6 | Renders inline code in Codegraff Dark | Warm chip text on a warm wash over raised, ≥ 9:1, not body text | rule | `Codegraff Dark inline code is warm chip text on a warm wash over raised, not body text` |
| CD-7 | Opens Settings → Appearance → Dark theme | Codegraff Dark is in the dark list; Graff Moon is not; light themes are not | UI tree | `Settings › Appearance: the dark theme's picker lists the dark themes, and picking one repaints the window` |
| CD-8 | Reloads a saved `graff-moon` selection | Dark id is `codegraff-dark`, light stays Codegraff Light, chips use warm text on a warm wash | UI tree | `a saved graff-moon selection aliases to Codegraff Dark` |
| CD-9 | Snaps the default dark | The workspace shows syntax-colored code, a composer selection, and tinted inline chips | scene | `scenes/codegraff-dark-workspace.json` |
| HL-2 | Highlights a `zig` or `diff` fence | Keywords, functions, types, strings, numbers and comments take distinct dusty roles; unknown tags stay plain | rule | `zig and diff fences paint the workspace scene's tokens` |
| HL-3 | Measures Light and Dark syntax on the code surface | Light each role ≥ 4.5:1; Dark each role ≥ 7:1; keyword ≠ function ≠ type ≠ string ≠ number ≠ comment; added/removed lines wash sage/rose | rule | `Light and Codegraff Dark split dusty syntax roles at 4.5:1 on the code surface` |
| HL-4 | Renders the workspace zig and diff fences | Token spans match the catalog; `+`/`-` rows take sage/rose washes, headers do not | UI tree | `transcript markdown: a zig fence paints distinct tokens and a diff fence washes added and removed lines` |
