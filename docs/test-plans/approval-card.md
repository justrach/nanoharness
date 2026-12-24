# Approvals that don't take the keyboard

An agent asking for permission must not take the keyboard from the person who
is typing. The request is a card above the message box with two buttons,
**Allow** and **Don't allow**. The message box stays as it was.

An approval is a request with exactly one question, headed "Approve tool",
"Approve command", "Approve file change" or "Permission", whose options are
exactly Yes and No, in either order. Every other question keeps its panel:
digits, arrows, free text, several pages, an MCP server proposal with its own
buttons, and the question about a branch that moved.

All chats, commands, paths and replies are made up. The clock is the test's
own. The tests are in `apps/nano/src/tests_ux_approval.zig`, and every name
starts with `ux approval: `, left out below. What a breaker added after the
change was built is in `apps/nano/src/tests_ux_approval_edges.zig`.

| Id | What the person does | What must then be true | Layer | Test |
|---|---|---|---|---|
| AP-0 | An agent sends a request | Only a lone Yes or No under one of the four headers is an approval, whichever comes first. Two questions, another header, other options or an MCP server proposal are not | rule | `only a lone Yes or No under one of four headers is an approval` |
| AP-1 | Is typing when an approval arrives, from each kind of agent | The text, the caret and the keyboard stay in the message box, and the next letters land there | UI | `typing goes on when an approval arrives` |
| AP-1 | Is typing in the middle of the text | The caret stays where it was | UI | `the caret stays in the middle of the text` |
| AP-2 | Presses 1, 2, y, n, Space, an arrow, Escape or Return in the message box, empty or not, for both orders of the options | No answer is sent and the card stays. Digits and letters are typed | UI | `no key in the message box answers it` |
| AP-3 | Finishes the message and presses Return | It goes to the queue once, the box empties, nothing is answered and the card stays | UI | `Return queues the message once and leaves the card` |
| AP-4 | Presses **Allow** or **Don't allow**, for each kind of request | One answer, "Yes" or "No", for that request in that chat. The draft stays | UI | `Allow answers Yes once and Don't allow answers No once` |
| AP-4 | Looks at the card with a message queued | The card, the queue and the message box are in that order. The card says what is asked and has no answer box, page buttons or old panel buttons | UI | `the card sits above the queue and the message box and has no answer box` |
| AP-5 | Clicks a button, or presses it with assistive technology, a tenth and three tenths of a second after the card appears, then after 0.7 seconds | The early presses do nothing. The late one answers | UI | `the buttons wait half a second before they work` |
| AP-5 | Clicks as a second approval takes the first one's place | The second one waits half a second of its own | UI | `a second approval waits half a second of its own` |
| AP-5 | Holds the pointer down on a button before the half second is up and lets go after it | Nothing is answered | UI | `a press that began before the buttons work doesn't answer` |
| AP-6 | Clicks **Allow** twice, or **Allow** and then **Don't allow**, before the engine replies | One answer, "Yes" | UI | `two quick clicks send one answer` |
| AP-7 | Presses Tab from the message box, then Return or Space on a button | The button is pressed once and the draft isn't sent. Each button is at least 32 by 32 pt, and its name begins with its words and includes the command or path | UI | `Tab reaches both buttons, and Return or Space presses one` |
| AP-7 | Answers with a button that has the keyboard, then types | The letters land in the message box, the first one included | UI | `after an answer the next letters land in the message box` |
| AP-8 | Has the keyboard in the side panel when the approval arrives | The card shows and works, the panel keeps the keyboard until then, and the draft stays | state | `the card works while a side panel has the keyboard` |
| AP-8 | Opens and closes Settings | The card is back and works, and the draft stays | state | `the card is back after Settings closes` |
| AP-9 | Opens another chat, then comes back | The other chat has no card. The first chat's card is back and answers for it | state | `another chat doesn't show the card and coming back does` |
| AP-9 | Has two chats in a split, each asking, and presses a button in the pane without the keyboard, one after the other | Each pane holds its own card. One press answers at once, for the chat whose card was pressed, and brings that pane forward | state | `in a split each pane shows its own card and answers its own chat` |
| AP-10 | Presses Stop with the card up, whether the chat is marked as working or as waiting | The turn is stopped once and nothing is answered | UI | `Stop still ends the turn while the card is up` |
| AP-10 | Watches the request be withdrawn, or the turn finish or be cut short | The card goes, the draft and the keyboard stay | state | `the card goes away when the request or the turn ends` |
| AP-11 | Presses **Allow** while the device is offline | The card stays, says the answer didn't go, and can be pressed again. The draft stays | failure | `an answer that can't be sent leaves the card and says so` |
| AP-11 | Presses **Allow** and the agent's device refuses the answer | The same | failure | `an answer the agent refuses leaves the card and says so` |
| AP-12 | Gets a request sent as JSON, with the old or the new field names, one path or several, or a kind not seen before | A plain sentence with no JSON in it, and every command or path it is about. The patterns offered for always allowing are not shown as the request | rule | `a request sent as JSON reads as a sentence and what it is about` |
| AP-12 | Gets a request that can't be read | The whole text as sent. A long one scrolls, and the card says how many lines are out of sight | rule, UI | `a request it can't read is shown whole, as it was sent` |
| AP-12 | Gets a request in the words each adapter writes, some around a command that holds the same words | Who wants what, and the whole command or path. With nothing to set apart, the words as sent | rule | `every adapter's sentence splits into who wants what and the whole command` |
| AP-12 | Looks at the card for such a request | The path or command is there. No braces or request numbers anywhere, the buttons' names included | UI | `the card shows a sentence and the path, never JSON` |
| AP-13 | Gets one very long line, or a hundred short ones, in a 960 by 680 window, with and without eight queued messages | At least three lines of the command are in view. The card, both buttons and the message box are inside the window, in that order, and the buttons work | UI | `a long command stays readable and the message box stays on screen` |
| AP-13 | Has a tall, a short or a tiny pane | The command may take ten lines, less where that keeps the chat in view, three at least, or what a tiny pane has | rule | `the command keeps three lines, or what the pane has` (`view_approval.zig`) |
| AP-1, AP-4 | Types "1 more thing" while the card is up, in a window and in fullscreen, light and dark | The card shows the command, **Allow** and **Don't allow**, and the words are in the message box | scene | `apps/nano/scenes/approval-card.json`, `approval-card-dark.json` |
| Q-1 | With a question hidden by the side panel, presses an empty part of the chat, its text, or the row that says it is waiting | The question is back | UI | `pressing the chat brings back a question a side panel hid` |
| Q-1 | The same in a split | The question is back | UI | `pressing the chat in a split brings back a question a side panel hid` |
| Q-1 | Closes the panel with its shortcut, closes its last tab, or closes Files | The question is back | UI | `closing the side panel brings back the question it hid` |
| Q-2 | Presses **Stop turn** on a question | The turn is ended once. Nothing is called "Cancel question" | UI | `the button that ends the turn says Stop turn` |
| Q-2 | Reads any message about ending the turn | It doesn't use the button's old name | rule | `no message about ending the turn uses the button's old name` |
| Q-2 | Presses Escape on a question nobody has touched, then picks an answer and presses Escape twice | Nothing happens. The pick is cleared, and the last Escape does nothing | UI | `Escape on a question nobody has touched does nothing` |

## What the breaker added

| Id | What the person does | What must then be true | Layer | Test |
|---|---|---|---|---|
| AP-5 | Comes back from Settings, or opens another chat whose request has the same id | The buttons wait half a second again | UI | `coming back from Settings starts the half second again`, `another chat's card waits half a second though its request has the same id` |
| AP-5 | Holds a button while the next request takes the card's place, then lets go | Neither request is answered | UI pointer | `a press held while the next request takes the card's place answers neither` |
| AP-5 | Leaves the window alone | It is drawn again when the buttons start to work | UI | `a card that comes up asks to be drawn again when its buttons work` |
| AP-7 | Presses Return twice on a button that has the keyboard | One answer, and the draft isn't sent | UI keyboard | `Return pressed twice on a button doesn't send the draft` |
| AP-7 | Answers with **Don't allow**, or sees a new request, with a button that has the keyboard | The message box has the keyboard, unless it isn't on screen | UI keyboard | `Don't allow gives the keyboard back too, and so does a new request`, `a card that goes while the message box is out of sight doesn't call for it` |
| AP-7 | Uses a screen reader | A button's name is one line of a sensible length | UI | `a button's name is one short line` |
| AP-9 | Answers the other pane's card with assistive technology | That pane comes forward, as with a click, so a refusal can be said | state | `assistive technology brings the answered pane forward as a click does` |
| AP-10 | Deletes the open chat while its card is up | The card goes with the chat | state | `the card goes when its chat is deleted` |
| AP-11 | Answers, and the agent takes its time, never replies, refuses, or the connection goes | One answer is sent. The card stays away while the agent takes it, comes back when it failed, and says why, on its own card only | failure | `once answered the card stays away while the agent takes the answer`, `a request being answered can't be answered again`, `no reply in thirty seconds brings the card back and says so`, `each way an answer can fail has its own words`, `a failed answer is said on its own card in a split, and only there`, `an answer pressed with no connection comes back at once and says so`, `a connection lost on the way brings the card back`, `the chat is archived or deleted while its answer is on the way`, `a long reason is cut between two characters and still said`, `a long error is cut, and forgotten once the request is answered elsewhere` |
| AP-12 | Gets a command with characters that hide or reorder it | They are written out as `\u{202E}`. Text that runs from right to left by itself is left alone | security | `characters that hide or reorder a command are shown for what they are` |
| AP-12 | Gets a request of a kind with a long or unusual name, or one that names nothing | The kind is named. A request that names nothing it should is shown as sent, and "*" is not shown as something to judge it by | rule | `a kind of request with a long or unusual name is still named`, `a request that names nothing it is about is shown as sent`, `a request says who asks and what for` |
| AP-13 | Gets a command whose end is below thirty blank lines | The card says in words how many more lines there are | security | `blank lines don't hide the rest of a command` |
| AP-13 | Gets a second long command after scrolling the first | It starts at its first line, can be selected, and fades only while there is more | UI | `a new command starts at its first line`, `the command can be selected, and its foot fades only when there is more` |
| AP-13 | Has the narrowest pane, or a message queued | Both buttons are inside the card, and the chat stays in view | UI geometry | `both buttons stay inside the card in the narrowest pane`, `the card leaves room over the message box, and the chat in view` |
| AP-13 | Gets 25 KB on one line | Drawing it takes about as long as the same words on many lines | cost | `a long command on one line costs about what it does on many` |
| AP-12 | Looks at the chat | The request isn't there a second time | UI | `the chat doesn't repeat the request the card shows` |

## Guards

These pass before the change and must go on passing.

| Id | What the person does | What must then be true | Layer | Test |
|---|---|---|---|---|
| G-1 | Answers a Yes or No question under another header with a digit, or in their own words | The panel is today's, with no card, and the answer goes once | UI | `an ordinary Yes or No question still answers from the keyboard` |
| G-2 | Uses questions with several pages, choices, attachments and splits | As now | UI | the tests that start `question surface` and `question focus` |
| G-3 | Answers an MCP server proposal | As now | UI | the tests that start `mcp propose card` |

## Tests whose words changed

Q-2 renames a button and changes what Escape does, so the tests that looked for
"Cancel question" now look for "Stop turn". One test, whose last step was that
Escape dismisses an untouched question, now says that Escape leaves it alone
and that **Stop turn** ends the turn. No other assertion changed.

## Mutation result

A breaker who had not seen the change being built tried 61 mutants, one at a
time, in `view_approval.zig`, `app_question.zig`, `question_outcome.zig`,
`question_drafts.zig` and the lines that place the card. The tests above the
breaker's killed 27 of them, and the breaker's first ones 30 more. One of the other four
changes nothing anyone could tell. For the last three it wrote more tests,
which are in its table.

The breaker's attack found ten defects, each a row above and fixed in the same
change: characters that disguise a command, blank lines that hide its end, a
held press that answers the next request, a second Return that sends the
draft, two kinds of request that didn't say what they were about, a refusal
nobody heard of after answering with assistive technology, a card left by a
deleted chat, buttons cut off in the narrowest pane, and a second-long pause
for a long one-line command.

## Left open

- Two approvals open at once in one chat show one card, the newest, as
  questions do.

## Running them

From `apps/nano`, one build at a time:

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter="ux approval"
../../scripts/heavy-build.sh zig build test -Dtest-filter="question"
```
