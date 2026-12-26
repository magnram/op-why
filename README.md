# op-why

See **who** is asking for your 1Password, **what** they want and **why**, before you touch the sensor.

When a coding agent uses the 1Password CLI, the Touch ID prompt only says "Allow Claude to get CLI access". With several
sessions running at once, you cannot tell which one is asking. `op-why` shows a small panel at the top of the screen while
the prompt waits:

![The panel shows the session title, a short reason, the command, and a label that says "Can read secrets"](docs/panel.png)

- The panel shows only while the CLI is waiting, and closes when you answer. There is nothing extra to click.
- It never takes the focus from the 1Password prompt.
- Several requests at once get one panel each.
- A label shows how much the command can do: **Names only**, **Can read secrets**, **Makes changes** or **Deletes**. It comes from
  the command, not from what the caller says.

Here it is above the real prompt, with the panel in Norwegian. The account name is covered:

<img src="docs/prompt.png" width="480" alt="Screenshot: the op-why panel directly above the 1Password Touch ID prompt">

## Install

You need macOS, the [1Password CLI](https://developer.1password.com/docs/cli) and the Xcode command line tools.

```bash
git clone https://github.com/magnram/op-why.git
cd op-why
./install.sh
```

This builds the panel into `~/.local/share/op-why` and puts a wrapper named `op` in `~/.local/bin`. That folder must come
before the real CLI in your `PATH`; the installer tells you if it does not. `./install.sh --uninstall` removes both.

## Tell it why

Without help, the panel turns the command into a sentence, such as "Wants to get «GitHub»." A reason from the caller is better:

```bash
OP_REASON="Needs the staging key to test sign-in." op item get "Staging"
```

For agents, add a line like this to `CLAUDE.md` or `AGENTS.md`:

> Before a 1Password CLI call, set the reason in the same command: `OP_REASON="<one short sentence: what you need and what for>"`.
> Never put a secret in it.

| Setting | What it does |
| --- | --- |
| `OP_REASON` | The sentence under the title |
| `OP_WHY_TITLE` | The title, for agents that `op-why` does not know |
| `OP_WHY_LANG` | `en` or `nb`. You can also write the code in `~/.config/op-why/language` |

In the Claude desktop app, the title of the session and the description of the step are found automatically. They are read from
Claude's own files on your Mac. That format is not documented, so an update can break it. The rest of the panel still works then.

## How it works

`bin/op` starts the panel in the background and then becomes the real CLI with `exec`, so input, output and exit codes are
unchanged. The panel looks up the parent processes, waits 0.8 seconds, and shows itself if the CLI is still running. A request
that is already approved is normally done by then. A slow request can show the panel even when no prompt is open.

## What it does not do

- **It is not a security control.** It cannot approve or stop anything. The reason, the title and the step are the caller's own words,
  and a program can call the real CLI directly to avoid the panel. If something looks wrong, trust the command line and press Cancel.
- **The label is about this one command.** Your approval is wider: 1Password then lets the same terminal session use the CLI until it has been
  idle for 10 minutes.
- It does not read secrets. It hides values after `=` (except for flags that choose what to look up, such as `--fields`), `--session` and `--otp`, and everything after `--`. Other arguments are shown as they are.
- It sends nothing over the network and keeps no log.
- It covers the `op` command only, not browser autofill or the SSH agent.

## Tests

`./test.sh` uses a fake CLI and never calls 1Password. `SKIP_WINDOW=1 ./test.sh` skips the tests that open a window.

## License

MIT. This project is not made by or connected to 1Password or Anthropic.
