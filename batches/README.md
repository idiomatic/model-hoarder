# Batches

The archive's rules, a file per ranking and size, `RANKING-SZ.txt`, as `best-32GB.txt`: self-contained `pick` and `add` lines, every value written out, under comments saying what was chosen and why. The file format is in [docs/cli.md](../docs/cli.md#batch); how `pick` chooses, in [docs/selection.md](../docs/selection.md).[^user-lists][^user-groups]

## Running one

* **Command:** `model-hoarder batch batches/RANKING-SZ.txt --variant VARIANT > scripts/RANKING-SZ-VARIANT.sh`, without `--budget`, so the header matches the archive's copies, in this repository's root, for each of `mlx-4bit`, `mlx-8bit`, `gguf-q4_k_m`, and `gguf-q8_0`; a resident rule takes only a GGUF one.[^user-variant] The script lists the group's every pick, whatever's downloaded; run, it skips what's in place.
* **Script:** the group's record, pinning each repository's commit and each file's SHA-256, which the spec can't reproduce once the Hub moves on. Commit it with its spec's change, then copy it into the archive's `scripts/`, under the same name, and run it from the archive's root, as `sh scripts/SCRIPT`, as [docs/download-script.md](../docs/download-script.md#running-it) says; the two copies stay identical.[^user-scripts]
* **Changing:** once a group's script is written, change only the spec's comments; add rules as new lines or groups.

## Groups

* **Rankings:** `popular`, the most downloaded; `best`, the best scoring among their size; `diverse`, the labs' spread: the biggest labs' most popular (`--top-labs`), and every rule taking a lab once each (`--one-per-lab`).[^user-groups]
* **Sizes:** SZ, the most memory a model needs: 12 GB, a small machine's usable memory, whole or with a resident part that fits; then 12 to 32, 32 to 128, and 128 to 512 GB, whole.[^user-groups]
* **Repeats:** a rule both ranked and diverse, as `--popular 3 --one-per-lab`, is in both groups, and groups run alone, with independent lines, so a model fitting two bands, partly resident in 12 GB and whole in 32 GB, is taken in each, as two variants. The archive holds each variant once: a later run finds it in place. Run against the archive on December 23, 2026, the 12 to 32 GB rules took Qwen3.6-35B-A3B as an MLX 4-bit, 20.4 GB, beside the resident rules' GGUF. Complexity comes from layering groups, and running a script partly.[^user-groups]
* **History:** the archive was first written in three batches, by date: batch 0, four models chosen by hand, now [hand-picked.txt](hand-picked.txt); batch 1, models from 2026-07 on up to 128 GB, within 2 TB; batch 2, those up to 512 GB, and older ones from 2026-01 to 2026-06, within 5 TB. On December 23, 2026, the user regrouped their rules, each kept as written; the batches' specs and their scripts, `batch0.sh` to `batch2.sh`, are in Git's history, and the archive's `scripts/` keeps the scripts, the record of what was downloaded.[^user-groups]

| Group | Rules | Scripts (one per variant) | Notes |
|---|---|---|---|
| [popular-12GB](popular-12GB.txt), [best-12GB](best-12GB.txt), [diverse-12GB](diverse-12GB.txt) | Up to 12 GB, whole or resident, each window | [popular-12GB-*.sh](../scripts/popular-12GB-mlx-4bit.sh), [best-12GB-*.sh](../scripts/best-12GB-mlx-4bit.sh), [diverse-12GB-*.sh](../scripts/diverse-12GB-mlx-4bit.sh) | The resident rules take MiniCPM-V-4.7-35B-A3B and Inkling-2-Mini rather than KAT-Coder and flint since the code review of December 22, 2026, after which batch 1's script was written again. |
| [popular-32GB](popular-32GB.txt), [best-32GB](best-32GB.txt), [diverse-32GB](diverse-32GB.txt) | 12 to 32 GB, a lab once each | [popular-32GB-*.sh](../scripts/popular-32GB-mlx-4bit.sh), [best-32GB-*.sh](../scripts/best-32GB-mlx-4bit.sh), [diverse-32GB-*.sh](../scripts/diverse-32GB-mlx-4bit.sh) | The rule for best from 2026-07 on excludes Nemotron-3.5-Lightning-30B-A3B, which a since-dropped score gap kept out of batch 1's first script. |
| [popular-128GB](popular-128GB.txt), [best-128GB](best-128GB.txt), [diverse-128GB](diverse-128GB.txt) | 32 to 128 GB, a lab once each | [popular-128GB-*.sh](../scripts/popular-128GB-mlx-4bit.sh), [best-128GB-*.sh](../scripts/best-128GB-mlx-4bit.sh), [diverse-128GB-*.sh](../scripts/diverse-128GB-mlx-4bit.sh) | |
| [popular-512GB](popular-512GB.txt), [best-512GB](best-512GB.txt), [diverse-512GB](diverse-512GB.txt) | 128 to 512 GB, a lab once each | [popular-512GB-*.sh](../scripts/popular-512GB-mlx-4bit.sh), [best-512GB-*.sh](../scripts/best-512GB-mlx-4bit.sh), [diverse-512GB-*.sh](../scripts/diverse-512GB-mlx-4bit.sh) | |
| [hand-picked](hand-picked.txt) | Batch 0's four models, chosen by hand from the user's notes: 197.3 GB | [hand-picked.sh](../scripts/hand-picked.sh) | Pinned; no rule chose them. |

## Named batches

* **Named:** a list of the user's, as `google-top-open-medium.txt`, resolved to pinned `add` lines, each under a comment naming the model and why that variant; it may repeat what other files hold, as the same variant or another; its script is written as a group's is.[^user-named]

| Batch | Picks | Script |
|---|---|---|
| [google-top-open-medium](google-top-open-medium.txt) | The user's list of medium models, mostly GGUF 4-bit: 9 repositories, 599.0 GB | [google-top-open-medium.sh](../scripts/google-top-open-medium.sh) |
| [google-top-open-moe-for-swe](google-top-open-moe-for-swe.txt) | The user's list of mixture-of-experts models for software engineering: 5 repositories, 3035.1 GB | [google-top-open-moe-for-swe.sh](../scripts/google-top-open-moe-for-swe.sh) |
| [modelfit-mini-64-text](modelfit-mini-64-text.txt) | modelfit.io's text models for a 64 GB Mac mini: 6 repositories, 152.6 GB | [modelfit-mini-64-text.sh](../scripts/modelfit-mini-64-text.sh) |
| [modelfit-studio-128-text](modelfit-studio-128-text.txt) | modelfit.io's text models for a 128 GB Mac Studio: 8 repositories, 437.3 GB | [modelfit-studio-128-text.sh](../scripts/modelfit-studio-128-text.sh) |
| [modelfit-studio-256-text](modelfit-studio-256-text.txt) | modelfit.io's text models for a 256 GB Mac Studio: 16 repositories, 1164.9 GB | [modelfit-studio-256-text.sh](../scripts/modelfit-studio-256-text.sh) |

[^user-lists]: The user's request, December 22, 2026, to simplify or eliminate list files, and choice of batch files of command lines.
[^user-named]: The user's lists and direction, December 22, 2026, that named batches may overlap; resolving them to pinned `add` lines, an agent's, approved.
[^user-groups]: The user's requests, December 23, 2026, to rearrange the batches into size groups, `size-SZ`, then into `popular-SZ`, `best-SZ`, and `diverse-SZ`, repeating a model that fits several, leaving the named batches alone; and choices that a rule taking a lab once each goes in both its ranking's group and `diverse`'s, and that batch 0's models get a file of their own. The bands, keeping the batches' scripts, and the details, an agent's.
[^user-variant]: The user's request, December 23, 2026, for a script per variant through the batch command's `--variant`, over the same ranking-and-size files.
[^user-scripts]: The user's suggestion, December 22, 2026, to keep the scripts in Git; the layout, an agent's.
