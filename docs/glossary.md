# Glossary

The terms model-hoarder's docs and output use, each defined once here, with a link to the doc that specifies it.[^user-glossary]

## The archive

* **Archive:** one folder of downloaded models, where a script runs; it holds each repository's folder and manifest, the index, and the staging area. See [download-script.md](download-script.md#running-it).
* **Folder:** a repository's place in the archive: `OWNER/NAME`, mirroring Hugging Face, or `OWNER/NAME@LABEL` for a selection. See [download-script.md](download-script.md#running-it).
* **Selection:** some of a repository's files, chosen by patterns, as one GGUF quantization of several; it gets a folder of its own.
* **Label:** the part after `@` in a selection's folder, as `q4_k_m`, `ud-q4_k_xl-mmproj`, or `sel-` and 8 hex digits. See [download-script.md](download-script.md#running-it).
* **Manifest:** `FOLDER.sha256`, beside a folder: its files and their SHA-256s, in `sha256sum`'s format; one in the archive means a verified folder.
* **Staging:** `.hoard/`, in the archive's root, where a folder downloads and is checked before it moves into place, with its manifest as `.hoard/FOLDER.sha256`.
* **Index:** the table in the archive's `README.md`, a row per folder, written by scripts; its Status is `wanted` until the folder checks, then `verified`. See [download-script.md](download-script.md#index).

## The script

* **Script:** a POSIX `sh` file that downloads a plan into the archive; written by `add`, `pick`, or `batch`, run with `sh` and `curl`. See [download-script.md](download-script.md).
* **Prelude:** the script's four lines of constants and two functions, `want` and `hoard`, at most 625 characters without the gated and quiet options. See [download-script.md](download-script.md#format).
* **Plan:** the rest of the script, data: a `want` line per folder, then a `hoard` line per folder with its manifest.
* **`want`:** appends a folder's row to the index, `wanted`, unless it has one. See [download-script.md](download-script.md#functions).
* **`hoard`:** downloads a folder unless its manifest is in place, checks it, moves it into place, and marks its row `verified`. See [download-script.md](download-script.md#functions).
* **Endpoint:** the Hub a run asks and its script downloads from, `https://huggingface.co` by default. See [cli.md](cli.md#add).
* **Gated:** a repository whose files need its terms accepted and a token; see [cli.md](cli.md#gated-repositories).

## Models

* **Repository:** a Hugging Face model repository, `OWNER/NAME`, as `unsloth/Qwen3.8-27B-GGUF`: a Git repository of a model's files, the owner often a quantizer rather than the lab; a script pins each to a commit. A REPO argument names one, with an optional `@REVISION` and patterns. See [cli.md](cli.md#add).
* **Model:** an entry in models.dev, as `alibaba/qwen3.8-27b`, `LAB/MODEL`; its weights are on Hugging Face.
* **Lab:** a model's maker, models.dev's folder name for it, as `alibaba`.
* **Base:** a model's first Hugging Face repository, its own weights, from which variants are made.
* **Variant:** a repository of a base's weights in one format and quantization, as an MLX 4-bit or a GGUF Q4_K_M; see [selection.md](selection.md#variants).
* **Kind:** what `--variant` names: `mlx-4bit`, `mlx-8bit`, `gguf-q4_k_m`, `gguf-q8_0`, or `original`, the base itself. See [cli.md](cli.md#pick).
* **Uploader:** a Hugging Face owner whose variants are asked for besides the base's own, as `mlx-community`. See [selection.md](selection.md#variants).
* **Type:** models.dev's kind of model: `chat` when it gives none, or a specialty, as `embedding` or `transcription`.
* **General:** a model of type `chat` with text among its outputs; `pick` considers only these. See [selection.md](selection.md#candidates).
* **Specialty:** any model not general, as an image, speech, or embedding model.
* **Modalities:** what a model takes and outputs, written `TI→T`, from models.dev. See [selection.md](selection.md#modalities).
* **Media:** the letters of modalities: `T` text, `I` image, `A` audio, `V` video, as `--takes` and `--outputs` give them.
* **Mixture of experts:** a model whose layers route each token to a few of many experts, so it reads only part of its weights per token.
* **Resident part:** what a mixture-of-experts model needs in memory for every token, all but its routed experts.
* **Active size:** the GB a mixture-of-experts variant reads per token, shown in the index's Size column in parentheses.

## Choosing

* **Candidate:** a general, open-weight model with a Hugging Face repository, released in the window, not excluded, with the media asked for; what a rule can pick. See [selection.md](selection.md#candidates).
* **Window:** the release dates a rule considers, `--since` to before `--before`.
* **Rule:** one `pick` command: a band, a ranking, labs, and a window. See [cli.md](cli.md#pick).
* **Band:** the sizes a rule takes, `[MIN..]MAX`, as `12GB..32GB`, either held whole (`--memory`) or resident (`--resident`). See [selection.md](selection.md#bands).
* **Held whole:** a variant whose every byte fits in the band, as `--memory` takes.
* **Resident (band):** a variant too big to hold whole whose resident part fits, its experts read from storage, as `--resident` takes.
* **Ranking:** how a rule orders candidates: `--popular N`, by downloads, or `--best N`, by score. See [selection.md](selection.md#ranking).
* **Popularity:** a model's recent Hugging Face downloads, over its repositories.
* **Peers:** the models a candidate is scored against: general models of any age whose base would fall in the band.
* **Score:** a model's mean percentile over the benchmarks it shares with its peers; none with too few.
* **Rank:** a pick's place by score among its peers, shown in the index as `32GB #1`.
* **Taken:** a variant an earlier line of a batch picked, counted by later lines without being written twice. See [selection.md](selection.md#taken).
* **Budget:** the most a run's picks may total, `--budget SIZE`; over it, nothing is written.

## Batches

* **Batch:** a file of `pick` and `add` lines, run by `model-hoarder batch` into one script. See [cli.md](cli.md#batch).
* **Group:** one batch file of the archive's rules, by ranking and size, as `popular-12GB.txt`, written as a script per kind. See [batches/README.md](../batches/README.md).
* **Named batch:** a batch kept for its own purpose, as `hand-picked.txt` or `modelfit-mini-64-text.txt`, beside the groups.

[^user-glossary]: The user's request, December 23, 2026, for a glossary of terms; the terms and wording are an agent's, from the docs as they stand.
