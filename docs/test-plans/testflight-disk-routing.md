# TestFlight verification when the local Mac is low on disk

`ruby scripts/test_testflight_routing.rb` runs the workflow's own routing steps with a synthetic `df` and verifier. The 30 GiB reserve is headroom for Xcode, not a claim about an exact build size. These checks do not contact Apple, fill a disk, or dispatch a release.

| Case | Expected | Test (in `TestFlightRoutingTest`) |
|---|---|---|
| Fresh heartbeat; either build volume is below the reserve or unreadable | Queue `xcode-27`, without starting local Xcode | `test_fresh_heartbeat_does_not_override_low_disk_on_either_volume`, `test_unmeasurable_capacity_queues_cloud` |
| Both volumes at the reserve | Use the local Mac | `test_healthy_mac_at_the_reserve_is_still_used` |
| Missing, stale or future heartbeat | Use the hosted Mac | `test_stale_missing_or_future_heartbeat_queues_cloud` |
| Local checkout can't finish, or verification reports disk exhaustion | No local pass; hosted verification must run before upload | `test_disk_exhaustion_during_verification_declines_without_verifying`, `test_hosted_fallback_is_queued_and_upload_needs_a_real_verification` |
| A test fails, an assertion mentions disk exhaustion, or the process is cancelled | Preserve failure; no retry as a disk problem | `test_only_a_real_pass_can_mark_local_verification_complete`, `test_an_assertion_is_not_a_disk_retry_even_when_it_mentions_enospc` |
| Verification succeeds | A verified result, not a successful routing decision, permits the hosted upload; listing certificates is still a non-build operation | `test_hosted_fallback_is_queued_and_upload_needs_a_real_verification` |

On the previous workflow, a fresh heartbeat with a nearly full build volume selected the local runner. Shifting the disk comparison from `<` to `<=` in memory failed the exact-reserve case. The additional assertion case caught a false retry when a failed test only *mentioned* `ENOSPC`. No live TestFlight build, full disk, or certificate change is needed to run these checks.
