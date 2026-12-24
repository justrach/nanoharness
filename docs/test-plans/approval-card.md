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

## What a second breaker added

| Id | What the person does | What must then be true | Layer | Test |
|---|---|---|---|---|
| AP-4 | Presses, opens other chats and gets replies in every order | Nothing is answered that nobody pressed | state | `no order of presses, chats and replies answers what nobody pressed` |
| AP-5 | Holds either button while the request changes | No request but its own is answered | UI pointer | `a press held on either button answers no request but its own` |
| AP-7 | Presses Return again within half a second of a button, or holds it down | The draft isn't sent. After a click, a letter or half a second it is | UI keyboard | `a second Return anywhere in the half second, or one held down, doesn't send the draft`, `Return sends the draft at once after a click, a letter, or half a second`, `Return sends the draft at once after a button is clicked or pressed for the person`, `Return still down from opening a chat doesn't send the words waiting in it` |
| AP-7 | Has Return set to start a new line, then presses it twice on a button, or holds it down | One answer, and no lines are added to the draft. Once let go and held down in the message box, it adds lines | UI keyboard | `Return pressed twice, or held, doesn't add lines to the draft`, `Return still down from a button adds no lines, and pressed on purpose it does` |
| AP-9 | Answers in either pane of a split | Only that pane comes forward | state | `only the pane that was answered comes forward, whichever it is` |
| AP-10 | Deletes the open chat, or another one | The tab beside it shows with its own card. Another chat's end changes nothing here | state | `deleting the open chat shows the tab beside it with its own card`, `deleting another chat leaves the open one as it is` |
| AP-10 | Deletes the open chat with a prompt typed in a new chat beside it, or under it in the same tab | The prompt is in the message box, as after closing the tab | state | `a new chat's prompt is still there after the chat beside it is deleted`, `words typed in a new chat come back when the chat beside or over them is deleted` |
| AP-10 | Deletes the chat in front in a split of two or three panes, in a tab behind this one, among a pane's own tabs, or open in two places | Only that chat's pane or tab closes. The chat beside it is on screen with its card, its draft and the keyboard. The tab on screen doesn't change when the deleted chat was in another | state | `deleting a chat in a split leaves the chat beside it on screen`, `deleting the chat in the middle of three panes keeps the other two and their words`, `deleting a chat in a tab behind this one leaves the chat beside it there`, `a chat open in two places leaves both when it is deleted`, `deleting the chat in front of a pane's own tabs shows the tab beside it`, `deleting the chat in front of a lone pane's own tabs shows the tab beside it`, `deleting a chat keeps the pane beside it, whether a chat is there or only words` |
| AP-11 | Answers in both panes of a split, and the pane that isn't in front is refused, before or after its answer is acknowledged | That card comes back and says why. An ordinary question says why once its chat is in front again, never in the other chat | failure | `a refused answer brings its card back though the other pane's was answered next`, `a refusal that comes before its answer is acknowledged still opens the card, in either pane`, `a question whose answer was refused behind another pane says why once it is in front`, `what a queue last said is kept for a few chats, and not for a deleted one` |
| AP-12 | Gets text with characters that hide some of it, in the command, in who asks, or in a request that can't be read | Every one is written out, and nothing else is | security | `every character that hides text or breaks a line is written out, and only those`, `who asks, and a request that can't be read, hide nothing either` |
| AP-12 | Gets a JSON request that leaves something out, or one that names a path and "*" | The first is shown as sent. The second says both, in the order they were sent, and "*" alone names nothing | security | `a JSON request that leaves something out is shown as sent`, `a request for everything and one more thing says everything`, `a star is said where it was sent, and names nothing when it is alone` |
| AP-13 | Scrolls a long command, at every width a pane can have | The number of lines out of sight is right, and it and both buttons have room of their own | UI geometry | `the card counts the lines that are out of sight, as it scrolls too`, `at every width the count and both buttons have room of their own`, `a tall command leaves the chat its room under the bars of its pane` |
| AP-13 | Gets a command with a stretch of Hebrew or Arabic in it, short or long | Every line is inside the card, as wide as its words, and none is broken into scraps | security | `a command with text from right to left is all inside its card`, `each line of a wrapped command is as wide as its words`, `a few words from right to left don't break a command into scraps`; in the toolkit, `text from right to left breaks into lines that are drawn inside the width` and `only a line that turns is broken by the typesetter` (`nanoui/src/ui/tests_wrap.zig`) |
| AP-13 | Leaves a long command on screen | Breaking it into lines keeps no memory | cost | `breaking a command into lines keeps no memory` |
| Q-1 | Deletes a chat in a split, then opens another chat that asks a question | The question and the message box show at once | state | `after deleting a chat in a split the next chat's question shows`, `after deleting the chat beside a blank pane the next chat's question shows` |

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

Two breakers who had not seen the change being built went at it one after the
other. The second ran 105 mutants, the first one's among them, in
`view_approval.zig`, `app_question.zig`, `question_outcome.zig`,
`question_drafts.zig`, `view_chat_menu.zig` and the lines that place the card:
104 were killed. The last changes nothing anyone could tell. Seven had
survived until the breakers wrote the tests for them that are in their tables.

Another 24 were run in the fixes for what the second breaker found, in
`app.zig`, `app_question.zig`, `app_progress.zig`, `question_drafts.zig`,
`tabs.zig` and `view_composer.zig`. All were killed, four of them only once
three tests were added for them.

The attacks found eighteen defects, each a row above. Seventeen are fixed in
the same change: characters that disguise a command, blank lines that hide its
end, a held press that answers the next request, a second Return that sends
the draft or adds lines to it, requests that didn't say all they were about,
refusals nobody heard of, a card left by a deleted chat, a split that closed
with one of its chats, a prompt lost with the chat beside it, a question that
stayed hidden after that, buttons cut off in the narrowest pane, a command
drawn past the edge of its card, and a second-long pause for a long one-line
command.

## Left open

- Two approvals open at once in one chat show one card, the newest, as
  questions do.
- When the open chat is deleted on another computer its card stays. A list of
  chats can arrive short after a reconnect, and closing the open chat for that
  would be worse.

## Running them

From `apps/nano`, one build at a time:

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter="ux approval"
../../scripts/heavy-build.sh zig build test -Dtest-filter="question"
```
