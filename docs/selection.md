# Selection

How `pick` chooses models, line by line, and so how a batch does. The options are in [cli.md](cli.md#pick); batches in [batches/](../batches/README.md).

## Aims

* **Popular, good, and diverse:** the archive weighs popularity and benchmark scores, and spans labs rather than taking only the top lab's models.[^user-objective]
* **Published scores:** scores come from published benchmark results, not benchmarks run locally; see [sources.md](sources.md#scores).[^user-objective]
* **Rules, not weights:** each `pick` line is one rule: so many models whose variant needs a band of memory, by popularity or by score, under a constraint on labs. A batch is a file of such lines.[^user-pick]

## Candidates

* **Who:** models.dev's open-weight general text models with a Hugging Face repository, released on or after `--since` and before `--before`, where given, and not `--exclude`d, read from `--models-dev` with [corrections](sources.md#corrections) applied. General means type `chat` (or none) with text among its outputs; specialties (embedding, reranking, decision, speech, transcription, image, video, and extraction models) are left out.[^user-plan-filters] A model's first repository is its base.
* **Window:** `--since` and `--before` compare release dates as text, so `--before 2026-07` ends with June. Models outside the window, or excluded, remain score peers.[^user-batch2]
* **Popularity:** its repositories' recent downloads on Hugging Face, one request each, which also gives its base's parameter count; asked for every general model, peers included, and cached.

## Variants

* **Matrix:** the archive is a sparse matrix of models by variants (the original weights and each pre-quantized download), each cell chosen on its own.[^user-variants]
* **Pre-quantized:** variants are downloaded as published, not quantized locally.[^user-variants]
* **Uploaders:** the base model's owner, mlx-community, lmstudio-community, unsloth, and bartowski; others' quantizations, mostly fine-tunes and one-offs, are left out. A variant counts only with at least 0.35 bytes per base parameter, or 1 GB if the base's total is unknown, so a partial upload (an MTP draft head) isn't taken for a model.[^user-variant-sources]
* **Chosen:** its most downloaded MLX 4-bit, the most useful soon on Apple silicon, needing its size; or, for `--resident`, a GGUF Q4_K_M from the first of the 3 most downloaded GGUF repositories to have one, needing its resident part. A repository's Q4_K_M is its largest group of `.gguf` files with `Q4_K_M` in their names, the parts of a split file (`-00001-of-00003`) grouped, so a draft head (`MTP/`) or an old copy beside it isn't downloaded too. The original weights of the largest models (FP16 or larger, at trillions of parameters) are skipped at first.[^user-variants]
* **Mechanical:** round-to-nearest quantizations (MLX 4-bit and 8-bit from `mlx_lm.convert`, GGUF Q8_0, and Q4_K_M without an importance matrix) follow from the original weights and the tool's version, so the original can regenerate them, given hardware that holds it.[^memory]
* **Not mechanical:** these can't be regenerated from the original at the same quality, so they're worth archiving as published:[^memory]
  * **Trained:** quantization-aware checkpoints (Gemma's QAT, gpt-oss's MXFP4) and distilled ones (MLX DWQ).
  * **Calibrated:** GGUF IQ quants and imatrix K-quants, Unsloth's dynamic (UD) quants, AWQ, and GPTQ, which depend on calibration data and on running the full model over it.
  * **Native:** releases in reduced precision (DeepSeek in FP8, gpt-oss in MXFP4), where that is the original.

## Bands

* **`--memory BAND`:** models whose whole variant needs memory in BAND, `[MIN..]MAX`, each a size with its unit, more than MIN (none if omitted) and at most MAX: `12GB`, `12GB..32GB`.[^user-memory-groups]
* **`--resident BAND`:** models too big to hold whole in BAND, as neither their MLX 4-bit nor their GGUF fits it, but whose resident part fits it, the rest read from storage as needed, reading at most 1 GB per token. Today these are mixture-of-experts models, whose experts are read as a token needs them, by llama.cpp from a GGUF.[^user-resident]
* **Overlap:** bands may overlap, and a model may fit more than one, as a mixture-of-experts model may be held whole in 32 GB or partly resident in 12; a model is taken in each band whose rule ranks it, as the variant that band chooses.[^user-independent]
* **Active size:** the GB a mixture-of-experts variant uses per token, shown in the index: from the active parameters a name states by convention (`35B-A3B`: 3 billion), the model's id, its base's, or its variant's, at the variant's bytes per parameter (its size over the base's total, else 0.55), else from the base's config as `variants` estimates it. The name comes first because a config's estimate counts embedding tables, of which a token reads only a row, as read in full: Qwen4-35B-A3B's came to 14.5 GB, its name's to 1.7.[^user-active]
* **Limit:** `--resident` assumes llama.cpp, which reads GGUF experts from storage as needed; the estimates are as `variants`' are.[^memory]

## Ranking

* **`--popular N`:** the N most downloaded models in the band. **`--best N`:** the N best scoring among their size. N is 1 to 100.
* **Score, among its size:** a model is scored against the band's peers: general models of any age, not only those in the window, whose base, at 0.55 bytes per parameter (a typical 4-bit variant), would fall in the band, or for `--resident`, above it, known from parameter counts before any lookup. Among them, within each group of benchmark entries sharing a name (ignoring case) and version, whatever their metric label, with at least 10 peers, a model's percentile from its best entry, higher being better; its score is the mean over its benchmarks, if it has at least 2, else none, and a band whose peers share too few benchmarks gets no picks by score.[^user-peer-scores] The index shows a pick's place among them, not its score, as `32GB #1`; see [download-script.md](download-script.md#index).[^user-rank]
* **Labs:** `--one-per-lab` takes at most one model per lab; `--top-labs L` takes N models from each of the L labs with the most downloads, so `--popular 1 --top-labs 20` is each big lab's most popular. Without either, any number from one lab.
* **Ranks:** a rule walks its ranking, counting a model once its variant is found in the band, so `popular #N` and `best #N` are ranks within the band. A model whose base has too many or too few parameters for the band, at 0.35 to 0.7 bytes each, is skipped without a lookup; a model is looked up once a run, at about a dozen requests, and a ranking looks up at most 200 models, over all its labs, those already looked up included.
* **Failed lookups:** a model whose variants can't be looked up, as when a request to the Hub fails (a repository missing, or gated to the token, isn't a failure: its base is of unknown size, or its GGUF repository skipped), is named on stderr, and nothing is written, with exit status 1, rather than a script silently missing it; a repository whose downloads can't be read counts as none, with a warning. Likewise if any of models.dev's files can't be read.

## Archived and taken

* **Archived:** with `--archive DIR`, the repositories there with a manifest, `OWNER/NAME.sha256`, count as archived, up to 100,000. A model a rule takes is archived if any repository holding its chosen variant is, its chosen one or the same format and quantization from another uploader, so a change in which uploader is most downloaded doesn't take it again, while another variant of it, such as an 8-bit one, doesn't count. A GGUF repository holds many quantizations, so it counts only if its manifest lists a `.gguf` file with `Q4_K_M` in its name.[^user-lists]
* **Taken:** in a batch, a variant an earlier line took, in any repository, as for archived ones, counts as taken for later lines; another variant of the same model doesn't, so each line takes what it would alone, and the script holds each repository once.[^user-independent]
* **Places:** an archived or taken model fills its place in the rule's count and its lab's, but isn't written again or counted toward the budget, so a rerun writes only what has changed since, and rules don't skip past held models to take weaker ones.[^user-lists]
* **Budget:** `--budget SIZE` caps what a run adds, as `5TB`; over it, nothing is written.

## Output

* **Script:** the download script, as [download-script.md](download-script.md) describes, the command in its header.
* **Note:** each repository's comment in the script, `# BAND, popular|best #N[ of its lab]: LAB/MODEL, needs X GB; N downloads; score 0.NN among its size`.
* **Index row:** the variant, the size with the GB used per token, downloads, the score among its size, and each [benchmark](benchmarks.md)'s best entry on models.dev.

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
[^memory]: Suggested by an agent, with no source.
