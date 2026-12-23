# The download script

What `model-hoarder add`, `pick`, and `batch` write: a shell script that downloads and checks the selected files. model-hoarder downloads nothing itself; whoever holds the drive runs the script there.[^user-output]

## Running it

* **Where:** in the archive's root, as `sh SCRIPT`, on whatever host holds the drive.[^user-output]
* **Self-contained:** a script needs only the tools below, so it can be shared and run without model-hoarder.[^user-header]
* **Requirements:** `sh`, `curl`, `grep`, `awk`, `find`, `head`, `date`, `cat`, `mkdir`, `mv`, `rm`, `rmdir`, and `sha256sum` or `shasum`; gated repositories need curl 8.3 or later. Alpine lacks `curl` until `apk add curl`; without it, each download fails with `curl: not found`.[^user-script]
* **Paths:** relative to the current directory, mirroring Hugging Face as `<owner>/<repo>/<file>`; the owner is often the quantizer, such as mlx-community, not the lab.[^memory]
* **Staging:** downloads go to `.partial/OWNER/NAME/`, and a repository moves into place, `OWNER/NAME/`, only once every file matches its manifest, so the archive's folders, and any server pointed at them, see only verified files. `.partial/` is on the archive's drive, so the move is a rename.[^user-hoard]
* **Rerunning:** a rerun, or a later script, skips repositories already in place without reading them, and resumes what's in `.partial/`.[^user-hoard]
* **Symbolic links:** before writing anything, the script exits with status 1, saying why, if the folder holds a symbolic link anywhere (`find . -type l`): one planted there could redirect the index's edits, a manifest, or a download, as `curl -C -` appends to whatever a link names.[^audit-symlinks]
* **Limit:** a link planted while the script runs isn't caught, so the archive must be writable only by the account that runs it; the container below also confines writes to the mounted folder.[^audit-symlinks]
* **Ownership:** files and folders get the downloading account's owner and umask, so run the script as the archive's owner, or another account may be unable to read them.[^user-podman]
* **Checking:** `sha256sum -c */*.sha256 | grep -v ': OK$'` in the archive's root, without the script (macOS before 15: `shasum -a 256 -c`), after a download, after copying the archive, or years later; good files print nothing, corrupt ones `PATH: FAILED`, and missing ones an error naming the file.[^user-hoard]
* **Limit:** a run checks only what it staged, never what's in place, so a file that rots in place is caught only by the check above; run it now and then.[^user-hoard]
* **BusyBox:** its `sh`, `awk`, and `sha256sum` ran the script in `curlimages/curl` and in Alpine with `apk add curl` (BusyBox 1.38.0, curl 8.24.0) on December 23, 2026, under Apple's `container`, against `hf-internal-testing/tiny-random-gpt2`: a fresh run, a rerun, an old archive's first run, a resume, and a staged file whole but wrong; no automated test covers BusyBox.

### In a container

On a host without curl, or to download as the archive's owner, run it under rootful Podman in [curl's official image](https://hub.docker.com/r/curlimages/curl), in the archive's root:[^user-podman]

```sh
podman run --rm -it --init --name model-hoarder -v .:/models -w /models --user "$(stat -c %u:%g .)" curlimages/curl sh archive.sh
```

* **`-v .:/models -w /models`:** mounts the current folder, the archive's root, and runs there; Podman accepts the relative `.`.
* **`--name model-hoarder`:** a second run fails at once rather than download the same files alongside the first, and `podman stop model-hoarder` stops the run.
* **`--init`:** runs a small init as PID 1, which forwards Ctrl-C to `sh` and curl; without it, `sh` is PID 1, which Linux doesn't give default signal actions, so Ctrl-C is ignored; stop such a run with `podman stop model-hoarder`, and rerun to resume.[^user-init]
* **`-it`:** a terminal, so Ctrl-C reaches the running curl or `sha256sum` at once; without it, init passes the signal to `sh` alone, which acts only after the hash or download in progress. Leave it out when not running from a terminal, as from cron, where Podman refuses `-t`. Inferred from how signals reach processes in a container; untested.[^user-interrupt]
* **`curlimages/curl`:** Alpine with curl and BusyBox's `sh`, `grep`, and `sha256sum`, so nothing is installed on each run. Pin it as `curlimages/curl@sha256:DIGEST` for runs that must repeat exactly.
* **`--user "$(stat -c %u:%g .)"`:** runs as the archive root's owner and group, so what it writes is theirs; `stat -c` is GNU's syntax, as on Linux (macOS: `stat -f %u:%g .`).
* **`sh archive.sh`:** the image's `/entrypoint.sh` runs its arguments as a command when the first names one on `PATH`, and passes them to curl otherwise.
* **Rootless Podman:** run by the archive's owner, use `--userns=keep-id:uid=100,gid=101` instead of `--user`, mapping that account to the image's `curl_user`.
* **Tested:** the image with Apple's `container` 1.8.0 (curl 8.24.0): `sh archive-test.sh` through the entrypoint ran, exited 0, and its check printed nothing. On December 22, 2026, on a NAS under rootful Podman with `--user "$(stat -c %u:%g .)"`: the file downloaded, matched its checksum, and was readable over SMB by the account that couldn't read a run's files as another user; a rerun fetched nothing (416). The relative `-v .:/models` was confirmed there separately. Not observed: the files' numeric owner on the NAS.

## Format

The script is a plan written as data, `want` and `hoard` lines, over a prelude of shell functions that do the work; its lines aren't meant to run apart.[^user-hoard]

```sh
# popular #1 among models in 12GB..32GB, ...
want 'o/n' '71034c5d8bde858ff824298bdedc65515b97d2b9' '| [o/n](https://huggingface.co/o/n/tree/71034c5d…) | GGUF Q4_K_M | ... | '

hoard 'o/n' '71034c5d8bde858ff824298bdedc65515b97d2b9' public '2 files, 4.1 GB' <<'EOF'
9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08  o/n/a.json
60303ae22b998861bce3b28f33eec1be758a213c86c93c076dbe9f558c11c752  o/n/d/b.gguf
EOF

exit $hoardrc
```

* **Header:** comment lines, in order:[^user-header]
  * `# Code generated by model-hoarder. DO NOT EDIT.`, the common notice that a tool writes the file, so an edit is lost.[^user-notice]
  * `# model-hoarder VERSION, YYYY-MM-DD: N repositories, N files, X GB`, the space a downloader needs.
  * `# made by: model-hoarder COMMAND`, the command that chose the repositories, then, for a batch, each of its lines as `#   LINE`.
  * How to run it, for someone who receives only the file:

    ```
    # Run in the archive's root: sh SCRIPT. Needs sh, curl, grep, awk, and sha256sum or shasum.
    # Rerun to resume or finish; downloads wait in .partial/ until they check. README.md lists the archive's repositories.
    # Check, here or on a copy: sha256sum -c */*.sha256 | grep -v ': OK$' (macOS before 15: shasum -a 256 -c); no output means all is well
    ```

  * `# failed: OWNER/NAME: REASON` for each repository that couldn't be read, and, if any is gated, a line saying gated ones need curl 8.3 or later, the downloader's token in `~/.cache/huggingface/token`, and the repository's terms accepted.[^memory]
* **Prelude:** `hoardrc=0`, the exit status; `command -v sha256sum >/dev/null || sha256sum() { shasum -a 256 "$@"; }`, for macOS before 15, which has only `shasum`; the index's `ixtable`, `want`, and `ixcheck`, one line each; `hoardcheck`, `hoardinit`, and `hoard`, spanning lines, indented four spaces; the symbolic-link guard; and `[ -f .partial/.checked ] || hoardinit`. It bakes in the run's options (endpoint, `--parallel`, `--progress`), so the plan holds only data.[^user-hoard]
* **Plan:** a `want` line per repository, each under a comment saying why a `pick` line picked it; then a `hoard` line per repository; then `exit $hoardrc`. Every `want` comes first, so the index shows the whole plan from the start, and its Status column how far the run got.[^user-index-plan]
* **Exit status:** 1 if any repository failed to reach the archive, after trying every one, so one renamed or delisted midway holds up none after it; else 0.[^user-hoard-exit]

### Functions

* **`hoard OWNER/NAME COMMIT ACCESS LABEL`:** ACCESS is `public` or `gated`; LABEL is `N files, X GB`; the manifest follows as a quoted here-document (`<<'EOF'`), so the shell expands nothing in it, and no line of it can read `EOF`, as each starts with a hash. In order:[^user-hoard]
  * **In place:** if `OWNER/NAME/` exists, prints `OWNER/NAME: in the archive` and returns 0, reading nothing.
  * **Label:** prints `OWNER/NAME: LABEL`, with `, gated` for a gated one, above curl's meter.[^user-echo]
  * **Manifest:** writes the here-document to `.partial/OWNER/NAME.sha256`.
  * **Download:** one `curl -Z --parallel-max N -fL -C - --create-dirs [FLAGS] -o '.partial/#1/#2' 'ENDPOINT/{OWNER/NAME}/resolve/COMMIT/{PATH,PATH,...}'`, its paths taken from the manifest; with `-C -`, a complete file gets HTTP 416 and a partial one resumes (206). If curl fails, as when interrupted, or a repository renamed or delisted answers 404, it prints that a rerun resumes, leaves the index's status alone, and fails.
  * **Check:** `hoardcheck` in `.partial/`. As curl finished, a file that fails is whole but wrong, so it's deleted for a rerun to fetch afresh; the status becomes `failed`, and it fails.
  * **Move:** on a pass, moves `.partial/OWNER/NAME` and its manifest into place and removes `.partial/OWNER/` once empty; the status becomes `verified`, and it returns 0.
  * **Failing:** sets `hoardrc=1` and returns 1; the script goes on to the next repository.
* **`hoardcheck OWNER/NAME DIR`:** `sha256sum -c` of `DIR/OWNER/NAME.sha256` from inside DIR, printing only lines not ending `: OK`, as `sha256sum` has no portable quiet option (GNU's `--quiet`, BusyBox's `-s`); stderr goes through the filter too, as macOS reports a missing file only there. It deletes each file reported `: FAILED`, a whole file with the wrong hash; a missing file deletes nothing. Returns 1 if anything printed.[^user-hoard][^user-quiet]
* **`hoardinit`:** runs once per archive, until `.partial/.checked` exists, to check what scripts before staging left. For each manifest beside a folder (`OWNER/NAME.sha256`, listed with `find`, as zsh stops at a glob matching nothing), it checks the folder in place with `hoardcheck`, marking it `verified`; one that fails is marked `failed` and moves into `.partial/` with its manifest, for a script to finish. A manifest without its folder, planned but never fetched, is deleted. It then writes `.partial/.checked`, a file rather than the folder alone, as a failure creates `.partial/` midway. It reads the whole archive once, which takes hours for terabytes, and leaves the exit status alone, as what it stages is `hoard`'s to finish.[^user-hoard]
* **Limit:** a repository whose folder exists is skipped, so a new revision of one already archived isn't fetched until its folder is moved aside; its index row then names the new commit, with status `wanted`. This replaces mixing two revisions in one folder, which `curl -C -` would do.[^user-hoard]
* **Limit:** a repository is usable only once all its files check; a large one arrives all at once.[^user-hoard]

### curl

* **Globs:** the braces make `OWNER/NAME` and the paths URL globs, which `-o '.partial/#1/#2'` joins into the output path, so each is written once, and no file can be saved under a path other than the one it's fetched from. Tested with curl 8.14.1 on macOS (fresh, rerun, resume, and a path with folders) and in [tests/cli.zig](../tests/cli.zig).[^user-glob][^user-parallel]
* **Options:** `--parallel N` sets `--parallel-max N`, one curl call per repository even at 1; `--progress meter`, the default, adds no flags, for curl's meter, one line for all transfers with `-Z`, and `quiet` adds `-sS -w '%{response_code} %{filename_effective}\n'`, silent but for errors and a line per file as it ends; curl 8.14.1 ignores `-#` with `-Z`, so there's no bar. See [cli.md](cli.md#add).[^user-hoard][^user-index]
* **Gated:** curl adds `--variable "tok@$HOME/.cache/huggingface/token" --expand-header 'Authorization: Bearer {{tok:trim}}'`, reading the downloader's own token from Hugging Face's token file, so the token never appears in the script or on a command line, and curl drops it when the Hub redirects to its CDN.[^memory]

## Index

The script keeps a table of the archive's repositories in `README.md` in the archive's root, editing its rows in place and leaving the rest of the file, the user's prose, alone.[^user-index-prose]

* **Columns:** Model (the repository, linked at its commit), Variant (format and quantization, as `MLX 4-bit` or `GGUF Q4_K_M`), Size (GB), Downloads, Rank, GPQA, SWE-V, TB 2.1, HLE, and Status; numbers and Rank right-aligned. Ten columns, as eleven overflowed GitHub's page width.[^user-index-width]
  * **Size:** on disk, with the GB used per token in parentheses for a mixture-of-experts model, following the `35B-A3B` convention.
  * **Rank:** a pick's place by score among models of its size, as `32GB #1`: the band it was picked for, by its upper bound, resident or not, and its place among the band's scored peers, ties sharing one; blank without a score.[^user-rank]
  * **Sources:** Variant comes from `pick`, or for a repository named by hand, from its name; Downloads, Rank, and the benchmarks come from `pick`, blank for repositories named by hand.
  * **Values:** each 1 to 16 letters, digits, `._-#`, and inner spaces, so none holds a quote, `|`, or parenthesis; any other, as an absurd score, is left blank with a warning on stderr rather than stopping the script.[^user-index][^user-index-width]
* **Benchmarks:** four widely reported on models.dev in December 2026, as counted in [benchmarks.md](benchmarks.md): GPQA Diamond, SWE-bench Verified, Terminal-Bench 2.1 (its most reported version), and Humanity's Last Exam. Fixed, as every script's rows share one table.[^user-index]
* **Footnotes:** the headers but Model carry footnotes, `[^ix-size]`, `[^ix-downloads]`, `[^ix-rank]`, `[^ix-benchmark]`, and `[^ix-status]`, defined below the table, saying what each means and the benchmarks' full names; the `ix-` prefix keeps them apart from the user's own.[^user-index-width]
* **Status:** `wanted` until checked, then `verified YYYY-MM-DD` or `failed YYYY-MM-DD`.[^user-index]
* **Table:** found by its header line, starting `| Model |`; its rows are the lines starting `|` after the header and the separator below it, up to the first line that doesn't, so a line of prose that starts like a row is left alone.[^memory]
* **`ixtable`:** called by `want`; unless a line starts `| Model |`, adds a line about the table, its header, and its footnotes after the file's text, ending its last line with a newline if it lacks one, or after a `# Model archive` title if the file is empty or missing.[^user-index]
* **`want OWNER/NAME COMMIT ROW`:** refreshes the repository's row where it stands, keeping its status at the same commit, else `wanted`, or inserts it before the first row larger on disk, so rows a user reorders stay put. One row per repository, as the archive keeps one revision per folder; idempotent, so reruns and other scripts' rows coexist.[^user-index]
* **`ixcheck OWNER/NAME STATUS`:** sets the row's status, `verified` or `failed`, with the date.[^user-index]
* **Writing:** `awk` matches a row by its `| [OWNER/NAME](` prefix with `index()`, literally, so names need no escaping; `want` reads the file twice, first to learn whether the row exists; each edit goes to `README.md.tmp`, renamed over `README.md`, so an interruption never leaves half a file.[^user-index]
* **Limit:** two scripts run at once in one folder can lose each other's index updates; the Podman command's `--name` prevents that for its runs.[^memory]
* **Limit:** a second table with the `| Model |` header gets the same edits, and if no line starts so, as after editing the header, a new table is appended at the end.[^memory]

## What it holds

* **Pinned:** each URL names the commit the revision resolved to (`/{OWNER/NAME}/resolve/COMMIT/{PATH}`), so everyone fetches the same bytes even if the repository changes.[^memory]
* **Files:** those the repository's patterns select, plus every file outside Git LFS: the model card, license, config, tokenizer, and other small files that cost little and make a model usable.[^memory]
* **Checksums:** for a file in Git LFS, the SHA-256 the Hub lists; the Hub gives files outside LFS only a Git hash, so model-hoarder downloads and hashes those itself, up to 64 MiB each. They let other archivists verify copies that never came from Hugging Face, and catch corruption on a drive years later.[^memory][^user-script]
* **Manifests:** `OWNER/NAME.sha256`, the repository's files and SHA-256s in `sha256sum`'s format, paths from the archive's root, so the archive checks itself with standard tools wherever it's copied. Beside the folder, not in it, so the folder holds exactly the Hub's files; moved into place only with its folder, so a manifest in the archive means a verified repository, the only kind `pick --archive` counts and `sha256sum -c */*.sha256` checks.[^user-manifest][^user-hoard]
* **Quoting:** paths and URLs are single-quoted. A file whose path has a segment that is empty, `.`, or `..`, or a character other than letters, digits, and `._+-=@`, is left out with a warning rather than escaped; a comma would split a glob into several URLs.[^memory]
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
