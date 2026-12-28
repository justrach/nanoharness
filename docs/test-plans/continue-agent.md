# Continue with another agent

All fixtures use a made-up local project and simulated engine responses. On an open native chat, the user can choose an offered agent and review an editable draft in a separate tab before submitting. The draft includes a link to the source and at most 16 KiB of text, including the link and any headings. Imported conversations remain on Graff.

| ID | Action | Expected result | Layer | Test |
| --- | --- | --- | --- | --- |
| CA-1 | Choose Codex for a Graff conversation, switch tabs and return | Only enabled choices appear with a billing reminder. The destination tab retains the same project and linked context. Source agent and unsent text stay intact. No run or chat creation occurs. | UI and RPC | continue agent opens a linked unsent draft and preserves the original tab |
| CA-2 | Cancel, then open the menu for a Codex or Claude import | Cancel leaves the original text alone. Neither import offers switching away from Graff. | UI and refusal | continue agent cancel and imported chats preserve their original destination |
| CA-3 | Continue after a long reply containing multi-byte text | Draft fits 16 KiB, decodes as UTF-8 and contains the latest request. | Rule through UI | continue agent bounds older context and retains the latest request as UTF-8 |
| CA-4 | Open the menu with only private reasoning | The handoff action is unavailable. No new draft or request is made. | Failure | continue agent never offers an empty or private-only handoff |
| CA-5 | Click the open chat's menu, pick Codex and read its draft | Enabled destinations appear, disabled ones stay hidden and the original request is visible in the editable draft. | Scene | continue-agent.json |

From `apps/nano` run each command separately.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter="continue agent"
../../scripts/heavy-build.sh zig build snap -- scenes/continue-agent.json /tmp/continue-agent
```

Capture the menu and draft in light and dark mode, both windowed and fullscreen. The menu capture precedes the first new control assertion for comparison with the unmodified app.
