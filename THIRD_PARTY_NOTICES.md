# Third-party notices

## Upstream application and CodeGraff artwork

Harness is adapted from [Zeron](https://github.com/zeronsh/zeron),
Copyright (c) 2026 Wing. The original MIT license, including its permission
and warranty notice, is retained verbatim in
[`third_party/licenses/Zeron-MIT.txt`](third_party/licenses/Zeron-MIT.txt).
The Harness license does not erase the MIT rights in that upstream material.

The CodeGraff emblem and workshop/context illustrations reproduced in
`docs/brand/` come from [justrach/codegraff](https://github.com/justrach/codegraff)
(`gui/public/codegraff-emblem.png`, `docs/images/readme-rats.png`, and
`docs/images/readme-context-workshop.png`). CodeGraff is Copyright (C) 2026
Rach Pradhan and Yu Xi Lim and is distributed under its modified AGPLv3 terms;
the complete notice is retained in
[`third_party/licenses/CodeGraff-LICENSE.txt`](third_party/licenses/CodeGraff-LICENSE.txt).
These images are credited to CodeGraff and are not claimed as original Harness
contributions. The Harness app icon was created for this project with its
visual language aligned to the CodeGraff emblem.

Harness's own source code is licensed under the terms in `LICENSE`. Bundled third-party components retain their respective licenses and notices.

## Pairing codes

The desktop app uses [QR Code generator 1.8.0](https://github.com/nayuki/QR-Code-generator/tree/v1.8.0/c)
by Project Nayuki to generate pairing QR codes locally. Its MIT license is
retained in [QR-Code-generator-MIT.txt](third_party/licenses/QR-Code-generator-MIT.txt).

## Mathematical typesetting

Native Markdown equations use [LaTeX-Rust 2.1.1](https://github.com/jscarr64/latex-rust/tree/v2.1.1),
Copyright 2026 Jeffrey S Carr, under MIT OR Apache-2.0. Its embedded STIX Two
Math 2.13 font is SIL OFL-1.1; its modified dvips color-name table is
LPPL-1.3c-or-later. The upstream notice, MIT license, font license and modified
color-table header are retained in
[`third_party/licenses/LaTeX-Rust-NOTICES.txt`](third_party/licenses/LaTeX-Rust-NOTICES.txt).
The notice identifies the original LaTeX graphics bundle and its source.

## Symbols

Harness bundles the SVG icon set and filename/folder associations from
[Symbols](https://github.com/miguelsolorio/vscode-symbols/tree/296ef1b62287fb2315cb5651e552e09e8c8e1de8).
Symbols is MIT licensed. The complete upstream license and copyright notice is
retained at `apps/nano/assets/file-icons/LICENSE.symbols`.

## On-device dictation: speech models and engines

On Apple Silicon Macs, on-device dictation supports two selectable local models:

1. **NVIDIA Parakeet Unified English 0.6B** ([`nvidia/parakeet-unified-en-0.6b`](https://huggingface.co/nvidia/parakeet-unified-en-0.6b),
   commit `d4ac992`). When enabled, Harness downloads one file,
   `parakeet-unified-en-0.6b-Q8_0.gguf` from
   [codegraff.com/parakeet](https://codegraff.com/parakeet) (an unmodified
   mirror of
   [`handy-computer/parakeet-unified-en-0.6b-gguf`](https://huggingface.co/handy-computer/parakeet-unified-en-0.6b-gguf)
   at revision `7e948f21b7bdbac698d3318db9d350f1096f3b6c`, SHA-256
   `4b50b6dd862bf6e346929aaf4f5eaacec003bfa3f56462d6c874b41ef2f38795`,
   731,357,568 bytes, originally converted by handy-computer for transcribe.cpp)
   and converts it on the Mac into the layout its engine reads. No weight value
   changes.

   Licensed by NVIDIA Corporation under the NVIDIA Open Model License.
   The model's governing terms are the
   [NVIDIA Open Model License Agreement](https://www.nvidia.com/en-us/agreements/enterprise-software/nvidia-open-model-license/);
   a copy of the version in force when this was written (October 24, 2025) is
   in [`third_party/licenses/NVIDIA-Open-Model-License.txt`](third_party/licenses/NVIDIA-Open-Model-License.txt).
   Its use must also be consistent with NVIDIA's
   [Trustworthy AI terms](https://www.nvidia.com/en-us/agreements/trustworthy-ai/terms/).
   The conversion's model card lists CC-BY-4.0 as inherited from the base
   model; the base model's own card names the NVIDIA Open Model License, and
   that is what this notice follows. The GGUF conversion is credited to
   handy-computer.

2. **Cohere Transcribe 2.0 Nano** ([`CohereLabs/cohere-transcribe-2.0-nano`](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano),
   revision `5c711e69110b7a9759876fe2e1ad4d831ab7bdc8`, 14 languages). When
   selected, CodeGraff downloads the pre-converted affine Q8_0 (`group_size=64`,
   472,661,154 bytes across `model.safetensors`, `config.json`, `LICENSE`, and
   `NOTICE`) from [codegraff.com/cohere-transcribe](https://codegraff.com/cohere-transcribe).
   Licensed under the Apache License, Version 2.0; a complete copy is
   retained in [`third_party/licenses/Cohere-Transcribe-APACHE-2.0.txt`](third_party/licenses/Cohere-Transcribe-APACHE-2.0.txt).

3. **Cohere Transcribe 2.0 (2B)** ([`CohereLabs/cohere-transcribe-2.0`](https://huggingface.co/CohereLabs/cohere-transcribe-2.0),
   revision `48365bd792a8542f8a833ee468c261106a9dc80d`, 14 languages). When
   selected, CodeGraff downloads the pre-converted affine Q8_0 (`group_size=32`,
   2,398,209,519 bytes across `model.safetensors`, `config.json`, `LICENSE`,
   `NOTICE`, and `README.md`) from
   [codegraff.com/cohere-transcribe](https://codegraff.com/cohere-transcribe).
   Licensed under the Apache License, Version 2.0; a complete copy is
   retained in [`third_party/licenses/Cohere-Transcribe-APACHE-2.0.txt`](third_party/licenses/Cohere-Transcribe-APACHE-2.0.txt).

The engines are [nanoattention](https://github.com/justrach/nanoattention)
`v0.3.82`'s `parakeet` and `cohere` modules (MIT, Copyright (c) 2026 justrach),
compiled into the macOS Apple Silicon build, and `v0.3.83`'s `CohereASRKit`
Swift package (`CohereASR.xcframework`) on iOS. Its own notices are in that
release's `THIRD_PARTY_NOTICES.md`. The download, staged install, engine thread
and microphone capture are adapted from
[nanowhisper](https://github.com/justrach/nanowhisper) (MIT, Copyright (c)
2026 justrach); the files that carry them say so.

## Local LLM inference: NanoAttention & Muse-Glimmer-1.5-30B

On Apple Silicon Macs, the macOS app bundle ships prebuilt `flint`, `nano`, and
`nano-glimmer` runtimes from [justrach/nanoattention](https://github.com/justrach/nanoattention)
`v0.3.95` (MIT, Copyright (c) 2026 justrach; targeting macOS 15.0) for managed
local inference under **Settings → Agents → NanoAttention**.

When the user downloads **Muse-Glimmer-1.5-30B** in the app, CodeGraff fetches
the Apache-2.0 weights and DFlash2 assistant drafts from the CodeGraff mirror
at [codegraff.com/glimmer](https://codegraff.com/glimmer), preserving each
upstream repository's `LICENSE`, `NOTICE`, and `USAGE_POLICY.md` in every
downloaded folder:

- **Muse-Glimmer-1.5-30B-INT4** (Meta Superintelligence Labs,
  [`meta-models/Muse-Glimmer-1.5-30B-INT4`](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B-INT4),
  revision `a40eef960bfbb0afd41ced4ba1fc168f46d968bf`) and its INT4 DFlash2
  assistant ([`meta-models/Muse-Glimmer-1.5-30B-INT4-assistant`](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B-INT4-assistant),
  revision `1966a87abdb368b106ae19d1382667ecf6d0b928`), Apache-2.0.
- **Muse-Glimmer-1.5-30B-INT8** (NetProjects MLX 8-bit conversion of Meta
  Superintelligence Labs' Muse-Glimmer-1.5-30B,
  [`netprojects/Muse-Glimmer-1.5-30B-MLX-8bit`](https://huggingface.co/netprojects/Muse-Glimmer-1.5-30B-MLX-8bit),
  revision `54dcae8677ba027b2f5ac7e573d49c1bd38d978e`) and its BF16 DFlash2
  assistant ([`meta-models/Muse-Glimmer-1.5-30B-assistant`](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B-assistant),
  revision `f8417c127ef82fd30337acd210ea2a89c9f9f65c`), Apache-2.0.

## iOS Keyboard (Hex)

Parts of the CodeGraff iOS keyboard extension (`apps/ios/HarnessKeyboard/` and
`apps/ios/HarnessKeyboardShared/FullKeyboard/`), including the UIKit key plane
and backdrop layout, floating key callouts, long-press accent catalog, Core
Haptics key tick and trackpad haptic drivers, delete-word swipe, spacebar
trackpad cursor, SHARK2-inspired swipe decoder, `WKWebView` microphone capture,
`SpeechAnalyzer` live transcription, dictation undo planner, and the
`ContainingAppOpener` bridge, are adapted from
[Hex](https://github.com/anomalyco/hex) (MIT, Copyright (c) 2026 Christopher Langton).

The bundled English swipe-typing word list
(`apps/ios/HarnessKeyboardShared/en_swipe_words.txt`) is derived from Hex's
English typing model (`ios/HEXKeyboard/TypingModel/en.hextm`), which aggregates
word frequency data from:

- **Google Books Ngram Viewer v3** (2020-02-17) by Google and the Google Books
  Ngram contributors (`https://storage.googleapis.com/books/ngrams/books/datasetsv3.html`),
  licensed under Creative Commons Attribution 3.0 Unported (CC BY 3.0).
- **SCOWL and VarCon** (sizes up to 70, `http://wordlist.aspell.net/`), Copyright
  2000-2018 by Kevin Atkinson (permissive SCOWL license), with inflections from
  WordNet 1.6 (Copyright 1997 Princeton University).
- **Leipzig Corpora Collection** (English news 2023-2025, Leipzig University
  and the Saxon Academy of Sciences and Humanities in Leipzig; D. Goldhahn,
  T. Eckart and U. Quasthoff, LREC 2012), licensed under Creative Commons
  Attribution 4.0 International (CC BY 4.0).

## Model maker marks

The model picker's maker marks (`apps/nano/assets/icons/maker-*.svg`) are the
monochrome SVGs from [LobeHub Icons](https://github.com/lobehub/lobe-icons)
(`@lobehub/icons-static-svg` 1.95.1), reduced to a fixed 24px frame. LobeHub
Icons is MIT licensed, Copyright (c) 2023 LobeHub; the complete license is
retained at `apps/nano/assets/icons/LICENSE.lobehub`. The marks identify each
model's maker and imply no affiliation or endorsement.

The additional gateway/runtime marks (except MLX/oMLX) use the same upstream
MIT license, from `@lobehub/icons-static-svg` 1.98.0. Original SVG geometry is
preserved. These identify routes separately from the model maker.

The MLX wordmark comes from `ml-explore/mlx` (`docs/logo/mlx_logo.svg`, MIT;
license retained as `LICENSE.mlx`). The oMLX favicon comes from `jundot/omlx`
(`apps/omlx-web/omlx_web/static/favicon.svg`, Apache-2.0; license retained as
`LICENSE.omlx`). Geometry is unchanged.

## Bundled theme palette adaptations

The desktop Harp adaptations reference the native sidebar surfaces from
[dominikmartn/harp at bad92b3](https://github.com/dominikmartn/harp/blob/bad92b3fee6224941c9de92eaa3968a53e61ae6b/app/src/workspace/view/vertical_tabs.rs#L8983-L9107),
declared as AGPL-3.0-only in their embedded provenance. Warm Harp's warm palette
is authored in Harness, with the Harp layout reference retained in its source
metadata. The desktop Codegraff variants use that warm palette while retaining
their Codegraff identities. This adaptation does not replace the shared mobile
catalog.

Harness includes manually curated palette adaptations derived from the projects
below. The source repository and exact audited revision are also embedded in
each resolved theme variant. These projects are not affiliated with or endorsed
by Harness. Their names identify the corresponding palette adaptations.

| Theme project | Audited revision | License and upstream notice |
| --- | --- | --- |
| Visual Studio Code Dark+/Light+ | `e33d147d4c0fa65ce17cb73ec9d798f064b4bf1f` | [MIT](https://github.com/microsoft/vscode/blob/e33d147d4c0fa65ce17cb73ec9d798f064b4bf1f/LICENSE.txt) |
| Catppuccin for VS Code | `befc9e6fc41980f4241408f7049755d47c06ff45` | [MIT](https://github.com/catppuccin/vscode/blob/befc9e6fc41980f4241408f7049755d47c06ff45/LICENSE) |
| Tokyo Night VS Code Theme | `7c0f11eaef322f293621ca7befe462214b7ea468` | [MIT](https://github.com/tokyo-night/tokyo-night-vscode-theme/blob/7c0f11eaef322f293621ca7befe462214b7ea468/LICENSE.txt) |
| Dracula for Visual Studio Code | `1b9ecf4d7e0c8cc2e2e890a7a41ad1db5fff1e6c` | [MIT](https://github.com/dracula/visual-studio-code/blob/1b9ecf4d7e0c8cc2e2e890a7a41ad1db5fff1e6c/LICENSE) |
| GitHub VS Code Theme | `cd78e5e4e7bcf132a6f428ae0f32264bb1b729cf` | [MIT](https://github.com/primer/github-vscode-theme/blob/cd78e5e4e7bcf132a6f428ae0f32264bb1b729cf/LICENSE) |
| Ayu for VS Code | `444ef92911cb75c3933c8003e3a7c79b6b6c914f` | [MIT](https://github.com/ayu-theme/vscode-ayu/blob/444ef92911cb75c3933c8003e3a7c79b6b6c914f/LICENSE) |
| Gruvbox Theme | `ca3b8ad203e84a884ca33fb84b5795cf43032709` | [MIT](https://github.com/jdinhify/vscode-theme-gruvbox/blob/ca3b8ad203e84a884ca33fb84b5795cf43032709/LICENSE) |
| Rosé Pine for VS Code | `d8f5ebe8e096fa833e997c07eb7685ee1677a4ba` | [MIT](https://github.com/rose-pine/vscode/blob/d8f5ebe8e096fa833e997c07eb7685ee1677a4ba/LICENSE) |
| Nord Visual Studio Code | `8ead09822c02d0d49d0f764104505e5a34d3689f` | [MIT](https://github.com/nordtheme/visual-studio-code/blob/8ead09822c02d0d49d0f764104505e5a34d3689f/license) |
| One Dark Pro | `e6ccf638d5b69aa38cd1005edb0ee7ba7ef6fedc` | [MIT](https://github.com/Binaryify/OneDark-Pro/blob/e6ccf638d5b69aa38cd1005edb0ee7ba7ef6fedc/LICENSE.txt) |
| Atom One Dark Theme | `a8be970644982221f9b61fb1c4b3da74b4beab79` | [MIT](https://github.com/akamud/vscode-theme-onedark/blob/a8be970644982221f9b61fb1c4b3da74b4beab79/LICENSE) |
| Night Owl | `cc291eba7976b20d7c66bde6883c27b902196b07` | [MIT](https://github.com/sdras/night-owl-vscode-theme/blob/cc291eba7976b20d7c66bde6883c27b902196b07/LICENSE.md) |
| Winter is Coming | `260547834cb6ac37dd5b8bb5842cc1c8d3164946` | [MIT](https://github.com/johnpapa/vscode-winteriscoming/blob/260547834cb6ac37dd5b8bb5842cc1c8d3164946/LICENSE.md) |
| Palenight Theme | `6291efaace90855abe3d79025327ca41b9a3138c` | [MIT](https://github.com/whizkydee/vscode-palenight-theme/blob/6291efaace90855abe3d79025327ca41b9a3138c/license.md) |
| SynthWave '84 | `ecfa2fe1279f7233663fa3f98a96e6756000567b` | [MIT](https://github.com/robb0wen/synthwave-vscode/blob/ecfa2fe1279f7233663fa3f98a96e6756000567b/LICENSE) |
| Cobalt2 | `c4e9574372b85afad1682ed0fdd1ac0411c62512` | [MIT](https://github.com/wesbos/cobalt2-vscode/blob/c4e9574372b85afad1682ed0fdd1ac0411c62512/LICENSE) |
| Andromeda | `d1abb48c69493000aa0133a32d594eb25e523d4f` | [MIT](https://github.com/EliverLara/Andromeda/blob/d1abb48c69493000aa0133a32d594eb25e523d4f/LICENSE.md) |

The palette values are adapted under the corresponding upstream license. The
linked license pages contain each project's copyright and permission notice and
are pinned to the same revision as the adapted source.

Copyright notices retained from those pinned upstream licenses:

- Copyright (c) 2015 - present Microsoft Corporation
- Copyright (c) 2021 Catppuccin
- Copyright (c) 2018-present Enkia
- Copyright (c) 2016 Dracula Theme
- Copyright (c) 2020 Primer
- Copyright (c) 2016 Ike Kurghinyan
- Copyright © 2017 JD
- Copyright (c) 2021 Rosé Pine
- Copyright (c) 2016-present Sven Greb <development@svengreb.de> (https://www.svengreb.de)
- Copyright (c) 2013-2022 Binaryify
- Copyright (c) 2015 Mahmoud Ali
- Copyright (c) 2018 Sarah Drasner
- Copyright (c) 2015-2017 JohnPapa.net, LLC
- Copyright (c) 2017-present Olaolu Olawuyi
- Copyright (c) 2019 Robb Owen
- Copyright (c) 2018 Wes Bos, Roberto Achar
- Copyright (c) 2017 <eliverlara@gmail.com>

The common MIT permission notice for the adaptations above follows:

> Permission is hereby granted, free of charge, to any person obtaining a copy
> of this software and associated documentation files (the “Software”), to deal
> in the Software without restriction, including without limitation the rights
> to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
> copies of the Software, and to permit persons to whom the Software is
> furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in
> all copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED “AS IS”, WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
> IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
> FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
> AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
> LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
> OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
> SOFTWARE.

## Simulator streaming helper

Settings → Simulators streams a Mac's iOS Simulators to the phone through
[`expo-device-hub`](https://github.com/expo/expo-device-hub) 0.12.0 (MIT),
which vendors Expo's fork of [`serve-sim`](https://github.com/EvanBacon/serve-sim)
(Apache-2.0) and a LiveKit WebRTC framework (BSD-style). It is not bundled: the
engine installs it with `npm ci --ignore-scripts` from a lockfile it ships
(`crates/engine/src/simulators/helper/package-lock.json`) into
`<data dir>/tools` only when the user sets simulators up, and each package's
license travels with its install. Its dependencies are MIT, ISC, BSD,
Apache-2.0, and MPL-2.0 (`mediabunny`, `node-datachannel`, used only by its
Android path) packages; the lockfile lists each one's license. The engine
integration and the host script (`harness-sim-host.mjs`) are independently
written Harness code.

## Fonts

The desktop and iOS apps bundle [Nanosans](https://github.com/justrach/nanofont)
0.0.4 for the interface and Nanosans Mono 0.0.3 for code. The Watch app
and landing page also use fonts from this family. Copyright 2026 The
Nanosans Project Authors. Nanosans is derived from
[Geist](https://github.com/vercel/geist-font), Copyright 2024 The Geist Project
Authors, which the desktop app also bundles as an interface font choice.
Nanosans Mono is a modified version of
[Google Sans Code](https://github.com/googlefonts/googlesans-code), Copyright
2025 The Google Sans Code Project Authors; "Google Sans Code" is a trademark of
Google LLC, and Nanosans Mono is not affiliated with or endorsed by Google. All
are licensed under the SIL Open Font License 1.1; the notices are retained in
[`apps/nano/assets/fonts/licenses/`](apps/nano/assets/fonts/licenses/),
[`third_party/licenses/Geist-OFL.txt`](third_party/licenses/Geist-OFL.txt) and
[`third_party/licenses/GoogleSansCode-OFL.txt`](third_party/licenses/GoogleSansCode-OFL.txt).

## Session emoji metadata — emoji-datasource 16.0.0

Session emoji names, aliases, categories and Unicode sequences are derived from
[emoji-datasource](https://github.com/iamcal/emoji-data/tree/v16.0.0),
Copyright (c) 2013 Cal Henderson, under the MIT License.
The complete license is in `apps/nano/assets/session-emoji/LICENSE`; source URLs
and hashes are in the adjacent `SOURCE.json`. No emoji artwork is bundled.
