# script

Writes the download script specified in [docs/download-script.md](../../docs/download-script.md); the code is [root.zig](root.zig).

## Tests

* **Unit tests:** [root.zig](root.zig) checks the exact lines.[^memory]
* **End to end:** [tests/cli.zig](../../tests/cli.zig) runs the built binary against a stand-in for the Hub on loopback, then runs a script for the small files with the system's `sh`, `curl`, `awk`, and `sha256sum`, twice, checking a line per file from curl, nothing from the check, and a verified row in `README.md`; then damages a file and checks that the check lines mark the row failed and the index lines alone keep that.[^memory]
* **By hand:** on December 21, 2026, with curl 8.14.1 on macOS, in sh and zsh, against `hf-internal-testing/tiny-random-gpt2`: download, rerun, resume, `curl` lines alone; check lines for a good, corrupted, and missing file, with both commands, `sha256sum` only, `shasum` only, and neither. Repeated on December 22, 2026, in Alpine 3.25.1 (Apple's `container` 1.8.0), with curl 8.24.0 and both BusyBox's and GNU coreutils 9.11's `sha256sum`; the same results. Not tested: Debian, Ubuntu, Fedora, and Windows.[^user-script]

[^user-script]: The user's direction, December 2026: a `curl` line per file followed by a short one-line check that tries both hash commands and prints only failures, each line runnable alone; details from an agent's prototype.
[^memory]: Suggested by an agent, with no source.
