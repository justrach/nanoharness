<p align="center">
  <img src="dist/macos/icon-1024.png" width="112" height="112" alt="CodeGraff app icon">
</p>

<h1 align="center">CodeGraff</h1>

<p align="center">
  <strong>Run your coding agents, review their diffs, and ship from one native workspace.</strong><br>
  Built in Zig on <a href="https://github.com/justrach/nanoui">nanoui</a>.
</p>

<p align="center">
  <strong><a href="https://github.com/justrach/nanoharness/releases/latest">Download CodeGraff</a></strong> ·
  <a href="#download-with-curl">Download with curl</a>
</p>

<p align="center">
  English · <a href="README.zh-CN.md">简体中文</a> ·
  <a href="README.de.md">Deutsch</a> ·
  <a href="README.es.md">Español</a> ·
  <a href="README.hindi.md">हिन्दी</a> ·
  <a href="README.thai.md">ไทย</a> ·
  <a href="README.indo.md">Bahasa Indonesia</a> ·
  <a href="README.malay.md">Bahasa Melayu</a>
</p>

<p align="center">
  <img src="docs/media/readme/nanoharness-github-light.png" width="960" alt="CodeGraff with an agent chat beside the GitHub pull request review pane">
  <br><sub>Review a pull request without leaving the agent conversation. Synthetic example.</sub>
</p>

## Get started

### Prebuilt releases

Choose a package from the [latest release](https://github.com/justrach/nanoharness/releases/latest).

| Platform | Package | Notes |
| --- | --- | --- |
| **macOS (Apple Silicon)** | `CodeGraff-macos-arm64.dmg` | Same bytes as `Harness-macos-arm64.dmg` (kept for existing links). Developer ID signed &amp; notarized; auto-updates in-app |
| **Windows (x64)** | [CodeGraff installer](https://github.com/justrach/nanoharness/releases/latest/download/CodeGraff-windows-x86_64.exe) | Run the installer, then open **CodeGraff** from Start. It installs for your user account. |
| **Windows (x64, portable)** | [Portable ZIP](https://github.com/justrach/nanoharness/releases/latest/download/CodeGraff-windows-x86_64.zip) | Extract the entire ZIP, keep the files together and run `harness.exe`. Use this option for releases before v0.2.284. |
| **Arch Linux** | `harness-VERSION-linux-x86_64.pkg.tar.zst` (or `-aarch64`) | Install via `sudo pacman -U ./harness-*.pkg.tar.zst` (Vulkan driver required; updates via pacman) |
| **Linux (headless / other distros)** | `harness-VERSION-linux-x86_64.tar.gz` (or `-aarch64`) | Unpack and run `./install.sh` (installs to `~/.local/bin`). Or `curl -fsSL https://edge.codegraff.com/install.sh \| sh`. |

### Download with curl

<details>
<summary>Show commands for macOS, Windows, and Arch Linux</summary>

These commands save the package in the current directory. Open it to install CodeGraff.

**macOS (Apple Silicon):**

```sh
curl -fLO https://github.com/justrach/nanoharness/releases/latest/download/CodeGraff-macos-arm64.dmg
# existing installs and bookmarks: Harness-macos-arm64.dmg still works
```

**Windows (x64, PowerShell):**

```powershell
curl.exe -fLO https://github.com/justrach/nanoharness/releases/latest/download/CodeGraff-windows-x86_64.exe
# For a portable copy, download the ZIP instead. Older Harness-windows-x86_64.zip links still work.
# curl.exe -fLO https://github.com/justrach/nanoharness/releases/latest/download/CodeGraff-windows-x86_64.zip
```

**Arch Linux (x86_64; set `arch=aarch64` for ARM64):**

```sh
release=https://github.com/justrach/nanoharness/releases
arch=x86_64
version=$(curl -fsSL "$release/latest/download/latest.txt") &&
  curl -fLO "$release/download/v$version/harness-$version-linux-$arch.pkg.tar.zst"
```

</details>

[Workspace](#the-workspace) · [GitHub review](#native-github-and-splits) · [Agents](#agents-and-settings) · [Build from source](#build-from-source) · [License](#license)

## The workspace

Open **What's New** in the sidebar for a short guide to comparing models, continuing a chat with a different agent and watching a pull request. Once you read or dismiss it, you can reopen it from the account menu at the bottom of the sidebar. In Zen, right-click your name or **Sign in** to open that menu.

On the CodeGraff dashboard, expand a row under **Usage → Requests**. For Graff requests that send app tags, `harness/0.2.309 graff` means the desktop engine launched Graff directly. A suffix such as `claude` means Graff inherited that launcher's environment. The tag identifies the launcher. Check the model column for the model billed. The tag contains no chat identifier. An explicit `GRAFF_HOST_APP` takes precedence. Set `GRAFF_CLIENT_TAGS=off` in the engine environment to opt out.

- **Bring your agents.** Switch agents, models, and speed tiers from the same composer and keyboard shortcuts.
- **Review changes beside the chat.** Use side-by-side splits for GitHub review, files, the browser, and terminals.
- **Work locally, sync when you want.** Start without an account, then opt in to follow or drive sessions from another trusted desktop or iOS device.

<p align="center">
  <img src="docs/media/readme/nanoharness-workspace-light.png" width="960" alt="CodeGraff desktop workspace in light mode showing a multi-project sidebar, tool summary, native typeset math, color emoji, and code block">
  <br><sub>CodeGraff in light mode with <strong>Graff</strong>, native Markdown &amp; LaTeX typesetting, color emoji, and viewport-culled transcripts. Synthetic example session.</sub>
</p>

## Native GitHub and splits

Open pull requests, inspect file diffs, read review activity, and check CI right beside your conversation without leaving the workspace.

- **Compare models.** Open a new chat in a Git project and choose **New worktree**. In the full model picker, Shift-click or press Shift-Return on two to four models. Choose **Compare**, check the number of runs, then send once. Each model gets its own chat and worktree and is billed separately. Results open in adjacent panes when space permits.
- **Continue with another agent.** Right-click the open local chat in the sidebar and choose **Continue with…**. Review the editable excerpt in the new tab before sending. The destination uses its own account. Imported chats continue in Graff.
- **Review earlier changes.** Select **Review** on an earlier turn to inspect its saved edits. Missing snapshots are marked unavailable. The latest turn still opens the live changes.
- **Watch a pull request.** In the GitHub pane choose **Watch PR** and confirm. A new failure, review or conflict can queue a follow-up in the original chat and consume credits. Choose **Stop watching** to end it early. The watch ends when the PR closes or the app disconnects.

During a multi-question prompt, attach each file on the page it belongs to. Going back to a question restores its files.

## Agents and settings

The CodeGraff app supports **graff**, Claude Code, Codex, Cursor, Devin, Grok, Hermes, Pi, OpenCode, Antigravity, Gemini CLI, GitHub Copilot, [Exo](https://github.com/exoharness/exo), and one local ACP server. Enable or configure installed agents from **Settings → Agents**. Exo is off by default and connects through its agent-cli adapter (`./exo.sh --setup agent-cli`) via the app's built-in ACP bridge.

**Gemini CLI and GitHub Copilot** are off by default. Install the CLI using the command shown in Settings, sign in from the CLI, then enable the agent. CodeGraff runs `gemini --acp` or `copilot --acp` with that CLI's account. To use a specific installation, set `GEMINI_ACP_EXECUTABLE` or `COPILOT_ACP_EXECUTABLE` to its absolute path in the engine's environment.

**Local ACP** runs a program you trust with your user permissions. Set `CODEGRAFF_ACP_EXECUTABLE` to its absolute path in the engine's environment. For optional arguments, set `CODEGRAFF_ACP_ARGS` to a JSON array of literal strings such as `["--profile", "Demo Notes"]`. Restart CodeGraff, then enable Local ACP. Arguments go directly to the program without shell expansion. Windows requires an .exe or .com file.

<p align="center">
  <img src="docs/media/readme/nanoharness-agents-light.png" width="960" alt="CodeGraff Settings Agents page in light mode showing Graff, Claude Code, Codex, OpenCode, and Cursor">
  <br><sub>Installed agents appear in <strong>Settings → Agents</strong>, including Graff's context compaction threshold and one-click CLI updates.</sub>
</p>

### Native NanoAttention (Flint, Inkling 2 Mini, Qwen4, Muse-Glimmer & Muse-Spark)

Run **Flint INT4** (`nanoattention/flint`), **Inkling 2 Mini** (`nanoattention/inkling-2-mini`), **Qwen4-35B-A3B** (`nanoattention/qwen4-35b-a3b`), **Muse-Glimmer-1.5-30B** INT4 & INT8 (`nanoattention/muse-glimmer-1.5-30b` and `nanoattention/muse-glimmer-1.5-30b-int8`, with DFlash2 speculative drafts), or **Muse-Spark-Open-816B-A42B** (`nanoattention/muse-spark`, RAM-gated for 256 GB / 512 GB Macs) locally on Apple Silicon powered by [justrach/nanoattention](https://github.com/justrach/nanoattention) `v0.3.96` inside **Settings → Agents**. Licensed Flint weights and SHA-256 checksums are at **[codegraff.com/flint](https://codegraff.com/flint)**, Inkling 2 Mini weights are on **[Hugging Face](https://huggingface.co/thinkingmachines/Inkling-2-Mini)**, Qwen4-35B-A3B weights and DFlash2 draft are at **[codegraff.com/qwen4](https://codegraff.com/qwen4)**, and Apache-2.0 Muse-Glimmer-1.5-30B INT4 & INT8 weights, DFlash2 assistant drafts, `LICENSE`, `NOTICE`, and `USAGE_POLICY.md` are mirrored at **[codegraff.com/glimmer](https://codegraff.com/glimmer)** (also downloadable in-app).

Glimmer on macOS 26 or later keeps a single inference process loaded across tool calls and chat turns. The working row shows model loading, prompt tokens read and tokens generated. Stop the local server to release the weights. Inkling 2 Mini uses a smaller prompt batch on Macs with up to 48 GiB of unified memory.

## Build from source

Build from a checkout with Zig `0.17.0` and the Rust toolchain in [`rust-toolchain.toml`](rust-toolchain.toml). The desktop app and the `harness` CLI are Zig (`apps/nano`); the engine they run is the Rust `harness-engine`.

| Platform | Run |
| --- | --- |
| **macOS** | `./scripts/run-macos-dev.sh` |
| **Linux** | `cargo build -p harness-engine --bin harness-engine && (cd apps/nano && zig build) && apps/nano/zig-out/bin/harness-nano` |
| **Windows** | Install Inno Setup 6.3 or later and run `./scripts/package-windows.ps1 -ReleasesUrl https://github.com/justrach/nanoharness/releases/latest/download -CargoProfile release`. Run the installer at `target/package/harness-VERSION-windows-x86_64.exe` or launch `harness-nano.exe` from the adjacent portable folder. |

The macOS script builds `harness-engine` and the Zig app into `target/macos-dev/Harness.app` and opens it, with its own data in `target/macos-dev/data` (or `HARNESS_DEV_DATA_DIR`) and its own engine port, `49777` (or `HARNESS_DEV_IPC_PORT`). Quit the app before rebuilding. On Linux, `harness-nano` starts its engine through the `harness` beside it, which finds `target/debug/harness-engine` in the checkout.

See [Windows development](docs/reference/windows-development.md) for platform-specific details, and [`apps/nano/README.md`](apps/nano/README.md) for tests and offscreen scenes.

## CodeGraff

CodeGraff includes a first-class adapter for [CodeGraff](https://github.com/justrach/codegraff). Its app icon was designed to sit beside the CodeGraff mark.

<p align="center">
  <img src="docs/brand/codegraff-emblem.png" width="82" alt="CodeGraff emblem">
  &nbsp;&nbsp;
  <img src="docs/brand/codegraff-workshop.png" width="156" alt="CodeGraff workshop illustration">
</p>

<p align="center">
  <img src="docs/brand/codegraff-context.png" width="900" alt="How context moves through graff">
</p>

The macOS app bundles a managed `graff` CLI. While the CodeGraff app is open, it checks the [latest stable graff release](https://github.com/justrach/codegraff/releases) shortly after launch and every six hours, installing newer versions only after verifying the release archive's SHA-256 checksum. You can also update `graff` in **Settings → Agents** or choose **Install beta** to opt in to the newest published graff beta for new sessions (open sessions keep their current engine; **Update** switches back to stable). Set `HARNESS_GRAFF_AUTO_UPDATE=0` to disable background checks; the app leaves a custom `GRAFF_EXECUTABLE` alone.

The CodeGraff images are credited in [third-party notices](THIRD_PARTY_NOTICES.md).

## Devices and accounts

Each desktop device runs an engine and stores its local sessions. The desktop app connects to the engine on its local port (`127.0.0.1:27664`, or `HARNESS_IPC_PORT`); when none answers, it starts `harness headless` as a separate process, which keeps running after the app quits. `harness headless` runs the engine without a window.

Off-by-default agents (Antigravity, Cursor, and the others that are not Graff / Codex / Claude Code) are enabled on a desktop in **Settings → Agents**. On a headless Linux host, write the same setting to `{data_dir}/harness-prefs.json` under the `optedIn` key (default data dir `~/.harness`, override with `HARNESS_DATA_DIR`):

```json
{"optedIn":["antigravity"]}
```

Or pass `--opt-in antigravity` / set `HARNESS_OPTED_IN=antigravity` (not persisted; a systemd user unit also reads `~/.harness/env`). Remote control stays off unless that same file sets `"remoteControl": true`. See [Antigravity over ACP](docs/antigravity-acp.md#headless-linux) for the full path table and `agy` search paths.

In the desktop app, open the account menu and choose **Enable sync**. Sign in with your CodeGraff account, then choose whether to bring existing local work into the synced workspace or start fresh. The app does not upload existing local sessions until you choose **Bring my work**. New work in the synced workspace is stored at `edge.codegraff.com` and appears on your other signed-in devices, including the SwiftUI iOS companion. Running commands, terminals or file writes from another device also needs **Settings → Devices → Allow remote control** on the computer that would execute them (off by default), and the first of those actions from a given device still asks for a local approval. New installs default agent autonomy to Workspace; existing preferences are left alone.

For a headless device, stop the engine before changing profiles:

```sh
harness daemon stop
harness login
harness daemon start
```

CodeGraff sync uses CodeGraff OAuth; signing in to the `graff` agent is a separate step. Coding agents keep their own provider credentials on the host device. Synced chat content and workspace metadata go to the edge service at `edge.codegraff.com`. A trusted remote device can ask an online host to read and write workspace files; **Show ignored files** also exposes ignored files such as `.env`. Sign in only devices you trust with those files. To return to the local profile on a headless device, stop the daemon, run `harness logout`, and restart it.

For the internals, see [architecture](ARCHITECTURE.md). For appearance and theme import, see [the theme guide](docs/theme-system.md). For every outbound network call, see [privacy](PRIVACY.md). Set `DO_NOT_TRACK=1` or `HARNESS_OFFLINE=1` to stop product telemetry, crash uploads, and background update/catalog pings.

## License

**Modified GNU AGPL-3.0** ([`LICENSE`](LICENSE)), built the same way as [CodeGraff](https://github.com/justrach/codegraff)'s. Network use triggers Section 13. Standard Harness Pte. Ltd., **Rach Pradhan (justrach)** and **Yu Xi Lim (yxlyx)** reserve the right to offer proprietary or hosted versions of the original CodeGraff contributions they own. A recipient's AGPL license is perpetual unless they breach it. Commercial permission without copyleft exists only if **all three grant it jointly in writing**, and is revocable. Earlier and third-party material keeps its own copyright and license notices; see [third-party notices](THIRD_PARTY_NOTICES.md).

**Companies need a commercial license.** Every version after v0.2.108 adds one term. Your organization, counted together with its affiliates, needs a commercial license for any use of CodeGraff (including on its own machines, cloud, CI and network) if it meets **any one** of these:

- it has raised more than **US$500k** in total from investors or lenders;
- its net worth or latest valuation is more than **US$500k**;
- its gross revenue was more than **US$100k** in its last fiscal year or any 12-month period.

A company that crosses a line must contact us within 5 working days. Individuals always use CodeGraff under the AGPL, whatever they earn, and so do organizations that meet none of these tests. Versions up to v0.2.108 keep the license they shipped with. Unsure? Treat yourself as covered and get in touch.
Contact [rach@standardharness.com](mailto:rach@standardharness.com).

**Contributing.** All contributions require prior agreement to the [Contributor Assignment and License Agreement (`CLA.md`)](CLA.md) (see [`CONTRIBUTING.md`](CONTRIBUTING.md)), under which contributions are irrevocably assigned to the Licensors and become part of `Licensor Material` governed by [`LICENSE`](LICENSE).

### Upstream license notice ([zeronsh/zeron](https://github.com/zeronsh/zeron))

Earlier portions of the workspace and engine stack were adapted from [Zeron (`zeronsh/zeron`)](https://github.com/zeronsh/zeron), Copyright (c) 2026 Wing, under the MIT License. The original MIT permission and warranty notice is retained verbatim in [`third_party/licenses/Zeron-MIT.txt`](third_party/licenses/Zeron-MIT.txt) alongside [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
