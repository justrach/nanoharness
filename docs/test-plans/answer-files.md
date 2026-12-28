# Files for individual answers

Use the desktop question panel with two synthetic questions and committed file references. The host is simulated in memory. No file from a real project is uploaded.

| Id | Action | Expected result | Layer | Test |
| --- | --- | --- | --- | --- |
| AF-1 | Attach ink.txt to the first answer and grid.txt to the next. Go Back and Next. | The second page starts empty. Each page then displays only its own file. | NanoUI | `answer files follow Back and Next in the question panel` |
| AF-2 | Submit the two answers. | Each question ID receives its text and exactly one copy of its own file. The draft underneath returns. | Command | `answer files travel once with their own question ID` |
| AF-3 | Reject the command at the host. | Both pages recover the correct text and file for retry. | Recovery | `answer files return to their original pages after host rejection` |
| AF-4 | Finish the same questions over a draft that has draft.txt attached. | The draft file stays out of the answer command and remains available after submission. | Isolation | `answer files stay separate from the original unsent draft` |

From `apps/nano`, run `../../scripts/heavy-build.sh zig build test -Dtest-filter="answer files"`. Set `NANO_QUESTION_SNAP_DIR` to an existing output directory for the panel screenshots. The synthetic fixtures use only made-up paths.
