# SSH

`com.tab5os.ssh`: an SSH client for Tab5OS. Needs firmware with API level 3 (`ui.terminal`, `tb.ssh`).

- **Terminal**: tab5os's `ui.terminal` (an xterm-compatible emulator: truecolor, styled underlines, mouse, bracketed paste, synchronized output, OSC 8/52, the **kitty keyboard protocol** and the **kitty graphics protocol**) with JetBrains Mono Nerd Font and Ghostty's default palette. Chinese, Japanese and Korean text and emoji come from Noto Sans CJK and Noto Emoji fallbacks (emoji in one colour; see `fonts/README.md` for the character coverage). `TERM` is `xterm-256color`, `COLORTERM=truecolor`.
- **SSH**: `tb.ssh`: Ed25519, ECDSA and RSA host keys and user keys; curve25519-sha256 with strict KEX, chacha20-poly1305@openssh.com; public key, password and keyboard-interactive login; host keys checked against `data:/known_hosts` (trust on first use, a warning when a key changes).
- **Keys**: the app makes an Ed25519 key for the device on first use ("This device's key" shows the line for `~/.ssh/authorized_keys`; "New key" makes an Ed25519 or ECDSA P-256 one). To use your own, put it on the SD card as `/home/ssh/id_ed25519`, `id_ecdsa`, `id_rsa` or `id_key` and press "Import from SD" (it asks which when there are several). Ed25519, ECDSA (P-256/384/521) and RSA (1024–8192 bits; it signs with rsa-sha2-512 or -256, never SHA-1) work, as OpenSSH files with or without a passphrase, or unencrypted PEM/PKCS#8 files (`ssh-keygen -m PEM`, OpenSSL). Encrypted PEM files need converting first: `ssh-keygen -p -f <key>`. "Passphrase…" adds, changes or removes the key's passphrase. A passphrase-protected key asks for its passphrase at the first login; the app keeps it in memory until it quits and never writes it anywhere.
- **Tailscale**: with Tailscale on (Settings > Tailscale), hosts on the tailnet work by name or 100.x address.

Keys on the Tab5 keyboard: Esc, Tab, arrows and Ctrl/Alt combinations go to the host; the toolbar has Esc, Tab, ^C, ^D, ^Z, arrows and F-keys, and the command palette has F1–F12. Ctrl+Shift+C / V copy and paste, Shift+PgUp / PgDn scroll the history, long-press and drag selects.

## Develop

Needs the Tab5OS app SDK (`tab5-sdk`): `uv tool install /path/to/tab5-sdk`.

```sh
tab5 pair 123456 --host tab5-xxxx.local
tab5 check
tab5 run --watch
tab5 test                                   # the selfcheck command
```

Fonts: `uv run --with fonttools tools/build_fonts.py` (needs node for `npx lv_font_conv`; reads JetBrains Mono Nerd Font Mono from `~/Library/Fonts`, or `--src DIR`). The CJK and emoji fallbacks: add `--cjk NotoSansCJKsc-Regular.otf --emoji 'NotoEmoji[wght].ttf'` (`--only-fallbacks` skips the main faces).

## Release

```sh
tab5 pack && tab5 sign --key <first-party key>
```
