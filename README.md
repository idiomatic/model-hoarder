# model-hoarder

Tools to decide which open-weight LLMs to archive while they're still available, weighing popularity, benchmark scores, and diversity across labs, and to write the choice as a download script of `curl` commands that any archivist can run. Built so far: `model-hoarder candidates` and `benchmarks`, which list open-weight models and their scores from models.dev; `model-hoarder variants`, which finds their quantized versions on Hugging Face; `model-hoarder pick`, which applies one rule, so many models in a band of memory by popularity or score, and writes their download script; `model-hoarder batch`, which runs a batch file of such rules, the record of one group of the archive; and `model-hoarder add`, which writes the download script for repositories you name.

## Batches

The archive so far, as ready-made download scripts: run one with `sh`, no build needed, and it downloads each model at the exact commit chosen, checks every file against its SHA-256, and keeps an index of the archive in its `README.md`. The rules saying what was chosen and why are in [batches/](batches/README.md), a file per ranking (popular, best scoring, and diverse across labs) and size, from models that run in 12 GB to those needing 512 GB; the scripts so far were written by date, in three batches, before the rules were regrouped.

| Script | What | Repositories | Size (GB) |
|---|---|--:|--:|
| [batch0.sh](scripts/batch0.sh) | Four models picked by hand | 4 | 197.3 |
| [batch1.sh](scripts/batch1.sh) | Released since July 2026, for up to 12, 32, and 128 GB of memory: the most popular, the best scoring, and the big labs' | 15 | 307.3 |
| [batch2.sh](scripts/batch2.sh) | Released since July 2026 up to 512 GB, and January to June 2026's up to 512 GB | 24 | 2712.2 |

Copy a script into the folder that holds, or will hold, the archive, and run it there; it needs `sh`, `curl`, `grep`, `awk`, and `sha256sum` or `shasum`, skips files already complete, and resumes where a run stopped:

```sh
cp scripts/batch1.sh /path/to/archive/
cd /path/to/archive && sh batch1.sh
```

Gated models need a Hugging Face token in `~/.cache/huggingface/token`. How each batch was chosen is in [batches/](batches/README.md); running the scripts in a container, in [docs/download-script.md](docs/download-script.md#running-it); serving the models, in [docs/install.md](docs/install.md).

## Writing your own scripts

Clone with the [models.dev](https://github.com/anomalyco/models.dev) data in [vendor/models.dev](vendor/models.dev), and build with Zig 0.17.1 or later:

```sh
git clone --recurse-submodules REPOSITORY-URL
cd model-hoarder
zig build
```

In an existing clone, fetch the data with:

```sh
git submodule update --init
```

Write a download script, here for one repository named by hand, or for a batch of your own rules with `pick` and `batch` ([docs/cli.md](docs/cli.md)):

```sh
zig-out/bin/model-hoarder add mlx-community/Qwen3.8-27B-4bit > archive.sh
```

Then, on your NAS or wherever the archive's drives are, run it in the archive's root:

```sh
sh archive.sh
```

To run it in a container instead, as the archive's owner, see [docs/download-script.md](docs/download-script.md#running-it).

## Documentation

* **[docs/cli.md](docs/cli.md):** the command line: options, limits, exit status, and tokens.
* **[docs/selection.md](docs/selection.md):** how `pick` chooses models: candidates, variants, bands, ranking, labs, and what's archived.
* **[batches/](batches/README.md):** the archive's batches, each a file of `pick` and `add` lines; **[scripts/](scripts/):** the download script written from each.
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
