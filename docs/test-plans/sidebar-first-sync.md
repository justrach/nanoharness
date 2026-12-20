# Sidebar before the first chat snapshot

Use synthetic chats with all projects and dates visible. Exercise both **In one list** and **By status** in the real desktop view.

| ID | User action | Expected result | Layer | Test |
|---|---|---|---|---|
| FS-1 | Open an empty local workspace, then switch to a synced account before its first snapshot | Only the synced sidebar shows “Loading sessions…”. Neither shows “No sessions yet” or “Send a message to start.” | UI tree | `sidebar first sync: only a synced account waiting for rows shows loading` |
| FS-2 | Receive a chat while the initial sync is still pending | The chat title replaces loading. No empty label or start cue appears. | UI tree | Same as FS-1 |
| FS-3 | Finish sync with an authoritative empty list | “No sessions yet” and “Send a message to start.” appear without loading. | UI tree | Same as FS-1 |
| FS-4 | Compare the pending and confirmed-empty sidebar in normal and fullscreen windows | Inspect the transition in Codegraff Light and Dark. The sidebar stays visible, with no clipping or overlap. | Offscreen | `scenes/sidebar-first-sync.json` |
| FS-5 | Sign in to the provider but not the workspace | Local-only guidance directs the user to Settings → Account and clears in a synced workspace. | UI tree | `sidebar first sync: a provider login alone explains where to sync` |
| FS-6 | Start browser sign-in | The workspace stays local until the replacement engine reports its scope. | RPC handler | `sidebar first sync: starting browser sign-in cannot change workspace scope` |
| FS-7 | Complete sign-in from local and relaunch the engine on the same port | The registry delivers a synthetic project and its chat from another Mac through the sidebar watches. | Engine + loopback | `signing_in_from_a_local_runtime_stops_it_so_a_synced_engine_can_start` |
| FS-8 | Reconnect to a synced workspace after the local engine confirmed an empty list | Show “Loading sessions…” instead of local guidance or the start cue until the new `WatchChats` reply confirms the list is empty. | UI tree + RPC | `sidebar first sync: reconnect waits for a fresh snapshot after an empty local list` |

Mutation pass: 2 tried, 2 killed, 0 surviving. FS-1 caught removal of the synced-scope check. Dropping `awaiting_chat_snapshot` initially survived; FS-8 caught it by delaying the new snapshot while `chats_synced` was already true.

Run the scene once per theme (`dark: false` and `dark: true`) with separate output directories. It also runs on the original renderer, where the pending list is blank. The synthetic link marks the chat list complete in `snap.zig`; without a workspace locator it cannot open a conversation.
