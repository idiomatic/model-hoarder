# model-hoarder

Decides which open-weight LLMs to archive while they're still available, weighing popularity, benchmark scores, and diversity across labs, and writes the choice as a download script of `curl` commands any archivist can run.

* **`candidates` and `benchmarks`:** list open-weight models and their scores, from models.dev.
* **`variants`:** finds their quantized versions on Hugging Face.
* **`pick`:** applies one rule, so many models in a band of memory by popularity or score, and writes their download script.
* **`batch`:** runs a file of such rules.
* **`add`:** writes the download script for repositories you name.

## The archive's scripts

Ready-made download scripts are in [scripts/](scripts/): run one with `sh`, no build needed. It downloads each model at its pinned commit, checks every file against its SHA-256, moves each model into place once it checks, and keeps an index in the archive's `README.md`. The rules behind them are in [batches/](batches/README.md), a file per ranking and size.

| Script | Repositories | Size (GB) |
|---|--:|--:|
| [popular-12GB.sh](scripts/popular-12GB.sh) | 19 | 138.1 |
| [best-12GB.sh](scripts/best-12GB.sh) | 2 | 42.9 |
| [diverse-12GB.sh](scripts/diverse-12GB.sh) | 13 | 130.2 |
| [popular-32GB.sh](scripts/popular-32GB.sh) | 6 | 114.9 |
| [best-32GB.sh](scripts/best-32GB.sh) | 3 | 52.4 |
| [diverse-32GB.sh](scripts/diverse-32GB.sh) | 8 | 150.4 |
| [popular-128GB.sh](scripts/popular-128GB.sh) | 6 | 378.5 |
| [best-128GB.sh](scripts/best-128GB.sh) | 0 | 0.0 |
| [diverse-128GB.sh](scripts/diverse-128GB.sh) | 6 | 378.5 |
| [popular-512GB.sh](scripts/popular-512GB.sh) | 6 | 1719.8 |
| [best-512GB.sh](scripts/best-512GB.sh) | 5 | 1457.4 |
| [diverse-512GB.sh](scripts/diverse-512GB.sh) | 8 | 2394.7 |
| [hand-picked.sh](scripts/hand-picked.sh) | 4 | 197.3 |
| [google-top-open-medium.sh](scripts/google-top-open-medium.sh) | 9 | 599.0 |
| [google-top-open-moe-for-swe.sh](scripts/google-top-open-moe-for-swe.sh) | 5 | 3035.1 |
| [modelfit-mini-64-text.sh](scripts/modelfit-mini-64-text.sh) | 6 | 152.6 |
| [modelfit-studio-128-text.sh](scripts/modelfit-studio-128-text.sh) | 8 | 437.3 |
| [modelfit-studio-256-text.sh](scripts/modelfit-studio-256-text.sh) | 16 | 1164.9 |

A model may be in several scripts; the archive holds it once. `batch0.sh` to `batch2.sh`, in the same folder, are the scripts the archive was first written with.

Copy a script into the archive's root and run it there; rerun it to resume:

```sh
cp scripts/popular-12GB.sh /path/to/archive/
cd /path/to/archive && sh popular-12GB.sh
```

Gated models need a Hugging Face token in `~/.cache/huggingface/token`. Running in a container is in [docs/download-script.md](docs/download-script.md#running-it); serving the models, in [docs/install.md](docs/install.md).

## Writing your own

Build with Zig 0.17.1 or later, with the [models.dev](https://github.com/anomalyco/models.dev) data in [vendor/models.dev](vendor/models.dev) (in an existing clone, `git submodule update --init`):

```sh
git clone --recurse-submodules REPOSITORY-URL
cd model-hoarder && zig build
```

Write a script for a repository named by hand, or for rules of your own with `pick` and `batch` ([docs/cli.md](docs/cli.md)), then run it in the archive's root:

```sh
zig-out/bin/model-hoarder add mlx-community/Qwen3.8-27B-4bit > archive.sh
sh archive.sh
```

## Documentation

* **[docs/cli.md](docs/cli.md):** the command line: options, limits, exit status, and tokens.
* **[docs/selection.md](docs/selection.md):** how `pick` chooses models: candidates, variants, bands, ranking, and labs.
* **[batches/](batches/README.md):** the archive's rules, a file of `pick` and `add` lines per group; **[scripts/](scripts/):** the scripts written from them.
* **[docs/download-script.md](docs/download-script.md):** the download script: running it, in a container too, its format, and the archive's index.
* **[docs/sources.md](docs/sources.md):** models.dev, corrections, Hugging Face, and the popularity and score sources, used or not.
* **[docs/benchmarks.md](docs/benchmarks.md):** the benchmarks, what each measures, and how many models report it.
* **[docs/install.md](docs/install.md):** serving archived models with llama.cpp, Ollama, LM Studio, mlx-lm, oMLX, vLLM, and SGLang.
* **[docs/notes-2026-12.md](docs/notes-2026-12.md):** the user's notes the project started from, frozen.
* **[DEVELOPMENT.md](DEVELOPMENT.md):** what's unbuilt; **[SECURITY.md](SECURITY.md):** the untrusted inputs and defenses.

## How it was made

model-hoarder was written with [Claude](https://claude.com).

## License

BSD 3-Clause; see [LICENSE](LICENSE).
