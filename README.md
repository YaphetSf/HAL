<p align="center">
  <img src="Resources/Brand/logo.svg" alt="HAL" width="120" height="120">
</p>

<h1 align="center">HAL</h1>

<p align="center">
  Simplified Chinese Pinyin input method for macOS.<br>
  Built with InputMethodKit, librime, and rime-ice.
</p>

## Features

- **Caps Lock switches Chinese and English** inside HAL, without handing the keyboard back
  to another input source.
- **`EN+`** (Shift + Caps Lock) completes English words from the system dictionary as you
  type; **`EN`** is a plain passthrough.
- **The word list is yours.** While typing, ⌘⇧↩ puts the highlighted word first, ⌘⇧⌫
  removes it for good and ⌘Z undoes either. A word HAL does not offer takes one ⌘⇧↩ per
  character. HAL → Words lists them all and takes new ones, which then turn up inside
  sentences too.
- **Rare characters by their radical.** A backquote and the radical's Pinyin narrow the list
  down: `` yan`nv `` leaves the ones with 女.
- **Proofread or rephrase the selection** with Option + Caps Lock, on Apple Intelligence or
  a model server of your own.
- **Fuzzy Pinyin rules you write yourself**, from any spelling to any syllable.
- **Top-row keys as plain F-keys**, so that Dictation or Spotlight can carry your own
  shortcut.
- **A candidate window in your colors**, for the keyboard and the mouse.

## Requirements

macOS 26+, Apple Silicon.

## Install

Download the DMG from [Releases](https://github.com/YaphetSf/HAL/releases). Open `HAL.app`,
then add HAL in System Settings → Keyboard → Input Sources → Edit, under Chinese,
Simplified.

Control centre: `~/Applications/HAL.app`. Rime overrides: `~/Library/Application Support/HAL/Rime`.

## Terminals

HAL turns Caps Lock into F18. Terminals send F18 to the shell even after HAL has used it, so every
switch also types `~`. Ghostty config:

```text
keybind = f18=ignore
keybind = shift+f18=ignore
keybind = alt+f18=ignore
```

zsh in any other terminal, in `~/.zshrc`:

```zsh
for s in '^[[32~' '^[[32;2~' '^[[32;3~'; do bindkey -s $s ''; done
```

## AI editing

Select some text and press Option + Caps Lock, then 1 to proofread or 2 to rephrase, and
Return to take the result. Only what changed is replaced, so formatting survives.

The model is either Apple Intelligence or any server that speaks OpenAI's chat completions,
on this Mac or another one. HAL does not bundle, download, or manage third-party models. The
Rephrase prompt can be rewritten in HAL → AI editing and applies to both.

### Recommended starting point

If you want a known baseline, start with
[`mlx-community/Qwen3.5-9B-MLX-4bit`](https://huggingface.co/mlx-community/Qwen3.5-9B-MLX-4bit).
It scored **42/54 (77.8%)** in HAL's v7 suite across English, Chinese, and mixed-language
Proofread and Rephrase. The checkpoint is about 6 GB and uses approximately 5.8 GB of memory
while running.

Run the downloaded model with MLX-LM outside HAL:

```bash
mlx_lm.server \
  --model /path/to/Qwen3.5-9B-MLX-4bit \
  --host 127.0.0.1 \
  --port 8901 \
  --chat-template-args '{"enable_thinking":false}'
```

Then open HAL → AI editing, choose **OpenAI-compatible server**, enter `127.0.0.1:8901` and
press Test. For a server on another machine, use its LAN or Tailscale address and make sure
it listens on that network interface.

Qwen is a measured recommendation, not a requirement. Any server and model implementing the same
Chat Completions interface can be used.

## Build from source

```bash
brew install xcodegen
scripts/rebuild-dev.sh          # build, sign ad hoc, install into ~ and restart HAL
xcodebuild test -scheme HAL
scripts/release.sh              # signed and notarized DMG
```

## Evaluate AI editing

Run the same Proofread and Rephrase capability suite against either Apple Intelligence
or an OpenAI-compatible endpoint:

```bash
# macOS Foundation Models
scripts/eval-local-rewrite.sh

# Model server
Evals/src/endpoint_eval.py \
  --endpoint http://127.0.0.1:8901/v1/chat/completions \
  --label my-model \
  --cases Evals/src/cases.json \
  --prompts Evals/src/prompts.json \
  --report Evals/results/my-model.json
```

The capability eval is intentionally separate from unit tests because model output and
performance depend on the installed runtime and checkpoint. See
[`Evals/README.md`](Evals/README.md) for repeated runs, individual
cases, and strict gating.

## Licence

HAL: [MIT](LICENSE). librime: BSD-3-Clause. rime-ice: GPL-3.0. Versions:
[Rime/VERSIONS.md](Rime/VERSIONS.md).
