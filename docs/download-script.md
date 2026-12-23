# The download script

What `model-hoarder add`, `pick`, and `batch` write: a shell script that downloads and checks the selected files. model-hoarder downloads nothing itself; the user, or another archivist, runs the script wherever their drive is.[^user-output]

## Running it

* **Where:** run it in the archive's root, typically piped into `sh` on whatever host holds the drive, so storage is the downloader's choice.[^user-output]
* **Paths:** relative to the current directory, mirroring Hugging Face as `<owner>/<repo>/<file>`; the owner is often the quantizer, such as mlx-community, not the lab.[^memory]
* **Symbolic links:** before writing anything, the script exits with status 1, saying why, if the folder holds a symbolic link anywhere (`find . -type l`): one planted there would redirect the index's edits, a manifest, or a download, as `curl -C -` appends to whatever a link names.[^audit-symlinks]
* **Limit:** a link planted while the script runs isn't caught, so the archive must be writable only by the account that runs it; the documented container also confines writes to the mounted folder.[^audit-symlinks]
* **Requirements:** `sh`, `curl`, `grep`, `awk`, `find`, `date`, `cat`, `mkdir`, `mv`, `rm`, `rmdir`, and `sha256sum` or `shasum`; gated repositories need curl 8.3 or later. Alpine lacks `curl` until `apk add curl`, and without it each download line fails with `curl: not found`.[^user-script]
* **Data and functions:** the script is a plan, written as data, the `want` and `hoard` lines, over a prelude of shell functions that do the work; its lines aren't meant to run apart.[^user-hoard]
* **Staging:** downloads go to `.partial/OWNER/NAME/` in the archive's root, and a repository moves into place, `OWNER/NAME/`, only once every file matches its manifest, so the archive's folders hold only verified files, and a server pointed at the archive never sees a partial or corrupt one. `.partial/` is on the archive's own drive, so the move is a rename.[^user-hoard]
* **Ownership:** files and folders get the downloading account's owner and umask, so run the script as the account that owns the archive, or another account may be unable to read what it wrote.[^user-podman]
* **In a container:** on a host without curl, or to download as the archive's owner, run it under rootful Podman in [curl's official image](https://hub.docker.com/r/curlimages/curl), in the archive's root:[^user-podman]

  ```sh
  podman run --rm -it --init --name model-hoarder -v .:/models -w /models --user "$(stat -c %u:%g .)" curlimages/curl sh archive.sh
  ```

  * **`-v .:/models -w /models`:** mounts the current folder, the archive's root, and runs there; Podman accepts the relative `.`.
  * **`--name model-hoarder`:** makes an accidental second run fail at once, rather than download the same files alongside the first, and names the run for `podman stop model-hoarder`.
  * **`--init`:** runs a small init process as the container's PID 1, which forwards Ctrl-C to `sh` and curl; without it, `sh` is PID 1, and Linux doesn't apply default signal actions to PID 1, so Ctrl-C is ignored. Stop a run without it with `podman stop model-hoarder`; rerunning resumes partial files.[^user-init]
  * **`-it`:** gives the container a terminal, so Ctrl-C reaches the running curl or `sha256sum` at once; without it, Podman passes the signal to init, init to `sh` alone, and `sh` acts on it only when the current command ends, after the hash or download in progress. Leave it out when not running from a terminal, as from cron, where Podman refuses `-t`. Inferred from how signals reach processes in a container; untested.[^user-interrupt]
  * **`curlimages/curl`:** built on Alpine, with curl and BusyBox's `sh`, `grep`, and `sha256sum`, so nothing is installed on each run. Pin it as `curlimages/curl@sha256:DIGEST` for runs that must repeat exactly.
  * **`--user "$(stat -c %u:%g .)"`:** runs curl as the archive root's owner and group, so what it writes is theirs; `stat -c` is GNU's syntax, as on Linux (macOS: `stat -f %u:%g .`).
  * **`sh archive.sh`:** the image's `/entrypoint.sh` runs its arguments as a command when the first names one on `PATH`, and passes them to curl otherwise.
  * **Rootless Podman:** run by the archive's owner, use `--userns=keep-id:uid=100,gid=101` instead of `--user`, mapping that account to the image's `curl_user`.
  * **Tested:** the image with Apple's `container` 1.8.0 (curl 8.24.0): `sh archive-test.sh` through the entrypoint ran, exited 0, and its check printed nothing. On December 22, 2026, on a NAS under rootful Podman with `--user "$(stat -c %u:%g .)"`: the file downloaded, matched its checksum, and was readable over SMB by the account that couldn't read a run's files as another user; a rerun fetched nothing (416). The relative `-v .:/models` was confirmed there separately. Not observed: the files' numeric owner on the NAS.
* **Checking:** `sha256sum -c */*.sha256 | grep -v ': OK$'` in the archive's root, needing no script (macOS before 15: `shasum -a 256 -c`), after a download, after copying the archive to another drive, or years later; good files print nothing, corrupt ones `PATH: FAILED`, and missing ones an error naming the file. A run checks only what it staged, so this is the audit of what's already in place.[^user-hoard]
* **Rerunning:** a rerun, or a later run's script, skips repositories already in place without reading them, and resumes what's in `.partial/`; see `hoard`.[^user-hoard]
* **Limit:** reruns no longer re-hash the archive, so a file that rots in place is caught only by the check above; run it now and then.[^user-hoard]

## Format

* **Header:** comment lines: `# Code generated by model-hoarder. DO NOT EDIT.`, the common notice that a file is written by a tool, so an edit is lost when it's written again;[^user-notice] then `# model-hoarder VERSION, YYYY-MM-DD: N repositories, N files, X GB`, the space a downloader needs; then `# made by: model-hoarder COMMAND`, the command that chose the repositories, followed for a batch by each of its lines as `#   LINE`; then how to run it, for someone who receives only the file:[^user-header]

  ```
  # Run in the archive's root: sh SCRIPT. Needs sh, curl, grep, awk, and sha256sum or shasum.
  # Rerun to resume or finish; downloads wait in .partial/ until they check. README.md lists the archive's repositories.
  # Check, here or on a copy: sha256sum -c */*.sha256 | grep -v ': OK$' (macOS before 15: shasum -a 256 -c); no output means all is well
  ```

* **Header, continued:** `# failed: OWNER/NAME: REASON` for each repository that couldn't be read; and if any repository is gated, a line saying those need curl 8.3 or later, the downloader's token in `~/.cache/huggingface/token`, and the repository's terms accepted.[^memory]
* **Self-contained:** a script needs nothing but the tools above; it can be shared and run without model-hoarder.[^user-header]
* **Prelude:** one-line definitions: `command -v sha256sum >/dev/null || sha256sum() { shasum -a 256 "$@"; }`, for macOS before 15, which has only `shasum`; `hoardrc=0`, the exit status; the index's functions `ixtable`, `want`, and `ixcheck`; `hoardcheck`, `hoardinit`, and `hoard`; then the symbolic-link guard, and `[ -f .partial/.checked ] || hoardinit`. The functions span lines, indented four spaces. The prelude bakes in the run's options (endpoint, `--parallel`, `--progress`), so the plan below holds only data.[^user-hoard]
* **Example:** a plan of one repository, after the prelude:[^user-hoard]

  ```sh
  # popular #1 among models in 12GB..32GB, ...
  want 'o/n' '71034c5d8bde858ff824298bdedc65515b97d2b9' '| [o/n](https://huggingface.co/o/n/tree/71034c5d…) | GGUF Q4_K_M | ... | '

  hoard 'o/n' '71034c5d8bde858ff824298bdedc65515b97d2b9' public '2 files, 4.1 GB' <<'EOF'
  9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08  o/n/a.json
  60303ae22b998861bce3b28f33eec1be758a213c86c93c076dbe9f558c11c752  o/n/d/b.gguf
  EOF

  exit $hoardrc
  ```

* **Plan:** the `want` lines, one per repository, each under the comment saying why a `pick` line picked it, then the `hoard` lines, then `exit $hoardrc`; see [Index](#index).[^user-index-plan]
* **`hoard OWNER/NAME COMMIT ACCESS LABEL`:** ACCESS is `public` or `gated`; LABEL is `N files, X GB`; its manifest follows as a quoted here-document (`<<'EOF'`), so the shell expands nothing in it, and no line of it can read `EOF`, as each starts with a hash. In order:[^user-hoard]
  * **In place:** if `OWNER/NAME/` exists, prints `OWNER/NAME: in the archive` and returns 0, reading nothing.
  * **Label:** prints `OWNER/NAME: LABEL`, with `, gated` for a gated one, above curl's meter.[^user-echo]
  * **Manifest:** writes the here-document to `.partial/OWNER/NAME.sha256`.
  * **Download:** one `curl -Z --parallel-max N -fL -C - --create-dirs [FLAGS] -o '.partial/#1/#2' 'ENDPOINT/{OWNER/NAME}/resolve/COMMIT/{PATH,PATH,...}'`, its paths taken from the manifest; with `-C -`, a complete file gets HTTP 416 and a partial one resumes (206). If curl fails, as when interrupted, or a repository renamed or delisted answers 404, prints that a rerun resumes, leaves the status alone, and fails.
  * **Check:** `sha256sum -c` of the manifest from inside `.partial/`, printing only failures. As curl finished, a file that fails is whole but wrong, so it's deleted, for a rerun to fetch afresh; the status becomes `failed`, and it fails.
  * **Move:** on a pass, moves `.partial/OWNER/NAME` and its manifest into place, `OWNER/NAME` and `OWNER/NAME.sha256`, and removes `.partial/OWNER/` once empty; the status becomes `verified`, and it returns 0.
  * **Failing:** sets `hoardrc=1` and returns 1; the script goes on to the next repository.
* **`hoardinit`:** an archive's first run under staging, marked by `.partial/.checked` not yet existing, checks what older scripts left: each manifest beside a folder (`OWNER/NAME.sha256`, listed with `find`, as zsh stops at a glob matching nothing), its folder checked in place, as `hoard` would; one that fails moves into `.partial/` with its manifest, its failed files deleted, marked `failed`, for its script to finish, this run or a later one; a manifest without its folder, planned by an older script but never fetched, is deleted. It then writes `.partial/.checked`, a file rather than the folder alone, as a failure creates `.partial/` midway. It reads the whole archive once, which takes hours for terabytes, and doesn't change the exit status, as the repositories it stages are `hoard`'s to finish.[^user-hoard]
* **`hoardcheck OWNER/NAME DIR`:** `sha256sum -c` of `DIR/OWNER/NAME.sha256` from inside DIR, printing only what isn't OK, and deleting each file that printed `: FAILED`, a whole file with the wrong hash; a missing file prints an error and deletes nothing. Returns 1 if anything printed.[^user-hoard]
* **Globs:** the braces make `OWNER/NAME` and `PATH` URL globs, which `-o '.partial/#1/#2'` joins into the output path, so each is written once, and the file can't be saved under a different path than it's fetched from. Tested with curl 8.14.1 on macOS (fresh, rerun, resume, and a path with folders) and in [tests/cli.zig](../tests/cli.zig).[^user-glob]
* **`--parallel N`:** curl's `--parallel-max N`; `1` fetches one file at a time, in the same single curl call, rather than a line per file as before.[^user-hoard]
* **Progress flags:** none with `--progress meter` (the default), for curl's meter, which with `-Z` is one line for all transfers; `-sS -w '%{response_code} %{filename_effective}\n'` with `quiet`, silent but for errors and a line per file as it ends. curl 8.14.1 ignores `-#` with `-Z`, showing the same meter, so there's no bar.[^user-index]
* **Gated:** for `gated`, curl adds `--variable "tok@$HOME/.cache/huggingface/token" --expand-header 'Authorization: Bearer {{tok:trim}}'`, so it reads the downloader's own token from Hugging Face's token file: the token never appears in the script or on a command line, and curl drops it when the Hub redirects to its CDN.[^memory]
* **Manifest:** the repository's files and checksums in `sha256sum`'s format, paths from the archive's root, beside its folder rather than in it, so the folder holds exactly the Hub's files and loaders never see it. Written into place only with its folder, so a manifest in the archive means a verified repository: `pick --archive` counts only those, and `sha256sum -c */*.sha256` checks only those.[^user-manifest][^user-hoard]
* **Quiet check:** `sha256sum` has no portable quiet option (GNU's `--quiet`, BusyBox's `-s`), so `hoard` filters out `: OK$` lines; it sends stderr through the filter too, as macOS reports a missing file only there.[^user-quiet]
* **Exit status:** 1 if any repository failed to reach the archive, after trying every one, so a repository renamed or delisted midway holds up none after it; else 0.[^user-hoard-exit]
* **Limit:** a repository whose folder exists is skipped, so a new revision of one already archived isn't fetched until its folder is moved aside; its index row then names the new commit, with status `wanted`. This replaces mixing two revisions in one folder, which `curl -C -` would do.[^user-hoard]
* **Limit:** a repository is usable only once all its files check; a large one arrives all at once.[^user-hoard]

## Index

The script keeps a table of the archive's repositories in `README.md` in the archive's root, editing its rows in place and leaving the rest of the file alone, so prose above and below the table is the user's to write.[^user-index-prose]

* **Columns:** Model (the repository, linked at its commit), Variant (format and quantization, as `MLX 4-bit` or `GGUF Q4_K_M`), Size (GB), Downloads, Rank, GPQA, SWE-V, TB 2.1, HLE, and Status; numbers right-aligned, and Rank too, so its places line up. Ten columns, as eleven overflowed GitHub's page width. Size is on disk, with the GB used per token in parentheses for a mixture-of-experts model, following the `35B-A3B` convention. Rank is a pick's place by score among models of its size, as `32GB #1`: the band it was picked for, by its upper bound, resident or not, and its place among the band's scored peers, ties sharing one; blank without a score.[^user-rank] Variant comes from `pick`, or for a repository named by hand, from its name; the rest but Model, Size, and Status come from `pick`, blank for repositories named by hand. A value the index can't hold, more than 16 characters or of other characters, as an absurd score, is left blank with a warning on stderr, rather than stopping the script.[^user-index-width]
* **Footnotes:** the headers carry footnotes (`[^ix-size]`, `[^ix-downloads]`, `[^ix-rank]`, `[^ix-benchmark]`, and `[^ix-status]`) defined below the table, saying what each means and the benchmarks' full names; Model carries none, as the table is found by its `| Model |` header. The `ix-` prefix keeps them apart from the user's own footnotes.[^user-index-width]
* **Benchmarks:** four widely reported on models.dev in December 2026, as counted in [benchmarks.md](benchmarks.md): GPQA Diamond, SWE-bench Verified, Terminal-Bench 2.1 (of its versions, the most reported), and Humanity's Last Exam. Fixed, as every script's rows share one table.[^user-index]
* **Status:** `wanted` until checked, then `verified YYYY-MM-DD` or `failed YYYY-MM-DD`.[^user-index]
* **Plan first:** every `want` line comes before any `hoard` line, so the index holds the script's whole plan from its start, and the status column says how far it got; with each row written just before its download, at most one row would be unfinished at a time, and the column would say little.[^user-index-plan]
* **Rows:** one per repository, as the archive keeps one revision per folder; `ixtable` adds a line about the table, its header, and its footnotes after the file's text, ending its last line with a newline if it lacks one, or after a `# Model archive` title if the file is empty or missing, unless a line starts `| Model |`. `want OWNER/NAME COMMIT ROW` refreshes the repository's row where it stands, keeping its status if it's at the same commit, else `wanted`, or inserts it before the first row larger on disk, so rows a user reorders stay put; it's idempotent, so reruns and other scripts' rows coexist. `ixcheck OWNER/NAME STATUS`, called by `hoard`, sets `verified` or `failed` with the date.[^user-index]
* **Table:** its rows are the lines starting with `|` after the `| Model |` header and the separator below it, up to the first line that doesn't; `want` and `ixcheck` look for rows only there, so a line in the user's prose that starts like a row is left alone.[^memory]
* **Writing:** `awk` matches a row by its `| [OWNER/NAME](` prefix with `index()`, literally, so names need no escaping; `want` reads the file twice, first to learn whether the row exists; each edit is written to `README.md.tmp` and renamed over `README.md`, so an interruption never leaves half a file.[^user-index]
* **Safety:** every cell is a checked path, endpoint, hex commit, or fact value (letters, digits, `._-`), so none holds a quote, `|`, or parenthesis.[^user-index]
* **Limit:** two scripts run at once in one folder can lose each other's updates to the index; the Podman command's `--name` prevents that for its runs.[^memory]
* **Limit:** the table is found by its header line, `| Model |`; a second table with that header would get the same edits, and if none starts so, as after editing the header, a new table is appended at the end.[^memory]
* **BusyBox:** its `sh`, `awk`, and `sha256sum` ran the script in `curlimages/curl` and in Alpine with `apk add curl` (BusyBox 1.38.0, curl 8.24.0) on December 23, 2026, under Apple's `container`, against `hf-internal-testing/tiny-random-gpt2`: a fresh run, a rerun, an old archive's first run, a resume, and a staged file whole but wrong; no automated test covers BusyBox.

## What it holds

* **Pinned:** each URL names the commit the revision resolved to (`/{OWNER/NAME}/resolve/COMMIT/{PATH}`), so everyone fetches the same bytes even if the repository changes.[^memory]
* **Files:** those the repository's patterns select, plus every file outside Git LFS: the small files such as the model card, license, config, and tokenizer, which cost little and make a model usable.[^memory]
* **Checksums:** for a file in Git LFS, the SHA-256 the Hub lists; the Hub gives files outside LFS only a Git hash, so model-hoarder downloads and hashes those itself, up to 64 MiB each.[^memory]
* **Manifests:** `OWNER/NAME.sha256` beside each repository's folder lists its files and their SHA-256 in `sha256sum`'s format, so the archive checks itself with standard tools, wherever it's copied, without the script.[^user-manifest]
* **Why checksums:** they let other archivists verify copies that never came from Hugging Face, and catch corruption on a drive years later.[^user-script]
* **Quoting:** paths and URLs are single-quoted. A file whose path has a segment that is empty, `.`, or `..`, or a character other than letters, digits, and `._+-=@`, is left out with a warning, rather than escaped; a comma would split a glob into several URLs.[^memory]
* **Sizes:** in GB (10⁹ bytes) with one decimal throughout.[^rules-columns]

[^user-output]: The user's direction on output and budget, December 2026: `curl` commands that skip what's downloaded, piped into a shell wherever the drive is.
[^user-script]: The user's direction, December 2026: a `curl` line per file followed by a short one-line check that tries both hash commands and prints only failures, each line runnable alone (`grep '^curl' archivescript | sh`), noise filtered with `grep -v`; details from an agent's prototype.
[^rules-columns]: [RULES.md](../../agentic/RULES.md)'s rule on columns: one unit and precision throughout.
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
[^memory]: Suggested by an agent, with no source.
