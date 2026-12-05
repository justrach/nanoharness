# Graff Moon and Codegraff Dark

Graff Moon is an opt-in cool dark theme. Codegraff Dark is the default dark: Light's night pair. Saved `codegraff-dark` preferences keep working because the id is unchanged.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| GM-1 | Opens the bundled catalog | `graff-moon` is a dark variant named Graff Moon; defaults stay `codegraff-light` / `codegraff-dark` | rule | `Graff Moon is an opt-in dark theme and is not the default` |
| GM-2 | Reads Graff Moon's roles | Grounds, text, muted, accent, danger and success match the authored tokens | rule | `Graff Moon is an opt-in dark theme and is not the default` |
| GM-3 | Measures Graff Moon contrast | Text on background ≈ 12.57:1, muted ≈ 7.17:1, chip text on raised ≈ 10.88:1; selection text ≥ 7:1 | rule | `Graff Moon is an opt-in dark theme and is not the default` |
| CD-1 | Reads Codegraff Dark | Night pair of Light: `#27221a` paper, `#f2f0eb` cream, dusty gold `#b49d7e`; still the default dark id | rule | `Codegraff Dark is Light's night pair and the default dark` |
| CD-2 | Measures Codegraff Dark contrast | Text ≥ 12:1, muted ≥ 7:1, chip text ≥ 10:1; selection text ≥ 7:1 | rule | `Codegraff Dark is Light's night pair and the default dark` |
| GM-4 | Renders inline code in Codegraff Light | Accent on the accent wash | rule | `inline code is accent on the accent wash and list markers are accent; task boxes muted and success` |
| GM-5 | Renders inline code in Graff Moon | Body text on the raised surface, not the dusty blue accent | rule | `Graff Moon inline code is body text on the raised surface, not the accent` |
| CD-3 | Renders inline code in Codegraff Dark | Body text on the raised surface, not the dusty gold accent | rule | `Codegraff Dark inline code is body text on the raised surface, not the accent` |
| GM-6 | Opens Settings → Appearance → Dark theme | Graff Moon is in the dark list; light themes are not | UI tree | `Settings › Appearance: the dark theme's picker lists the dark themes, and picking one repaints the window` |
| GM-7 | Picks Graff Moon | Dark id becomes `graff-moon`, light stays Codegraff Light, chips use raised + text | UI tree | `picking Graff Moon from the dark menu leaves the default light theme and Codegraff Dark unselected` |
| GM-8 | Snaps the synthetic workspace | Sidebar, chat with chips, composer | scene | `scenes/graff-moon-workspace.json` |
| CD-4 | Snaps Codegraff Light, Dark, and Dark with a selection | Same workspace in each; Dark selection shows a tinted wash over body text and syntax in the code fence | scene | `scenes/codegraff-light-workspace.json`, `scenes/codegraff-dark-workspace.json`, `scenes/codegraff-dark-selection.json` |
