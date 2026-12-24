# The download script

What `model-hoarder add`, `pick`, and `batch` write: a shell script that downloads and checks the selected files. model-hoarder downloads nothing itself; whoever holds the drive runs the script there.[^user-output]

## Running it

* **Where:** in the archive's root, on whatever host holds the drive, as `sh SCRIPT`, or `sh scripts/SCRIPT` with the scripts kept in a `scripts/` folder there: every path a script writes is relative to where it runs, not where it's kept.[^user-output]
* **Self-contained:** a script needs only the tools below, so it can be shared and run without model-hoarder.[^user-header]
* **Requirements:** `sh`, `curl`, `grep`, `sed`, `paste`, `cmp`, `cat`, `mkdir`, `mv`, `rm`, and `sha256sum` (macOS 15 or later, or Linux); gated repositories need curl 8.3 or later. Alpine lacks `curl` until `apk add curl`; without it, each download fails with `curl: not found`.[^user-script][^user-tiny]
* **Paths:** relative to the current directory, mirroring Hugging Face as `<owner>/<repo>/<file>`; the owner is often the quantizer, such as mlx-community, not the lab.[^memory] A selection of a repository's files, as a GGUF quantization, has a folder of its own, `<owner>/<repo>@<label>/`, so selections of one repository, as its Q4_K_M and Q8_0, don't replace each other: the label is the first quantization its patterns name, lowercase, as `q4_k_m` or `ud-q4_k_xl`, else `mxfp4`, `bf16`, `f16`, or `f32`, else `sel-` and 8 hex digits of the patterns' SHA-256; then `-mmproj` if a pattern names an image encoder, as a text-only selection of the same quantization lacks one.[^user-selection-folders]
* **Staging:** downloads go to `.hoard/FOLDER/`, FOLDER being `OWNER/NAME` or `OWNER/NAME@LABEL`, and a repository moves into place, `FOLDER/`, only once every file matches its manifest, so the archive's folders, and any server pointed at them, see only verified files. `.hoard/` is on the archive's drive, so the move is a rename.[^user-hoard]
* **Rerunning:** a rerun, or a later script, skips a repository whose manifest in place is the script's, reading nothing else, and resumes what's staged in `.hoard/` under the same manifest; a staged copy under another manifest is removed and fetched afresh.[^user-tiny]
* **Ownership:** files and folders get the downloading account's owner and umask, so run the script as the archive's owner, or another account may be unable to read them.[^user-podman]
* **Checking:** `sha256sum -c */*.sha256 | grep -v ': OK$'` in the archive's root, without the script, after a download, after copying the archive, or years later; good files print nothing, corrupt ones `PATH: FAILED`, and missing ones an error naming the file.[^user-hoard]
* **Limit:** `sha256sum -c` reads whatever paths a manifest names, so on an archive received from someone else, a hostile manifest could have it read, though not change, files outside the archive; it prints only their names and whether they match.[^audit-2]
* **Limit:** on a case-insensitive disk, as macOS's by default, two files of a repository differing only in case, as `A.bin` and `a.bin`, share one file, and the repository fails its check; none is known on the Hub.[^audit-2]
* **Curl's settings:** `curl -q` ignores the runner's `~/.curlrc`, so a setting there can't change where files go or what's sent.[^audit-2]
* **Limit:** a run trusts a manifest in place: it never reads the folder beside it, so a file that rots or is deleted there is caught only by the check above; run it now and then.[^user-tiny]
* **Limit:** the script follows symbolic links, so a link in the archive could redirect its writes outside it; run it only in a folder no one else can write to. The container below also confines writes to the mounted folder.[^user-tiny][^audit-symlinks]
* **BusyBox:** its `sh`, `sed`, `paste`, and `sha256sum` ran the script in `curlimages/curl` (BusyBox 1.38.0, curl 8.24.0) on December 23, 2026, under Apple's `container`, against `hf-internal-testing/tiny-random-gpt2`: a fresh run, a rerun, a changed manifest, and a staged file whole but wrong; no automated test covers BusyBox.

### In a container

On a host without curl, or to download as the archive's owner, run it under rootful Podman in [curl's official image](https://hub.docker.com/r/curlimages/curl), in the archive's root:[^user-podman]

```sh
podman run --rm -it --init --name model-hoarder -v .:/models -w /models --user "$(stat -c %u:%g .)" curlimages/curl sh scripts/popular-12GB-mlx-4bit.sh
```

* **`-v .:/models -w /models`:** mounts the current folder, the archive's root, and runs there; Podman accepts the relative `.`.
* **`--name model-hoarder`:** a second run fails at once rather than download the same files alongside the first, and `podman stop model-hoarder` stops the run.
* **`--init`:** runs a small init as PID 1, which forwards Ctrl-C to `sh` and curl; without it, `sh` is PID 1, which Linux doesn't give default signal actions, so Ctrl-C is ignored; stop such a run with `podman stop model-hoarder`, and rerun to resume.[^user-init]
* **`-it`:** a terminal, so Ctrl-C reaches the running curl or `sha256sum` at once; without it, init passes the signal to `sh` alone, which acts only after the hash or download in progress. Leave it out when not running from a terminal, as from cron, where Podman refuses `-t`. Inferred from how signals reach processes in a container; untested.[^user-interrupt]
* **`curlimages/curl`:** Alpine with curl and BusyBox's `sh`, `grep`, `sed`, `paste`, `cmp`, and `sha256sum`, so nothing is installed on each run. Pin it as `curlimages/curl@sha256:DIGEST` for runs that must repeat exactly.
* **`--user "$(stat -c %u:%g .)"`:** runs as the archive root's owner and group, so what it writes is theirs; `stat -c` is GNU's syntax, as on Linux (macOS: `stat -f %u:%g .`).
* **`sh scripts/popular-12GB-mlx-4bit.sh`:** the script, from a `scripts/` folder in the archive's root, run there; the image's `/entrypoint.sh` runs its arguments as a command when the first names one on `PATH`, and passes them to curl otherwise.
* **Rootless Podman:** run by the archive's owner, use `--userns=keep-id:uid=100,gid=101` instead of `--user`, mapping that account to the image's `curl_user`.
* **Tested:** the image with Apple's `container` 1.8.0 (curl 8.24.0): `sh archive-test.sh` through the entrypoint ran, exited 0, and its check printed nothing. On December 22, 2026, on a NAS under rootful Podman with `--user "$(stat -c %u:%g .)"`: the file downloaded, matched its checksum, and was readable over SMB by the account that couldn't read a run's files as another user; a rerun fetched nothing (416). The relative `-v .:/models` was confirmed there separately. Not observed: the files' numeric owner on the NAS.

## Format

The script is a plan written as data, `want` and `hoard` lines, over a four-line prelude (its constants and two shell functions) of at most 625 characters, without the gated and quiet options, which add about 110 and 51, written as plain `sh` with the run's options baked in; its lines aren't meant to run apart.[^user-hoard][^user-tiny]

```sh
grep -sqF '| Model |' $rdme||echo '
| Model | Variant | I/O | Size (GB) | Downloads | Rank | GPQA | SWE-V | TB 2.1 | HLE | Status |
|---|---|---|--:|--:|--:|--:|--:|--:|--:|---|'>>$rdme
# 12.0 to 32.0 GB, popular #1: lab/model, needs 4.1 GB
want 'o/n' '71034c5d8bde858ff824298bdedc65515b97d2b9' 'GGUF Q4_K_M | TI→T | 4.1 (0.2) | 1234 |  |  |  |  | '

hoard 'o/n' '71034c5d8bde858ff824298bdedc65515b97d2b9' <<'EOF'
9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08  o/n/a.json
60303ae22b998861bce3b28f33eec1be758a213c86c93c076dbe9f558c11c752  o/n/d/b.gguf
EOF

exit ${failed-0}
```

* **Header:** comment lines, in order:[^user-header]
  * `# Code generated by model-hoarder. DO NOT EDIT.`, the common notice that a tool writes the file, so an edit is lost.[^user-notice]
  * `# model-hoarder VERSION, YYYY-MM-DD: N repositories, N files, X GB`, the date in UTC, and the space a downloader needs.
  * `# COMMAND`, the command as given, options included, without `model-hoarder`: `add`, `pick`, or `batch`; for a batch, `# batch FILE ...:`, then each of its lines as `#   LINE`.
  * How to run and check it, for someone who receives only the file: `# Run in the archive's root: sh SCRIPT; rerun to resume. Check: sha256sum -c */*.sha256 | grep -v ': OK$'`.[^user-short-header]
  * `# failed: OWNER/NAME: REASON` for each repository that couldn't be read or had files left out for unsafe names, and, if any is gated, a line saying gated ones need curl 8.3 or later, the downloader's token in `$HF_HOME/token`, else `~/.cache/huggingface/token`, and the repository's terms accepted.[^memory]
* **Prelude:** `hub`, the endpoint, `rdme`, the index's file, and `h`, `.hoard`, each written once; `want`; `hoard`; and `mkdir -p $h`.[^user-tiny]
* **Plan:** a line appending the index's header and separator unless a line holds `| Model |`, then a `want` line per repository, each under a comment saying why a `pick` line picked it; then a `hoard` line per repository; then `exit ${failed-0}`. Every `want` comes first, so the index shows the whole plan from the start.[^user-index-plan]
* **Exit status:** 1 if any repository failed to reach the archive, after trying every one, so one renamed or delisted midway holds up none after it; else 0.[^user-hoard-exit]
* **Quoting:** every argument is a checked value (path, endpoint, hex commit, or fact value), so `$1` needs no quotes in `hoard`, and `echo` is safe in `want`, its `$3` in double quotes: no value holds a glob, backslash, quote, or leading `-`.[^user-tiny]

### Functions

* **`want FOLDER COMMIT CELLS`:** appends the row, `| [FOLDER]($hub/OWNER/NAME/tree/COMMIT) | CELLS | wanted |`, to `README.md` unless a line holds `[FOLDER](`; FOLDER is `OWNER/NAME`, or `OWNER/NAME@LABEL`, and CELLS are the columns from Variant to HLE.[^user-tiny][^user-want][^user-selection-folders]
* **`hoard FOLDER COMMIT`:** the manifest follows as a quoted here-document (`<<'EOF'`), so the shell expands nothing in it, and no line of it can read `EOF`, as each starts with a hash. In order:[^user-hoard][^user-tiny]
  * **Skip:** keeps the manifest in `n`, a shell variable, so the script writes no temporary file, and returns if `FOLDER.sha256` holds it, byte for byte.
  * **Label:** prints FOLDER, above curl's meter.[^user-echo]
  * **Stage:** removes `.hoard/FOLDER/` unless `.hoard/FOLDER.sha256` holds `n`, as a staged copy of another commit; makes `OWNER/` and `.hoard/OWNER/` in one `mkdir -p`; and writes `n` to `.hoard/FOLDER.sha256`.[^user-tiny]
  * **Download:** one `curl` in `.hoard/`, from `OWNER/NAME`, FOLDER without its `@LABEL`, into FOLDER, its paths the staged manifest's after `FOLDER/`, joined with commas by `sed` and `paste`; with `-C -`, a complete file gets HTTP 416 and a partial one resumes (206). If curl fails, as when interrupted, or a repository renamed or delisted answers 404, it fails.
  * **Check:** `sha256sum -c` of the staged manifest, in `.hoard/`, printing only lines not ending `: OK`, as `sha256sum` has no portable quiet option (GNU's `--quiet`, BusyBox's `-s`), stderr too, as macOS reports a missing file only there; it fails if anything printed.[^user-quiet]
  * **Move:** on a pass, marks FOLDER's row `verified` with `sed -i~`, the form GNU, BSD, and BusyBox `sed` share, then removes the old FOLDER, if any, and the backup, `README.md~`, with one `rm`, and moves `.hoard/FOLDER` and its manifest into place, as FOLDER and `FOLDER.sha256`.
  * **Failing:** sets `failed=1`; the script goes on to the next repository.
* **Limit:** a repository whose manifest changed, as for another commit, is fetched whole again, as manifests rarely change, so recycling files isn't worth the preamble.[^user-tiny]
* **Limit:** any script's manifest for a folder replaces the one in place, so a script received from someone else, selecting other files or another commit of a repository you hold, replaces your copy once its own download checks; read a received script's `hoard` lines before running it.[^user-tiny][^audit-2]
* **Limit:** a file staged whole but wrong stays in `.hoard/`, and `curl -C -` won't fetch it again (416), so delete it, as its `FAILED` line names it, and rerun.[^user-tiny]
* **Limit:** a repository is usable only once all its files check; a large one arrives all at once.[^user-hoard]

### curl

* **Globs:** the braces make the paths a URL glob, which `-o"$1/#1"` joins to FOLDER, so each is written once, and no file can be saved under a path other than the one it's fetched from. Tested with curl 8.14.1 on macOS (fresh, rerun, resume, and a path with folders) and in [tests/cli.zig](../tests/cli.zig).[^user-glob][^user-parallel]
* **Options:** `--parallel N` sets `--parallel-max N`; `--progress meter`, the default, adds no flags, for curl's meter, one line for all transfers with `-Z`, and `quiet` adds `-sS -w '%{response_code} %{filename_effective}\n'`, silent but for errors and a line per file as it ends; curl 8.14.1 ignores `-#` with `-Z`, so there's no bar. See [cli.md](cli.md#add).[^user-index]
* **Gated:** a script with a gated repository adds `--variable "tok@${HF_HOME:-$HOME/.cache/huggingface}/token" --expand-header 'Authorization: Bearer {{tok:trim}}'` to every download, reading the downloader's own token from Hugging Face's token file, so the token never appears in the script or on a command line, and curl drops it when the Hub redirects to its CDN.[^memory]

## Index

The script appends a table of the archive's repositories to `README.md` in the archive's root, leaving what's already there, the user's prose, alone.[^user-index-prose][^user-tiny]

* **Columns:** Model (its folder, linked to the repository at its commit), Variant (format and quantization: `MLX 4-bit`, `MLX 8-bit`, `GGUF Q4_K_M`, `GGUF Q8_0`, or `Original`; for a repository named by hand, what its name says, as `MLX 6-bit` or `FP8`, or blank), I/O (its [modalities](selection.md#modalities), as `TI→T`), Size (GB), Downloads, Rank, GPQA, SWE-V, TB 2.1, HLE, and Status; numbers and Rank right-aligned.[^user-index-width]
  * **Size:** on disk, with the GB used per token in parentheses for a mixture-of-experts model, following the `35B-A3B` convention.
  * **Rank:** a pick's place by score among models of its size, as `32GB #1`: the band it was picked for, by its upper bound, resident or not, and its place among the band's scored peers, ties sharing one; blank without a score.[^user-rank]
  * **Sources:** Variant comes from `pick`, or for a repository named by hand, from its name; I/O, Downloads, Rank, and the benchmarks come from `pick`, blank for repositories named by hand.
  * **Values:** each 1 to 16 bytes of letters, digits, `._-#`, inner spaces, and the arrow `→`, so none holds a quote, `|`, or parenthesis; any other, as an absurd score, is left blank with a warning on stderr rather than stopping the script.[^user-index][^user-index-width]
* **Benchmarks:** four widely reported on models.dev in December 2026, as counted in [benchmarks.md](benchmarks.md): GPQA Diamond, SWE-bench Verified, Terminal-Bench 2.1 (its most reported version), and Humanity's Last Exam. Fixed, as every script's rows share one table.[^user-index]
* **Rows:** one per folder, added once; a new commit of a repository keeps its row, linked to the old commit, until the user edits it.[^user-want][^user-tiny][^user-selection-folders]
* **Status:** `wanted`, then `verified` once `hoard` moves the repository into place; no `failed` and no date, to keep the prelude short.[^user-tiny]
* **Limit:** a row stays `verified` if its repository later fails, as when a changed manifest fails its check, and is marked just before the move, so a move that fails, as on a full disk, leaves it `verified` with the run exiting 1.[^user-tiny]
* **Limit:** `sed -i~` writes `README.md~` beside the index and the move removes it, so a file of the user's by that name is lost.[^user-tiny][^audit-2]
* **Limit:** the table must be the last thing in `README.md`, as rows are appended to the file's end; prose after it would split the table.[^user-tiny]
* **Limit:** two scripts run at once in one folder can lose each other's index updates, and fetching one repository at once would corrupt its staged files; the Podman command's `--name` prevents that for its runs. A lock per repository, about 75 characters, was postponed.[^memory][^user-tiny]

## What it holds

* **Pinned:** each URL names the commit the revision resolved to (`/{OWNER/NAME}/resolve/COMMIT/{PATH}`), so everyone fetches the same bytes even if the repository changes.[^memory]
* **Files:** those the repository's patterns select, plus every file outside Git LFS: the model card, license, config, tokenizer, and other small files that cost little and make a model usable.[^memory]
* **Checksums:** for a file in Git LFS, the SHA-256 the Hub lists; the Hub gives files outside LFS only a Git hash, so model-hoarder downloads and hashes those itself, up to 64 MiB each. They let other archivists verify copies that never came from Hugging Face, and catch corruption on a drive years later.[^memory][^user-script]
* **Manifests:** `FOLDER.sha256`, the repository's files and SHA-256s in `sha256sum`'s format, paths from the archive's root, so the archive checks itself with standard tools wherever it's copied. Beside the folder, not in it, so the folder holds exactly the Hub's files; moved into place only with its folder, so a manifest in the archive means a verified repository, and the script skips one whose manifest is its own.[^user-manifest][^user-hoard]
* **Paths allowed:** a file whose path has a segment that is empty, `.`, or `..`, or a character other than letters, digits, and `._+-=@`, is left out with a warning rather than escaped; a comma would split a glob into several URLs.[^memory]
* **Sizes:** in GB (10⁹ bytes) with one decimal throughout.[^rules-columns]

[^user-output]: The user's direction on output and budget, December 2026: `curl` commands that skip what's downloaded, piped into a shell wherever the drive is.
[^user-script]: The user's direction, December 2026: a `curl` line per file followed by a short one-line check that tries both hash commands and prints only failures, each line runnable alone (`grep '^curl' archivescript | sh`), noise filtered with `grep -v`; details from an agent's prototype.
[^rules-columns]: agentic's `RULES.md`'s rule on columns: one unit and precision throughout.
[^user-glob]: The user's question, December 2026, whether curl could take the output path from the URL, and choice of globbing over `--output-dir`, which still repeats the folder.
[^user-hoard-exit]: The user's choice, December 23, 2026, replacing their earlier one of an exit status that didn't report the checks: try every repository, then exit 1 if any failed.
[^user-header]: The user's request, December 2026, that a script be self-contained and distributable on its own, and choice of a usage comment and clearer per-repository lines.
[^user-podman]: The user's command for running a script on a NAS, December 2026, choice of curl's image over Alpine with `apk add`, and invitation to simplify its `--uidmap`; `--user` from the folder's owner, and the rootless variant, are an agent's.
[^user-init]: The user's report, December 2026, that the Podman run couldn't be interrupted.
[^user-parallel]: The user's suggestion, December 2026, of `curl -Z`; one line per repository through URL globs is an agent's, approved.
[^user-index]: The user's design, December 2026, over several rounds: an index of the archive in its `README.md`, kept by the script with `ixadd` and `ixcheck` lines and `awk`; an inline `sha256sum` check per repository, with a `shasum` fallback defined once; type, quantization, active size, and score columns; no progress lines. The benchmark columns and the details are an agent's, approved.
[^user-index-plan]: The user's observation, December 2026, that rows written up front communicate the whole plan, and their invitation to rename the functions to suit, as `ixadd` and `ixcheck`.
[^user-hoard]: The user's direction, December 23, 2026: drop the constraint that each kind of line runs alone, for shell functions over a plan written as data, with downloads staged and moved into place once they check; staging, the checksums carried by `hoard`, the first run's re-check of what older scripts left, and `want`'s name, replacing `ixadd`, and its status, replacing `planned`, were the user's ideas or choices; staging's persistence across runs, checking old folders in place, and the details an agent's.
[^user-index-prose]: The user's request, December 2026, that the script edit rows in place rather than rewrite `README.md`, so they can add prose that doesn't belong in scripts.
[^user-manifest]: The user's request, December 2026, for a succinct check, suggesting a sum over a `tar` of the files; a manifest per repository, beside its folder, is an agent's alternative, approved, as `tar` streams differ between implementations and their sum can't be known before downloading.
[^user-interrupt]: The user's report, December 22, 2026, that Ctrl-C under `--init` waited for the running check; `-it` is an agent's fix.
[^user-quiet]: The user's request, December 22, 2026, to suppress the check's OK lines.
[^user-echo]: The user's decision, December 22, 2026, to echo the label rather than leave it a comment, reverting an earlier choice of no progress lines; the label's placement before each `curl` is theirs too.
[^user-index-width]: The user's suggestion, December 22, 2026, of footnotes on table headings, and report that the table was a column too wide on GitHub; merging Type and Quant into Variant, and shortening the benchmark headers, are an agent's.
[^user-rank]: The user's redesign of the Score column, December 22, 2026: a rank, as `32GB #1`, headed Rank, with no marker for resident bands.
[^user-notice]: The user's request, December 22, 2026, for a notice that the scripts are machine-generated; its wording, the convention Go and other generators use, an agent's.
[^audit-symlinks]: The security audit of December 22, 2026, which planted links that copied a private file into the index, overwrote files outside the archive, and appended downloads to them; the check, an agent's fix.
[^user-short-header]: The user's request, December 23, 2026, to simplify the script's header and the index: no prose above the table, footnotes half as long, none on Status; the header's wording, an agent's, approved.
[^user-want]: The user's design, December 23, 2026: find the row by its commit, keep its status, else add the row at the table's end.
[^user-tiny]: The user's direction, December 23, 2026: a preamble of at most 500 characters, later 530 for readable names (`hub`, `rdme`, `want`, `hoard`, `failed`, and `.hoard/` for staging), then 625 for the staged manifest kept beside a staged copy, the manifest held in a variable, and one `mkdir`, in a more functional `sh` with `sed`, taking shortcuts such as skipping a repository whose manifest matches; giving up in-place row edits, the status `failed`, dates, the first run's re-check, deleting a file that fails, the `shasum` fallback, the symbolic-link check, and restaging a repository whose manifest changed, as manifests rarely change; the Status column kept; `w` as `grep -sqF`, then `echo`, the user's own.
[^user-selection-folders]: The user's choice, December 23, 2026, of a folder per selection, as `OWNER/NAME@LABEL`, over a manifest per selection sharing one folder, so selections of one repository don't collide; the label's rule, an agent's.
[^audit-2]: The security audits of December 22 and 23, 2026, their findings S-I, S2-M1, and S2-L3, accepted as limits once selections got folders of their own and the manifest moved into a variable.
[^memory]: Suggested by an agent, with no source.
