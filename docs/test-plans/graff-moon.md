# Codegraff Dark (Moon plum)

Codegraff Dark is the default dark: Moon's plum with dusty blue send, warm text, gold caret and focus, and tinted blue inline chips. Saved `codegraff-dark` preferences keep working because the id is unchanged. A saved `graff-moon` id aliases to this default; the picker lists one dark Codegraff entry.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CD-1 | Opens the bundled catalog | Defaults stay `codegraff-light` / `codegraff-dark`; no Graff Moon row | rule | `every built-in variant is offered, Codegraff among them` |
| CD-2 | Reads Codegraff Dark | Moon plum, warm text `#eae6df`, blue send `#8693bb`, gold caret `#c9a46e` | rule | `Codegraff Dark is Moon plum with dusty blue send and the default dark` |
| CD-3 | Measures Codegraff Dark contrast | Text ≥ 12:1, muted ≥ 7:1, chip text ≥ 7:1 on the blue wash; selection text ≥ 7:1 | rule | `Codegraff Dark is Moon plum with dusty blue send and the default dark` |
| CD-4 | Resolves a saved `graff-moon` id | `find` and `themeId` return `codegraff-dark` | rule | `a saved graff-moon id aliases to Codegraff Dark` |
| HL-1 | Reads any bundled theme | Selection wash is present; the selected row uses that wash | rule | `every bundled theme has a tinted selection wash and Light's text stays readable on it` |
| CD-5 | Renders inline code in Codegraff Light | Accent on the accent wash | rule | `inline code is accent on the accent wash and list markers are accent; task boxes muted and success` |
| CD-6 | Renders inline code in Codegraff Dark | Blue-family chip text on a blue wash over raised, ≥ 7:1, not body text | rule | `Codegraff Dark inline code is blue-family text on a blue wash over raised, not body text` |
| CD-7 | Opens Settings → Appearance → Dark theme | Codegraff Dark is in the dark list; Graff Moon is not; light themes are not | UI tree | `Settings › Appearance: the dark theme's picker lists the dark themes, and picking one repaints the window` |
| CD-8 | Reloads a saved `graff-moon` selection | Dark id is `codegraff-dark`, light stays Codegraff Light, chips use blue-family text on a blue wash | UI tree | `a saved graff-moon selection aliases to Codegraff Dark` |
| CD-9 | Snaps the default dark | The workspace shows syntax-colored code, a composer selection, and tinted inline chips | scene | `scenes/codegraff-dark-workspace.json` |
| HL-2 | Highlights a `zig` or `diff` fence | Keywords, functions, types, strings, numbers and comments take distinct dusty roles; unknown tags stay plain | rule | `zig and diff fences paint the workspace scene's tokens` |
| HL-3 | Measures Light and Dark syntax on the code surface | Each role ≥ 4.5:1; keyword ≠ function ≠ type ≠ string ≠ number ≠ comment; added/removed lines wash sage/rose | rule | `Light and Codegraff Dark split dusty syntax roles at 4.5:1 on the code surface` |
| HL-4 | Renders the workspace zig and diff fences | Token spans match the catalog; `+`/`-` rows take sage/rose washes, headers do not | UI tree | `transcript markdown: a zig fence paints distinct tokens and a diff fence washes added and removed lines` |
