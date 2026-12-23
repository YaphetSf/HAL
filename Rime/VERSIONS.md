# Pinned Rime versions

Both are vendored, not fetched at build time (D4, D5). Changing either version means redoing
the steps below and updating this file.

## librime 1.19.0

- Release: https://github.com/rime/librime/releases/tag/1.19.0, taken 2026-12-23
- Asset: `rime-1.19.0-macOS-universal.tar.bz2` (official prebuilt, universal x86_64 + arm64),
  SHA-256 `cf6ab85ebf5b4ac63db1ca227520e4d7c3a149601691f42d8cfa2872da956154`
- librime commit `49c36d6`
- Bundled plugins: hchunhui/librime-lua `e4f42df`, lotem/librime-octagram `57d18b9`,
  rime/librime-predict `920bd41`

Vendored into `Rime/lib/`: `librime.1.19.0.dylib` (plus the upstream `librime.1.dylib` and
`librime.dylib` symlinks), `rime-plugins/*.dylib`, `include/*.h`.

The dylib links only against `libSystem` and `libc++` — every dependency (yaml-cpp, leveldb,
marisa, opencc) is static, so the `rime-deps` asset is not needed. Its install name is
`@rpath/librime.1.dylib`, so the app embeds it under exactly that name.

## rime-ice (雾凇拼音)

- Repo: https://github.com/iDvel/rime-ice
- Commit: `75e6572bebc05b49021e842949ce947882e3e4b2` (2026-08-22), taken 2026-08-24
- Tarball: https://github.com/iDvel/rime-ice/archive/75e6572bebc05b49021e842949ce947882e3e4b2.tar.gz

Vendored into `Rime/rime-ice/`, with everything outside the scope in PLAN.md §1.2 removed:
the double pinyin schemas, T9, the Squirrel and Weasel front-end configs, `others/`, the
repo's own docs, and the double-pinyin variants of `en_dicts/cn_en_*.txt`.

Kept: `default.yaml`, `rime_ice.{schema,dict}.yaml`, `melt_eng.*`, `radical_pinyin.*`
(rime_ice uses it for reverse lookup), `cn_dicts/`, `en_dicts/en*`, `opencc/`, `lua/`,
`symbols_*.yaml`, `custom_phrase.txt`, `LICENSE`.

`default.yaml` still lists the removed schemas in `schema_list`; HAL narrows that to
`rime_ice` with a `default.custom.yaml` patch in the user directory rather than editing the
snapshot (D12).

## Licences (D20)

librime is BSD-3-Clause, rime-ice is GPL-3.0. Both ship inside HAL's DMG, and whoever has the
DMG must be able to get this source: the public repository is how (D20).
