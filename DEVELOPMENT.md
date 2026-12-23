# Development

Scope, plans, and findings for model-hoarder. Each item moves into the docs when it ships.

## Objective

* **Why:** open-weight models may someday become harder to obtain, so archive some while they're available.[^user-objective]
* **What:** a tool that decides which models to archive, weighing popularity and benchmark scores, with diversity across labs, and writes a download script other archivists can share.[^user-objective]
* **Periodic:** run again as new models appear, each run revising the selection.[^user-objective]

## Constraints

* **Trust:** every outside source and downloaded file is untrusted, and the emitted script must be safe to run whatever the sources say; see [AGENTS.md](AGENTS.md).[^user-trust]
* **Interface:** a command line or a TUI.[^user]
* **Language:** Zig.[^user]
* **Platforms:** macOS, Linux, and Windows, each on x86_64 and aarch64, checked by `zig build check`; the scripts it writes need a POSIX `sh`.[^rules-platforms]
* **Limit:** Windows is compiled by `zig build check` and released, but CI runs the tests only on Linux and macOS, and the scripts need a POSIX shell there (Git Bash or WSL).[^memory]
* **Weights:** stored outside Git.[^user]
* **Budget:** each batch's, in its batch file; batch 1's was 2 TB.[^user-output]
* **RAM:** batch 1's smallest band is 12 GB; larger-than-RAM mixture-of-experts models count where their resident part fits and a server keeps experts on SSD.[^user-experts]

## Deferred

* **Install commands:** model-hoarder printing each model's install steps (an Ollama `Modelfile`, the links for LM Studio and oMLX) rather than leaving them to [docs/install.md](docs/install.md).[^memory]
* **More servers:** [docs/install.md](docs/install.md) covers seven; others, such as Jan and KoboldCpp, may follow.[^user-install-untested]
* **Tested instructions:** checking [docs/install.md](docs/install.md) by serving a small archived model with each server, in a VM, once hardware at hand can run the models.[^user-install-untested]
* **Exact expert sizes:** reading each variant's safetensors headers (tensor names, shapes, and types) with HTTP range requests, and summing the tensors named as experts, instead of estimating from `config.json`; exact for any architecture, at a few requests per variant.[^memory]

## Prior art

* **Hugging Face CLI:** the notes' first attempt ran `hf download <repo> --local-dir <dir>` from `huggingface_hub[cli]` in an Alpine container under Podman, with a separate Hub cache and models folder, mounted as oMLX's `~/.omlx/models`.[^user-notes]
* **Ollama:** `ollama pull <tag>`, including `hf.co/<repo>:<quant>` for a GGUF on Hugging Face.[^user-notes]

## Next

* **Batches:** each batch's spec and script are in [batches/](batches/README.md).[^user-lists]
* **Thin scores:** models.dev's benchmarks are too sparse to score models among their size: on December 22, 2026, with `--since 2026-07`, no peer up to 12 GB or up to 128 GB had a score. Batch 1 accepts that, picking by score only where the data allows; the ways to more scores are on the back burner, below.[^user-thin-scores]
* **Later batches:** originals and higher-precision variants, as 8-bit, bands above 512 GB once such memory is mass-market, specialties, other popularity sources (OpenRouter, Ollama, ModelScope), independent evaluators' scores, and exact expert sizes.[^memory]

## Back burner

Deprioritized: planned, but not pursued until scores come to matter more than popularity and lab diversity already deliver.[^user-back-burner]

* **Goal:** a score for each model comparable with its peers of the same size; a source helps only if it measures a group's models the same way, so scattered lab-reported numbers don't fill the gaps.[^user-back-burner]
* **Artificial Analysis, for the larger bands:** its Intelligence Index, from the free tier described in [docs/sources.md](docs/sources.md#independent-evaluators), as the peer score up to 32 GB and up to 128 GB, where it covers a few models each; one reasoning setting per model, the best; a table matching its names to models.dev's; cached, a day at most, each day's pages kept. First: read its Data Platform Terms on redistribution, and if its numbers can't be shared, use them to choose but leave them out of scripts and the archive's index.[^user-back-burner]
* **Self-testing, for the small bands:** Artificial Analysis covers nothing up to 12 GB, so run static benchmarks ourselves: GPQA Diamond (198 questions) and IFEval, through lm-evaluation-harness or lighteval with MLX on a Mac, over every peer in a group, not only those missing scores, so the numbers compare; hours per model. Agentic benchmarks (SWE-bench, Terminal-Bench, DeepSWE) need Docker and long runs, so they're out. This departs from the published-scores aim in [docs/selection.md](docs/selection.md#aims), which would be revisited first.[^user-back-burner]
* **Set aside:** [DeepSWE](https://deepswe.datacurve.ai) rates 28 frontier models with one harness, its open ones large (GLM-5.3, Kimi K3, DeepSeek V4, Qwen3.8-Max); it may help the groups above 128 GB in a later phase. Small models would score near 0 on it, which can't rank them.[^user-back-burner]
* **Upstream:** scores found with a citable source go to models.dev as pull requests, rather than into corrections, which can't set benchmarks.[^user-back-burner]

## Unresolved

* **Weighing:** settled for batch 1 as rules, in [docs/selection.md](docs/selection.md); later batches may revisit.
* **Cells:** batch 1 takes one variant per model: MLX 4-bit, or GGUF Q4_K_M for a resident band; more per model, and originals, are for later batches.
* **Variant sources:** for batch 1, the most downloaded of the same variant wins, as `pick` does.
* **Between runs:** additions settled by `--archive` ([docs/selection.md](docs/selection.md)); whether a run reports models dropped or updated since the last, and whether dropped files are kept, is open.
* **Overlapping bands:** a model taken in one band also fills its place, and its lab's, in a later line whose band it fits, as Qwen3.6-35B-A3B, taken partly resident up to 12.5 GB, kept Qwen3.5-27B out up to 32 GB in batch 2; whether it should count only where taken, or where its variant is shared, is open, and today's behavior stays until decided.[^user-overlap]
* **Normalizing scores:** batch 1 uses mean percentiles within matching models.dev entries (see [docs/selection.md](docs/selection.md)); combining independent evaluators, and models with no entries, are for later batches.
* **Quantized scores:** whether and how to weigh a variant's quality loss, given no common source for it.
* **Scraping:** how to keep the OpenRouter and Ollama scrapers working as their pages change, and what a run does when one fails.
* **Name:** settled: model-hoarder, after the notes' title, LLM Hoarder; formerly model-archive.[^user-name]
* **API keys:** llm-stats needs a key; where it's kept, per the rules on secrets. Artificial Analysis's is `~/.config/model-hoarder/aa-key`, mode 0600.

## Findings

### Code review

From the code review of December 22, 2026, at `48a84bb`. The high and medium findings, and the low ones on wording, comments, and dead code, were fixed the same day; these remain, numbered as the review numbered them.

* **L1, `ssd`:** `variants`' `fits` column still says `ssd` where selection says resident and storage; it's output users see, so renaming it is the user's call.
* **L4, duplication:** the Hub client is built twice in [src/main.zig](src/main.zig); `candidates` repeats `inWindow`; `parseTotal` in [src/variants/shape.zig](src/variants/shape.zig) repeats `hub.parseInfo`, as `variants` may not import `hub`; [src/script/root.zig](src/script/root.zig)'s endpoint check is looser than `main`'s (it accepts `user@`, `?`, and `#`); `Gb.bare` chooses between two formats.
* **L5, limits in messages:** error messages write limits out rather than reading the constants, and no test checks [docs/cli.md](docs/cli.md)'s limits against them; `variants --list`'s 1 MiB and 1,000-spec limits are undocumented.
* **L6, messages:** `InvalidDate`'s names only `--since`; `InvalidRules` means a bad count; `ArchiveTooLarge` has no message; a failure to read the archive prints twice; a big file outside LFS reports `TooLarge` as the Hub's answer.
* **L7, undocumented behavior:** a model with no parameter count never scores; `topLabs` counts in-window models outside the band and breaks ties by name; `add` lines don't count toward `--budget`, which uses variants' sizes, not listings'; the batch header omits `batch`'s own options; `add` scripts have no `# made by:` line; unsafe file names aren't `# failed:` lines, as [docs/cli.md](docs/cli.md) says.
* **L8, lenient parsing:** sizes and `--max-age` accept `1e3`, `1_000`, and hex floats; a listing's duplicate file names aren't refused.
* **L9, robustness:** no `HOME` fails a run though the token is optional; no notice while waiting out a 429 when stderr isn't a terminal; a `-Z` glob over 128 KiB would pass Linux's argument limit (inferred); the script reads the token only from `$HOME/.cache/huggingface`, not `$HF_HOME`; its usage comment omits `date` and `mv`; `cache.isPinned` can pin an answer for an owner named `revision`.
* **L11, test gaps:** another uploader's variant in the archive; overlapping bands; the budget leaving out held picks; the 64 KiB batch limit; sizes' edge cases; invalid dates; `ArchiveTooLarge`; ties and group sizes in `scores`; `topLabs`' tie-break; the index's sorting by size and reset at a new commit; gated `curl` lines; `TooManyFiles`; unsafe names end to end.

### Security

From the security audit of December 22, 2026, at `bccfaed`, by trust boundary; none high. Kept out of anything pushed until the user decides.

* **S-M1, no timeouts:** [src/main.zig](src/main.zig) `get` (std.http.Client has no read or idle timeout; 429, 3xx, and error bodies drained uncapped). Attacker: a hostile `--endpoint` or redirect target, or a stalled network path. Impact: `add`, `variants`, `pick`, and `batch` hang forever (reproduced on loopback). Fix: a deadline per request through `std.Io`, discarded bodies capped or the connection closed; the timeouts in [docs/cli.md](docs/cli.md).
* **S-M2, run-wide growth:** `readRepo` buffers each small file (up to 64 MiB, up to 100,000 a listing) in the run's arena and caches it forever; `baseVariants` sizes every MLX 4-bit of up to 33 uploaders; models.dev's files (up to 100,000 of 64 KiB, about 80× in the arena, quadratic duplicate-key checks) and the archive's manifests (up to 100,000 of 64 MiB) all go into one arena. Attacker: a hostile endpoint or Hub, a merged models.dev change, a writer to the archive. Impact: memory and cache disk exhausted, hours of CPU. Fix: hash small files as they stream, an arena per file or repository, caps on totals (bytes across manifests, keys a TOML file, variants sized a base), a cache size limit with pruning; totals in [SECURITY.md](SECURITY.md).
* **S-M3, symlinks in the archive:** [src/script/root.zig](src/script/root.zig) `ixtable`/`ixadd`/`ixcheck` (`README.md`, `README.md.tmp`), manifest lines (`> 'O/N.sha256'`), and `curl -C - --create-dirs` follow links planted in the archive. Attacker: anyone who can write to the archive before a run, as on a shared share. Impact, confirmed: a private file copied into a world-readable README, files outside overwritten, downloaded bytes appended to a file outside (a `.bashrc`); under the documented container, only within the mount. Fix: the prelude refuses symlinked `README.md`/`.tmp` and removes the `.tmp` first; manifests removed before writing; a repository skipped if `O`, `O/N`, or anything under it is a link; a `Limit:` that the archive must be writable only by the account running the script.
* **S-L1, cache entry crash:** [src/cache/root.zig](src/cache/root.zig) entry header: `model-hoarder cache 1\n0` without a final newline traps in `toss` (confirmed). Attacker: a writer to the cache folder. Fix: `takeDelimiter`, a fuzz target, and a [SECURITY.md](SECURITY.md) row.
* **S-L2, cache folder:** a pre-existing cache folder keeps its permissions, and entries are opened following links (a FIFO hangs the run); expired entries are never deleted. Fix: check owner and mode, open entries without following links, regular files only, prune.
* **S-L3, plaintext token:** `isEndpoint` accepts `http://` for any host, and the token goes to it; https-to-http redirects are followed. Fix: `http://` only for loopback, no downgrade on redirect.
* **S-L4, script endpoint:** [src/script/root.zig](src/script/root.zig) `isSafeEndpoint` accepts `@` (`https://huggingface.co@evil.example` sends a runner's token to `evil.example`, inferred), `http://`, `?`, `#`; the gated header names huggingface.co whatever the endpoint. Fix: one validator, hosts `[A-Za-z0-9.-]` with an optional port, `https` for gated lines, the real host in the header.
* **S-L5, Retry-After:** waits have no run-wide bound (10 × 300 s a request). Fix: a total wait budget, documented under rate limits.
* **S-L6, one bad fact fails the script:** a score of 1e16 or a saturated download sum exceeds 16 characters, and `script.write` refuses the whole script. Fix: drop the fact with a warning, or bound scores and downloads.
* **S-L7, long `-Z` lines:** one glob URL per repository can pass Linux's 128 KiB argument limit (inferred). Fix: split past about 100 KB.
* **S-L8, terminal escapes:** `candidates`' and `benchmarks`' `Field` passes C1 controls (U+009B) and bidirectional overrides from models.dev. Fix: escape them; extend the fuzz target.
* **S-L9, swapped entries:** the archive's and models.dev's entries are typed from the listing, then reopened following links (a FIFO hangs, a link reads outside, matched by path only); `--token-file` takes a FIFO. Fix: open without following, `fstat`, regular files only.
* **S-I, smaller points:** entries of `.unknown` type are skipped silently (an archive on such a filesystem reads as empty); `corrections/` is read from the current folder whatever `--models-dev` says; [SECURITY.md](SECURITY.md) lacks the archive's entries, totals, and CI as boundaries, and the planned API keys' reader; the model-files fuzz target checks only `benchmarks`' columns; `script.write` doesn't check `header.failures` or ids starting `-` or `.`; a runner's `~/.curlrc` applies (`curl -q` would ignore it); `sha256sum -c */*.sha256` on a received copy reads whatever a hostile manifest names; `A.bin` and `a.bin` collide on case-insensitive disks; a `*` in a Hub path makes a GGUF pattern match more than was sized; Hugging Face's login tool may write the token 0644, which the refusal message could explain.
* **Sound:** the token's origin check, file checks, and character set; redirects capped and not followed by std; no decompression; bodies in fixed buffers; cache keys the SHA-256 of the full URL; every script value allow-listed (no shell, awk, glob, or Markdown injection); curl drops the token on cross-host redirects (8.14.1); the TOML parser's bounds; CI pinned by commit, Zig by SHA-256, tokens read-only but the release job's.
* **Not covered:** std's TLS, proxy, and HTTP framing; Windows token permissions; BusyBox and GNU tools and Linux for S-L7; real terminals for S-L8; long fuzzing.

## Routine

| Task | Last | Commit |
|---|---|---|
| Code review | 2026-12-22 | `48a84bb` |
| Security audit | 2026-12-22 | `bccfaed` |
| Documentation audit | Never | |

[^user]: The user's description when creating the project.
[^user-notes]: The user's notes, `notes.md`, folded into the docs in December 2026.
[^user-objective]: The user's restatement of the objective, December 2026.
[^user-output]: The user's direction on output and budget, December 2026: `curl` commands that skip what's downloaded, piped into a shell wherever the drive is, and 2 TB for batch 1.
[^user-install-untested]: The user's direction, December 2026: install instructions for at least the six servers proposed, written but not tested.
[^user-trust]: The user's approval, December 2026, of an agent's proposal to treat every outside source as untrusted.
[^rules-platforms]: [RULES.md](../agentic/RULES.md)'s Platforms rule; Android doesn't apply to a tool that feeds a drive.
[^user-experts]: The user's request, December 2026, for expert and resident-size columns, usable RAM as a switch, 12.5 GB for batch 1.
[^user-thin-scores]: The user's choice, December 2026, to accept thin scores for batch 1, and the two ways forward named.
[^user-back-burner]: The user's decision, December 22, 2026, to put Artificial Analysis and self-testing on the back burner, and to document the plan; its details are an agent's proposals from that day, after a look at DeepSWE and Artificial Analysis's API that the user prompted.
[^user-name]: The user's choice, December 22, 2026, of model-hoarder over model-archive and an agent's other proposals (hoarder, llm-hoarder, stockpile, larder).
[^user-lists]: The user's request, December 22, 2026, to simplify or eliminate list files, and choice of batch files of command lines.
[^user-overlap]: Left open by the user, December 22, 2026, when asked.
[^memory]: Suggested by an agent, with no source.
