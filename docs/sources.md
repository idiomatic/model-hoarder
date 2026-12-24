# Sources

Where model-hoarder's data comes from and which sources are used. Every one is untrusted, as [SECURITY.md](../SECURITY.md) says.[^user-trust]

## models.dev

* **What:** the model catalog: each model's family, release date, `open_weights`, license, type, `[[weights]]` links to its Hugging Face repositories, and `[[benchmarks]]`.[^user-modelsdev]
* **Read:** from its repository ([anomalyco/models.dev](https://github.com/anomalyco/models.dev), `models/<lab>/<model>.toml` on the `dev` branch), not its `api.json`, which omits benchmarks and weights.[^user-modelsdev]
* **Checkout:** a shallow Git submodule at [vendor/models.dev](../vendor/models.dev), tracking `dev`, read locally; `git submodule update --remote` refreshes it in one fetch rather than about 1,200 requests, and the pinned commit records which data a selection used.[^user-submodule]
* **Used by:** `candidates`, `benchmarks`, and `pick`; see [cli.md](cli.md#candidates-and-benchmarks). On December 22, 2026, 498 of its 1,180 model files were open-weight.[^user-modelsdev]
* **Benchmark entries:** each has a `name`, `score`, `metric`, and `source`, and may have a `version`, `variant`, `harness`, `dataset`, and `date`; names vary in case ("SWE-Bench Pro", "SWE-bench Pro"), and metric labels name one measure many ways. Which benchmarks, and for how many models, is in [benchmarks.md](benchmarks.md).[^user-modelsdev]
* **Coverage:** on December 21, 2026, 131 of the 294 open-weight models of 17 major labs had benchmarks, nearly all recent releases among them.[^user-modelsdev]

## Corrections

models.dev is crowd-edited and sometimes wrong for this project, as when an OCR model has no type and so reads as a chat model; corrections fix that locally, without forking it.[^user-corrections]

* **Files:** `corrections/models/LAB/MODEL.toml` in this repository, mirroring models.dev's `models/LAB/MODEL.toml`, read from the current folder by `candidates`, `benchmarks`, and `pick`.
* **Contents:** top-level fields that replace models.dev's, only `name`, `type`, `open_weights`, `release_date`, and `license`; any other key skips the model's file as invalid, with a message. A comment says why.
* **Reviewed:** like code, as part of this repository; refreshing the submodule never conflicts with them.
* **Limit:** `corrections/` is read from the current folder, whatever `--models-dev` says, so run from this repository's root to apply them.[^audit-corrections]
* **Limit:** a correction for a model models.dev renames or deletes is silently unused; `candidates`' `type` column shows whether one took effect.[^memory]
* **Upstream:** a correction that's plainly models.dev's error could be offered to it as a pull request, with the user's go-ahead each time.

## Hugging Face

* **Used for:** each model's popularity (recent downloads); its base's parameter count and config; its quantized variants; and the files, commits, and checksums the download script pins. The requests are in [cli.md](cli.md#variants), [selection.md](selection.md), and [the code](../src/hub.zig).[^user]
* **Uploaders:** listed in [selection.md](selection.md#variants).[^user-variant-sources]
* **Counts:** downloads include CI and servers fetching models, so they overstate use; the sources below would temper them.[^user-popularity]

## Model characterization

How other catalogs describe what a model does, surveyed December 23, 2026, for the [modalities](selection.md#modalities) column; they use four axes, under different names.[^user-modalities-survey]

* **Task label:** one name for input to output. Hugging Face's `pipeline_tag`, one of about 50 tasks such as `text-generation`, `image-text-to-text`, `text-to-video`, and `any-to-any` ("two or more modalities" in and out), from `huggingface.co/api/tasks`; ModelScope's `tasks`, mostly the same names; Kaggle's and Vertex AI Model Garden's task filters; Artificial Analysis's leaderboards, one per task (text to image, image editing, text to video, image to video, text to speech, speech to text).
* **Input and output lists:** OpenRouter's `architecture.input_modalities` and `output_modalities` (`text`, `image`, `audio`, `video`, `file`), with a summary such as `text+image->text`; models.dev's `modalities.input` and `output` (`text`, `image`, `audio`, `video`, `pdf`, MIME types in its version 2, plus outputs `embedding`, `reranking`, and `decision`); LiteLLM's `supported_modalities` and `supported_output_modalities`.
* **Kind:** what a model produces, when not media. models.dev's `type` (`chat`, `image`, `video`, `embedding`, `reranking`, `decision`, `transcription`, `speech`, `realtime`); LiteLLM's `mode`; LM Studio's `type` (`llm`, `embedding`, `decision`; formerly `vlm`).
* **Capability flags:** Ollama's `capabilities` (`completion`, `vision`, `tools`, `thinking`, `embedding`, and others), mixing input and output; LM Studio's `vision`, `trained_for_tool_use`, and `reasoning`; models.dev's `attachment`, `reasoning`, `tool_call`, and `structured_output`; LiteLLM's `supports_*`; OpenRouter's `supported_parameters`.
* **Taken:** input and output lists, as models.dev gives them, so a task label is derived, not stored; kinds stay in `type`. Capability flags aren't shown yet.[^user-modalities-survey]
* **Unverified:** LiteLLM's field names are from search results, its file too large to fetch; Ollama's capability values beyond its docs' are from third-party write-ups.

## Popularity, not yet used

Planned for later batches, as [DEVELOPMENT.md](../DEVELOPMENT.md) says:[^user-popularity]

* **Use:** [OpenRouter's rankings](https://openrouter.ai/rankings), weekly tokens served per model, scraped; its [models API](https://openrouter.ai/api/v1/models) maps each model to its `hugging_face_id` and flags `is_open_weight`.
* **Local use:** [Ollama's library](https://ollama.com/library?sort=popular), pull counts per model, scraped, as there's no API.
* **Chinese labs:** [ModelScope](https://modelscope.cn/models), where Chinese labs often publish first; its API (`/openapi/v1/models`) gives downloads, likes, parameters, and file size.
* **Derivatives:** how many fine-tunes and quantizations on Hugging Face name a model as their base, which also shows which variants exist.
* **Rankings:** [BenchLM](https://benchlm.ai/?source=Open+Weight), rankings across benchmarks, scraped.[^user-notes]

## Scores

Only models.dev's benchmark entries are used today, as [selection.md](selection.md#ranking) describes.

* **Independent first:** prefer one evaluator that runs every model the same way; a lab's own number often differs from an independent run, so lab-reported scores only fill gaps.[^user-scores]
* **Full precision:** every source scores the original weights, not a quantized variant; some quantizers' cards (Unsloth's) report KL divergence or perplexity for theirs, but no common source does.[^user-scores]
* **Not used:** Vals.ai and Scale's SEAL leaderboards cover mostly closed models; LMArena measures preference, not benchmarks.[^user-scores]

### Independent evaluators

* **[Artificial Analysis](https://artificialanalysis.ai/data-api):** its Intelligence Index; the `/api/v2/data/*` endpoints were retired on November 4, 2026.[^user-scores]
  * **Free tier:** `GET /api/v2/language/models/free?page=N`, 200 models a page, with the key from `~/.config/model-hoarder/aa-key` (mode 0600) in `x-api-key`; 100 requests per 24 hours; headline indices only. Per-benchmark scores, `/api/v2/language/models`, need Pro (403 for a free key).[^user-aa]
  * **Coverage, December 22, 2026:** 827 models, 110 with an Intelligence Index (v5.1), about 40 of them open-weight and mostly large; of batch 1's picks, it covers Qwen4 35B A3B, Muse Glimmer 1.5, and Mistral 5 Nano, and nothing up to 12 GB. Scores are per reasoning setting (Max, High, Non-reasoning); entries have names and slugs but no Hugging Face links, so matching models.dev needs a name table.[^user-aa]
  * **Cache:** given the daily quota, refetched at most daily, with each day's pages kept as `~/.cache/model-hoarder/artificialanalysis/YYYY-MM-DD/language-models-free-page-N.json`, a record of scores as they stood. December 22, 2026's five pages are there.[^user-aa-cache]
  * **Unresolved:** its [Data Platform Terms](https://artificialanalysiscdn.com/legal/ProDataPlatformTerms.pdf) on redistribution, before its numbers go in shared scripts or the archive's index; attribution to artificialanalysis.ai is required wherever they appear.
* **[Epoch AI](https://epoch.ai/benchmarks):** its Benchmarking Hub's runs, downloaded as `epoch.ai/data/benchmark_data.zip`.[^user-scores]
* **Benchmark leaderboards:** [SWE-bench/experiments](https://github.com/SWE-bench/experiments), [Aider's polyglot leaderboard](https://github.com/Aider-AI/aider/blob/main/aider/website/_data/polyglot_leaderboard.yml), [LiveBench](https://livebench.ai) (its `livebench/*` datasets on Hugging Face), [Terminal-Bench](https://www.tbench.ai/leaderboard), and [DeepSWE](https://deepswe.datacurve.ai), scraped.[^user-scores]

### Lab-reported

* **models.dev:** each model file's `[[benchmarks]]`, the source used today.[^user-modelsdev]
* **Hugging Face:** `GET /api/models/<repo>?expand[]=evalResults`, the scores in a repository's `.eval_results/*.yaml`, each with a source URL; mostly the model card's, some from independent evaluators, and rarely `verified` (none of Qwen3.8-27B's 143 on December 21, 2026).[^user-scores]
* **[llm-stats](https://llm-stats.com/developer):** collected vendor scores over REST or MCP, 250 responses a day free, with an account.[^user-scores]

[^user]: The user's description when creating the project.
[^user-trust]: The user's approval, December 2026, of an agent's proposal to treat every outside source as untrusted.
[^user-modelsdev]: The user's pointer, December 2026, to the benchmarks in models.dev's model files (e.g. [claude-opus-5-5.toml](https://github.com/anomalyco/models.dev/blob/dev/models/anthropic/claude-opus-5-5.toml)); coverage counted by an agent that day.
[^user-submodule]: The user's suggestion, December 2026, to read models.dev through a Git submodule rather than hammer GitHub.
[^user-corrections]: The user's suggestion, December 2026, of corrections handled by model-hoarder or a local branch; the overlay folder, an agent's recommendation, chosen.
[^user-variant-sources]: The user's approval, December 2026, of an agent's proposal for slice 3: these uploaders, MLX 4-bit sized first, and bases given explicitly.
[^user-popularity]: The user's approval, December 2026, of the popularity sources an agent recommended.
[^user-notes]: The user's notes, `notes.md`, folded into the docs in December 2026.
[^user-scores]: The user's approval, December 2026, of the score sources an agent recommended, and of ranking by independent evaluators first.
[^user-aa]: The user's Artificial Analysis key, December 22, 2026, and an agent's coverage check with it the same day.
[^user-aa-cache]: The user's direction, December 22, 2026, to cache Artificial Analysis's answers; refetching at most daily and keeping each day's pages are an agent's.
[^memory]: Suggested by an agent, with no source.
[^audit-corrections]: The security audit of December 22, 2026 (S-I), which noted corrections don't follow `--models-dev`; accepted, as they're this repository's.
[^user-modalities-survey]: The user's request, December 23, 2026, for a survey of other catalogs' schemas, and approval to record it here; the survey and its reading are an agent's.
