///|
fn copyright_holder_line(line : StringView) -> Bool {
  if line.length() > 512 || line.contains("[") || line.contains("]") {
    return false
  }
  let holder = match line.split_once("<") {
    None => line
    Some((name, suffix)) => {
      guard suffix.split_once(">") is Some((email, trailing)) &&
        words(trailing.to_owned()).is_empty() &&
        email.split_once("@") is Some((user, domain)) &&
        !user.is_empty() &&
        !domain.is_empty() &&
        !email.contains(" ") &&
        !email.contains("\t") &&
        !email.contains("<") &&
        !domain.contains("@") else {
        return false
      }
      name
    }
  }
  let terms = words(holder.to_owned()).map(word => word.value)
  if terms.get(0) != Some("copyright") {
    return false
  }
  let index = if terms.get(1) == Some("c") { 2 } else { 1 }
  guard terms.get(index) is Some(year) else { return false }
  if year.length() != 4 {
    return false
  }
  for i in 0..<4 {
    if year[i] < 48 || year[i] > 57 {
      return false
    }
  }
  for i in (index + 1)..<terms.length() {
    let term = terms[i]
    match term {
      "all"
      | "rights"
      | "reserved"
      | "the"
      | "copyright"
      | "holder"
      | "holders"
      | "year"
      | "name"
      | "author"
      | "your" => continue
      _ => ()
    }
    for j in 0..<term.length() {
      if term[j] >= 97 && term[j] <= 122 {
        return true
      }
    }
  }
  false
}

///|
// Keep the original spelling in the export. Only normalize the label for
// validation; mixed declaration styles need a human to check their scope.
fn holder_style(line : StringView) -> String? {
  guard line.length() <= 512 else { return None }
  let lower = line.to_lower()
  for prefix in ["spdx-filecopyrighttext:", "copyright", "©", "(c)"] {
    guard lower.strip_prefix(prefix) is Some(rest) else { continue }
    let rest = rest.trim_start()
    let rest = if prefix == "spdx-filecopyrighttext:" {
      rest.strip_prefix("copyright").unwrap_or(rest).trim_start()
    } else {
      rest
    }
    if copyright_holder_line(("copyright " + rest.to_owned())[:]) {
      return Some(prefix)
    }
  }
  None
}

///|
// HTML numeric references allow leading zeroes and a missing semicolon.
// Check the whole digit run so e.g. &#1690; does not look like ©.
fn encoded_copyright(lower : StringView) -> Bool {
  for entity in lower.split("&#").drop(1) {
    if entity.strip_prefix("x") is Some(hex) {
      if hex.trim_start(chars="0").strip_prefix("a9") is Some(rest) &&
        !(rest is ['0'..<='9' | 'a'..<='f', ..]) {
        return true
      }
    } else if entity.trim_start(chars="0").strip_prefix("169") is Some(rest) &&
      !(rest is ['0'..<='9', ..]) {
      return true
    }
  }
  false
}

///|
// Fold full-width ASCII for detection only. The candidate always comes from
// the original source lines, never from the folded representation.
fn attribution_signal(line : StringView) -> Bool {
  let text = if line.iter().any(c => c >= '！' && c <= '～') {
    let folded = StringBuilder()
    for c in line {
      if c >= '！' && c <= '～' {
        folded.write_char((c.to_int() - 0xFEE0).to_char().unwrap())
      } else {
        folded.write_char(c)
      }
    }
    folded.to_string()[:].to_lower()
  } else {
    line.to_lower()
  }
  if text.contains("copyright") ||
    text.contains("©") ||
    text.contains("版权") ||
    text.contains("版權") ||
    text.contains("著作权") ||
    text.contains("著作權") ||
    text
    .split("&copy")
    .drop(1)
    .any(
      // A legacy HTML copyright entity may omit its semicolon.
      rest => !(rest is ['a'..<='z' | '0'..<='9' | '=', ..]),
    ) ||
    (text.contains("&#") && encoded_copyright(text)) ||
    text.contains("℗") ||
    text.contains("(c)") {
    return true
  }
  for segment in text.split("(").drop(1) {
    if segment.trim_start().strip_prefix("c") is Some(tail) &&
      tail.trim_start().has_prefix(")") {
      return true
    }
  }
  false
}

///|
// On failure return the first line that needs a reviewer, not a partial grant.
fn notice_source(
  text : String,
  hit : Finding,
  rule : CompiledRule,
) -> Result[(String, Int32), Int32] {
  guard rule.source.kind == "text" &&
    hit.start_line > 1 &&
    excerpt(text, hit.start_line, hit.end_line) is Some(body) &&
    words(body).map(word => word.value) == rule.words else {
    return Err(hit.start_line)
  }
  let mut style = None
  let mut start = hit.start_line
  let mut unresolved = None
  each_line(text, (number, raw) => {
    if unresolved is Some(_) ||
      (number >= hit.start_line && number <= hit.end_line) {
      return
    }
    let line = comment_content(number, raw)
    if line.is_empty() {
      return
    }
    if attribution_signal(line) {
      guard number < hit.start_line && holder_style(line) is Some(kind) else {
        unresolved = Some(number)
        return
      }
      if style is None {
        start = number
        style = Some(kind)
      } else if style != Some(kind) {
        unresolved = Some(number)
      }
    } else if number < hit.start_line &&
      style is Some(_) &&
      !line.has_prefix("SPDX-License-Identifier:") &&
      words(line.to_owned()).map(word => word.value) !=
      ["all", "rights", "reserved"] {
      unresolved = Some(number)
    }
  })
  if unresolved is Some(line) {
    return Err(line)
  }
  guard style is Some(_) && excerpt(text, start, hit.end_line) is Some(content) else {
    return Err(hit.start_line)
  }
  // A byte-order mark belongs to the encoded file, not its attribution.
  if start == 1 && content.has_prefix("\u{FEFF}") {
    Ok((content[1:].to_owned(), start))
  } else {
    Ok((content, start))
  }
}

///|
/// Assemble copyable notice candidates from verified evidence in a current scan.
/// Identical texts share an entry, and each matching source remains listed.
pub fn Scanner::notice(
  self : Scanner,
  root : String,
  current : Report,
) -> Json raise {
  let boundary = @local.Root::open(root)
  defer boundary.close()
  self.notice_at(boundary, current)
}

///|
fn Scanner::notice_at(
  self : Scanner,
  boundary : @local.Root,
  current : Report,
) -> Json raise {
  if current.rules_version != rules_version() {
    raise StaleEvidence
  }
  validate_report(current)
  if boundary.is_directory() != current.directory {
    raise StaleEvidence
  }
  let review : Array[Json] = []
  let sources : Map[String, Array[Json]] = Map([])
  let mut size = 0
  fn reserve(bytes : Int32) -> Unit raise ScanError {
    if bytes > report_limit - size {
      raise LimitExceeded("notice exceeds 16 MiB")
    }
    size += bytes
  }
  fn needs_review(
    file : FileResult,
    reasons : Array[String],
    check_line : Int32?,
  ) -> Unit raise ScanError {
    let row : Json = {
      "path": Json(file.path),
      "status": Json(file.status),
      "reasons": Json(reasons),
      "check_line": check_line.map(n => Json(n)).unwrap_or(Json::null()),
    }
    reserve(row.stringify().length() * 3 + 2)
    review.push(row)
  }
  // Re-enumerate within the original limits. A report can omit a whole file,
  // even when every finding it does contain is individually authentic.
  let expected = Map::from_iter(
    current.files.iter().map(file => (file.path, file)),
  )
  fn verify(file : FileResult, source : String?) -> Unit raise ScanError {
    guard expected.get(file.path) is Some(old) else {
      return needs_review(file, ["not_in_snapshot"], None)
    }
    expected.remove(file.path)
    if old.sha256 != file.sha256 || old.bytes != file.bytes {
      return needs_review(file, ["stale_evidence"], None)
    }
    if old != file {
      return needs_review(file, ["stale_or_incomplete_evidence"], None)
    }
    guard fully_scanned(file) && source is Some(text) else {
      return needs_review(file, [file.reason.unwrap_or(file.status)], None)
    }
    if !file.review.is_empty() {
      return needs_review(file, file.review, None)
    }
    if file.findings.is_empty() {
      return needs_review(file, ["unknown_license"], None)
    }
    let bodies = file.findings.filter(hit => hit.kind != "spdx")
    if !bodies.any(hit => hit.kind == "text") {
      return needs_review(
        file,
        ["no_complete_license_text"],
        Some(file.findings[0].start_line),
      )
    }
    // Never publish a verified subset of a file with unresolved grants.
    guard bodies is [hit] &&
      self.rules.iter().find_first(rule => rule.source.id == hit.rule_id)
      is Some(rule) else {
      return needs_review(
        file,
        ["unverified_complete_license_text"],
        Some(bodies[0].start_line),
      )
    }
    let (content, start) = match notice_source(text, hit, rule) {
      Ok(candidate) => candidate
      Err(line) =>
        return needs_review(
          file,
          ["unverified_complete_license_text"],
          Some(line),
        )
    }
    if !sources.contains(content) {
      reserve(Json(content).stringify().length() * 3 + 32)
      sources[content] = []
    }
    let row : Json = {
      "path": Json(file.path),
      "id": Json(hit.id),
      "expression": Json(hit.expression),
      "rule_id": Json(hit.rule_id),
      "start_line": Json(start),
      "end_line": Json(hit.end_line),
      "origin": "source",
    }
    reserve(row.stringify().length() * 3 + 2)
    sources[content].push(row)
  }
  let fresh = self.scan_at(boundary, current.options, on_file=verify)
  for _, file in expected {
    needs_review(file, ["stale_evidence"], None)
  }
  let entries : Array[Json] = []
  for text, locations in sources {
    entries.push({ "text": Json(text), "sources": Json(locations) })
  }
  let complete = current.enumeration_complete && fresh.enumeration_complete
  let diagnostics = current.diagnostics.copy()
  for note in fresh.diagnostics {
    if !diagnostics.contains(note) {
      diagnostics.push(note)
    }
  }
  if entries.is_empty() && review.is_empty() {
    diagnostics.push("no_notice_candidates")
  }
  reserve(@utf8.encode(Json(diagnostics).stringify()[:]).length() + 128)
  let status = if complete && review.is_empty() && diagnostics.is_empty() {
    "complete"
  } else {
    "needs_review"
  }
  {
    "status": Json(status),
    "entries": Json(entries),
    "review": Json(review),
    "enumeration_complete": Json(complete),
    "diagnostics": Json(diagnostics),
  }
}
