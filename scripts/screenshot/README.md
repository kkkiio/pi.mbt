# README screenshot (Toad)

Run from the repository root:

```bash
npm ci
npx --no-install playwright-core install chromium
just screenshot
```

Dependencies: MoonBit, Node.js (see root `package.json`), Python 3, `just`, `tmux`, Chromium, and [Toad](https://github.com/batrachianai/toad) (`curl -fsSL batrachian.ai/install | sh`).

The script builds the native `pim` binary, starts a local mock DeepSeek server, launches `toad acp "pim acp"` in an isolated **120×36** tmux session with temporary XDG/PIM directories, sends a fixed prompt, captures the ANSI screen, renders it through `xterm.js` (`terminal.html`), and writes `docs/assets/toad-session.png`.

Set `TMUX_BIN`, `TOAD_BIN`, or `CHROMIUM_BIN` to override the binary paths.
