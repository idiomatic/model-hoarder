# Command line

`model-hoarder` lists candidate models and writes download scripts; it downloads no weights itself. The script's format is in [download-script.md](download-script.md); how `pick` chooses, in [selection.md](selection.md).

## Usage

```
usage: model-hoarder add [--progress meter|quiet] [--parallel N]
                         [--endpoint URL] [--token-file FILE]
                         [--max-age HOURS] REPO...
       model-hoarder pick (--memory BAND | --resident BAND)
                          (--popular N | --best N)
                          [--one-per-lab | --top-labs L]
                          [--since DATE] [--before DATE] [--exclude LAB/MODEL]...
                          [--takes MEDIA] [--outputs MEDIA]
                          [--models-dev DIR] [--variant VARIANT] [--budget SIZE]
                          [SCRIPT-OPTION...]
       model-hoarder batch FILE [--variant VARIANT] [--budget SIZE] [SCRIPT-OPTION...]
       model-hoarder candidates [--models-dev DIR] [--since DATE]
       model-hoarder benchmarks [--models-dev DIR] [--since DATE]
       model-hoarder variants [--list FILE] [--uploaders LIST] [--ram SIZE]
                              [--endpoint URL] [--token-file FILE]
                              [--max-age HOURS] [REPO...]
       model-hoarder --help | --version
```

* **SCRIPT-OPTION:** `add`'s options from `--progress` to `--max-age`, which `pick` and `batch` share, as they write the same script.
* **Rate limits:** the Hub allows 1000 API requests per 5 minutes with a token, fewer without, then answers HTTP 429 with `retry-after`; each command waits that long (60 seconds without one; 1 to 300 seconds, shown on the status line, or as a line on stderr when it isn't a terminal) and retries, up to 10 times per request and 3600 seconds in all per run, then fails the request as rate-limited.[^memory]
* **Timeouts:** each request has 300 seconds, from connecting to reading its last byte, waits for a 429 aside; then it's abandoned, the Hub counted unreachable for it.[^audit-timeouts]
* **Limit:** a step that ignores cancellation, perhaps a DNS lookup or TLS handshake, may outlast the deadline (inferred, untested), as `std.Io` cancels only where a step checks.[^audit-2-io]
* **Limit:** the deadline needs `std.Io`'s concurrency; built without it, every request fails as unreachable, safe but unexplained.[^audit-2-io]
* **Exit status:** 0 on success; 1 when something failed, each failure on stderr, the output still written for the rest unless noted below; 2 for a usage error, with the synopsis on stderr.
* **Numbers:** plain decimal digits, with a `.` and more digits where a fraction is allowed (sizes and `--max-age`); no sign, `_`, exponent, or hex.[^memory]
* **Sizes:** a number and its unit, `GB` or `TB` (10⁹ or 10¹² bytes), above 0 and at most a million of the unit, as `12GB`, `0.5GB`, or `5TB`; a size without its unit is refused, batch files included.[^user-units]

## add

* **`add`:** writes a download script to stdout for repositories chosen by hand. Index rows show the variant the name says (`MLX 4-bit`, from `mlx-community/…-4bit`), leaving `pick`'s columns blank. Progress and problems go to stderr, with a status line when stderr is a terminal.
* **REPO:** `OWNER/NAME[@REVISION][:PATTERN,...]`, as `unsloth/Qwen3.8-27B-GGUF:*Q4_K_M*`; at least one.
* **OWNER, NAME, REVISION:** letters, digits, `.`, `_`, and `-`, not starting with `.` or `-`, without `..`, up to 96 each. REVISION is a branch, tag, or commit, `main` by default; branch names with `/` are refused.
* **PATTERN:** a glob over a file's path in the repository, up to 32, comma-separated; `*` matches any run of characters, `/` included, and `?` any one. Without patterns, every file is selected; files outside Git LFS (model card, license, config, tokenizer) always are.
* **Limits:** a REPO up to 512 characters; a repository up to 100,000 files; the Hub's listing up to 16 MiB, its files up to 2^50 bytes (about 1.1 PB) in all; a file outside LFS up to 64 MiB, and such files up to 1,000, and 256 MiB in all, per repository; the selected files' names up to 120,000 characters in all, as the script passes them to curl in one argument, and Linux refuses one over 128 KiB.[^audit-totals][^audit-2-small]
* **`--progress`:** `meter` (default), curl's meter, one line per repository; or `quiet`, a line per file as it ends, `CODE OWNER/NAME/PATH`, CODE being 200 fetched, 206 resumed, or 416 already complete; see [download-script.md](download-script.md#format).[^user-index]
* **`--parallel N`:** files fetched at once per repository, 1 to 64, 4 by default, by one `curl -Z --parallel-max N` per repository.[^user-parallel]
* **`--endpoint URL`:** the Hub to ask, `https://HOST[:PORT]` with no path, a host of letters, digits, `.`, and `-`; `https://huggingface.co` by default. `http://` only on `127.0.0.1`, not `localhost`, which a resolver could map elsewhere, so a token never crosses the network in the clear; redirects from https to http, and from `127.0.0.1` over http to another host, are refused.[^audit-endpoint] A mirror such as `https://hf-mirror.com` works if it serves the same API.
* **`--token-file FILE`:** a Hugging Face token; by default `$HF_HOME/token`, else `~/.cache/huggingface/token`, if it exists; with neither `HF_HOME` nor `HOME` set, none. The file must be a regular file, not a link, FIFO, or device, and not readable by group or others (mode 0600), except on Windows, which has no modes; the token is letters, digits, `_`, and `-`. See [Gated repositories](#gated-repositories).
* **`--max-age HOURS`:** 0 to 1,000,000; see [Cache](#cache).
* **Exit status:** 1 when something is left out (a repository that failed, or a file with an unsafe name), each also a `# failed:` line in the script; 1, with nothing written, for a malformed REPO or an unusable token file.

## candidates and benchmarks

Both read [models.dev](https://github.com/anomalyco/models.dev)'s model files, `DIR/models/LAB/MODEL.toml`, offline, with [corrections](sources.md#corrections) applied, and write a tab-separated table with a header row to stdout, sorted by lab, then model, for open-weight models only (`open_weights = true`).[^user-modelsdev]

* **`candidates`:** one row per model: `lab`, `model` (the file's name), `name`, `type` (`chat` when models.dev gives none), `modalities` (as `TI→T`; see [selection.md](selection.md#modalities)), `released`, `license` (empty if none), `benchmarks` (how many entries), and `repos`, its Hugging Face repositories from `[[weights]]`, `OWNER/NAME`, comma-separated, or `-` for none.
* **`benchmarks`:** one row per benchmark entry: `lab`, `model`, `benchmark`, `version`, `metric`, `score`, `variant`, `harness`, `dataset`, `date`, and `source`, empty where models.dev gives none. Entries compare only when benchmark, version, and metric match; that's left to the reader.[^memory]
* **`--models-dev DIR`:** a models.dev checkout; `vendor/models.dev`, the submodule, relative to the current folder, by default.
* **`--since DATE`:** `YYYY-MM-DD` or `YYYY-MM`, the month 01 to 12 and the day 01 to 31: only models released on or after it, compared as text, so `--since 2026-07-01` leaves out a model dated just `2026-07`.
* **Fields:** tabs, newlines, carriage returns, and backslashes appear as `\t`, `\n`, `\r`, and `\\`, other control characters as `\xNN`, and C1 controls and bidirectional embeddings, overrides, and isolates (U+202A to U+202E, U+2066 to U+2069) as `\u{XXXX}`, so every row is one line and a terminal shows it as written.[^audit-escapes]
* **Limits:** a model file up to 64 KiB, nested at most 32 deep, with up to 1,024 keys in a table; up to 100,000 model files, 64 MiB in all.[^audit-totals]
* **Exit status:** 1 when a lab or model file can't be read, each named on stderr with why (and its line, for a TOML error), the table written without it; 1, with nothing written, when `DIR/models` doesn't exist.
* **TOML:** the subset models.dev uses: `[table]` and `[[array]]` headers with one-part keys, bare and quoted keys, basic and literal strings, decimal integers and floats, booleans, arrays, and one-line inline tables. Dotted keys, multiline strings, dates, and other number forms are refused as unsupported.[^memory]

## variants

Lists each base model's quantized variants on Hugging Face, from its owner and known uploaders, and sizes the MLX 4-bit ones, as a tab-separated table with a header row on stdout.[^user-variants]

* **REPO:** a base model, `OWNER/NAME`, without `@REVISION` or patterns, as in `candidates`' `repos` column; at least one, from the arguments or `--list FILE`, one a line, blank lines and lines starting with `#` skipped, `-` reading stdin; the file up to 1 MiB, and up to 1,000 repositories.[^audit-totals]
* **Asked:** per uploader (the base's owner, then each of `--uploaders`), the Hub's models tagged `base_model:quantized:OWNER/NAME`; then the base's parameter total and `config.json`. Fine-tunes and others' uploads are left out.
* **`--uploaders LIST`:** comma-separated Hugging Face names, up to 32, asked besides the owner; `mlx-community,lmstudio-community,unsloth,bartowski` by default.
* **`--endpoint`, `--token-file`, `--max-age`:** as for `add`; a token raises the Hub's rate limits.
* **Columns:** `base`, `variant` (`OWNER/NAME`), `uploader`, `format`, `quant`, `size_gb`, `experts_pct`, `resident_gb`, `token_gb`, `fits`, `downloads` (the Hub's recent count), and `likes`; rows by base as given, then format, quantization, and downloads, most first.
* **`format`:** `mlx`, `gguf`, or `weights` (safetensors and the like, for vLLM and SGLang), from the name, else the tags.
* **`quant`:** `2bit`, `3bit`, `4bit`, `5bit`, `6bit`, `8bit`, `mxfp4`, `nvfp4`, `mxfp8`, `fp8`, `awq`, `gptq`, `bnb-4bit`, `several` (a GGUF repository, holding many), or `unknown`, from the name, else the tags.
* **`size_gb`:** the variant's files at its current commit, in GB with one decimal, for `mlx` `4bit` only, else empty. A tiny size marks a partial upload, such as an MTP draft head alone.
* **`experts_pct`:** the base's routed experts as a share of its parameters, rounded; `0` for a dense model (no expert count, or 0 or 1 experts); empty if unknown, as for a malformed expert count or an unread key naming experts. From the base's `config.json` (expert count, experts per token, hidden size, expert width, and layers, less dense ones as `first_k_dense_replace`, `moe_layer_freq`, `mlp_only_layers`, or `decoder_sparse_step` mark them) and the Hub's exact parameter total, each expert `3 × hidden_size × expert width` parameters.[^user-experts]
* **`resident_gb`:** for a sized variant, its size less the routed experts: what every token needs in RAM.[^user-experts]
* **`token_gb`:** for a sized variant, the routed-expert bytes a token reads (`experts per token ÷ experts` of them), from SSD when the experts don't fit in RAM; `0.0` for a dense model.[^user-experts]
* **`fits`:** for a sized variant, `ram` if it fits in `--ram`, `resident` if only its resident part does, the rest read from SSD as needed, as [selection.md](selection.md) calls it, else `no`; with an unknown shape, `ram` or empty.[^user-experts][^user-resident]
* **`--ram SIZE`:** usable RAM, for `fits`; `12GB` by default.[^user-experts]
* **Limit:** the split is an estimate, taking experts as quantized like the rest. When the formula's experts exceed the total, as for MiniMax-M3.1-Flash, whose `intermediate_size` isn't its expert width, the shape is reported unknown rather than guessed. Embedding tables count as resident, though a token reads only its rows, overstating `resident_gb` for models with large ones, as Qwen4-35B-A3B's n-gram tables.[^memory]
* **Limit:** `resident` assumes a server that memory-maps experts from SSD, as llama.cpp does with GGUF files; mlx-lm loads a whole model into RAM, so for MLX variants only `ram` runs; see [install.md](install.md).[^memory]
* **Limits:** one page, 1,000 variants, per uploader and base; the list up to 4 MiB; a base's 10 most downloaded MLX 4-bit variants sized, others not.[^audit-totals]
* **Exit status:** 1 when a base can't be read, named on stderr with why, the table written for the rest; 1, with nothing written, for a malformed REPO, one with `@REVISION` or patterns, or a `--list` file that can't be read or has an invalid line.
* **Example:** every candidate released since September: `model-hoarder candidates --since 2026-09 | tail -n +2 | cut -f7 | tr , '\n' | grep -v '^-$' | model-hoarder variants --list -`.

## pick

Applies one rule, so many models whose variant needs a band of memory, by popularity or by score, under a constraint on labs, and writes their download script to stdout, each repository under a comment saying why, the command in its header. How it chooses is in [selection.md](selection.md).[^user-pick]

* **`--memory BAND`, `--resident BAND`:** one of them. BAND is `[MIN..]MAX`, sizes more than MIN (none if omitted) and at most MAX, MIN below MAX: `12GB`, `12GB..32GB`. `--memory` takes models held whole in BAND, `--resident` models too big for that whose resident part fits; see [selection.md](selection.md#bands).
* **`--popular N`, `--best N`:** one of them, N 1 to 100: the N most downloaded, or best scoring among their size; see [selection.md](selection.md#ranking).
* **`--one-per-lab`, `--top-labs L`:** at most one model per lab, or N from each of the L labs with the most downloads, L 1 to 100; neither, any number from one lab.
* **`--since DATE`, `--before DATE`:** `YYYY-MM-DD` or `YYYY-MM`, as for `candidates`: only models released on or after `--since` and before `--before`; see [selection.md](selection.md#candidates).
* **`--exclude LAB/MODEL`:** a model never picked, as models.dev names it, up to 256 times.[^user-lists]
* **`--takes MEDIA`, `--outputs MEDIA`:** only models that take, or output, every medium named: one to four of `T`, `I`, `A`, and `V`, each once, as `--takes TI`; see [selection.md](selection.md#modalities).[^user-modalities]
* **`--models-dev DIR`:** as for `candidates`.
* **`--variant VARIANT`:** the variant taken: `mlx-4bit`, `mlx-8bit`, `gguf-q4_k_m`, `gguf-q8_0`, or `original`, the base repository's own weights; with `--resident`, a GGUF one. Without it, `mlx-4bit` for `--memory` and `gguf-q4_k_m` for `--resident`. See [selection.md](selection.md#variants).[^user-variant]
* **`--budget SIZE`:** the most the picks may total, as `5TB`; none by default. Over it, nothing is written, and the total goes to stderr.
* **Exit status:** 1, with nothing written, if a lookup fails, a models.dev file can't be read, or the picks exceed `--budget`.

## batch

Runs a batch file, the record of one group of the archive, writing one download script to stdout for all its lines.[^user-lists]

* **File:** a `pick` or `add` command a line, without `model-hoarder`, each self-contained, every value written out rather than left to defaults, which may change, with comments saying what was chosen and why; words separated by spaces or tabs, unquoted; blank lines and lines starting with `#` skipped; up to 64 KiB, and 256 words a line, a longer line refused. Batches are in [batches/](../batches/README.md).[^user-pick]
* **Independent:** each line takes what it would alone, and the script holds each repository once; see [selection.md](selection.md#taken).[^user-independent]
* **Options:** `--variant`, `--budget`, and SCRIPT-OPTIONs go on the `batch` command, applying to every line; a line giving one is refused. With `--variant`, a `--resident` line takes nothing unless it's a GGUF variant, with a note on stderr; the script's header gives the batch command as given, as `# batch FILE --variant VARIANT:`.[^user-variant]
* **Example:** `model-hoarder batch batches/popular-512GB.txt --variant gguf-q4_k_m --budget 5TB > scripts/popular-512GB-gguf-q4_k_m.sh`. It plans from its lines alone, whatever's downloaded; the script skips what's in place.[^user-no-archive]
* **Exit status:** 1, with nothing written, if a line is malformed, a lookup fails, a models.dev file can't be read, or the picks exceed `--budget`.

## Cache

`add`, `variants`, `pick`, and `batch` keep the Hub's successful answers, so a repeated run asks again only for what may have changed.[^user-cache]

* **Where:** `$XDG_CACHE_HOME/model-hoarder/`, else `~/.cache/model-hoarder/`, a folder of mode 0700 with entries of mode 0600, as answers to requests with a token may be gated; an existing folder others could reach is made 0700, and the cache is skipped if that fails; an entry that isn't a regular file, as a link or FIFO, is ignored;[^audit-cache] one file per request, named by the SHA-256 of its URL. Without either, or if it can't be opened, nothing is cached.
* **About a commit:** a listing at `/revision/COMMIT` or a file at `/resolve/COMMIT/` never changes, so it's kept until deleted.
* **Everything else:** downloads, variant lists, model info, configs, and listings at a branch expire after `--max-age HOURS`, 24 by default; `--max-age 0` asks afresh, refreshing the cache.
* **Kept:** only HTTP 200 answers, never errors, 429s, or 404s; a damaged or truncated entry is ignored and asked for again.
* **Limit:** entries are never pruned, only replaced when next asked for after expiring, a few MB for a batch; they don't record their URL, so expiry can't be judged by file. A hostile endpoint could leave up to 256 MiB of small files per repository it lists. Delete the folder to start over.[^memory]

## Gated repositories

* **Optional:** a token matters only for gated and private repositories, for model-hoarder and for its scripts.[^user-token-optional]
* **Listing:** the Hub lists a gated repository's files without a token, but model-hoarder refuses such a repository without one, as it can't hash the small files.
* **Token:** sent only to the endpoint's own scheme, host, and port, never on a redirect elsewhere; it never appears in the script.
* **Downloading:** a gated repository's lines need the downloader's own token and the repository's terms accepted; see [download-script.md](download-script.md#format).

[^user-token-optional]: The user's direction, December 2026: the token is optional.
[^user-modelsdev]: The user's choices, December 2026: models.dev's model files as a source, read through a Git submodule; slice 2 approved as proposed, with benchmarks in their own long table instead of fixed columns, an agent's change.
[^user-variants]: The user's approval, December 2026, of an agent's proposal: the base's owner plus mlx-community, lmstudio-community, unsloth, and bartowski; MLX 4-bit sized first; bases given explicitly rather than every candidate at once.
[^user-experts]: The user's request, December 2026, for expert and resident-size columns, with usable RAM as a switch, 12.5 GB for batch 1, to include larger-than-RAM models where servers allow; the method is an agent's.
[^user-cache]: The user's suggestion, December 2026, to cache the requests each plan run repeats; the design is an agent's, approved.
[^user-parallel]: The user's suggestion, December 2026, of `curl -Z`; one line per repository through URL globs, 4 at once by default, is an agent's, approved.
[^user-index]: The user's design, December 2026, over several rounds: an index of the archive in its `README.md`, kept by the script with `ixadd` and `ixcheck` lines and `awk`; an inline `sha256sum` check per repository, with a `shasum` fallback defined once; type, quantization, active size, and score columns; an `echo` line naming each repository before its download, its only progress line. The facts line, the benchmark columns, and the details are an agent's, approved.
[^user-no-archive]: The user's direction, December 23, 2026, that `pick` and `batch` have no concern over what's already downloaded, removing `--archive`; what's in place is the script's to skip.
[^user-variant]: The user's request, December 23, 2026, for scripts by variant, through a `--variant` switch on the batch command over the ranking-and-size files rather than a file per variant; the variants (`mlx-4bit`, `mlx-8bit`, `gguf-q4_k_m`, `gguf-q8_0`, `original`) and their spelling, the user's choices; the bytes per parameter and the resident rule's MLX of the same bits, an agent's.
[^user-lists]: The user's request, December 22, 2026, to simplify or eliminate list files, and choice of batch files of command lines; reading the archive's manifests, notes in the script, and `--exclude` are an agent's proposal, approved.
[^user-pick]: The user's redefinition, December 22, 2026: a batch as self-contained lines, each a rule of a band, a ranking, a count, and labs, as `--memory 32 --popular 10`; `pick` and the option names are an agent's, approved.
[^user-units]: The user's choice, December 22, 2026, of units written in values, as `12.5GB` and `5TB`.
[^audit-2-small]: The security audit of December 23, 2026 (S2-L2), which found a hostile listing naming many tiny files could prolong a run without end; 1,000, an agent's choice, as a model has a few dozen.
[^audit-escapes]: The security audit of December 22, 2026 (S-L8), which found models.dev's text could pass C1 controls and bidirectional overrides to a terminal.
[^audit-cache]: The security audit of December 22, 2026 (S-L2), which found a pre-existing cache folder kept its permissions and a FIFO entry could hang a run.
[^audit-2-io]: The security audit of December 23, 2026 (S2-I), its limits accepted as `std.Io`'s.
[^user-resident]: The user's choice, December 23, 2026, of `resident` over `ssd` in `fits`, matching selection's terms (review finding L1).
[^audit-timeouts]: The security audit of December 22, 2026, which found a stalled peer could hang a run, as std.http.Client has no timeout; 300 seconds, an agent's choice, room for a 64 MiB small file at about 1.7 Mbit/s.
[^audit-endpoint]: The security audit of December 22, 2026, which found tokens could go to `http://` endpoints, and a script's endpoint could hide another host after an `@`; one check for both, an agent's fix.
[^audit-totals]: The security audit of December 22, 2026, which found what a hostile Hub, models.dev change, or archive could make a run hold had no total; the caps, an agent's, each many times what's seen.
[^user-independent]: The user's choice, December 23, 2026, of independent lines, a batch's complexity coming from layering batches and running scripts partly, as repeats cost little; settling the overlap left open on December 22, 2026.
[^memory]: Suggested by an agent, with no source.
[^user-modalities]: The user's direction, December 23, 2026: a modalities dimension of input and output booleans, written `TI->T` for column width, then `TI→T`, as a browser broke lines after `-`, as a column in `candidates` and the index, with `pick` filters; the option names and letters are an agent's.
