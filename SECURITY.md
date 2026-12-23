# Security

model-hoarder reads untrusted input (the Hub's answers, models.dev, `variants --list` files), and others run the scripts it writes; the trust model is in [AGENTS.md](AGENTS.md#trust).

## Untrusted-input parsers

Each gets a fuzz target run by `zig build test` (briefly) and `zig build test --fuzz -j1`.

| Parser | Input | Fuzz target | Status |
|---|---|---|---|
| Repository specs | `OWNER/NAME[@REVISION][:PATTERN,...]` from arguments, batch files, and `variants --list`, and the glob matcher | `fuzz: arbitrary specs` in [src/spec/root.zig](src/spec/root.zig), checking that whatever parses has names safe in a URL path and patterns of printable ASCII | built |
| Hub listings | the JSON of `revision/REV?blobs=true`, from the Hub or whatever answers at `--endpoint`, parsed by `std.json` into fixed fields; sizes refused past 2^50 bytes, each and in all, so sums can't overflow | `fuzz: arbitrary listings` in [src/hub/root.zig](src/hub/root.zig), checking that commits and checksums are lowercase hex, and paths and sizes bounded | built |
| TOML | models.dev's model files, from the submodule or `--models-dev`, up to 64 KiB and 32 levels deep | `fuzz: arbitrary TOML` in [src/toml/root.zig](src/toml/root.zig), checking that whatever parses has unique keys, valid UTF-8, and finite floats | built |
| Model files | the parsed files' fields: types, dates, and `[[weights]]` URLs | `fuzz: arbitrary model files` in [src/catalog/root.zig](src/catalog/root.zig), checking that dates and repository names are well formed and every output row keeps its columns | built |
| Variant lists | the JSON of the Hub's model list, parsed by `std.json` into fixed fields; only the asked uploader's repositories kept | `fuzz: arbitrary variant lists` in [src/variants/root.zig](src/variants/root.zig), checking that every row keeps its columns and every variant is the uploader's | built |
| Model configs | a base model's `config.json`, parsed by `std.json`, up to 1 MiB; only non-negative integers read, layer lists no longer than the layers, products checked for overflow, and a shape refused when its experts exceed the total | `fuzz: arbitrary configs` in [src/variants/shape.zig](src/variants/shape.zig), checking that whatever parses has a share in (0, 1], at most as many experts per token as experts, and estimates within the size | built |
| Model names | names from models.dev and the Hub, read for an active-parameter part like `A3B` | `fuzz: arbitrary names` in [src/variants/shape.zig](src/variants/shape.zig), checking that whatever parses is positive and below 100,000 billion | built |
| Parameter totals | the Hub's model info for `safetensors.total`, parsed by `std.json` into a fixed field, up to 1 MiB | `fuzz: arbitrary model info totals` in [src/variants/shape.zig](src/variants/shape.zig), checking that whatever parses is positive | built |
| Model info | the Hub's `downloads` and parameter total for a repository, parsed by `std.json` into fixed fields, up to 1 MiB; either refused past 2^50 | `fuzz: arbitrary model info` in [src/hub/root.zig](src/hub/root.zig), checking that both are bounded | built |
| File paths | the listing's paths, checked before they go into the script | `fuzz: arbitrary paths` in [src/script/root.zig](src/script/root.zig), checking that whatever passes has no shell metacharacters and no empty, `.`, or `..` segments | built |
| Manifests | the archive's `OWNER/NAME.sha256` files, `SHA256  OWNER/NAME/PATH` a line, up to 64 MiB; only the paths under the repository kept, compared, never written | `fuzz: arbitrary manifests` in [src/main.zig](src/main.zig), checking that every path is non-empty and within one line | built |
| Cache entries | the files in the cache folder, which its owner or anyone it lets write there could change: a header (`model-hoarder cache 1`, the fetch time, the body's length, each a line), then the body, read into a buffer it must fit | `fuzz: arbitrary cache entries` in [src/cache/root.zig](src/cache/root.zig), checking that any header is read or refused without trapping | built |

## Other defenses

* **Script:** every path and URL is checked against an allow-list before it's written, and writing fails if one doesn't pass; files with other names are left out with a warning. Run, it refuses a folder holding any symbolic link before writing anything; one planted mid-run isn't caught, so the archive must be writable only by the account running it ([download-script.md](docs/download-script.md#running-it)).
* **Token:** read from a file that mustn't be readable by group or others; sent only over https, or http on loopback, never after a redirect from https to http, and only to the endpoint's own origin, never on a redirect elsewhere, as `std.http.Client` would ([ziglang/zig#37829](https://codeberg.org/ziglang/zig/issues/37829)). Never written into the script: `hoard` has curl read the downloader's own token file for a gated repository.
* **Cache:** the Hub's answers, some fetched with the token, kept in the user's private cache folder (0700, entries 0600); an entry is checked for its header and exact length, and its body goes to the same parsers as a fresh answer, so a tampered entry is no worse than a tampered Hub.
* **Corrections:** trusted, as part of this repository, but read with the same fuzzed TOML parser and limited to five fields.
* **Batch files:** trusted, as part of this repository; their commands go through the command line's parsers, and into the script's header only as printable ASCII. `pick`'s notes go in the script as comments, checked to be printable ASCII, and the index's values as letters, digits, and `._-`.
* **Archive:** `--archive` reads only manifests named as valid Hugging Face repositories, `OWNER/NAME.sha256`, and from each, up to 64 MiB, the paths under its repository, only to see whether a GGUF quantization is held.
* **Bounds:** batch files, `variants --list` files, manifests, listings, small files, specs, patterns, and redirects are capped, and so are totals: models.dev's files (64 MiB, each parsed apart, 1,024 keys a table), small files per repository (256 MiB, one reused buffer), variants sized per base (10), and manifests (256 MiB, only quantization paths kept); each request has a deadline, so a peer can't stall a run. The caps are in [docs/cli.md](docs/cli.md#usage).
* **Terminal:** control characters are escaped in arguments and file names echoed in errors, and in `candidates`' and `benchmarks`' text fields, whose lab and model names are checked like Hugging Face names.

## Reporting

Report a vulnerability privately to the owner, not in a public issue.
