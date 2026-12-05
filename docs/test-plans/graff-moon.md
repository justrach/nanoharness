# Graff Moon

Opt-in dark theme. New installs still use Codegraff Light and Dark.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| GM-1 | Opens the bundled catalog | `graff-moon` is a dark variant named Graff Moon; defaults stay `codegraff-light` / `codegraff-dark` | rule | `Graff Moon is an opt-in dark theme and is not the default` |
| GM-2 | Reads Graff Moon's roles | Grounds, text, muted, accent, danger and success match the authored tokens; Codegraff Dark's gold accent is unchanged | rule | `Graff Moon is an opt-in dark theme and is not the default` |
| GM-3 | Measures contrast | Text on background ≈ 12.57:1, muted ≈ 7.17:1, chip text on raised ≈ 10.88:1 | rule | `Graff Moon is an opt-in dark theme and is not the default` |
| GM-4 | Renders inline code in Codegraff Light or Dark | Accent on the accent wash | rule | `inline code is accent on the accent wash and list markers are accent; task boxes muted and success` |
| GM-5 | Renders inline code in Graff Moon | Body text on the raised surface, not the dusty blue accent | rule | `Graff Moon inline code is body text on the raised surface, not the accent` |
| GM-6 | Opens Settings → Appearance → Dark theme | Graff Moon is in the dark list; light themes are not | UI tree | `Settings › Appearance: the dark theme's picker lists the dark themes, and picking one repaints the window` |
| GM-7 | Picks Graff Moon | Dark id becomes `graff-moon`, light stays Codegraff Light, chips use raised + text | UI tree | `picking Graff Moon from the dark menu leaves the default light theme and Codegraff Dark unselected` |
| GM-8 | Snaps the synthetic workspace | Sidebar, chat with chips, composer | scene | `scenes/graff-moon-workspace.json` |
