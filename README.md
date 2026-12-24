# T3 Now

A small macOS menu bar app that shows what your [T3 Code](https://github.com/pingdotgg/t3code) threads are doing, without keeping T3 Code on screen.

> **Unofficial.** This is an independent project. It is not affiliated with, endorsed by, or maintained by T3 Tools, Inc.

<img src="docs/screenshot.png" width="340" alt="The list, with sections for threads waiting for you, threads working now, and threads you recently talked to">

The menu bar shows a bolt with the number of threads working. When a thread needs you, it turns into a bubble with the number waiting. Click it for the list, and click a thread to open it in T3 Code.

- **Waiting for you:** threads with a pending question or approval, plus threads whose last reply ends with a question. Right-click one of those to hide it.
- **Working now:** every running thread in one flat list, including pinned and grouped threads and subagents. Queued threads and threads waiting for a background task are labelled.
- **Recently talked to:** the threads you wrote in yourself during the last 30 days. Messages agents send each other don't count.

**WHY AREN'T YOU WORKING?** is a button for threads that closed one case and forgot the rest. It looks at threads that stopped by themselves in the last week, has Claude pick those that still have work of their own, and sends each a message asking it to go on, five at most. Threads whose provider has no quota left are skipped, and so are threads you stopped, settled or snoozed. It needs [Claude Code](https://claude.com/claude-code), and uses some of your subscription: a little for the check, and whatever the threads then do.

**YOU HAVE A MANDATE** is a button for threads that wait for you to choose something they could decide themselves. Claude picks them in the same way, five at most, and each gets a message telling it to decide and carry on. That includes questions open in T3 Code, but never approvals. It skips questions only you can answer, questions you have hidden, and anything about money, deleting, publishing or contacting others. The message also tells the thread to keep asking you about those.

**Hyper + T** (⌃⌥⇧⌘T) opens and closes the list from anywhere.

Right-click the icon for **Show as Window**, the shortcut, **Start at Login** and **Quit**.

## Why

With many threads in groups and pins, it is hard to see at a glance which ones are working. T3 Code's Working section leaves out grouped and pinned threads, and a thread that ends with a plain-text question shows as done. This is a sketch of what one flat overview could look like.

## Install

Needs macOS 14 or later and the T3 Code desktop app. Building needs Apple's command line tools (`xcode-select --install`).

```sh
git clone https://github.com/Mahognes/t3-now.git
cd t3-now
./build.sh install
```

This builds the app, puts it in `~/Applications` and starts it.

There is also a ready-made app for Apple silicon and Intel under [Releases](https://github.com/Mahognes/t3-now/releases). It is not notarized by Apple, so macOS blocks it the first time. To allow it, open **System Settings → Privacy & Security** and choose **Open Anyway**.

## How it works

The app reads `~/.t3/userdata/statev2.sqlite` through a read-only connection. It never writes to T3 Code's data, and makes no network requests unless you press one of the two buttons. A button sends the title, first and last message, and end of the last reply (or the open question) of up to 30 stopped threads to Claude through your own `claude` command, and messages threads with T3 Code's `t3 thread send`. Threads open through `t3code://threads/<environment>/<thread>` links.

Every two seconds it checks `PRAGMA data_version`, and runs its queries only if T3 Code has written something. The heavier "recently talked to" query runs only while the list is open.

| File | Contents |
| --- | --- |
| `Sources/Store.swift` | The SQL queries and the rule for spotting a closing question |
| `Sources/Wake.swift` | The two buttons: which threads to message, and the messages |
| `Sources/Model.swift` | Polling and state |
| `Sources/Views.swift` | The list |
| `Sources/main.swift` | Menu bar item, drop-down and window |

`./build.sh test` runs the tests. Running the app's binary with `--list` prints what it sees, `--wake-check` and `--mandate-check` print which threads each button would message without sending anything, and `--demo` shows made-up threads.

## Limits

- The database is internal to T3 Code, so an update can break this app. It says so in the list if a query stops working. Built against T3 Code Nightly, December 2026.
- It only shows threads on this Mac, not on linked machines.
- Closing questions are found by looking for a question mark near the end of the last reply, so it can miss some and include others that need no answer.
- If your data is not in `~/.t3`, run `defaults write io.github.mahognes.t3now t3Home /path/to/home` and restart the app.

The app is in English, or Norwegian if that is your Mac's language.

[MIT license](LICENSE).
