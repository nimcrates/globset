# globset

> Compiler: Nimony 6.0.0 (commit `a02d1c5c4`, 2026-12-29). Usage and API: [README.md](README.md).

Port of the Rust `globset` crate (BurntSushi/ripgrep's
crates/globset, as vendored in ripgrep 16.0.0) to Nimony: cross-platform
single glob and glob set matching, in pure library code, matching the
crate's exact semantics.

Ported:

- `compileGlob`/`compileGlobErr`/`compileGlobWith` — the crate's
  `Glob::new`/`GlobBuilder::build`, with the parser ported statement for
  statement: the `**` placement rules (leading `**/`, trailing `/**`,
  middle `/**/`, lone `**` matching everything, and the modern
  degrade-to-two-`*` behavior elsewhere), `[...]` classes with `!`/`^`
  negation, `a-z` ranges, the `[]]`/`[-]`/`[a-]` edge cases, POSIX
  `[[:alpha:]]`-style classes expanded at parse time (including the
  crate's quirk that an unknown class name still consumes `[:name:]`),
  `{a,b}` alternation with nesting up to the crate's
  `MAX_ALTERNATES_DEPTH` of 100, `\` escapes, and
  `allow_unclosed_class` rollback to a literal `[`. The crate's error
  kinds are surfaced as the `GlobErrorKind` enum (`InvalidRecursive` and
  `NestedAlternates` are deprecated and can no longer fire, so they are
  absent).
- `globsMatch`/`isMatch` — the crate's `GlobMatcher::is_match`. The crate
  translates its token tree to a regex and runs a regex engine; this port
  compiles the same tree to a tiny backtracking matcher program whose
  instructions correspond one for one to the crate's regex translation
  (`*` -> `.*`/`[^/]*`, `**/` prefix -> `(?:/?|.*/)`, `/**` tail ->
  `/.*`, `/**/` middle -> `(?:/|/.*/)`, classes with the
  `literal_separator` range filtering and negated-`[^/...]` behavior,
  ASCII-only `(?i)` case folding, empty-alternate elision). Failing
  (pc, sp) states are memoized so matching stays polynomial.
- the crate's per-glob fast-path strategy machinery:
  `globLiteral`, `globBasenameLiteral`, `globExt`, `globRequiredExt`,
  `globPrefix`, `globSuffix` (with the `entire`/component rule),
  `strategyOf` (the crate's `MatchStrategy::new` selection order) and
  `strategicIsMatch` (the crate's test-only `GlobStrategic`).
- `GlobSet` — `initGlobSet`, `add`, `addGlob`, `isMatch`, `matches`
  (matched pattern indices, ascending), `matchesAll`, `len`, `isEmpty`,
  plus the crate's `Candidate` (basename/extension precomputation, with
  `file_name`'s `..` handling and the basename-for-regex `..` fallback).
  The crate buckets globs by strategy into hash maps and Aho-Corasick /
  regex-set matchers; this port evaluates each glob's strategy in order,
  which is semantically identical (each glob lands in exactly one crate
  bucket, and `matches_all` per-glob equality was verified against the
  crate's bucket semantics, including duplicate-literal sets).
- `globsetEscape` — the crate's `escape`.

Tests are the crate's own vectors: the complete `syntax!`/`syntaxerr!`
tables, the `matches!`/`nmatches!` table checked through the matcher, the
strategic matcher AND a GlobSet exactly like the crate's own test macros,
the POSIX class and `allow_unclosed_class` vectors, the nested-alternates
depth limit (100 ok / 101 and 14,000 rejected), the `extract_*` strategy
accessor vectors, and the `mod tests` of lib.rs (set_works, empty set,
matches_all over every strategy, basename-regex-with-path-rules, parent
`..` components, set_does_not_remember, escape, the 64-modulo literal and
basename length filters with UTF-8 and escaped-star literals). Simple
patterns are additionally cross-checked against this repo's `glob` port
(both crates derive from the same lineage and agree wherever their syntax
overlaps).

Deviations from the crate:

- Matching is byte-oriented rather than Unicode-codepoint-oriented
  (identical for ASCII and for UTF-8 literals, which match as bytes on
  both sides; character-class ranges spanning non-ASCII codepoints are
  interpreted bytewise). The crate's `Regex` string output is therefore
  not part of this port's API (use `describeTokens` to inspect compiled
  patterns).
- The crate's regex-based `Glob::regex()` accessor and its
  debug-formatting tests are not ported; `toregex!` vectors are covered
  by the equivalent match vectors instead.
- Windows path separator normalization (`normalize_path`) is a unix
  no-op there and likewise here; `Candidate::from_bytes`, serde and
  arbitrary support are out of scope.
- Errors are the `GlobErrorKind` enum rather than the crate's `Error`
  value (which additionally carried the offending glob and, for
  `InvalidRange`, the two characters).
