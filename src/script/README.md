# script

Writes the download script specified in [docs/download-script.md](../../docs/download-script.md); the code is [root.zig](root.zig).

## Tests

* **Unit tests:** [root.zig](root.zig) checks the exact lines.[^memory]
* **End to end:** [tests/cli.zig](../../tests/cli.zig) runs the built binary against a stand-in for the Hub on loopback, which answers `Range` as the Hub does (206, or 416 for a whole file), then runs a script for the small files with the system's `sh`, `curl`, `awk`, and `sha256sum`: a fresh run, staged and moved into place, verified; a rerun reading nothing; an old archive's first run, re-checking a damaged folder and finishing it, deleting a manifest without its folder; a resume with a staged file whole but wrong, deleted, exit 1, then fetched; a repository gone from the Hub, the run going on and exiting 1; and a planted symbolic link. The same test passed with `sh` swapped for dash, ksh, zsh, and bash on December 23, 2026.[^memory]
* **By hand:** on December 23, 2026, the staged script in BusyBox, as [download-script.md](../../docs/download-script.md#running-it) says. Before staging, on December 21, 2026, with curl 8.14.1 on macOS, in sh and zsh, against `hf-internal-testing/tiny-random-gpt2`: download, rerun, resume, `curl` lines alone; check lines for a good, corrupted, and missing file, with both commands, `sha256sum` only, `shasum` only, and neither. Repeated on December 22, 2026, in Alpine 3.25.1 (Apple's `container` 1.8.0), with curl 8.24.0 and both BusyBox's and GNU coreutils 9.11's `sha256sum`; the same results. Not tested: Debian, Ubuntu, Fedora, and Windows.[^user-script]

[^user-script]: The user's direction, December 2026: a `curl` line per file followed by a short one-line check that tries both hash commands and prints only failures, each line runnable alone; details from an agent's prototype.
[^memory]: Suggested by an agent, with no source.
