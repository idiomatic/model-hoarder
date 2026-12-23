# Batches

Each batch of the archive is a spec here, `batchN.txt`: self-contained `pick` and `add` lines, every value written out, under comments saying what was chosen and why. Its record is the download script `model-hoarder batch` wrote from it, kept apart in [scripts/](../scripts/) as `batchN.sh`, the name it has in the archive's root, pinning each repository's commit and each file's SHA-256, which the spec can't reproduce once the Hub moves on; the format is in [docs/cli.md](../docs/cli.md#batch), and how `pick` chooses in [docs/selection.md](../docs/selection.md).[^user-lists]

## Running one

* **Command:** `model-hoarder batch batches/batchN.txt --archive ARCHIVE --budget SIZE > scripts/batchN.sh`, in this repository's root, with the archive's root as ARCHIVE, so what it already holds isn't picked again.
* **Script:** commit `scripts/batchN.sh` with its spec's change, then copy it into the archive's root and run it there, as [docs/download-script.md](../docs/download-script.md#running-it) says; the two copies stay identical, so a regenerated script is a commit too.[^user-scripts]
* **Rerunning:** against an archive that already holds the batch, it writes an empty script; with newer data, it writes what has changed.
* **Changing:** add a spec for each new batch; once its script is written, change only its comments, and leave the script as written. One exception, the user's: on December 22, 2026, the smallest band became 12 GB, from 12.5, in batches 1 and 2 too; it changed none of their picks.

## Batches

| Batch | Picks | Script | Notes |
|---|---|---|---|
| [0](batch0.txt) | 4 models chosen by hand before batch 1: 4 repositories, 197.3 GB | [batch0.sh](../scripts/batch0.sh) | |
| [1](batch1.txt) | Models from 2026-07 on, up to 128 GB, within 2 TB: 15 repositories, 307.3 GB | [batch1.sh](../scripts/batch1.sh) | Its line up to 32 GB excludes Nemotron-3.5-Lightning-30B-A3B, which a since-dropped score gap kept out of its first script. Its script was written again after the code review of December 22, 2026, whose fixes have its rules take MiniCPM-V-4.7-35B-A3B and Inkling-2-Mini resident rather than KAT-Coder and flint. |
| [2](batch2.txt) | Models up to 512 GB from 2026-07 on, and older models from 2026-01 to 2026-06, within 5 TB: 24 repositories, 2712.2 GB | [batch2.sh](../scripts/batch2.sh) | |

[^user-lists]: The user's request, December 22, 2026, to simplify or eliminate list files, and choice of batch files of command lines.
[^user-scripts]: The user's suggestion, December 22, 2026, to keep the scripts in Git; the layout, an agent's.
