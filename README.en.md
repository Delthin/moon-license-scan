# Moon License Scan

[简体中文](README.md)

Moon License Scan helps release teams review licenses in source trees and bundled third-party files. It locates SPDX declarations and license text with verifiable source line ranges, compares snapshots, and assembles attribution candidates with their sources. It runs offline on the MoonBit `native` target; Python, Node.js, and ScanCode are not required at runtime. Use it through the CLI, MoonBit SDK, MCP (Model Context Protocol), or local web workbench.

## Key features

- **Per-file detection.** The 127 curated text rules cover 81 SPDX license identifiers and two custom references: `LicenseRef-scancode-rsa-md4` and `LicenseRef-scancode-unicode-mappings`. Reports distinguish license text from distinctive fragments and flag shared clauses that need review. Explicit declarations support `AND`, `OR`, `WITH`, and parentheses, and are checked against SPDX License List 3.29.0 (740 license and 86 exception identifiers). Unknown or malformed declarations do not produce valid evidence; deprecated IDs and unresolved custom references are flagged for review.
- **Verified source previews.** Scan reports store root-relative paths, file SHA-256 digests, line ranges, and evidence metadata without retaining absolute host paths or raw source. `preview` checks the file digest and evidence before returning the relevant lines. Rescan when a source file changes.
- **Coverage-aware comparison.** `compare` lists added, removed, and changed evidence. Relevant paths without confirmed coverage appear under `not_comparable`, so exclusions, limits, and unreadable files are not mistaken for removed licenses. For files scanned on both sides with license evidence on either side, `source_changes` lists changed content so you can check the attribution even when the grant did not change. Use the same tool version and settings for both scans.
- **Attribution candidates.** `notice` pairs verified license text with copyright lines, merges identical texts, and retains their source paths and line ranges. It preserves consecutive lines using a consistent `Copyright`, `©`, `(c)`, or `SPDX-FileCopyrightText:` label. Detached or mixed attributions, incomplete grants, and conflicting evidence send the entire file to `review`. For example, if `&#x00A9; 2025 Alice` (© 2025 Alice) appears after the grant, `check_line` points to that line and the file is withheld from the candidates.
- **Read-only local scope.** The scanner reads regular files within the selected root without following symlinks or Windows junctions. It handles UTF-8 and BOM-marked UTF-16 LE/BE, skips binary files, and reports unreadable, undecodable, or incompletely scanned files.

## Installation and build

Download the macOS ARM64, Linux x64, or Windows x64 `.tar.gz` from the [CLI 1.1.1 release](https://github.com/Delthin/moon-license-scan/releases/tag/v1.1.1). Verify it against `SHA256SUMS` on the same page, extract it, then add `bin/` to `PATH` or invoke the executable directly.

```sh
# macOS / Linux
./bin/moon-license-scan --version
```

```powershell
# Windows PowerShell
.\bin\moon-license-scan.exe --version
```

To build from source, install [MoonBit](https://www.moonbitlang.com/download/) (`moonc` at least `1.0.0-rc3`) and a platform C toolchain. From the repository root, run:

```sh
moon update
moon check --target native
moon test --target native
moon build --target native --release
```

The executable is written to `_build/native/release/build/cmd/moon-license-scan/moon-license-scan.exe`.

## CLI quick start

CLI 1.1.1 and SDK 0.2.1 also read SPDX declarations in `///`, `//!`, `/** … */`, and `/*! … */` documentation comments. Notice candidates preserve the original attribution and comment markers. After upgrading, rescan both trees with the same settings and save new report files. Comparing snapshots from different rule versions returns `rules_mismatch`.

Run these commands from the source or extracted release root. If the executable is not on `PATH`, use its path instead. The newer example adds a [third-party file without an SPDX tag](examples/release-after/vendor/example.c). Keep reports outside the scanned directory. Choose new filenames on subsequent runs.

```sh
moon-license-scan scan examples/release-after
moon-license-scan scan examples/release-before --json --output before.json
moon-license-scan scan examples/release-after --json --output after.json
moon-license-scan compare before.json after.json
moon-license-scan notice examples/release-after after.json
```

`notice` rescans the root with the original exclusions and limits. This example returns two `entries`, for MIT and BSD-3-Clause. The BSD candidate starts with the copyright at line 2 and ends with the disclaimer at line 28. A verified run returns `status: "complete"` and exits `0`.

**Exit code `3` means manual review is required.** The command still writes JSON with `status: "needs_review"`. Check the paths and reasons in `review`, then check `diagnostics`:

- `not_in_snapshot` or `stale_evidence`: the inventory or file content changed. Rescan the release tree, keeping the report outside it.
- `unverified_complete_license_text`: the scanner could not associate all attribution with a single verified grant. Start at `check_line` when present and inspect the original file. No partial entry for that file appears in `entries`. Build from the current source to flag trailing attributions such as `&copy 2025 Alice` or `（Ｃ）2025 著者` at the original line. With CLI 1.1.1 or SDK 0.2.1, check these forms manually.
- If enumeration was truncated, use `diagnostics` to adjust the limits and rescan. Gate releases on `status`; `enumeration_complete` describes directory traversal alone.

**Preserve the exit code of `notice` in CI.** To save the result as well, run `moon-license-scan notice examples/release-after after.json --output notice.json`. Execution errors exit `1`; usage errors exit `2`. SDK, MCP, and Web clients should proceed with export only when `status` is `complete`.

The comparison shows an added BSD-3-Clause finding at lines 4–28. Replace `EVIDENCE_ID` with the finding’s `id` from `after.json` to read those lines:

```sh
moon-license-scan preview examples/release-after after.json EVIDENCE_ID
```

| Scan flag | Purpose | Default |
| --- | --- | --- |
| `--json` | Write a JSON report for comparison, preview, or notices | Text summary |
| `--output FILE` | Create a new output file without overwriting an existing one | Standard output |
| `--exclude PATH` | Add a repeatable root-relative exclusion prefix | `.git` excluded |
| `--max-file-bytes N` | Limit bytes read per file | 2 MiB |
| `--max-total-bytes N` | Limit total bytes read per scan | 64 MiB |
| `--max-entries N` | Limit filesystem entries | 12,000 |
| `--max-findings N` | Limit evidence findings | 4,000 |

`scan` accepts a directory or one file. It examines what is present in the release tree, including untracked or Git-ignored regular files.

## MoonBit SDK

The [Mooncakes SDK 0.2.1](https://mooncakes.io/docs/Delthin/moon_license_scan@0.2.1) applies the same review rules as CLI 1.1.1. Run `moon add` from your MoonBit application root and import the scanner in the entry package.

Place the files to check in a `release` directory at the application root, or set `root` to the actual path. Run `moon run --target native .` for a root entry package. Replace `.` with `src` if the entry package is there.

```sh
moon add Delthin/moon_license_scan@0.2.1
```

```moonbit
// moon.pkg
import { "Delthin/moon_license_scan" @scan }
pkgtype(kind: "executable")
```

```moonbit
// main.mbt
fn main raise {
  let root = "release"
  let scanner = @scan.Scanner::new()
  let report = scanner.scan(root)
  for file in report.files {
    for hit in file.findings {
      println("\{file.path}:\{hit.start_line}-\{hit.end_line} \{hit.expression}")
    }
  }
  let notice = scanner.notice(root, report)
  guard notice is { "status": "complete", "entries": Array(entries), .. } else {
    println(notice.stringify(indent=2))
    fail("Review the release files before exporting a notice")
  }
  println("Verified notices: \{entries.length()}")
}
```

With [release-after](examples/release-after) as input, the example lists MIT and BSD-3-Clause evidence and prints `Verified notices: 2`. If review is required, it prints the paths and reasons and stops.

Use `Session::open` to hold the selected directory and current report across previews and comparisons. Call `close` when done. See the [public API](src/pkg.generated.mbti).

For a local source dependency, download `Delthin-moon_license_scan-1.1.1.zip` from the [GitHub release](https://github.com/Delthin/moon-license-scan/releases/tag/v1.1.1) and extract it next to your app as `moon-license-sdk`. Set the dependency to `Delthin/moon_license_scan@1.1.1`. Run `moon work init my-app moon-license-sdk` from the common parent, replacing `my-app` with the application directory name.

## MCP server

Configure the following local stdio command in an MCP client, replacing the directory with an absolute path. The server supports revisions `2025-11-25` and `2025-06-18` and keeps all operations scoped to that directory.

```sh
moon-license-scan mcp /path/to/release
```

| Tool | Purpose |
| --- | --- |
| `license_scan` | Scan the startup directory and return the first page, with optional `options` |
| `license_report` | Pass `next_offset` as `offset` to read the next page; `limit` is 1–50 |
| `license_preview` | Verify and read source lines for a 64-character hexadecimal evidence `id` |
| `license_compare` | Compare the full `previous` report object against the current snapshot |
| `license_notice` | Export attribution candidates and review items for the current snapshot |

## Local web review workbench

```sh
moon-license-scan serve examples/release-after --port 0
```

Open the `127.0.0.1` address printed in the terminal. Set exclusions and limits under **Scan scope and limits**, then select **Scan authorized directory**. Filter files, open verified evidence, import a prior snapshot, or download JSON results. Port `0` picks an available port; restart the service to change directories.

After **Generate candidates**, choose **Download review JSON** to save source locations and review reasons. **Download NOTICE.txt** is available only after all checks pass. It rechecks the files at download time so an older attribution cannot silently replace a changed one.

HTTP clients send JSON with `Content-Type: application/json` as a POST to the same address. Send the scan response’s `X-Scan-Revision` value as a header on follow-up requests to avoid using a snapshot another client just replaced. Rescan if the server returns `409 Conflict`.

| Path | Request body |
| --- | --- |
| `/api/scan` | `{}` or `{"options":{"exclude":[".git","vendor/unused"]}}`; an explicit `exclude` replaces the default list |
| `/api/preview` | `{"id":"EVIDENCE_ID"}` |
| `/api/compare` | `{"previous":{...}}`, with the complete earlier report |
| `/api/notice` | `{}` |

## License and third-party attributions

The source is licensed under [Apache-2.0](LICENSE). Text rules are adapted from the CC BY 4.0 rule data in [ScanCode Toolkit v32.5.0](https://github.com/aboutcode-org/scancode-toolkit/tree/v32.5.0). SPDX identifiers and deprecation flags come from the Apache-2.0-licensed [EmbarkStudios/spdx 0.13.6](https://github.com/EmbarkStudios/spdx/blob/0ca398c29698ee46c9d2497569817aebde53feaf/src/identifiers.rs). See the [rule guide](docs/rules.md), [rule source manifest](rule-sources/selection.tsv), [SPDX data sources](spdx-sources/README.md), and [NOTICE](NOTICE) for coverage, reproduction, and attributions.
