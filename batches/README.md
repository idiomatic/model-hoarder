# Batches

The archive's picks are specs here, one per ranking and size, `RANKING-SZ.txt`: RANKING `popular`, `best`, or `diverse`, and SZ the most memory its models need, as `best-32GB.txt`; self-contained `pick` and `add` lines, every value written out, under comments saying what was chosen and why. A group's record is the download script `model-hoarder batch` writes from it, kept apart in [scripts/](../scripts/) as `RANKING-SZ.sh`, the name it has in the archive's root, pinning each repository's commit and each file's SHA-256, which the spec can't reproduce once the Hub moves on; the format is in [docs/cli.md](../docs/cli.md#batch), and how `pick` chooses in [docs/selection.md](../docs/selection.md).[^user-lists][^user-groups]

## Running one

* **Command:** `model-hoarder batch batches/RANKING-SZ.txt --archive ARCHIVE --budget SIZE > scripts/RANKING-SZ.sh`, in this repository's root, with the archive's root as ARCHIVE, so what it already holds isn't picked again.
* **Script:** commit `scripts/RANKING-SZ.sh` with its spec's change, then copy it into the archive's root and run it there, as [docs/download-script.md](../docs/download-script.md#running-it) says; the two copies stay identical, so a regenerated script is a commit too.[^user-scripts]
* **Rerunning:** against an archive that already holds the group, it writes an empty script; with newer data, it writes what has changed.
* **Changing:** once a group's script is written, change only its comments, and leave the script as written; add rules in a new line, or a new group.

## Groups

* **Rankings:** `popular`, the most downloaded; `best`, the best scoring among their size; `diverse`, the labs' spread: the biggest labs' most popular (`--top-labs`), and every rule taking a lab once each (`--one-per-lab`).[^user-groups]
* **Repeated:** a rule both ranked and diverse, as `--popular 3 --one-per-lab`, is in its ranking's group and in `diverse`'s, and a model a rule takes is in each group it's in; the archive holds it once, as a later group's run finds it there.[^user-groups]
* **Sizes:** 12 GB, a small machine's usable memory, whole or with a resident part that fits; then 12 to 32, 32 to 128, and 128 to 512 GB, whole.[^user-groups]
* **From batches:** the archive was first written in three batches, by date: batch 0, four models chosen by hand; batch 1, models from 2026-07 on up to 128 GB, within 2 TB; batch 2, those up to 512 GB, and older ones from 2026-01 to 2026-06, within 5 TB. On December 23, 2026, the user regrouped their rules by size, then by ranking and size, each rule kept as written; batch 0's models are [hand-picked.txt](hand-picked.txt). The batches' specs are in Git's history.[^user-groups]
* **Batch scripts:** `batch0.sh`, `batch1.sh`, and `batch2.sh`, the scripts the batches wrote, stay in [scripts/](../scripts/) as they are in the archive's root, the record of what was downloaded; their picks are the groups' so far.
* **Across groups:** each group is run alone, and a batch's lines are independent, each taking what it would alone, so a model fitting two bands, as one partly resident in 12 GB and whole in 32 GB, is taken in both, as two variants, the repetition the user chose. Run against the archive on December 23, 2026, the 12 to 32 GB rules for older models took Qwen3.6-35B-A3B as an MLX 4-bit, 20.4 GB, beside the resident rules' GGUF that batch 2 held. Complexity comes from layering groups, and from running a script partly.[^user-groups]

| Group | Rules | Notes |
|---|---|---|
| [popular-12GB](popular-12GB.txt), [best-12GB](best-12GB.txt), [diverse-12GB](diverse-12GB.txt) | Up to 12 GB, whole or resident, each window | The resident rules take MiniCPM-V-4.7-35B-A3B and Inkling-2-Mini rather than KAT-Coder and flint since the code review of December 22, 2026, after which batch 1's script was written again. |
| [popular-32GB](popular-32GB.txt), [best-32GB](best-32GB.txt), [diverse-32GB](diverse-32GB.txt) | 12 to 32 GB, a lab once each | The rule for best from 2026-07 on excludes Nemotron-3.5-Lightning-30B-A3B, which a since-dropped score gap kept out of batch 1's first script. |
| [popular-128GB](popular-128GB.txt), [best-128GB](best-128GB.txt), [diverse-128GB](diverse-128GB.txt) | 32 to 128 GB, a lab once each | |
| [popular-512GB](popular-512GB.txt), [best-512GB](best-512GB.txt), [diverse-512GB](diverse-512GB.txt) | 128 to 512 GB, a lab once each | |
| [hand-picked](hand-picked.txt) | Batch 0's four models, chosen by hand from the user's notes: 197.3 GB | Pinned; no rule chose them. |

## Named batches

* **Named:** a list of the user's, as `top-open-medium.txt`, resolved to pinned `add` lines, each under a comment saying which model it is and why that variant; without a script yet.[^user-named]
* **Overlap:** a named batch may repeat what the groups or other named batches hold, as another variant or the same one.[^user-named]

| Batch | Picks | Script | Notes |
|---|---|---|---|
| [top-open-medium](top-open-medium.txt) | The user's list of medium models, mostly GGUF 4-bit: 9 repositories, 599.0 GB | | Named |
| [top-open-moe-for-swe](top-open-moe-for-swe.txt) | The user's list of mixture-of-experts models for software engineering: 5 repositories, 3035.1 GB | | Named |
| [modelfit-mini-64-text](modelfit-mini-64-text.txt) | modelfit.io's text models for a 64 GB Mac mini: 6 repositories, 152.6 GB | | Named |
| [modelfit-studio-128-text](modelfit-studio-128-text.txt) | modelfit.io's text models for a 128 GB Mac Studio: 8 repositories, 437.3 GB | | Named |
| [modelfit-studio-256-text](modelfit-studio-256-text.txt) | modelfit.io's text models for a 256 GB Mac Studio: 16 repositories, 1164.9 GB | | Named |

[^user-lists]: The user's request, December 22, 2026, to simplify or eliminate list files, and choice of batch files of command lines.
[^user-named]: The user's lists and direction, December 22, 2026, that named batches may overlap; resolving them to pinned `add` lines, an agent's, approved.
[^user-groups]: The user's requests, December 23, 2026, to rearrange the batches into size groups, `size-SZ`, then into `popular-SZ`, `best-SZ`, and `diverse-SZ`, repeating a model that fits several, leaving the named batches alone; and choices that a rule taking a lab once each goes in both its ranking's group and `diverse`'s, and that batch 0's models get a file of their own. The bands, keeping the batches' scripts, and the details, an agent's.
[^user-scripts]: The user's suggestion, December 22, 2026, to keep the scripts in Git; the layout, an agent's.
