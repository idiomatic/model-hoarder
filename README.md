# model-hoarder

Decides which open-weight LLMs to archive while they're still available, weighing popularity, benchmark scores, and diversity across labs, and writes the choice as a download script of `curl` commands any archivist can run.

* **`candidates` and `benchmarks`:** list open-weight models and their scores, from models.dev.
* **`variants`:** finds their quantized versions on Hugging Face.
* **`pick`:** applies one rule, so many models in a band of memory by popularity or score, and writes their download script.
* **`batch`:** runs a file of such rules.
* **`add`:** writes the download script for repositories you name.

## The archive's scripts

Ready-made download scripts are in [scripts/](scripts/): run one with `sh`, no build needed. It downloads each model at its pinned commit, checks every file against its SHA-256, moves each model into place once it checks, and keeps an index in the archive's `README.md`. The rules behind them are in [batches/](batches/README.md), a file per ranking and size, written as a script per variant, `--variant`.

| Group | mlx-4bit | mlx-8bit | gguf-q4_k_m | gguf-q8_0 |
|---|---|---|---|---|
| popular-12GB | [15 repos, 55.8 GB](scripts/popular-12GB-mlx-4bit.sh) | [14 repos, 68.1 GB](scripts/popular-12GB-mlx-8bit.sh) | [22 repos, 145.5 GB](scripts/popular-12GB-gguf-q4_k_m.sh) | [17 repos, 128.2 GB](scripts/popular-12GB-gguf-q8_0.sh) |
| best-12GB | [0 repos, 0.0 GB](scripts/best-12GB-mlx-4bit.sh) | [0 repos, 0.0 GB](scripts/best-12GB-mlx-8bit.sh) | [2 repos, 42.9 GB](scripts/best-12GB-gguf-q4_k_m.sh) | [0 repos, 0.0 GB](scripts/best-12GB-gguf-q8_0.sh) |
| diverse-12GB | [8 repos, 27.6 GB](scripts/diverse-12GB-mlx-4bit.sh) | [8 repos, 34.7 GB](scripts/diverse-12GB-mlx-8bit.sh) | [15 repos, 137.6 GB](scripts/diverse-12GB-gguf-q4_k_m.sh) | [11 repos, 94.1 GB](scripts/diverse-12GB-gguf-q8_0.sh) |
| popular-32GB | [6 repos, 114.9 GB](scripts/popular-32GB-mlx-4bit.sh) | [5 repos, 144.4 GB](scripts/popular-32GB-mlx-8bit.sh) | [6 repos, 114.3 GB](scripts/popular-32GB-gguf-q4_k_m.sh) | [6 repos, 173.8 GB](scripts/popular-32GB-gguf-q8_0.sh) |
| best-32GB | [3 repos, 52.4 GB](scripts/best-32GB-mlx-4bit.sh) | [0 repos, 0.0 GB](scripts/best-32GB-mlx-8bit.sh) | [3 repos, 51.9 GB](scripts/best-32GB-gguf-q4_k_m.sh) | [0 repos, 0.0 GB](scripts/best-32GB-gguf-q8_0.sh) |
| diverse-32GB | [8 repos, 150.4 GB](scripts/diverse-32GB-mlx-4bit.sh) | [5 repos, 144.4 GB](scripts/diverse-32GB-mlx-8bit.sh) | [8 repos, 147.9 GB](scripts/diverse-32GB-gguf-q4_k_m.sh) | [6 repos, 173.8 GB](scripts/diverse-32GB-gguf-q8_0.sh) |
| popular-128GB | [6 repos, 378.5 GB](scripts/popular-128GB-mlx-4bit.sh) | [6 repos, 245.7 GB](scripts/popular-128GB-mlx-8bit.sh) | [6 repos, 437.6 GB](scripts/popular-128GB-gguf-q4_k_m.sh) | [6 repos, 238.7 GB](scripts/popular-128GB-gguf-q8_0.sh) |
| best-128GB | [0 repos, 0.0 GB](scripts/best-128GB-mlx-4bit.sh) | [0 repos, 0.0 GB](scripts/best-128GB-mlx-8bit.sh) | [0 repos, 0.0 GB](scripts/best-128GB-gguf-q4_k_m.sh) | [0 repos, 0.0 GB](scripts/best-128GB-gguf-q8_0.sh) |
| diverse-128GB | [6 repos, 378.5 GB](scripts/diverse-128GB-mlx-4bit.sh) | [6 repos, 245.7 GB](scripts/diverse-128GB-mlx-8bit.sh) | [6 repos, 437.6 GB](scripts/diverse-128GB-gguf-q4_k_m.sh) | [6 repos, 238.7 GB](scripts/diverse-128GB-gguf-q8_0.sh) |
| popular-512GB | [6 repos, 1719.8 GB](scripts/popular-512GB-mlx-4bit.sh) | [5 repos, 1177.0 GB](scripts/popular-512GB-mlx-8bit.sh) | [6 repos, 1892.3 GB](scripts/popular-512GB-gguf-q4_k_m.sh) | [6 repos, 1665.4 GB](scripts/popular-512GB-gguf-q8_0.sh) |
| best-512GB | [5 repos, 1457.4 GB](scripts/best-512GB-mlx-4bit.sh) | [5 repos, 1291.7 GB](scripts/best-512GB-mlx-8bit.sh) | [6 repos, 1631.8 GB](scripts/best-512GB-gguf-q4_k_m.sh) | [6 repos, 1846.6 GB](scripts/best-512GB-gguf-q8_0.sh) |
| diverse-512GB | [8 repos, 2394.7 GB](scripts/diverse-512GB-mlx-4bit.sh) | [7 repos, 1629.3 GB](scripts/diverse-512GB-mlx-8bit.sh) | [9 repos, 2501.9 GB](scripts/diverse-512GB-gguf-q4_k_m.sh) | [8 repos, 2107.7 GB](scripts/diverse-512GB-gguf-q8_0.sh) |

And scripts for repositories named by hand, and for the named lists:

| Script | Repositories | Size (GB) |
|---|--:|--:|
| [hand-picked.sh](scripts/hand-picked.sh) | 4 | 197.3 |
| [google-top-open-medium.sh](scripts/google-top-open-medium.sh) | 9 | 599.0 |
| [google-top-open-moe-for-swe.sh](scripts/google-top-open-moe-for-swe.sh) | 5 | 3035.1 |
| [modelfit-mini-64-text.sh](scripts/modelfit-mini-64-text.sh) | 6 | 152.6 |
| [modelfit-studio-128-text.sh](scripts/modelfit-studio-128-text.sh) | 8 | 437.3 |
| [modelfit-studio-256-text.sh](scripts/modelfit-studio-256-text.sh) | 16 | 1164.9 |

A model may be in several scripts; the archive holds it once. `batch0.sh` to `batch2.sh`, in the same folder, are the scripts the archive was first written with.

Copy a script into the archive's root and run it there; rerun it to resume:

```sh
cp scripts/popular-12GB-mlx-4bit.sh /path/to/archive/
cd /path/to/archive && sh popular-12GB-mlx-4bit.sh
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
