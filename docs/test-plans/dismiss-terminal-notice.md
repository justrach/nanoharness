# View output, hide the terminal or dismiss a finished run

All runs and prompts are synthetic. Dismissal applies to the finished run in
the current app session. It leaves the terminal and its output available.

| ID | Action | Expected result | Layer | Test |
|---|---|---|---|---|
| TN-1 | Inspect a pending agent terminal request | Review stays available with no dismiss control. | UI | `agent terminal handoff is reviewed and uses only the local PTY dock` |
| TN-2 | With two finished runs, dismiss the failed result on a narrow screen | One accessible button removes the 34 pt strip. The draft and both runs remain. No terminal close is sent. | UI | `agent terminal dismisses only the finished notice and leaves its output available` |
| TN-3 | Switch chats, return and toggle the terminal dock twice | The saved output can be read. Neither the dismissed result nor an older result reappears under the composer. | UI | Same as TN-2 |
| TN-4 | Start another run in the same chat, wait for input and finish it successfully | The running and waiting states cannot be dismissed. The new Done notice can be dismissed. | UI | Same as TN-2 |
| TN-5 | Inspect a failed run at 390 pt | The 34 pt strip shows **Failed** in error ink and **Exit 1**. The command and log stay private until opened. **View output** and × fit together at the right with 32 pt targets. | UI | Same as TN-2 |
| TN-6 | Choose **View output** with another tab selected, hover the tab close and **Hide terminal** controls, then hide the dock | The correct command and log appear. Each tab has its own close control. The hide tooltip includes the terminal shortcut. Hiding keeps the runs and restores the notice. | UI | Same as TN-2 |
| TN-7 | Close the finished agent tab | The tab disappears and exactly one request closes the associated terminal. | UI | Same as TN-1 |
| TN-8 | Open output after a run exits | The dock omits the “Terminal is not accepting input” message and exposes no **Focus terminal input** control to assistive technology. | UI | Same as TN-2 |
| TN-9 | In a 390pt window with four runs, select the first and choose **View output** for the fourth | The fourth log appears and its tab's close button is visible, clear of **Hide terminal**. Clicking it closes the fourth run. | UI | Same as TN-2 |

Run from `apps/nano` with a fresh screenshot directory for each revision.

```sh
mkdir -p /tmp/terminal-notice
NANO_SNAP_DIR=/tmp/terminal-notice ../../scripts/heavy-build.sh zig build test -Dtest-filter="agent terminal"
```

Compare the `notice-*` and `dock-*` images in Codegraff Light and Dark.
Check the full window and fullscreen for a single hairline, consistent inline
status, and trailing actions. The compact images show the closed and expanded
dock and the composer after dismissal.

## Initial dismissal verification

TN-2 failed on the original implementation because there were zero accessible
dismiss buttons. All 29 tests matching `terminal` passed after the change,
including 20 consecutive runs of the compiled tests. A mutation that ignored
`notice_dismissed` failed TN-2 because **Open agent terminal** remained visible.

## Control review

1. Clicking × removes the notice and frees its 34 pt of space.
2. The tooltip and accessible name both say **Dismiss terminal notice**.
3. The strip has one 32 pt dismiss target at the trailing edge.
4. **View output** opens the failed run. **Open agent terminal** remains the
   action while a run is live.
5. The draft, terminal and output survive dismissal. Each run owns its
   dismissal state in memory.
6. The change leaves text selection and copy behavior untouched.
7. The strip renders no Markdown or math.
8. Only failed and successful exits offer dismissal. Ongoing work,
   approval requests and unknown status keep their existing controls.
9. The same control appears at 840 × 620 and fullscreen at 1280 × 800 in
   Codegraff Light and Dark, and at 390 × 640 in Dark.
10. The TN-2 fixture generates every screenshot from the synthetic bookmark check.

## Breaker results

In a scratch copy, the latest-run lookup skipped a dismissed run and
continued looking for older results. TN-2 caught the stale **View output**
action immediately after dismissal. The other 19 focused checks passed.

TN-9 exposed a separate defect. The fourth log opened, but its tab
stayed outside the viewport with its close button at x = 589pt in a
390pt window.
