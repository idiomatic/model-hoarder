# Changelog

## Unreleased

* The smallest band is 12 GB, from 12.5, in batches 1 and 2 and as `variants --ram`'s default.
* The index's Score column is now Rank: a pick's place by score among models of its size, as `32GB #1`, rather than its percentile.
* `pick` fails, writing nothing, when a request in a lookup fails (a repository missing or gated to the token isn't a failure) or a models.dev file can't be read, rather than picking without the model; and refuses a batch line of more than 256 words rather than cutting it short.
* `pick --resident` takes only models whose GGUF, too, is too big to hold whole in the band; its GGUF is the repository's largest group of Q4_K_M files, so a draft head or an old copy isn't downloaded too; and an archived GGUF repository counts as holding it only if its manifest lists a Q4_K_M file.
* A ranking looks up at most 200 models over all its labs, and skips by parameter count only models that couldn't fit at 0.35 to 0.7 bytes a parameter.
* `model-hoarder pick` applies one rule, a band of memory (`--memory` or `--resident`), a ranking (`--popular N` or `--best N`), labs (`--one-per-lab` or `--top-labs L`), and a release window, and writes the download script, with a comment above each repository saying why it was picked; `model-hoarder batch FILE` runs a file of `pick` and `add` lines into one script, each line counting earlier lines' picks; `--archive DIR` counts what an archive's manifests hold, in the same variant from any uploader; `--budget TB` caps the total; `--exclude LAB/MODEL` leaves a model out.
* Sizes are written with their unit, `12.5GB` or `5TB`, in `pick`'s bands, `--budget`, and `variants --ram`.
* Renamed from model-archive to model-hoarder: the command, its cache (`~/.cache/model-hoarder`), and its config (`~/.config/model-hoarder`).
* `pick` takes a mixture-of-experts model's active size from the `A<N>B` in its name where there is one, rather than its config, which counts embedding tables in full.
* `add`, `variants`, `pick`, and `batch` cache the Hub's answers in `~/.cache/model-hoarder`: answers about a commit until deleted, others for `--max-age` hours, 24 by default.
* The download script has one `curl -Z` line per repository, fetching 4 files at once by default (`--parallel`).
* The Podman command in docs/script.md adds `-it`, so Ctrl-C stops a run at once.
* The download script keeps an index of the archive in its `README.md`, editing its table in place so prose around it stays: a row per repository with its variant, size, downloads, scores, and whether its files checked out, from `ixadd` and `ixcheck` lines. Each repository gets a manifest, `OWNER/NAME.sha256`, and its check is `sha256sum -c` on it, so `sha256sum -c */*.sha256` checks the archive without a script, and a check prints only failures; and each repository's files are announced by one `echo` line instead of a progress line per file; `--progress bar` is removed.
* `model-hoarder variants` lists base models' quantized variants from their owners and known uploaders, classified by format and quantization, with MLX 4-bit sizes, and how much of each is routed experts, resident, and read per token, and whether it fits in `--ram`.
* `model-hoarder candidates` and `benchmarks` list models.dev's open-weight models, with their Hugging Face repositories, and their benchmark entries, as tab-separated tables.
* `model-hoarder add` writes a download script for Hugging Face repositories named by hand: pinned to commits, with checksums, a `curl` line naming each path once (through URL globs) and a check line per file, progress options, globs to pick files, list files, gated repositories through the downloader's own token, and a choice of endpoint.
