# Autocomplete quality corpus

This directory contains the synthetic writing situations used to adapt and
evaluate the model shipped as `mac-arm64-stable-004` in SpellType 1.0.13.
They remain checked in because they are useful inputs for future controlled
quality evaluation. They are not bundled into the app and contain no private
user writing.

The six JSON files under `data/` are the authored source of truth:

- plain text, chat, and email situations;
- separate numeric-copy situations for those three writing modes; and
- fixed train, validation, and sealed evaluation assignments.

Together they contain 560 training situations, 118 validation situations, and
200 sealed evaluation situations. Do not move a situation between splits or
change a sealed evaluation target while comparing models.

The original release experiment used the same precision for its adapted and
unadapted candidates. The retained fixtures can be exported with the
production prompt compiler for a new controlled comparison.

The development quality tool can compile semantic prompt cases and evaluate
the installed model or an isolated candidate model:

```sh
make codex-quality-eval ARGS="export-prompts --input /path/to/cases.jsonl"
make codex-quality-eval ARGS="run-jsonl --input /path/to/compiled-cases.jsonl"
```

See [model provenance](../../docs/model.md#model-provenance) for the upstream
revision and how the released weights were prepared.
