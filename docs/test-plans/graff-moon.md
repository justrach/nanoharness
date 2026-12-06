# Graff Moon and Codegraff Dark

Codegraff Dark is the default dark: Moon's plum with Light's gold accent (pairing variant A). Saved `codegraff-dark` preferences keep working because the id is unchanged. Graff Moon stays selectable as pairing variant B: the same plum, dusty blue send, warm off-white text, gold caret and focus only.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| GM-1 | Opens the bundled catalog | `graff-moon` is a dark variant named Graff Moon; defaults stay `codegraff-light` / `codegraff-dark` | rule | `Graff Moon is an opt-in dark theme and is not the default` |
| GM-2 | Reads Graff Moon's roles | Moon plum grounds, warm text `#eae6df`, blue accent, gold caret | rule | `Graff Moon is an opt-in dark theme and is not the default` |
| GM-3 | Measures Graff Moon contrast | Text ≥ 12:1, muted ≥ 7:1, chip text ≥ 7:1 on the blue wash; selection text ≥ 7:1 | rule | `Graff Moon is an opt-in dark theme and is not the default` |
| CD-1 | Reads Codegraff Dark | Moon plum + gold `#c9a46e`; still the default dark id | rule | `Codegraff Dark is Light's night pair and the default dark` |
| CD-2 | Measures Codegraff Dark contrast | Text ≥ 12:1, muted ≥ 7:1, chip text ≥ 7:1 on the gold wash; selection text ≥ 7:1 | rule | `Codegraff Dark is Light's night pair and the default dark` |
| HL-1 | Reads any bundled theme | Selection wash is present; the selected row uses that wash | rule | `every bundled theme has a tinted selection wash and Light's text stays readable on it` |
| GM-4 | Renders inline code in Codegraff Light | Accent on the accent wash | rule | `inline code is accent on the accent wash and list markers are accent; task boxes muted and success` |
| GM-5 | Renders inline code in Graff Moon | Blue-family chip text on a blue wash over raised, ≥ 7:1, not body text | rule | `Graff Moon inline code is blue-family text on a blue wash over raised, not body text` |
| CD-3 | Renders inline code in Codegraff Dark | Gold-family chip text on a gold wash over raised, ≥ 7:1, not body text | rule | `Codegraff Dark inline code is gold-family text on a gold wash over raised, not body text` |
| GM-6 | Opens Settings → Appearance → Dark theme | Graff Moon is in the dark list; light themes are not | UI tree | `Settings › Appearance: the dark theme's picker lists the dark themes, and picking one repaints the window` |
| GM-7 | Picks Graff Moon | Dark id becomes `graff-moon`, light stays Codegraff Light, chips use blue-family text on a blue wash | UI tree | `picking Graff Moon from the dark menu leaves the default light theme and Codegraff Dark unselected` |
| GM-8 | Snaps Light, variant A, and variant B | Same workspace; each shows syntax-colored code and a composer selection | scene | `scenes/codegraff-light-workspace.json`, `scenes/codegraff-dark-workspace.json`, `scenes/graff-moon-workspace.json` |
| HL-2 | Highlights a `zig` or `diff` fence | Keywords, functions, types, strings, numbers and comments take distinct dusty roles; unknown tags stay plain | rule | `zig and diff fences paint the workspace scene's tokens` |
| HL-3 | Measures Light, A and B syntax on the code surface | Each role ≥ 4.5:1; keyword ≠ function ≠ type ≠ string ≠ number ≠ comment; added/removed lines wash sage/rose | rule | `Light, variant A and variant B split dusty syntax roles at 4.5:1 on the code surface` |
| HL-4 | Renders the workspace zig and diff fences | Token spans match the catalog; `+`/`-` rows take sage/rose washes, headers do not | UI tree | `transcript markdown: a zig fence paints distinct tokens and a diff fence washes added and removed lines` |
