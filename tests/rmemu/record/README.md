# Record a private Paper Pro demo

This is a real InkBot panel running in [rmemu](../README.md), not a hardware recording. The driver opens the included fictional [Fox Hollow guide](fox-hollow.pdf), writes **“Shortest trail for my dog? Use both pages.”** with simulated pen strokes, and taps Send. It circles Pine Loop if the reply mentions it and cites both pages. Review the answer yourself. There is no simulated physical e-ink delay or audio.

**Rehearse first.** The rehearsal labels the entire movie and the reply as a simulation. A local test provider requests both pages through InkBot's document tools and checks the extracted text before streaming its sample answer. It does not interpret handwriting. Only the separate `chatgpt` command uses a live model. There is no API-key fallback or automatic resend.

## Two roles

- **Emulator:** A disposable ARM64 Linux environment with the [smoke-test prerequisites and firmware entitlement](../README.md#host-and-isolation), plus `flock`. Building the bundle with `make package` requires Zig 0.16.0. The firmware stays network-isolated. Each take boots clean disposable volumes and removes them afterward. Never give the emulator a personal document, login, key, or host home directory.
- **Recorder:** A trusted Linux workstation with Go 1.22+, `cc`, a native `libpdfium.so`, Bash, `jq`, OpenSSH, Node 24 and FFmpeg with libx264, drawtext and a font. Use the same checkout revision on both machines. They may be the same Linux machine. Run commands from the repo root.

The workstation runs the ordinary InkBot bridge and PDF helper against a separate, identically seeded two-page library, **not** a mount of the emulator's library. This demonstrates saved PDF text, not access to annotations or other files. The Node client in the emulator's network namespace serves InkBot's loopback UI protocol. Only a fixture digest, bridge capabilities, one ink-only question, the visible response stream, a completion or cancellation marker and timed display updates travel over private stdin/stdout. The recorder contacts InkBot directly on numeric loopback, ignoring HTTP proxy settings. It does not forward arbitrary HTTP requests or expose the model server. As with desktop preview, use a trusted workstation: other local processes can reach the bridge on loopback port 47831 while it runs.

## Prepare

On the **emulator host**, from a clean build:

```sh
make package
work=$(mktemp -d)
tests/rmemu/run.sh start "$work" dist/inkbot.tar.gz --record
```

Keep this shell and the absolute `$work` path for teardown. This prepares the pinned images without signing in or launching a tablet. `--rm-shot` and the offline smoke commands use separate workspaces. Do not mix checkouts or share a workspace between simultaneous commands.

On the **recorder**, build the native executables and run the offline tests:

```sh
PDFIUM_LIBRARY=/absolute/path/to/libpdfium.so tests/rmemu/record.sh build
node --test tests/rmemu/record/record.test.mjs
```

Omit the variable if PDFium is at `/usr/lib/libpdfium.so`. The tablet archive is not a workstation build. Do not extract the tablet's library for this.

## Rehearse

Choose one command to run the device side. For a single ARM64 host:

```sh
tests/rmemu/record.sh rehearse rehearsal.mp4 tests/rmemu/run.sh record "$work"
```

With a separate emulator host, substitute its checkout and private workspace paths. Use a trusted noninteractive transport with no PTY, forwarding or startup output on stdout. No SSH server runs **inside** the emulator.

```sh
tests/rmemu/record.sh rehearse rehearsal.mp4 \
  ssh -T -o ForwardAgent=no -o ClearAllForwardings=yes user@arm-host \
  'cd /path/to/inkbot && tests/rmemu/run.sh record /tmp/your-workspace'
```

Expect a firmware startup delay. Do not interact with the screen. The recorder checks page one and the approximate stroke counts and coverage of all three lines before forwarding the question. This detects incomplete captures, not what the handwriting says. A matching **Stop** or a disconnected panel aborts the take and the pending bridge request. It cannot undo prior provider usage. The recorder uses the original display timing, crops the active portrait area, adds a disclosure strip, and writes a new 24 fps H.264 MP4. It won't overwrite an existing file. The test target is Paper Pro 3.27.1.0, 1620×2160 input and a 1404×1872 active area. Review locally; the [firmware and evidence restrictions](../README.md#scope-and-inputs) apply to recordings too. Don't upload footage or logs to the repository.

## Optional: one live ChatGPT take

Only proceed with an eligible account and permission to send the ink, context and synthetic excerpts. In a **private terminal** on the recorder, run `tests/rmemu/record.sh login` and follow the printed link on that computer. Select a model with image input and document tools. This is a dedicated InkBot sign-in, unrelated to the tablet or any coding tool. The standard sign-in page refers to a tablet; in this mode it stores the grant on the recorder under `~/.local/share/inkbot-recording/.config/inkbot-chatgpt`. Never copy this directory to the emulator.

**Browser on another computer?** From that computer, use the helper below instead of starting `login` separately. The remote checkout path is absolute or relative to the recorder's home, without shell expansions or spaces. The browser machine needs only Bash, SSH and the `record.sh` script; `build` was on the recorder.

```sh
tests/rmemu/record.sh login --host user@recorder code/inkbot
```

Keep SSH open and open the printed private link on the **browser machine**. Use a resolvable hostname or address, not an SSH config alias: the helper ignores SSH config files (`-F /dev/null`) to avoid inheriting unrelated forwards. This forwards only `127.0.0.1:47832` for the duration of sign-in. The [OpenAI callback](https://developers.openai.com/siwc/token-sharing-open-source/sign-in) must return to `127.0.0.1` in that browser. Don't substitute a LAN or Tailscale IP in the link or bind the listener to all interfaces. Don't paste the link, callback or codes into chat.

After authorization, on the **recorder**, run `tests/rmemu/record.sh status`. Substitute `chatgpt live.mp4` for `rehearse rehearsal.mp4` in the rehearsal command. **This submits one question without a further prompt.** Up to four provider requests can count against the plan or enabled credits. Check [usage settings](https://chatgpt.com/settings/usage) first. A failed take may still count. Review the actual reply and its source labels; the model chooses whether to consult both pages.

## Finish

`tests/rmemu/record.sh logout` on the recorder disconnects only the recording profile. The sign-in otherwise persists. After the recording command exits, run `tests/rmemu/run.sh stop "$work"` on the emulator host, including after failures. This removes only the private runner state, not the workstation movie. If a boot was interrupted or a repair prompt appeared, stop and prepare a fresh workspace. Do not reuse an existing tablet filesystem.
