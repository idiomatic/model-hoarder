# Development

Scope, plans, and findings for model-hoarder. Each item moves into the docs when it ships.

## Objective

* **Why:** open-weight models may someday become harder to obtain, so archive some while they're available.[^user-objective]
* **What:** a tool that decides which models to archive, weighing popularity and benchmark scores, with diversity across labs, and writes a download script other archivists can share.[^user-objective]
* **Periodic:** run again as new models appear, each run revising the selection.[^user-objective]
* **Name:** model-hoarder, after the notes' title, LLM Hoarder; formerly model-archive.[^user-name]

## Constraints

* **Trust:** every outside source and downloaded file is untrusted, and the emitted script must be safe to run whatever the sources say; see [AGENTS.md](AGENTS.md).[^user-trust]
* **Interface:** a command line or a TUI.[^user]
* **Language:** Zig.[^user]
* **Platforms:** macOS, Linux, and Windows, each on x86_64 and aarch64, checked by `zig build check`; the scripts it writes need a POSIX `sh`.[^rules-platforms]
* **Limit:** Windows is compiled by `zig build check` and released, but CI runs the tests only on Linux and macOS, and the scripts need a POSIX shell there (Git Bash or WSL).[^memory]
* **Weights:** stored outside Git.[^user]
* **Budget:** given per run, `--budget`; batch 1's was 2 TB.[^user-output]
* **RAM:** the smallest band is 12 GB; larger-than-RAM mixture-of-experts models count where their resident part fits and a server keeps experts on SSD.[^user-experts]

## Deferred

* **Install commands:** model-hoarder printing each model's install steps (an Ollama `Modelfile`, the links for LM Studio and oMLX) rather than leaving them to [docs/install.md](docs/install.md).[^memory]
* **More servers:** [docs/install.md](docs/install.md) covers seven; others, such as Jan and KoboldCpp, may follow.[^user-install-untested]
* **Tested instructions:** checking [docs/install.md](docs/install.md) by serving a small archived model with each server, in a VM, once hardware at hand can run the models.[^user-install-untested]
* **Exact expert sizes:** reading each variant's safetensors headers (tensor names, shapes, and types) with HTTP range requests, and summing the tensors named as experts, instead of estimating from `config.json`; exact for any architecture, at a few requests per variant.[^memory]

## Prior art

* **Hugging Face CLI:** the notes' first attempt ran `hf download <repo> --local-dir <dir>` from `huggingface_hub[cli]` in an Alpine container under Podman, with a separate Hub cache and models folder, mounted as oMLX's `~/.omlx/models`.[^user-notes]
* **Ollama:** `ollama pull <tag>`, including `hf.co/<repo>:<quant>` for a GGUF on Hugging Face.[^user-notes]

## Next

* **Thin scores:** models.dev's benchmarks are too sparse to score models among their size: on December 22, 2026, with `--since 2026-07`, no peer up to 12 GB or up to 128 GB had a score. The rules accept that, picking by score only where the data allows; ways to more scores are on the back burner, below.[^user-thin-scores]
* **Later groups:** bands above 512 GB once such memory is mass-market, specialties, other popularity sources (OpenRouter, Ollama, ModelScope), independent evaluators' scores, and exact expert sizes.[^memory]

## Back burner

Deprioritized: planned, but not pursued until scores come to matter more than popularity and lab diversity already deliver.[^user-back-burner]

* **Goal:** a score for each model comparable with its peers of the same size; a source helps only if it measures a group's models the same way, so scattered lab-reported numbers don't fill the gaps.[^user-back-burner]
* **Artificial Analysis, for the larger bands:** its Intelligence Index, from the free tier described in [docs/sources.md](docs/sources.md#independent-evaluators), as the peer score up to 32 GB and up to 128 GB, where it covers a few models each; one reasoning setting per model, the best; a table matching its names to models.dev's; cached, a day at most, each day's pages kept. First: read its Data Platform Terms on redistribution, and if its numbers can't be shared, use them to choose but leave them out of scripts and the archive's index.[^user-back-burner]
* **Self-testing, for the small bands:** Artificial Analysis covers nothing up to 12 GB, so run static benchmarks ourselves: GPQA Diamond (198 questions) and IFEval, through lm-evaluation-harness or lighteval with MLX on a Mac, over every peer in a group, not only those missing scores, so the numbers compare; hours per model. Agentic benchmarks (SWE-bench, Terminal-Bench, DeepSWE) need Docker and long runs, so they're out. This departs from the published-scores aim in [docs/selection.md](docs/selection.md#aims), which would be revisited first.[^user-back-burner]
* **Set aside:** [DeepSWE](https://deepswe.datacurve.ai) rates 28 frontier models with one harness, its open ones large (GLM-5.3, Kimi K3, DeepSeek V4, Qwen3.8-Max); it may help the groups above 128 GB in a later phase. Small models would score near 0 on it, which can't rank them.[^user-back-burner]
* **Upstream:** scores found with a citable source go to models.dev as pull requests, rather than into corrections, which can't set benchmarks.[^user-back-burner]

## Unresolved

* **Cells:** a rule takes one variant per model, its default or `--variant`'s; several per model in one rule is open.
* **Between runs:** a run lists its rules' picks whatever's downloaded, and its script skips what's in place; whether a run reports models dropped or updated since the last, and whether dropped files are kept, is open.
* **Normalizing scores:** mean percentiles within matching models.dev entries, as [docs/selection.md](docs/selection.md#ranking) says; combining independent evaluators, and models with no entries, are open.
* **Quantized scores:** whether and how to weigh a variant's quality loss, given no common source for it.
* **Scraping:** how to keep the OpenRouter and Ollama scrapers working as their pages change, and what a run does when one fails.
* **API keys:** llm-stats needs a key; where it's kept, per the rules on secrets. Artificial Analysis's is `~/.config/model-hoarder/aa-key`, mode 0600.

## Findings

### Code review

From the code review of December 22, 2026, at `48a84bb`: all its findings were fixed by December 23, 2026, but one dropped as moot, the index's sorting, as the index no longer sorts.

### Documentation audit

From the documentation audit of December 23, 2026, at `3d8cb32`, the first, of every doc; what was plainly wrong was fixed with it. These are where a doc and the code may each be the one to change.

* **D-1, repeated `add` lines:** [docs/selection.md](docs/selection.md#taken) says the script holds each repository once, but `addJob` doesn't check earlier lines, so an `add` repeated, or after a `pick` of the same files, writes it twice ([src/main.zig](src/main.zig), `addJob`).
* **D-2, gated originals:** [docs/selection.md](docs/selection.md#variants) says `original` takes none if the base is gated to the token, but without a token the Hub lists it, so it's picked, then fails as gated, a `# failed:` line and exit 1 (inferred, not run).
* **D-3, the row's address:** `want` finds a folder's row literally (`grep -F`), but the move's `sed` address `\|\[$1]|` is a pattern, so a `.` in a folder's name matches any character; a near-miss row could be marked instead (unlikely).
* **D-4, `variants --list` errors:** an unreadable or invalid list file prints two error lines, `readSpecs`' and `main`'s.
* **D-5, stated twice:** release windows, BAND syntax, the count's range, labs, variants and their defaults, the budget, failed lookups, and llama.cpp reading experts from storage are each in both [docs/cli.md](docs/cli.md) and [docs/selection.md](docs/selection.md); keep the option's syntax in the first and its meaning in the second.
* **D-6, specifications:** [docs/specifications/README.md](docs/specifications/README.md) collects none, and omits two the code relies on: TOML, for the subset parser, and `sha256sum -c`'s format.
* **D-7, `.new`:** an empty tracked file at the root since `bccfaed`, of no known use.
* **D-8, versions written differently:** GDPval-AA appears as `2` and `v2`, which `pick`'s scores count as different benchmarks; drop a version's leading `v` when grouping, or correct it upstream.[^memory]
* **D-9, index columns and opencode.ai's:** the index shows SWE-bench Verified, which opencode.ai's picker doesn't; opencode.ai shows DeepSWE 1.1, SWE-bench Pro, and BrowseComp, which the index doesn't. Unresolved: whether to follow opencode.ai's six.[^user-catalog]

### Security

From the security audit of December 22, 2026, at `bccfaed`, by trust boundary; none high. Its findings were fixed, or accepted as `Limit:` lines where they apply, by December 23, 2026; what it judged sound and left uncovered:

* **Sound:** the token's origin check, file checks, and character set; redirects capped and not followed by std; no decompression; bodies in fixed buffers; cache keys the SHA-256 of the full URL; every script value allow-listed (no shell, awk, glob, or Markdown injection); curl drops the token on cross-host redirects (8.14.1); the TOML parser's bounds; CI pinned by commit, Zig by SHA-256, tokens read-only but the release job's.
* **Not covered:** std's TLS, proxy, and HTTP framing; Windows token permissions; real terminals for the escaping of C1 and bidirectional characters; long fuzzing.

### Security, second audit

From the security audit of December 23, 2026, at `8031cf4`, covering `bccfaed..8031cf4`: the script's redesign, the removal of `--archive`, and the first audit's fixes. Stale claims in [SECURITY.md](SECURITY.md) were fixed with it. Its findings were fixed, or accepted as `Limit:` lines where they apply, the same day; what it judged sound and left uncovered:

* **Sound:** every value from the Hub or models.dev reaching the script passes the generator's validators; the script's unquoted `$1`, `echo`, and here-documents are safe for those values; the token stays in its file, read by curl; `--archive`'s removal left no code or limit behind; the first audit's findings (since fixed) unchanged then.
* **Not covered:** `std`'s HTTP, TLS, proxy, and cancellation; DNS; fuzzing; BusyBox beyond the runs recorded in [docs/download-script.md](docs/download-script.md).

## Routine

| Task | Last | Commit |
|---|---|---|
| Code review | 2026-12-22 | `48a84bb` |
| Security audit | 2026-12-23 | `8031cf4` |
| Documentation audit | 2026-12-23 | `3d8cb32` |

[^user]: The user's description when creating the project.
[^user-notes]: The user's notes, `notes.md`, folded into the docs in December 2026.
[^user-objective]: The user's restatement of the objective, December 2026.
[^user-output]: The user's direction on output and budget, December 2026: `curl` commands that skip what's downloaded, piped into a shell wherever the drive is, and 2 TB for batch 1.
[^user-install-untested]: The user's direction, December 2026: install instructions for at least the six servers proposed (seven written), written but not tested.
[^user-trust]: The user's approval, December 2026, of an agent's proposal to treat every outside source as untrusted.
[^rules-platforms]: agentic's `RULES.md`'s Platforms rule; Android doesn't apply to a tool that feeds a drive.
[^user-experts]: The user's request, December 2026, for expert and resident-size columns, usable RAM as a switch, 12.5 GB for batch 1.
[^user-thin-scores]: The user's choice, December 2026, to accept thin scores for batch 1, and the two ways forward named.
[^user-back-burner]: The user's decision, December 22, 2026, to put Artificial Analysis and self-testing on the back burner, and to document the plan; its details are an agent's proposals from that day, after a look at DeepSWE and Artificial Analysis's API that the user prompted.
[^user-name]: The user's choice, December 22, 2026, of model-hoarder over model-archive and an agent's other proposals (hoarder, llm-hoarder, stockpile, larder).
[^memory]: Suggested by an agent, with no source.
[^user-catalog]: The user's request, December 22, 2026, to maintain a benchmark catalog, with opencode.ai's picker as an example; moved here from docs/benchmarks.md by the documentation audit.
