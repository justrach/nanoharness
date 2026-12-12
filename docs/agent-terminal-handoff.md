# Local agent terminal handoff

In a supported local Graff chat on macOS or Linux, the `harness` MCP server
advertises `request_terminal_handoff`. Agents should request this **before**
starting an interactive command, instead of opening a separate terminal. It
proposes an absolute executable and literal arguments for the chat's project
checkout. It does not run anything until someone in CodeGraff reviews the exact
arguments and clicks **Run in terminal**. Requests expire after five minutes.

The chat's terminal dock displays output and accepts keystrokes for that PTY.
For a known, line-oriented prompt, the tool may include a literal `prompt`
marker. CodeGraff shows **Waiting for input** after it sees that marker once, and
returns to **Running** after a submitted line, Ctrl+C, or Ctrl+D. Without a
marker, the dock shows **Running** until the process exits; it does not guess
whether an arbitrary program is blocked on input. Successful exit is **Done**;
a nonzero exit is **Failed**. The program controls terminal echo. Do not put
credentials in the tool arguments, prompt marker, or chat. Terminal I/O stays
on this device; the tool gets no attach ID, output, or answers.

This tool is not offered to other adapters, cloud sandboxes, restricted Graff
runs, or Graff runs started with an agent-managed worktree directive. The host
also refuses a missing, archived, remote, or mismatched project checkout. CodeGraff
cannot identify or return to an already-open macOS Terminal session through
this tool. If a command was started externally, return to the original app
and session yourself; requesting a CodeGraff handoff would start a **new** process.
