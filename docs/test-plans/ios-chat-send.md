# iOS chat send latency

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CS-1 | Sends a prompt and a steer in a chat with 512 earlier commands | Each call immediately adds one pending bubble with the submitted text and the new command's message ID. The median time for each operation is under one fifth of a full question history refresh. | SessionStore with a synthetic Loro document | `testRunAndSteerEchoWithoutReadingCommandHistory` |
| CS-2 | Answers a question, sends prompts and steers, then dismisses another question | Each question write appears immediately in order with its pending status. Intervening sends keep the answer intact and meet the same latency budget. | SessionStore with a synthetic Loro document | `testQuestionWritesRefreshImmediatelyAlongsideRunAndSteer` |

Both tests use the real local command path on the main actor with a free document.
The store never starts a connection. Measure seven samples per operation against
the same document. The interval ends when the send call returns, before any host
reply or display refresh. Existing remote control and host outcome tests cover
blocked sends and questions that only the computer can answer.

Mutation pass (1 tried, 1 killed, 0 surviving). CS-1 failed both latency
checks when every command refreshed the entire question history.
