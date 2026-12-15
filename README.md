# Emacs Agents

A separate Emacs configuration for running many AI coding agents side by side. It is built on [agent-shell](https://github.com/xenodium/agent-shell) (Claude Code through the ACP adapter) and adds a live dashboard, a past-sessions browser, an agent switcher with archiving, and a quiet, vim-style interface.

It runs its own Emacs server (`agents`), so it never touches your main Emacs.

## Screenshots

The dashboard and the agent view are staged with demo content (no real sessions); the code and markdown views are real buffers. They are SVGs written by `lisp/agents-svg.el`, because the macOS build of Emacs cannot export frames.

![The agent dashboard](docs/screenshots/dashboard.svg)

![An agent buffer](docs/screenshots/agent.svg)

![Go with tree-sitter highlighting](docs/screenshots/code.svg)

![Markdown](docs/screenshots/markdown.svg)

To regenerate them, run this in the running session:

```sh
emacsclient -s agents --eval '(load "/path/to/emacs-agents/docs/screenshots.el" nil t)'
```

`agents-svg-export-buffer` also works on any buffer: it takes a buffer, a file, and optional `:beg`, `:end`, `:cols`, `:header` and `:mode-line`.

## Requirements

- Emacs 31 (the config uses `defvar-keymap`, `mode-line-format-right-align`, `buffer-match-p` and other recent features)
- `git` and network access on first launch: every package is installed by elpaca
- `node` with `npx`, which runs the Claude ACP adapter (`@agentclientprotocol/claude-agent-acp`)
- A working `claude` login; no API key is used
- Victor Mono (the font set in `init.el`; change it there if you don't have it)

## Getting started

This repo is a complete Emacs init directory, so it is used with `--init-directory`; nothing is copied into `~/.emacs.d` or `~/.config/emacs`, and your main config is untouched.

- Check the requirements above: `emacs --version` should report 31, and `npx --version` and `claude --version` should work. Run `claude` once to log in if you haven't.
- Clone the repo anywhere.

  ```sh
  git clone git@github.com:meain/emacs-agents.git ~/dev/emacs-agents
  cd ~/dev/emacs-agents
  ```

- Start it with the launcher.

  ```sh
  bin/emacs-agents
  ```

- Wait on the first launch. Elpaca clones and builds every package (agent-shell, evil, vertico, corfu and the rest), which takes a few minutes and needs network. A plain frame can sit there for a while; progress shows in `*elpaca-log*` and `var/launch.log`. When it finishes you land on the dashboard.
- Press `a` in the dashboard to start an agent, pick a project, and type your prompt. `RET` sends it.
- Later launches are fast, and `bin/emacs-agents` reuses the running instance: it opens a new frame on the dashboard instead of a second Emacs.

### Without the launcher

The launcher only wraps this command, so you can run it yourself, for example from an alias:

```sh
emacs --init-directory ~/dev/emacs-agents
```

On macOS, if `emacs` is not on your `PATH`, use `/Applications/Emacs.app/Contents/MacOS/Emacs` instead. The launcher takes the repo location from its own path; set `EMACS_AGENTS_DIR` to override it.

### Talking to the running instance

- `emacsclient -s agents --eval '(agents-dashboard)'` shows the dashboard
- `emacsclient -s agents -c -n` opens another frame
- To stop it, quit Emacs normally (`:qa`) or `emacsclient -s agents --eval '(kill-emacs)'`; agents die with it, but past sessions stay resumable from the sessions browser

### Troubleshooting

- Nothing appears or the frame is blank: read `var/launch.log`, then `*Messages*` and `*elpaca-log*` inside Emacs.
- A package failed to build: delete `elpaca/` and launch again (it reinstalls everything).
- The agent never starts: run `npx -y @agentclientprotocol/claude-agent-acp` in a terminal to see the adapter's own error, and check that `claude` is logged in.
- Autocompletion or evil errors that mention a native-compile trampoline: see "Native compilation" below.

## Layout

- `early-init.el`: frame setup, cache locations under `var/`, native-compilation settings
- `init.el`: elpaca bootstrap, packages, agent-shell settings, mode line, key bindings
- `lisp/agents-dashboard.el`: the live dashboard, switcher, cycling and archiving
- `lisp/agents-sessions.el`: browser for past sessions
- `lisp/agents-svg.el`: exports a buffer, faces included, as an SVG
- `docs/`: the screenshot script (`screenshots.el`), its demo Go file, and the generated SVGs
- `bin/emacs-agents`: launcher
- `var/`, `elpaca/`, `eln-cache/`: generated, not tracked
- `history`, `agent/`, `.agent-shell/`: prompt history and conversation transcripts, not tracked (private)

## Keys

Everything is evil; there is no Emacs-state fallback. The mode line starts with the state letter (`I` insert, `N` normal, `V` visual). `M` is Option.

### Global

- `C-c a` dashboard
- `C-c j` switch agent by name (blocked ones first)
- `C-c n` / `C-c p` next / previous agent, in a stable order
- `C-c x` archive the current agent
- `C-c s` past sessions
- `M-h` `M-j` `M-k` `M-l` move between splits (wraps around)
- `M-v` split right, `M-b` split below; the new window takes focus
- `M-i` imenu: jump to a heading or definition in the buffer
- `M-x agent-shell` start or reuse an agent for the current project; `C-u` forces a new one, `C-u C-u` picks an existing one

### Dashboard

Agents are listed most urgent first: blocked, failed, busy, ready. The keys are also printed at the bottom of the buffer.

- `j` `k` move; `/` `n` `N` search (plain evil)
- `RET` or `o` open the agent (lands on the pending prompt if it is blocked)
- `gb` jump to the next agent that needs you
- `a` new agent in a project you pick
- `x` archive, `u` unarchive, `gA` show or hide archived agents
- `m` mark, then `gw` show the marked agents in a grid (the one at point if nothing is marked)
- `gF` fork, `gx` interrupt, `r` rename, `d` kill (asks first)
- `s` past sessions, `gr` refresh (it also refreshes itself every second), `q` close

States: `◆` needs you, `✗` failed, `●` working, `○` ready, `–` archived. A notification fires when an agent becomes blocked, fails, or finishes while its buffer is out of sight.

Archiving keeps the agent running but takes it out of the list, the switcher and notifications. It comes back by itself if it ends up blocked on you.

### Past sessions

Reads `~/.claude/projects`, so sessions started elsewhere show up too.

- `RET` resume in a new agent, `gt` read the raw transcript
- `/` filter by regexp over project and prompt (empty clears)
- `gr` reload, `gd` back to the dashboard, `q` close

### Agent buffers

Buffers open in insert state.

- Insert: `RET` sends (queues while the agent is busy), `M-RET` steers a running turn, `S-RET` or `C-j` adds a newline, `ESC` goes to normal, `C-c C-c` interrupts, `C-<tab>` cycles the session mode
- Normal: `j` `k` `C-d` `C-u` `gg` `G` `/` move through the transcript; `TAB` / `S-TAB` step through folds and buttons; `RET` toggles a fold or presses a button; `i` `a` `A` `o` return to the prompt
- Normal, agent keys (from evil-collection): `y` / `n` / `!` answer a pending permission (`v` shows its diff), `gs` cycles the session mode, `gm` picks the mode, `gv` the model, `gx` interrupts, `go` goes to the other agent, `gc` composes in a separate buffer, `gq` opens the prompt queue, `gF` forks, `gr` reloads, `gt` opens the transcript, `gy` copies the session id

## Editing code

This is mainly an agent cockpit, but code and docs you open get decent basics.

### Tree-sitter

- Emacs 31 has tree-sitter built in; `treesit-auto` swaps the classic major modes for their `-ts-mode` versions (`go-ts-mode`, `python-ts-mode`, `yaml-ts-mode` and so on) and highlights at level 4.
- Grammars are compiled into `tree-sitter/` here (git-ignored). This needs `git` and a C compiler, and network access.
- The first time you open a file whose grammar is missing, Emacs asks whether to install it.
- `M-x agents-treesit-install-grammars` installs the usual set at once: go, gomod, json, yaml, bash, python, typescript, tsx, javascript, rust, css, toml, dockerfile (about a minute and a half). Edit `agents-treesit-languages` to change the list.

### LSP

- Eglot (built into Emacs) starts on its own when a language server for the file is on `PATH`, and does nothing, quietly, when it is not. Install servers the usual way (for example `gopls`, `typescript-language-server`, `rust-analyzer`, `bash-language-server`, `yaml-language-server`); none are bundled.
- It is hooked into the tree-sitter modes: go, go.mod, python, typescript, tsx, javascript, rust, bash, yaml, json, css and dockerfile.
- The server stops with the last buffer that uses it, and the protocol log is off.
- In normal state: `gd` definition, `gD` definition in another window, `gr` references, `ga` code actions, `K` documentation.
- Anywhere in a managed buffer: `C-c l r` rename, `C-c l a` code actions, `C-c l f` format, `C-c l d` documentation.
- Diagnostics show through Flymake.

## How the buffers are simplified

The setup favours the conversation over the machinery. Everything below is a setting in `init.el`.

- No welcome banner, no usage block at the end of a turn, and notices (stderr and error chatter) are dropped
- Tool calls, activity groups and thoughts stay folded to their one-line header
- The header line carries the agent name, folder and session title; agent-shell's own header is off
- The mode line carries the model, the context use and the busy indicator, plus the session mode only when it is not Auto. Everything that changes width is left-aligned, with the busy indicator last, so nothing jumps
- User and agent labels are flat pastel pills instead of inverse boxed badges
- The current-line highlight is off in agent buffers, where it painted the prompt line

## Things that are not obvious

- **Return key.** In the GUI the Return key arrives as `<return>`, not `RET`, and evil's insert state turns both into `newline`. The insert-state submit binding therefore covers both events.
- **Header line.** With `agent-shell-header-style` set to `nil`, agent-shell resets the header line to `nil` on every update. An `:after` advice on the internal `agent-shell--update-header-and-mode-line` sets ours again. If an agent-shell update renames that function, the header goes blank and nothing else breaks. The mode line info (`agents--mode-info`) also reads agent-shell internals.
- **Native compilation.** Advising a primitive (evil does, for `select-window`) makes Emacs compile a trampoline, and clang rejects the macOS version this system reports (`-mmacosx-version-min=18.0`). `early-init.el` pins `MACOSX_DEPLOYMENT_TARGET=15.0` unless it is already set.
- **Mode line copies.** Evil copies the mode line into each buffer as a local value for its own state tag. `evil-mode-line-format` is `nil` and the state letter is part of our format instead.
- **Cycling order.** `agent-shell-buffers` is ordered by recent use, which would make next / previous bounce between two agents. The dashboard keeps its own first-seen order for cycling.
- **Percent signs.** Strings that come out of `:eval` in a mode line are scanned for `%` constructs again, so text such as `(8%)` has to be escaped before it is returned.

## Customising

- Languages: `agents-treesit-languages` for grammars, and the hook list in the `use-package eglot` block for LSP
- Colors: the `custom-set-faces` block in `init.el` (header line, mode lines, chat labels)
- Padding: `spacious-padding-widths` in `init.el`
- Fewer or more details in agent buffers: the `agent-shell-*` options in the `use-package agent-shell` block
- Dashboard keys: `agents-dashboard-mode-map` (plain) and the `evil-define-key` block in `lisp/agents-dashboard.el`; the hints at the bottom come from `agents-dashboard--help` and `agents-dashboard--global-help`
