# ACP discovery

The fixture uses synthetic Hermes ACP peers with a temporary home and no
credentials. It counts starts of real protocol children, excluding version
checks. Two explicit refreshes must cost twice as many children as reading
both collections from one compatible session. No timing threshold measures speed.

| ID | Caller | Expected | Layer | Test |
| --- | --- | --- | --- | --- |
| AD1 | Open models, then commands | One session serves both, including the early command update. Forced refresh still works. | ACP subprocess | `models_then_commands_share_a_probe` |
| AD2 | Open commands, then models | Same savings in the opposite order. | ACP subprocess | `commands_then_models_share_a_probe` |
| AD3 | Change the account fingerprint after reading commands | Both lists reflect the new account, with one session per account. | ACP subprocess | `account_change_replaces_both_catalogs` |
| AD4 | A live prompt advertises commands, then the user opens its command picker | No competing probe. A different workspace and global model discovery stay separate. The original turn completes once. | ACP subprocess | `foreground_commands_win_only_in_their_workspace` |

Run `scripts/heavy-build.sh cargo test -p harness-adapters --test acp_discovery`.
