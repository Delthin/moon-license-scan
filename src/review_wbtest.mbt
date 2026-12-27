///|
fn review_hit(id : String, fingerprint : String, line : Int32) -> Finding {
  {
    id: hash_text(id),
    expression: "MIT",
    kind: "text",
    rule_id: "mit-text",
    scope: "file",
    start_line: line,
    end_line: line,
    evidence_sha256: hash_text(fingerprint),
  }
}

///|
fn review_file(path : String, findings : Array[Finding]) -> FileResult {
  {
    path,
    status: "scanned",
    reason: None,
    sha256: Some(hash_text(path)),
    bytes: 500,
    findings,
    review: [],
  }
}

///|
fn review_report(files : Array[FileResult], complete~ : Bool = true) -> Report {
  {
    schema_version,
    rules_version: rules_version(),
    directory: true,
    options: ScanOptions::default(),
    enumeration_complete: complete,
    entries: files.length(),
    bytes_read: files.fold(init=0, (total, file) => total + file.bytes),
    files,
    diagnostics: [],
  }
}

///|
fn reject_report(text : String) -> Unit raise {
  try parse_report(text) catch {
    InvalidInput(_) | LimitExceeded(_) => ()
    err => raise err
  } noraise {
    _ => fail("malformed report was accepted")
  }
}

///|
test "report import validates canonical JSON, bounds and unique evidence" {
  let file = review_file("第三方/example.c", [review_hit("1", "same", 2)])
  let report = review_report([file])
  let text = Json(report).stringify()
  assert_true(parse_report(text) == report)
  reject_report("{\"schema_version\":1," + text[1:].to_owned())
  reject_report("{\"schema\\u005fversion\":1," + text[1:].to_owned())
  reject_report(
    "{\"extra\":" +
    "[".repeat(20) +
    "0" +
    "]".repeat(20) +
    "," +
    text[1:].to_owned(),
  )
  reject_report(
    text.replace_all(
      old="\"schema_version\":1",
      new="\"schema_version\":1.00000000000000000001",
    ),
  )
  reject_report("界".repeat(report_limit / 3 + 1))
  for
    invalid in [
      { ..report, schema_version: 99, },
      { ..report, bytes_read: 1, },
      { ..report, options: { ..report.options, max_file_bytes: 0, }, },
      {
        ..report,
        options: { ..report.options, exclude: ["vendor", "vendor"], },
      },
      review_report([{ ..file, path: "vendor/../example.c", }]),
      review_report([{ ..file, path: "C:\\example.c", }]),
      review_report([{ ..file, sha256: Some("invalid"), }]),
      review_report([
        {
          ..file,
          findings: [{ ..file.findings[0], end_line: file.bytes + 1, }],
        },
      ]),
      review_report([file, file]),
      review_report([file, { ..file, path: "other.c", }]),
    ] {
    reject_report(Json(invalid).stringify())
  }
}

///|
test "comparison pairs repeated fingerprints and groups only changed evidence" {
  let old = review_file("vendor/lib.c", [
    review_hit("repeat1", "duplicate", 5),
    review_hit("repeat2", "duplicate", 10),
    review_hit("old", "old terms", 15),
  ])
  let new = review_file("vendor/lib.c", [
    review_hit("repeat1", "duplicate", 20),
    review_hit("repeat2", "duplicate", 25),
    review_hit("new", "new terms", 30),
  ])
  let diff = compare(review_report([old]), review_report([new]))
  guard diff
    is {
      "status": "comparable",
      "added": [],
      "removed": [],
      "changed": [{ "previous": [old_hit], "current": [new_hit], .. }],
      "unchanged": [{ "previous": first, "current": moved, .. }, _],
      ..
    } else {
    fail("expected moved repeated text and one changed evidence group")
  }
  assert_eq((first, moved), (Json(old.findings[0]), Json(new.findings[0])))
  assert_eq((old_hit, new_hit), (Json(old.findings[2]), Json(new.findings[2])))
}

///|
test "only paths covered on both sides can have added or removed evidence" {
  let file = review_file("vendor/lib.c", [review_hit("1", "terms", 2)])
  let old = review_report([file])
  let empty = review_report([])
  guard compare(old, empty) is { "removed": [_], "not_comparable": [], .. } else {
    fail("complete deletion")
  }
  for
    current in [
      { ..empty, enumeration_complete: false, },
      { ..empty, options: { ..empty.options, exclude: ["vendor"], }, },
      { ..empty, options: { ..empty.options, exclude: ["vendor/lib.c"], }, },
      review_report([
        {
          ..file,
          status: "partial",
          reason: Some("finding_limit"),
          findings: [],
        },
      ]),
      review_report([
        {
          ..file,
          path: "vendor",
          status: "skipped",
          reason: Some("link"),
          sha256: None,
          bytes: 0,
          findings: [],
        },
      ]),
    ] {
    guard compare(old, current) is { "removed": [], "not_comparable": [_], .. } else {
      fail("false deletion")
    }
    guard compare(current, old) is { "added": [], "not_comparable": [_], .. } else {
      fail("false addition")
    }
  }
  let near = { ..empty, options: { ..empty.options, exclude: ["vend"], }, }
  guard compare(old, near) is { "removed": [_], .. } else {
    fail("excluded prefix must end at a component boundary")
  }
  guard compare(old, { ..empty, rules_version: "older", })
    is { "status": "incomparable", "removed": [], .. } else {
    fail("different rules were compared")
  }
}

///|
async test "comparison reports budget gaps without findings" {
  let root = @test_fs.tmpdir(prefix="moon-license-compare")
  defer @test_fs.remove(root, recursive=true)
  @test_fs.write_binary(root + "/unit.c", b"// SPDX-License-Identifier: MIT\n")
  let scanner = Scanner::new()
  let limited = scanner.scan(root, options={
    ..ScanOptions::default(),
    max_total_bytes: 1,
  })
  assert_true(limited.enumeration_complete)
  guard compare(limited, limited)
    is {
      "status": "partial",
      "added": [],
      "removed": [],
      "not_comparable": [
        {
          "path": "unit.c",
          "previous_reason": "total_byte_limit",
          "current_reason": "total_byte_limit",
          ..
        },
      ],
      ..
    } else {
    fail("directory enumeration does not prove file coverage")
  }
}

///|
test "notice uses real adjacent attribution and rejects fragments or extra source words" {
  let scanner = Scanner::new()
  guard scanner.rules.iter().find_first(rule => rule.source.id == "mit-text")
    is Some(rule) else {
    fail("MIT full-text rule is required")
  }
  let text = "Copyright (c) 2026 Example Collective\n\n" + rule.source.pattern
  let (hits, _, _) = scanner.find("unit.c", text, 256)
  guard hits is [hit] else { fail("MIT body is required") }
  assert_eq(notice_source(text, hit, rule), Ok((text, 1)))
  let first = "Copyright (c) 2024 Alice Example <alice@example.org>\n"
  let both = first + text
  let (hits, _, _) = scanner.find("unit.c", both, 256)
  guard hits is [both_hit] else { fail("MIT body is required") }
  assert_eq(notice_source(both, both_hit, rule), Ok((both, 1)))
  let unresolved = "Copyright (c) 2024 [Your Name]\n" + text
  assert_eq(notice_source(unresolved, both_hit, rule), Err(1))
  let placeholder = "Copyright (c) 2026 [Your Name]\n\n" + rule.source.pattern
  assert_eq(notice_source(placeholder, hit, rule), Err(1))
  let mixed = text + " unrelated code"
  assert_eq(notice_source(mixed, hit, rule), Err(hit.start_line))
  assert_eq(
    notice_source(text, hit, {
      ..rule,
      source: { ..rule.source, kind: "fragment", },
    }),
    Err(hit.start_line),
  )
}

///|
async test "notice never silently drops file copyright declarations" {
  let fixture = @test_fs.tmpdir(prefix="moon-license-attribution")
  defer @test_fs.remove(fixture, recursive=true)
  let scanner = Scanner::new()
  guard scanner.rules.iter().find_first(rule => rule.source.id == "mit-text")
    is Some(rule) else {
    fail("MIT full-text rule is required")
  }
  let body = rule.source.pattern.trim_end().to_owned()
  let holders = StringBuilder()
  for i in 0..<9 {
    holders.write_string(
      "Copyright (c) 2026 Contributor " + i.to_string() + " Example\n",
    )
  }
  let complete = holders.to_string() + "\n" + body
  @test_fs.write_binary(fixture + "/many.c", @utf8.encode(complete[:]))
  let adjacent = "Copyright (c) 2026 Example Collective\n\n" + body
  for
    (name, text) in [
      (
        "separated.c",
        "Copyright (c) 2024 Earlier Author\n// project header\n" + adjacent,
      ),
      ("symbol.c", "// © 2024 Earlier Author\n" + adjacent),
      ("spdx.c", "// SPDX-FileCopyrightText: 2024 Earlier Author\n" + adjacent),
      ("trailing.c", adjacent + "\n// Copyright (c) 2024 Later Author"),
    ] {
    @test_fs.write_binary(fixture + "/" + name, @utf8.encode(text[:]))
  }
  let report = scanner.scan(fixture)
  let result = scanner.notice(fixture, report)
  guard result
    is {
      "entries": [{ "text": String(text), .. }],
      "review": Array(review),
      ..
    } else {
    fail(
      "incomplete attribution must be withheld and flagged: " +
      result.stringify(),
    )
  }
  assert_eq(text, complete)
  assert_eq(review.length(), 4)
  for row in review {
    guard row is { "reasons": ["unverified_complete_license_text"], .. } else {
      fail("missing attribution must require manual review")
    }
  }
}

///|
async test "notice deduplicates text and rejects a changed source" {
  let fixture = @test_fs.tmpdir(prefix="moon-license-review")
  defer @test_fs.remove(fixture, recursive=true)
  let scanner = Scanner::new()
  guard scanner.rules.iter().find_first(rule => rule.source.id == "mit-text")
    is Some(rule) else {
    fail("MIT full-text rule is required")
  }
  let text = "Copyright (c) 2026 Example Collective\n\n" +
    rule.source.pattern.trim_end().to_owned()
  let first = fixture + "/first.c"
  let second = fixture + "/second.c"
  @test_fs.write_binary(first, @utf8.encode(text[:]))
  @test_fs.write_binary(second, @utf8.encode(text[:]))
  let report = scanner.scan(fixture)
  assert_true(parse_report(Json(report).stringify()) == report)
  guard scanner.notice(fixture, report)
    is {
      "entries": [
        {
          "text": String(notice),
          "sources": [{ "path": "first.c", .. }, { "path": "second.c", .. }],
          ..
        },
      ],
      "review": [],
      ..
    } else {
    fail("identical notices must retain both source locations")
  }
  assert_eq(notice, text)
  @test_fs.write_binary(first, b"modified since scan")
  guard scanner.notice(fixture, report)
    is {
      "entries": [{ "sources": [{ "path": "second.c", .. }], .. }],
      "review": [{ "path": "first.c", "reasons": ["stale_evidence"], .. }],
      ..
    } else {
    fail("changed source file should be flagged but not exported")
  }
}

///|
async test "notice audits the entire current scope and preserves each source" {
  let root = @test_fs.tmpdir(prefix="moon-notice-scope")
  defer @test_fs.remove(root, recursive=true)
  let scanner = Scanner::new()
  guard scanner.rules.iter().find_first(rule => rule.source.id == "mit-text")
    is Some(rule) else {
    fail("MIT grant missing")
  }
  let grant = rule.source.pattern.trim_end().to_owned()
  let original = "Copyright (c) 2026 Delta Team\n\n" + grant
  let path = root + "/LICENSE"
  @test_fs.write_binary(path, @utf8.encode(original[:]))
  let before = scanner.scan(root)
  let added = root + "/vendor.c"
  @test_fs.write_binary(added, @utf8.encode(original[:]))
  guard scanner.notice(root, before)
    is {
      "status": "needs_review",
      "entries": [{ "sources": [{ "path": "LICENSE", .. }], .. }],
      "review": [{ "path": "vendor.c", "reasons": ["not_in_snapshot"], .. }],
      ..
    } else {
    fail("a newly bundled file disappeared from the release review")
  }
  let current = scanner.scan(root)
  let changed = "Copyright (c) 2026 Other Team\n\n" + grant
  @test_fs.write_binary(added, @utf8.encode(changed[:]))
  let after = scanner.scan(root)
  guard compare(current, after)
    is { "source_changes": ["vendor.c"], "unchanged": [_, _], .. } else {
    fail(
      "a changed holder must remain visible even when the license evidence is identical",
    )
  }
  guard scanner.notice(root, after)
    is { "status": "complete", "entries": [_, _], "review": [], .. } else {
    fail("distinct holders must not be deduplicated by grant")
  }
  let forged = {
    ..after,
    files: [after.files[0]],
    bytes_read: after.files[0].bytes,
  }
  guard scanner.notice(root, forged)
    is { "status": "needs_review", "review": [{ "path": "vendor.c", .. }], .. } else {
    fail("an omitted file was trusted")
  }
  let limited = scanner.scan(root, options={
    ..ScanOptions::default(),
    max_entries: 1,
  })
  guard scanner.notice(root, limited)
    is { "status": "needs_review", "enumeration_complete": false, .. } else {
    fail("truncated enumeration cannot yield a complete notice")
  }
}

///|
async test "documentation comments retain SPDX evidence and the original holder" {
  let root = @test_fs.tmpdir(prefix="moon-doc-comment")
  defer @test_fs.remove(root, recursive=true)
  let path = root + "/source.rs"
  let scanner = Scanner::new()
  guard scanner.rules.iter().find_first(rule => rule.source.id == "mit-text")
    is Some(rule) else {
    fail("MIT grant missing")
  }
  for
    (prefix, suffix) in [
      ("///", ""),
      ("//!", ""),
      ("/**", " */"),
      ("/*!", " */"),
    ] {
    let source = prefix +
      " Copyright 2026 Alice" +
      suffix +
      "\n" +
      prefix +
      " SPDX-License-Identifier: MIT" +
      suffix +
      "\n\n" +
      rule.source.pattern.trim_end().to_owned()
    @test_fs.write_binary(path, @utf8.encode(source[:]))
    let report = scanner.scan(path)
    guard report.files
      is [
        {
          findings: [
            { kind: "spdx", start_line: 2, expression: "MIT", .. },
            { kind: "text", .. },
          ],
          ..
        },
      ] else {
      fail("lost label: " + prefix)
    }
    guard scanner.notice(path, report)
      is {
        "status": "complete",
        "entries": [{ "text": String(candidate), .. }],
        ..
      } else {
      fail("lost attribution: " + prefix)
    }
    assert_eq(candidate, source)
  }
}

///|
async test "notice withholds uncertain attributions and preserves verified comment headers" {
  let root = @test_fs.tmpdir(prefix="moon-notice-labels")
  defer @test_fs.remove(root, recursive=true)
  let scanner = Scanner::new()
  guard scanner.rules.iter().find_first(rule => rule.source.id == "mit-text")
    is Some(rule) else {
    fail("MIT grant missing")
  }
  let grant = rule.source.pattern.trim_end().to_owned()
  let path = root + "/license.c"
  let original = "Copyright (c) 2026 Delta Team\n\n" + grant
  assert_false(attribution_signal("&#1690; &#x00a9f; &copycat &copy=1"))
  for
    extra in [
      "Copyright2023 Alice", "SPDX-SnippetCopyrightText: 2024 Bob", "版权所有 2020 丁",
      "&copy; 2022 Delta", "( C ) 2026 Other", "&#x00A9; 2024 Alice", "&#000169; 2025 Bob",
      "&#X00a9 2026 Carol", "&copy 2026 Carol", "（Ｃ）2025 著者", "Ｃｏｐｙｒｉｇｈｔ 2025 Alice",
    ] {
    let text = original + "\n// " + extra
    @test_fs.write_binary(path, @utf8.encode(text[:]))
    guard scanner.notice(path, scanner.scan(path))
      is {
        "entries": [],
        "review": [
          {
            "reasons": ["unverified_complete_license_text"],
            "check_line": line,
            ..
          },
        ],
        ..
      } else {
      fail("silent omission: " + extra)
    }
    assert_eq(line, Json(text.split("\n").count()))
  }
  for prefix in ["// SPDX-FileCopyrightText: ", "// © ", "// Copyright (c) "] {
    let text = prefix +
      "2018-2024 Alice\n" +
      prefix +
      "2026 Bob\n// SPDX-License-Identifier: MIT\n\n" +
      grant
    @test_fs.write_binary(
      path,
      @utf16.encode(text[:], bom=true, endianness=Little),
    )
    guard scanner.notice(path, scanner.scan(path))
      is {
        "status": "complete",
        "entries": [
          {
            "text": String(candidate),
            "sources": [{ "start_line": 1, .. }],
            ..
          },
        ],
        "review": [],
        ..
      } else {
      fail("valid attribution was lost: " + prefix)
    }
    assert_eq(candidate, text)
  }
}
