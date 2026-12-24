# Selection

How `pick` chooses models, and so how a batch's lines do. Option syntax is in [cli.md](cli.md#pick); the archive's rules in [batches/](../batches/README.md).

## Aims

* **Popular, good, and diverse:** the archive weighs popularity and benchmark scores, and spans labs rather than taking only the top lab's models.[^user-objective]
* **Recent:** a bias for current models, current benchmarks, and recent results, from 2026-07-01 on; older ones count only where nothing recent serves.[^user-recency]
* **Published scores:** scores come from published benchmark results, not benchmarks run locally; see [sources.md](sources.md#scores).[^user-objective]
* **Rules, not weights:** each `pick` line is one rule: so many models in a band of memory, by popularity or score, under a constraint on labs; a batch is a file of them.[^user-pick]

## Candidates

* **Who:** models.dev's open-weight general text models with a Hugging Face repository, released on or after `--since` and before `--before`, where given, and not `--exclude`d, read from `--models-dev` with [corrections](sources.md#corrections) applied. General means type `chat` (or none) with text among its outputs; specialties (embedding, reranking, decision, speech, transcription, image, video, and extraction models) are left out.[^user-plan-filters] A model's first repository is its base.
* **Media:** `--takes` and `--outputs` keep only models whose [modalities](#modalities) include every medium named, as `--takes I` for models that read images; a model without them is left out. Within general models, so `--outputs` narrows to those that output text and more.[^user-modalities]
* **Window:** `--since` and `--before` compare release dates as text, so `--before 2026-07` ends with June. Models outside the window, excluded, or without the media asked for remain score peers.[^user-batch2]
* **Popularity:** its repositories' recent Hugging Face downloads, one request each, which also gives its base's parameter count; asked for every general model, peers included.

## Variants

* **Matrix:** the archive is a sparse matrix of models by variants (the original weights and each pre-quantized download), each cell chosen on its own.[^user-variants]
* **Pre-quantized:** variants are downloaded as published, not quantized locally.[^user-variants]
* **Uploaders:** the base model's owner, mlx-community, lmstudio-community, unsloth, and bartowski; others' quantizations, mostly fine-tunes and one-offs, are left out. A variant counts only with at least its kind's least bytes per base parameter (below), or 1 GB if the base's total is unknown, so a partial upload (an MTP draft head) isn't taken for a model.[^user-variant-sources]
* **Kinds:** a rule takes one variant, `--variant`'s: `mlx-4bit` (its default for `--memory`, the most useful soon on Apple silicon), `mlx-8bit`, `gguf-q4_k_m` (its default for `--resident`), `gguf-q8_0`, or `original`, the base repository's own weights, as published.[^user-variants][^user-variant]
* **Chosen:** for MLX, its most downloaded repository of that kind, of the 10 most downloaded sized; for GGUF, the quantization's files from the first of the 3 most downloaded GGUF repositories to have them; for `original`, the base repository, every file, none if it's gated to the token. A repository's quantization is its largest group of `.gguf` files with `Q4_K_M` or `Q8_0` in their names, the parts of a split file (`-00001-of-00003`) grouped, so a draft head (`MTP/`) or an old copy beside it isn't downloaded too.[^user-variants]
* **Bytes per parameter:** a whole model in each kind takes, typically, then at least and at most: 4-bit, 0.55, 0.35 to 0.7, as some tensors stay unquantized; 8-bit, 1.05, 0.7 to 1.3; `original`, 2.0, 0.35 to 2.2, from MXFP4 to BF16. Scores place peers by the typical, lookups are skipped outside the range, and a variant under the least is a partial upload.[^memory]
* **Mechanical:** round-to-nearest quantizations (MLX 4-bit and 8-bit from `mlx_lm.convert`, GGUF Q8_0, and Q4_K_M without an importance matrix) follow from the original weights and the tool's version, so the original can regenerate them, given hardware that holds it.[^memory]
* **Not mechanical:** these can't be regenerated from the original at the same quality, so they're worth archiving as published:[^memory]
  * **Trained:** quantization-aware checkpoints (Gemma's QAT, gpt-oss's MXFP4) and distilled ones (MLX DWQ).
  * **Calibrated:** GGUF IQ quants and imatrix K-quants, Unsloth's dynamic (UD) quants, AWQ, and GPTQ, which depend on calibration data and on running the full model over it.
  * **Native:** releases in reduced precision (DeepSeek in FP8, gpt-oss in MXFP4), where that is the original.

## Bands

* **`--memory BAND`:** models whose whole variant needs memory in BAND, `[MIN..]MAX`, each a size with its unit, more than MIN (none if omitted) and at most MAX: `12GB`, `12GB..32GB`.[^user-memory-groups]
* **`--resident BAND`:** models too big to hold whole in BAND, as neither their GGUF nor the MLX of its bits fits it, but whose resident part fits it, the rest read from storage as needed, reading at most 1 GB per token. Today these are mixture-of-experts models, whose experts are read as a token needs them, by llama.cpp from a GGUF.[^user-resident]
* **Overlap:** bands may overlap, and a model may fit more than one, as a mixture-of-experts model may be held whole in 32 GB or partly resident in 12; a model is taken in each band whose rule ranks it, as the variant that band chooses.[^user-independent]
* **Active size:** the GB a mixture-of-experts variant uses per token, shown in the index: the active parameters its name states (`35B-A3B`: 3 billion; the model's id, its base's, or for MLX, its variant's), at the variant's bytes per parameter (its size over the base's total, else 0.55); else the base's config, as `variants` estimates it. Names come first, as a config's estimate counts embedding tables in full, though a token reads one row: Qwen4-35B-A3B's came to 14.5 GB, its name's to 1.7.[^user-active]
* **Limit:** `--resident` assumes llama.cpp, which reads GGUF experts from storage as needed; the estimates are as `variants`' are.[^memory]

## Ranking

* **`--popular N`, `--best N`:** the N most downloaded models in the band, or the N best scoring among their size.
* **Peers:** a model is scored against the band's peers: general models of any age, not only those in the window, whose base, at its variant's typical bytes per parameter, would fall in the band, or for `--resident`, above it, known from parameter counts before any lookup. Among them, within each group of benchmark entries sharing a name (ignoring case) and version, whatever their metric label, with at least 10 peers, a model's percentile from its best entry, higher being better.[^user-peer-scores]
* **Score:** the mean of its percentiles, if it has at least 2, else none; a band whose peers share too few benchmarks gets no picks by score, and a model whose parameter count is unknown can't be placed among peers, so it's never scored.[^user-peer-scores]
* **Shown:** the index shows a pick's place among them, not its score, as `32GB #1`; see [download-script.md](download-script.md#index).[^user-rank]
* **Labs:** `--one-per-lab` takes at most one model per lab; `--top-labs L` takes N models from each of the L labs with the most downloads, counting their eligible models (in the window, not excluded, with the media asked for) of any size, ties broken by the lab's name, so `--popular 1 --top-labs 20` is each big lab's most popular. Without either, any number from one lab.
* **Ranks:** a rule walks its ranking, counting a model once its variant is found in the band, so `popular #N` and `best #N` are ranks within the band. A base with too many or too few parameters for the band, at its variant's range of bytes per parameter, is skipped without a lookup; a lookup, about a dozen requests, happens once a run per model, and a ranking looks up at most 200 models over all its labs, earlier lookups included.
* **Failed lookups:** if a request in a lookup fails, or a models.dev file can't be read, the model is named on stderr and nothing is written (exit 1), rather than a script silently missing it. A repository missing or gated to the token isn't a failure: its base is of unknown size, or its GGUF repository skipped. A repository whose downloads can't be read counts as none, with a warning.

## Taken

* **No archive:** rules plan from models.dev and the Hub alone, never from what's downloaded; the script skips what's in place.[^user-no-archive]
* **Taken:** in a batch, a variant an earlier line took counts as taken for later lines, from any uploader, so a change in the most downloaded uploader doesn't take it twice; a GGUF repository counts only with a file of the chosen quantization, `Q4_K_M` or `Q8_0`, in its name. Another variant of the same model doesn't count, so each line takes what it would alone, and the script holds each repository once.[^user-independent]
* **Places:** a taken model fills its place in the rule's count and its lab's but isn't written again or counted toward the budget, so rules don't skip past it to weaker ones.[^user-lists]
* **Budget:** `--budget SIZE` caps a run's picks, as `5TB`, by their variants' sizes, not their listings'; `add` lines don't count toward it. Over it, nothing is written.


## Modalities

What a model takes and outputs, from models.dev's `[modalities]`, written as `TI→T`: the letters of its inputs, `→`, then those of its outputs.[^user-modalities]

* **Letters:** `T` text, `I` image, `A` audio, `V` video, always in that order, as `TIAV→TA`.[^user-modalities]
* **From models.dev:** a MIME type counts as its first part, as `image/png` for `I`; a PDF (`pdf`, `application/pdf`) as `TI`, as models read its pages; outputs that aren't media (`embedding`, `reranking`, `decision`) as none, so an embedding model is `T→`, its kind left to `type`.[^memory]
* **Unknown:** empty, for a model without `[modalities]`; none of models.dev's 498 open-weight models lacked one on December 23, 2026, so Hugging Face's `pipeline_tag` isn't read as a fallback.[^user-modalities]
* **Shown:** in `candidates`' `modalities` column and the index's I/O column; blank in the index for repositories named by hand.
* **Prior art:** catalogs' schemas are surveyed in [sources.md](sources.md#model-characterization); this follows OpenRouter's and models.dev's input and output lists, in a denser notation.[^user-modalities]

## Output

* **Script:** the download script, as [download-script.md](download-script.md) describes, the command in its header.
* **Note:** each repository's comment in the script, `# BAND, popular|best #N[ of its lab]: LAB/MODEL, needs X GB`; downloads and score are in its index row.[^user-tiny-comment]
* **Index row:** the variant, its modalities, the size with the GB used per token, downloads, its rank among its size, and each [benchmark](benchmarks.md)'s best entry on models.dev.

## Prior art

* **Picks by memory:** [modelfit.io](https://modelfit.io) and [The Local LLM Cheat Sheet for 2027](https://medium.com/data-science-collective/the-local-llm-cheat-sheet-for-2027-which-model-file-and-app-for-your-mac-or-gpu-642c7a25d67d) recommend a model and quantization for a machine's memory.[^user-notes]

[^user-objective]: The user's restatement of the objective, December 2026.
[^user-pick]: The user's redefinition, December 22, 2026: a batch as self-contained lines, each a rule of a band, a ranking, a count, and labs, as `--memory 32 --popular 10`; `pick` and the option names are an agent's, approved.
[^user-plan-filters]: The user's direction, December 2026: popularity is flawed over all time, so `--since`; and batch 1 omits specialties. Which types count as specialties is an agent's reading of models.dev's schema.
[^user-batch2]: The user's batch 2 choices, December 22, 2026, in batch 2's spec, now its rules in [batches/](../batches/README.md)'s groups: older models in a window, and earlier batches counted; `--before` and the archive's matching are an agent's design, approved with the spec.
[^user-variants]: The user's direction on quantizations, December 2026: multiple pre-quantized downloads in a sparse matrix, MLX 4-bit first.
[^user-variant-sources]: The user's approval, December 2026, of an agent's proposal for slice 3: these uploaders, MLX 4-bit sized first, and bases given explicitly.
[^user-memory-groups]: The user's suggestion, December 2026: groups named by the minimum memory a model needs, rather than a new namespace of tier numbers; now a band on each line.
[^user-resident]: The user's request, December 22, 2026, for a term not tied to a technology or architecture for a model only partly in memory; `--resident` is an agent's.
[^user-active]: The user's suggestion, December 2026, that sizes show active parameters "per conventions"; reading them from names, after the config's estimate proved wrong for Qwen4-35B-A3B, is an agent's.
[^user-peer-scores]: The user's direction, December 2026: "best scoring" means within the tier; scoring among models of the band's size, peers placed by parameter count, is an agent's suggestion, taken.
[^user-lists]: The user's request, December 22, 2026, to simplify or eliminate list files, and choice of batch files of command lines; reading the archive's manifests, notes in the script, and `--exclude` are an agent's proposal, approved.
[^user-notes]: The user's notes, `notes.md`, folded into the docs in December 2026.
[^user-rank]: The user's redesign of the Score column, December 22, 2026: a rank, as `32GB #1`, headed Rank, with no marker for resident bands.
[^user-independent]: The user's choice, December 23, 2026, of independent lines, a batch's complexity coming from layering batches and running scripts partly, as repeats cost little; settling the overlap left open on December 22, 2026.
[^user-no-archive]: The user's direction, December 23, 2026, that `pick` and `batch` have no concern over what's already downloaded, removing `--archive`; what's in place is the script's to skip.
[^user-tiny-comment]: The user's request, December 23, 2026, to cut what the comment above a repository repeats from its row.
[^user-variant]: The user's request, December 23, 2026, for scripts by variant, through `--variant`; the five variants and their spelling, the user's choices; the bytes per parameter, and resident GGUF weighed against the MLX of its bits, an agent's.
[^memory]: Suggested by an agent, with no source.
[^user-modalities]: The user's direction, December 23, 2026: a modalities dimension of input and output booleans, written `TI->T` for column width, then `TI→T`, as a browser broke lines after `-`, as a column in `candidates` and the index, with `pick` filters, models.dev alone for now; the letters, option names, and PDF rule are an agent's.
[^user-recency]: The user's direction, December 23, 2026: a bias for current models, current benchmarks, and by extension recent results, with 2026-07-01 as a starting cut-off.
