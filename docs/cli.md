# Command line

`model-hoarder` lists candidate models and writes download scripts; it downloads no weights itself. The script's format is in [download-script.md](download-script.md).

## Usage

```
usage: model-hoarder add [--progress meter|quiet] [--parallel N]
                         [--endpoint URL] [--token-file FILE]
                         [--max-age HOURS] REPO...
       model-hoarder pick (--memory BAND | --resident BAND)
                          (--popular N | --best N)
                          [--one-per-lab | --top-labs L]
                          [--since DATE] [--before DATE] [--exclude LAB/MODEL]...
                          [--models-dev DIR] [--archive DIR] [--budget SIZE]
                          [SCRIPT-OPTION...]
       model-hoarder batch FILE [--archive DIR] [--budget SIZE] [SCRIPT-OPTION...]
       model-hoarder candidates [--models-dev DIR] [--since DATE]
       model-hoarder benchmarks [--models-dev DIR] [--since DATE]
       model-hoarder variants [--list FILE] [--uploaders LIST] [--ram SIZE]
                              [--endpoint URL] [--token-file FILE]
                              [--max-age HOURS] [REPO...]
       model-hoarder --help | --version
```

* **Rate limits:** the Hub allows 1000 API requests per 5 minutes with a token, fewer without, then answers HTTP 429 with `retry-after`; every command that asks it waits that long (at most 300 seconds, shown on the status line) and retries, up to 10 times per request, and at most 3600 seconds in all a run, after which the request fails as rate-limited, so a peer answering only 429 can't stretch a run without end.[^memory]
* **Timeouts:** each request has 300 seconds, from connecting to reading its last byte, after which it's abandoned and the Hub counts as unreachable for it, so a peer that stalls or answers without end can't hold a run; a wait for a 429 isn't counted.[^audit-timeouts]
* **Exit status:** 0 on success; 1 when something failed, each failure on stderr, with the output still written for the rest, except as noted below; 2 for a usage error, with the synopsis on stderr.
* **Sizes:** a number and its unit, `GB` or `TB` (10⁹ or 10¹² bytes), above 0 and at most a million of the unit, as `12GB`, `0.5GB`, or `5TB`; a size without its unit is refused, so a value says what it means wherever it appears, a batch file included.[^user-units]

## add

* **`add`:** writes a download script to stdout for each REPO, as for repositories chosen by hand; the format is in [download-script.md](download-script.md). Its index rows show the variant its name says (`MLX 4-bit`, from `mlx-community/…-4bit`), and leave the columns only `pick` knows blank. Progress and problems go to stderr, with a status line while it works when stderr is a terminal.
* **REPO:** `OWNER/NAME[@REVISION][:PATTERN,...]`, as `unsloth/Qwen3.8-27B-GGUF:*Q4_K_M*`; at least one.
* **OWNER, NAME, REVISION:** letters, digits, `.`, `_`, and `-`, not starting with `.` or `-`, without `..`, up to 96 each. REVISION is a branch, tag, or commit, `main` by default; branch names with `/` aren't accepted.
* **PATTERN:** a glob over a file's path in the repository, up to 32 of them, comma-separated; `*` matches any run of characters, `/` included, and `?` any one. Without patterns, every file is selected. Files outside Git LFS (model card, license, config, tokenizer) are always included.
* **Limits:** a REPO up to 512 characters; a repository up to 100,000 files; the Hub's listing up to 16 MiB, its files up to 2^50 bytes (about 1.1 PB) in all; a file outside LFS up to 64 MiB, and such files up to 256 MiB in all per repository, each hashed in one reused buffer.[^audit-totals]
* **`--progress`:** what the script shows while downloading: `meter` (default), curl's meter with speed and time left, one line for a repository's transfers together, below a line naming the repository; `quiet`, curl silent but for errors, and a line per file as it ends, `CODE OWNER/NAME/PATH`, CODE being 200 fetched, 206 resumed, or 416 already complete.[^user-index]
* **`--parallel N`:** files fetched at once per repository, 1 to 64, 4 by default: each repository's files are fetched by one `curl -Z --parallel-max N`, in the script's `hoard`; with 1, one at a time.[^user-parallel]
* **`--endpoint URL`:** the Hub to ask, `https://HOST[:PORT]` with no path, a host of letters, digits, `.`, and `-`; `http://` only on `127.0.0.1` or `localhost`, as a token sent elsewhere would cross the network in the clear; redirects from https to http are refused;[^audit-endpoint] `https://huggingface.co` by default. A mirror such as `https://hf-mirror.com` works if it serves the same API.
* **`--token-file FILE`:** optional: a Hugging Face token, needed only for gated and private repositories. Without the option, model-hoarder reads `$HF_HOME/token`, else `~/.cache/huggingface/token`, where Hugging Face's own tools keep it, if it exists. The file must not be readable by group or others (mode 0600), except on Windows, which has no modes; the token is letters, digits, `_`, and `-`.
* **Exit status:** 1 when something is left out (a repository that failed, or a file with an unsafe name), each failure also a `# failed:` line in the script; 1, with nothing written, for a malformed REPO, or a token file that can't be used.
* **Shared:** `pick` and `batch` take these options too, from `--progress` to `--token-file` and `--max-age`, as they write the same script.

## candidates and benchmarks

Both read [models.dev](https://github.com/anomalyco/models.dev)'s lab model files, `DIR/models/LAB/MODEL.toml`, offline, with [corrections](sources.md#corrections) applied, and write a tab-separated table with a header row to stdout, sorted by lab, then model, for open-weight models only (`open_weights = true`).[^user-modelsdev]

* **`candidates`:** one row per model: `lab`, `model` (the file's name), `name`, `type` (models.dev's, `chat` when it gives none), `released`, `license` (empty if none), `benchmarks` (how many entries), and `repos`, its Hugging Face repositories from `[[weights]]`, as `OWNER/NAME`, comma-separated, or `-` for none.
* **`benchmarks`:** one row per benchmark entry: `lab`, `model`, `benchmark`, `version`, `metric`, `score`, `variant`, `harness`, `dataset`, `date`, and `source`, empty where models.dev gives none. Entries compare only when benchmark, version, and metric match; that's left to the reader.[^memory]
* **`--models-dev DIR`:** a models.dev checkout; `vendor/models.dev`, the submodule, by default, relative to the current folder.
* **`--since DATE`:** `YYYY-MM-DD` or `YYYY-MM`: only models released on or after it, comparing the dates as text, so `--since 2026-07-01` leaves out a model dated just `2026-07`.
* **Fields:** tabs, newlines, carriage returns, and backslashes in text appear as `\t`, `\n`, `\r`, and `\\`, other control characters as `\xNN`, so every row stays one line.
* **Limits:** a model file up to 64 KiB, nested at most 32 deep, with up to 1,024 keys in a table; up to 100,000 model files, 64 MiB in all; each parsed apart, only its model kept.[^audit-totals]
* **Exit status:** 1 when a lab or model file can't be read, each named on stderr with why (and its line, for a TOML error), the table written without it; 1, with nothing written, when `DIR/models` doesn't exist.
* **TOML:** the parser reads the subset models.dev uses: `[table]` and `[[array]]` headers with one-part keys, bare and quoted keys, basic and literal strings, decimal integers and floats, booleans, arrays, and one-line inline tables. Dotted keys, multiline strings, dates, and other number forms are refused as unsupported.[^memory]

## variants

Lists each base model's quantized variants on Hugging Face, from its own owner and a few known uploaders, and sizes the MLX 4-bit ones, batch 1's first priority, as a tab-separated table with a header row on stdout.[^user-variants]

* **REPO:** a base model, `OWNER/NAME`, without `@REVISION` or patterns, as in `candidates`' `repos` column; at least one, from the arguments or `--list FILE`, one a line, blank lines and lines starting with `#` skipped, `-` reading stdin.
* **Asked:** the Hub's list of models declaring themselves quantizations of the base (`base_model:quantized:OWNER/NAME`), once per uploader: the base's owner, then each of `--uploaders`; then the base's parameter total and `config.json`. Fine-tunes and one-off uploads by others are left out.
* **`--uploaders LIST`:** comma-separated Hugging Face names, up to 32, asked besides the owner; by default `mlx-community,lmstudio-community,unsloth,bartowski`.
* **`--endpoint`, `--token-file`:** as for `add`; a token raises the Hub's rate limits.
* **Columns:** `base`, `variant` (`OWNER/NAME`), `uploader`, `format`, `quant`, `size_gb`, `experts_pct`, `resident_gb`, `token_gb`, `fits`, `downloads` (the Hub's recent count), and `likes`; rows by base as given, then format, quantization, and downloads, most first.
* **`format`:** `mlx`, `gguf`, or `weights` (safetensors and the like, for vLLM and SGLang), from the name, else the tags.
* **`quant`:** `2bit`, `3bit`, `4bit`, `5bit`, `6bit`, `8bit`, `mxfp4`, `nvfp4`, `mxfp8`, `fp8`, `awq`, `gptq`, `bnb-4bit`, `several` (a GGUF repository, holding many as files), or `unknown`, from the name, else the tags.
* **`size_gb`:** the variant's files at its current commit, in GB with one decimal, for `mlx` `4bit` only; empty otherwise. A tiny size marks a partial upload, such as an MTP draft head alone.
* **`experts_pct`:** the base's routed experts as a share of its parameters, rounded; `0` for a dense model (no expert count, or 0 or 1 experts); empty if unknown, as when an expert count is malformed or a key naming experts is one not read. It comes from the base's `config.json` (expert count, experts per token, hidden size, expert width, and layers, less dense ones as `first_k_dense_replace`, `moe_layer_freq`, `mlp_only_layers`, or `decoder_sparse_step` mark them) and the Hub's exact parameter total, taking each expert as `3 × hidden_size × expert width` parameters.[^user-experts]
* **`resident_gb`:** for a sized variant, its size less the routed experts: what must be in RAM for every token.[^user-experts]
* **`token_gb`:** for a sized variant, the routed-expert bytes a token reads (`experts per token ÷ experts` of them), which come from SSD when the experts don't fit in RAM; `0.0` for a dense model.[^user-experts]
* **`fits`:** for a sized variant, `ram` if it all fits in `--ram`, `ssd` if only its resident part does, else `no`; with an unknown shape, `ram` or empty.[^user-experts]
* **`--ram SIZE`:** usable RAM, for `fits`; `12GB` by default, batch 1's machine.[^user-experts]
* **Limit:** the split is an estimate, taking experts as quantized like the rest. Where the expert formula doesn't match an architecture, the shape is reported unknown rather than guessed, when the experts it computes exceed the total, as for MiniMax-M3.1-Flash, whose `intermediate_size` isn't its expert width. Embedding tables count as resident, though only the rows a token uses are read, which overstates `resident_gb` for models with large ones, as Qwen4-35B-A3B's n-gram tables.[^memory]
* **Limit:** `ssd` assumes a server that keeps experts on SSD, memory-mapped, as llama.cpp does with GGUF files; mlx-lm loads a whole model into RAM, so for MLX variants only `ram` runs there. See [install.md](install.md).[^memory]
* **Limits:** one page, 1000 variants, per uploader and base; the list up to 4 MiB; the 10 most downloaded MLX 4-bit variants of a base sized, others left unsized.[^audit-totals]
* **Exit status:** 1 when a base can't be read, named on stderr with why, the table written for the rest; 1, with nothing written, for a REPO with `@REVISION` or patterns.
* **Example:** every candidate released since September, one base a line: `model-hoarder candidates --since 2026-09 | tail -n +2 | cut -f7 | tr , '\n' | grep -v '^-$' | model-hoarder variants --list -`.

## pick

Applies one rule, so many models whose variant needs a band of memory, by popularity or by score, under a constraint on labs, and writes their download script to stdout, as `add` does, each repository under a comment saying why it was picked; the command goes in the script's header. How it chooses is in [selection.md](selection.md).[^user-pick]

* **`--memory BAND`:** models held whole in BAND, `[MIN..]MAX`, each a size with its unit, more than MIN (none if omitted) and at most MAX: `12GB`, `12GB..32GB`. **`--resident BAND`:** models too big for that, whose resident part fits BAND, the rest read from storage as needed; see [selection.md](selection.md#bands). One of them.
* **`--popular N`:** the N most downloaded in the band. **`--best N`:** the N best scoring among their size; see [selection.md](selection.md#ranking). One of them; N is 1 to 100.
* **`--one-per-lab`:** at most one model per lab. **`--top-labs L`:** N models from each of the L labs with the most downloads, L 1 to 100. Neither: any number from one lab.
* **`--since DATE`, `--before DATE`:** `YYYY-MM-DD` or `YYYY-MM`: only models released on or after `--since` and before `--before`, compared as text, so `--before 2026-07` ends with June.
* **`--exclude LAB/MODEL`:** a model never picked, as models.dev names it, repeatable up to 256 times.[^user-lists]
* **`--models-dev DIR`:** as for `candidates`.
* **`--archive DIR`:** an archive's root, whose manifests, `OWNER/NAME.sha256`, say what's archived, up to 100,000 of up to 64 MiB each and 256 MiB in all, of which only the GGUF quantization's paths are kept; an archived model fills its place but isn't written again; see [selection.md](selection.md#archived-and-taken).[^user-lists]
* **`--budget SIZE`:** the most the new picks may total, as `5TB`; over it, nothing is written, the total on stderr, and the exit status is 1. None by default.
* **Exit status:** 1, with nothing written, if a lookup fails, a models.dev file can't be read, or the picks go over `--budget`.

## batch

Runs a batch file, the record of one batch of the archive, and writes one download script to stdout for all its lines.[^user-lists]

* **File:** the batch's spec: a `pick` or `add` command a line, without `model-hoarder`, each self-contained, with every value written out rather than left to defaults, which may change, and comments saying what was chosen and why; words separated by spaces, without quoting; blank lines and lines starting with `#` are skipped; up to 64 KiB, and 256 words a line, a longer line refused. Batches are kept in [batches/](../batches/README.md), `RANKING-SZ.txt` for a ranking and size group.[^user-pick]
* **Independent:** each line takes what it would alone; a variant an earlier line took fills its place in a later line's ranking but isn't written twice, while another variant of the same model is, so the script holds each repository once; see [selection.md](selection.md#archived-and-taken).[^user-independent]
* **Options:** `--archive`, `--budget`, and the script's options go on the `batch` command, applying to every line; a line giving one is refused, so a batch's lines say only what to pick.
* **Header:** the script's header says `# made by: model-hoarder batch FILE`, then each of its commands, `#   LINE`.
* **Example:** `model-hoarder batch batches/popular-512GB.txt --archive /path/to/archive --budget 5TB > scripts/popular-512GB.sh`; run against an archive that already holds the batch, it writes an empty script.
* **Exit status:** 1, with nothing written, if a line is malformed, a lookup fails, a models.dev file can't be read, or the picks go over `--budget`.

## Cache

`add`, `variants`, `pick`, and `batch` keep the Hub's successful answers, so a repeated run, as while adjusting a batch, asks it again only for what may have changed.[^user-cache]

* **Where:** `$XDG_CACHE_HOME/model-hoarder/`, else `~/.cache/model-hoarder/`, a folder of mode 0700 with entries of mode 0600, as answers to requests with a token may be gated; one file per request, named by the SHA-256 of its URL. Without either, or if it can't be opened, nothing is cached.
* **About a commit:** a listing at `/revision/COMMIT` or a file at `/resolve/COMMIT/` never changes, so it's kept until deleted.
* **Everything else:** downloads, variant lists, model info, configs, and listings at a branch expire after `--max-age HOURS`, 24 by default; `--max-age 0` asks afresh, refreshing the cache.
* **Kept:** only successful answers (HTTP 200), never errors, 429s, or 404s; a damaged or truncated entry is ignored and asked for again.
* **Limit:** entries are never pruned; an expired one is replaced when next asked for, and they total a few MB for a batch. Entries don't record their URL, so expiry can't be judged by file; a hostile endpoint could leave up to 256 MiB of small files per repository it lists. Delete the folder to start over.[^memory]

## Gated repositories

* **Optional:** a token matters only for gated and private repositories; everything else works without one, for model-hoarder and for the scripts it writes.[^user-token-optional]
* **Listing:** the Hub lists a gated repository's files without a token, but model-hoarder refuses one without a token, since it can't hash the small files or download anything.
* **Token:** sent only to the endpoint's own scheme, host, and port, never on a redirect elsewhere; it never appears in the script.
* **Downloading:** a gated repository's lines, and only those, need the downloader's own token in `~/.cache/huggingface/token` and the repository's terms accepted on huggingface.co, since the Hub refuses them otherwise (HTTP 401); see [download-script.md](download-script.md).

[^user-token-optional]: The user's direction, December 2026: the token is optional.
[^user-modelsdev]: The user's choices, December 2026: models.dev's model files as a source, read through a Git submodule; slice 2 approved as proposed, with benchmarks in their own long table instead of fixed columns, an agent's change.
[^user-variants]: The user's approval, December 2026, of an agent's proposal: the base's owner plus mlx-community, lmstudio-community, unsloth, and bartowski; MLX 4-bit sized first; bases given explicitly rather than every candidate at once.
[^user-experts]: The user's request, December 2026, for expert and resident-size columns, with usable RAM as a switch, 12.5 GB for batch 1, to include larger-than-RAM models where servers allow; the method is an agent's.
[^user-cache]: The user's suggestion, December 2026, to cache the requests each plan run repeats; the design is an agent's, approved.
[^user-parallel]: The user's suggestion, December 2026, of `curl -Z`; one line per repository through URL globs, 4 at once by default, is an agent's, approved.
[^user-index]: The user's design, December 2026, over several rounds: an index of the archive in its `README.md`, kept by the script with `ixadd` and `ixcheck` lines and `awk`; an inline `sha256sum` check per repository, with a `shasum` fallback defined once; type, quantization, active size, and score columns; an `echo` line naming each repository before its download, its only progress line. The facts line, the benchmark columns, and the details are an agent's, approved.
[^user-lists]: The user's request, December 22, 2026, to simplify or eliminate list files, and choice of batch files of command lines; reading the archive's manifests, notes in the script, and `--exclude` are an agent's proposal, approved.
[^user-pick]: The user's redefinition, December 22, 2026: a batch as self-contained lines, each a rule of a band, a ranking, a count, and labs, as `--memory 32 --popular 10`; `pick` and the option names are an agent's, approved.
[^user-units]: The user's choice, December 22, 2026, of units written in values, as `12.5GB` and `5TB`.
[^audit-timeouts]: The security audit of December 22, 2026, which found a stalled peer could hang a run, as std.http.Client has no timeout; 300 seconds, an agent's choice, room for a 64 MiB small file at about 1.7 Mbit/s.
[^audit-endpoint]: The security audit of December 22, 2026, which found tokens could go to `http://` endpoints, and a script's endpoint could hide another host after an `@`; one check for both, an agent's fix.
[^audit-totals]: The security audit of December 22, 2026, which found what a hostile Hub, models.dev change, or archive could make a run hold had no total; the caps, an agent's, each many times what's seen.
[^user-independent]: The user's choice, December 23, 2026, of independent lines, a batch's complexity coming from layering batches and running scripts partly, as repeats cost little; settling the overlap left open on December 22, 2026.
[^memory]: Suggested by an agent, with no source.
