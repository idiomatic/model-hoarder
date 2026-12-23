# model-hoarder

Tools to decide which open-weight LLMs to archive, by popularity, benchmark scores, and lab diversity, run periodically, writing a shareable list of `curl` commands. [RULES.md](../agentic/RULES.md) applies; this file holds only what's particular to model-hoarder.

## Where each part is specified

* **Objective, constraints, and unbuilt work:** [DEVELOPMENT.md](DEVELOPMENT.md).
* **Selection:** [docs/selection.md](docs/selection.md), how `pick` chooses.
* **Sources:** [docs/sources.md](docs/sources.md): models.dev, corrections, Hugging Face, and the popularity and score sources, used or not.
* **Command line:** [docs/cli.md](docs/cli.md); the code in [src/main.zig](src/main.zig).
* **Download script:** [docs/download-script.md](docs/download-script.md); written by [src/script/root.zig](src/script/root.zig), tested as [src/script/README.md](src/script/README.md) says.
* **Repository specs and globs:** [src/spec/root.zig](src/spec/root.zig).
* **Hub API:** [src/hub/root.zig](src/hub/root.zig); requests and redirects in [src/main.zig](src/main.zig).
* **models.dev's files:** [docs/cli.md](docs/cli.md#candidates-and-benchmarks); the TOML subset in [src/toml/root.zig](src/toml/root.zig), the model fields and tables in [src/catalog/root.zig](src/catalog/root.zig).
* **Corrections to models.dev:** [corrections/](corrections/), described in [docs/sources.md](docs/sources.md#corrections); add one, with a comment saying why, rather than editing the submodule.
* **Variants:** [docs/cli.md](docs/cli.md#variants); classifying and the table in [src/variants/root.zig](src/variants/root.zig), the requests in [src/main.zig](src/main.zig).
* **Pick:** [docs/cli.md](docs/cli.md#pick) and [docs/selection.md](docs/selection.md); scores and a rule's selection in [src/pick/root.zig](src/pick/root.zig), variant lookups and the run in [src/main.zig](src/main.zig).
* **Batches:** [batches/](batches/README.md), a spec per ranking and size group of the archive, `RANKING-SZ.txt` (`popular`, `best`, or `diverse`), and `hand-picked.txt`, and [scripts/](scripts/), the download script written from each, `RANKING-SZ.sh`, its record, besides `batch0.sh` to `batch2.sh`, written before the groups by date: the spec self-contained `pick` and `add` lines with every value written out, under comments saying what the user chose and why; run by `batch` as [docs/cli.md](docs/cli.md#batch) says. Once a script is written, change only its spec's comments, and keep each script in `scripts/` identical to the archive's. Named batches, the user's lists, `NAME.txt`, may repeat what other batches hold; see [batches/README.md](batches/README.md#named-batches).
* **Cache:** [docs/cli.md](docs/cli.md#cache); the code in [src/cache/root.zig](src/cache/root.zig). Tests point `HOME` at a temporary folder, so they never touch the user's cache.
* **Security:** [SECURITY.md](SECURITY.md).
* **The user's notes:** [docs/notes-2026-12.md](docs/notes-2026-12.md), the snapshot the project started from, frozen; don't update it.
* **Benchmark catalog:** [docs/benchmarks.md](docs/benchmarks.md): what each benchmark measures and models.dev's coverage; update it when the submodule is refreshed or the index's columns change.
* **Getting started:** [README.md](README.md).
* **Serving archived models:** [docs/install.md](docs/install.md), for llama.cpp, Ollama, LM Studio, mlx-lm, oMLX, vLLM, and SGLang.
* **models.dev data:** [vendor/models.dev](vendor/models.dev), a Git submodule; see [docs/sources.md](docs/sources.md#modelsdev).
* **External specifications:** [docs/specifications/README.md](docs/specifications/README.md).

## Build and test

* **Build:** `zig build` (Zig 0.17.1), `zig build test`, and `zig build check`, which compiles for macOS, Linux, and Windows on x86_64 and aarch64; `zig fmt --check build.zig src tests` in CI.
* **Fuzzing:** `zig build test --fuzz -j1`; without `-j1`, Zig 0.17.1's fuzz processes sometimes race and panic with "failed to create file 'inNN': FileNotFound" before fuzzing anything, a fault in Zig's fuzzer, not ours.
* **Layering:** `catalog` imports `toml` and `spec`, `variants` imports `spec`, and `pick` imports `catalog` and `spec`; `spec`, `hub`, `script` (the download script's writer), `toml`, and `cache` import no other module; [build.zig](build.zig)'s `modules` list declares imports, and an undeclared one doesn't build.
* **Tests:** [tests/cli.zig](tests/cli.zig) runs the binary against a stand-in for the Hub on loopback, never the real Hub, and runs the scripts it writes with the system's `sh` and `curl`; it reads every file in the models.dev submodule, skipping that test if the submodule isn't checked out; it also checks that [docs/cli.md](docs/cli.md)'s synopsis is `--help`'s.

## Agent hazards

* **Submodule:** never edit [vendor/models.dev](vendor/models.dev); refresh it only with `git submodule update --remote`, committing the new pin. Each new worktree needs `git submodule update --init` first.
* **Model weights:** never in Git; they're stored outside the repository.
* **Downloads:** don't download model weights without asking; they're large.
* **Site:** the user's archive, storage, hosts, and machine are described in `local/AGENTS.md`, untracked; read it, if present, before touching the archive, and keep such details out of tracked files, which are published.
* **Token:** the user's Hugging Face token is `~/.cache/huggingface/token` (mode 0600); never print, copy, or commit it.

## Trust

* **Trusted:** the user, and this repository's code and docs.
* **Untrusted:** every catalog, popularity, and score source in [DEVELOPMENT.md](DEVELOPMENT.md), including the [vendor/models.dev](vendor/models.dev) submodule, and every downloaded file; each parser of them gets a fuzz target and a row in [SECURITY.md](SECURITY.md).
* **Emitted script:** others run it, so every URL and path it contains is checked or escaped, whatever the sources say.
