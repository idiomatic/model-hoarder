# model-hoarder

Tools to decide which open-weight LLMs to archive, by popularity, benchmark scores, and lab diversity, run periodically, writing shareable download scripts. agentic's `RULES.md` applies; this file holds only what's particular to model-hoarder.

## Where each part is specified

* **Objective, constraints, and unbuilt work:** [DEVELOPMENT.md](DEVELOPMENT.md).
* **Selection:** [docs/selection.md](docs/selection.md), how `pick` chooses.
* **Sources:** [docs/sources.md](docs/sources.md): models.dev, corrections, Hugging Face, and the popularity and score sources, used or not.
* **Command line:** [docs/cli.md](docs/cli.md); the code in [src/main.zig](src/main.zig).
* **Download script:** [docs/download-script.md](docs/download-script.md); written by [src/script.zig](src/script.zig), tested as [src/script.md](src/script.md) says.
* **Repository specs and globs:** [src/spec.zig](src/spec.zig).
* **Hub API:** [src/hub.zig](src/hub.zig); requests and redirects in [src/main.zig](src/main.zig).
* **models.dev's files:** [docs/cli.md](docs/cli.md#candidates-and-benchmarks); the TOML subset in [src/toml.zig](src/toml.zig), the model fields and tables in [src/catalog.zig](src/catalog.zig).
* **Corrections to models.dev:** [corrections/](corrections/), described in [docs/sources.md](docs/sources.md#corrections); add one, with a comment saying why, rather than editing the submodule.
* **Variants:** [docs/cli.md](docs/cli.md#variants); classifying and the table in [src/variants.zig](src/variants.zig), the requests in [src/main.zig](src/main.zig).
* **Pick:** [docs/cli.md](docs/cli.md#pick) and [docs/selection.md](docs/selection.md); scores and a rule's selection in [src/pick.zig](src/pick.zig), variant lookups and the run in [src/main.zig](src/main.zig).
* **Batches:** [batches/](batches/README.md), the archive's rules, a file per group, and [scripts/](scripts/), the download scripts written from them, and how a written script may change, as that README says.
* **Cache:** [docs/cli.md](docs/cli.md#cache); the code in [src/cache.zig](src/cache.zig). Tests point `HOME` at a temporary folder, so they never touch the user's cache.
* **Security:** [SECURITY.md](SECURITY.md).
* **Changes:** [CHANGELOG.md](CHANGELOG.md); CI in [.github/workflows/ci.yml](.github/workflows/ci.yml).
* **The user's notes:** [docs/notes-2026-12.md](docs/notes-2026-12.md), the snapshot the project started from, frozen; don't update it.
* **Benchmark catalog:** [docs/benchmarks.md](docs/benchmarks.md): what each benchmark measures and models.dev's coverage, and when to update it.
* **Getting started:** [README.md](README.md).
* **Terms:** [docs/glossary.md](docs/glossary.md), each defined once; add a term there when a doc coins one.
* **Serving archived models:** [docs/install.md](docs/install.md), for llama.cpp, Ollama, LM Studio, mlx-lm, oMLX, vLLM, and SGLang.
* **models.dev data:** [vendor/models.dev](vendor/models.dev), a Git submodule; see [docs/sources.md](docs/sources.md#modelsdev).
* **External specifications:** [docs/specifications/README.md](docs/specifications/README.md).

## Build and test

* **Build:** `zig build` (Zig 0.17.1), `zig build test`, and `zig build check`, which compiles for macOS, Linux, and Windows on x86_64 and aarch64; `zig fmt --check build.zig src tests` in CI.
* **Fuzzing:** `zig build test --fuzz -j1`; without `-j1`, Zig 0.17.1's fuzz processes sometimes race and panic with "failed to create file 'inNN': FileNotFound" before fuzzing anything, a fault in Zig's fuzzer, not ours.
* **Layering:** `catalog` imports `toml` and `spec`, `variants` imports `spec`, and `pick` imports `catalog` and `spec`; `spec`, `hub`, `script` (the download script's writer), `toml`, and `cache` import no other module; [build.zig](build.zig)'s `modules` list declares imports, and an undeclared one doesn't build.
* **Layout, an exception to RULES.md's Cohesive docs:** each module is `src/FOO.zig`, its other files in `src/FOO/`, as Zig's standard library lays out `foo.zig` beside `foo/`, so editors don't show eight `root.zig` tabs; a module's guide is `src/FOO.md` beside its file, as [src/script.md](src/script.md), not a `README.md` in a folder of its code. A file imported by path from another module fails the build ("file exists in modules"), so layering still holds.
* **Tests:** [tests/cli.zig](tests/cli.zig) runs the binary against a stand-in for the Hub on loopback, never the real Hub, and runs the scripts it writes with the system's `sh` and `curl`; it reads every file in the models.dev submodule, skipping that test if the submodule isn't checked out; it also checks that [docs/cli.md](docs/cli.md)'s synopsis is `--help`'s.

## Agent hazards

* **Submodule:** never edit [vendor/models.dev](vendor/models.dev); refresh it only with `git submodule update --remote`, committing the new pin. Each new worktree needs `git submodule update --init` first.
* **Model weights:** never in Git; they're stored outside the repository.
* **Downloads:** don't download model weights without asking; they're large.
* **Site:** the user's archive, storage, hosts, and machine are described in `local/AGENTS.md`, untracked; read it, if present, before touching the archive, and keep such details out of tracked files, which are published.
* **Token:** the user's Hugging Face token is `~/.cache/huggingface/token` (mode 0600); never print, copy, or commit it.

## Trust

* **Trusted:** the user, and this repository's code and docs.
* **Untrusted:** every catalog, popularity, and score source in [docs/sources.md](docs/sources.md), including the [vendor/models.dev](vendor/models.dev) submodule, and every downloaded file; each parser of them gets a fuzz target and a row in [SECURITY.md](SECURITY.md).
* **Emitted script:** others run it, so every URL and path it contains is checked or escaped, whatever the sources say.
