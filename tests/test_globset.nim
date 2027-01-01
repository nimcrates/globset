## Tests for globset, ported from the globset crate's own test suites: the
## `mod tests` in src/glob.rs (syntax/token structure, error kinds, the big
## match/nomatch table — checked through the matcher, the strategic matcher
## and a GlobSet exactly like the crate's `matches!`/`nmatches!` macros —
## plus the strategy accessor vectors and the nested-alternates depth
## limit) and the `mod tests` in src/lib.rs (GlobSet behavior:
## set_works/empty_set/matches_all_*/length filters/escape, and a
## cross-check against the sibling `glob` port for the patterns where the
## two crates' semantics coincide).
import std/[syncio, assertions]
import globset
import glob

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

proc rep(s: string; n: int): string =
  result = ""
  for i in 0 ..< n:
    result.add s

proc ck(pattern, path: string; want: bool; options: GlobOptions) =
  # The crate's matches!/nmatches! macros: matcher + strategic + set.
  var g = emptyGlob()
  var err = geUnclosedClass
  assert compileGlobWith(pattern, options, g, err), "compile failed: " & pattern
  if want:
    assert globsMatch(g, path), "matcher should match: " & pattern & " vs " & path
    assert strategicIsMatch(g, path), "strategic should match: " & pattern & " vs " & path
    var gs = initGlobSet()
    gs.addGlob(g)
    assert gs.isMatch(path), "set should match: " & pattern & " vs " & path
  else:
    assert not globsMatch(g, path), "matcher should not match: " & pattern & " vs " & path
    assert not strategicIsMatch(g, path), "strategic should not match: " & pattern & " vs " & path
    var gs = initGlobSet()
    gs.addGlob(g)
    assert not gs.isMatch(path), "set should not match: " & pattern & " vs " & path

proc m(pattern, path: string) =
  ck(pattern, path, true, initGlobOptions())

proc mWith(pattern, path: string; options: GlobOptions) =
  ck(pattern, path, true, options)

proc nm(pattern, path: string) =
  ck(pattern, path, false, initGlobOptions())

proc nmWith(pattern, path: string; options: GlobOptions) =
  ck(pattern, path, false, options)

proc syn(pattern, want: string) =
  var g = emptyGlob()
  var err = geUnclosedClass
  assert compileGlobWith(pattern, initGlobOptions(), g, err), "compile failed: " & pattern
  assert describeTokens(g) == want,
    "syntax " & pattern & ": got " & describeTokens(g) & " want " & want

proc synerr(pattern: string; want: GlobErrorKind) =
  var g = emptyGlob()
  var err = geUnclosedClass
  assert not compileGlobWith(pattern, initGlobOptions(), g, err),
    "should be invalid: " & pattern
  assert err == want, "error kind for " & pattern & ": " & errName(err)

proc exLit(pattern, want: string; options: GlobOptions = initGlobOptions()) =
  var g = emptyGlob()
  var err = geUnclosedClass
  assert compileGlobWith(pattern, options, g, err)
  assert globLiteral(g) == want, "literal(" & pattern & "): " & globLiteral(g)

proc exExt(pattern, want: string; options: GlobOptions = initGlobOptions()) =
  var g = emptyGlob()
  var err = geUnclosedClass
  assert compileGlobWith(pattern, options, g, err)
  assert globExt(g) == want, "ext(" & pattern & "): " & globExt(g)

proc exReqExt(pattern, want: string) =
  var g = emptyGlob()
  var err = geUnclosedClass
  assert compileGlobWith(pattern, initGlobOptions(), g, err)
  assert globRequiredExt(g) == want, "required_ext(" & pattern & "): " & globRequiredExt(g)

proc exPrefix(pattern, want: string; options: GlobOptions = initGlobOptions()) =
  var g = emptyGlob()
  var err = geUnclosedClass
  assert compileGlobWith(pattern, options, g, err)
  assert globPrefix(g) == want, "prefix(" & pattern & "): " & globPrefix(g)

proc exSuffix(pattern, wantSuffix: string; wantEntire: bool;
              options: GlobOptions = initGlobOptions()) =
  var g = emptyGlob()
  var err = geUnclosedClass
  assert compileGlobWith(pattern, options, g, err)
  let su = globSuffix(g)
  assert su.suffix == wantSuffix and su.entire == wantEntire,
    "suffix(" & pattern & "): " & su.suffix & " entire=" & $su.entire

proc exBaseLit(pattern, want: string) =
  var g = emptyGlob()
  var err = geUnclosedClass
  assert compileGlobWith(pattern, initGlobOptions(), g, err)
  assert globBasenameLiteral(g) == want, "basename_literal(" & pattern & "): " & globBasenameLiteral(g)

proc exStrat(pattern: string; want: GlobStrategy; options: GlobOptions = initGlobOptions()) =
  var g = emptyGlob()
  var err = geUnclosedClass
  assert compileGlobWith(pattern, options, g, err)
  assert strategyOf(g) == want, "strategy(" & pattern & "): " & $ord(strategyOf(g)) &
    " want " & $ord(want)

proc checkIdx(have: seq[int]; want: seq[int]; what: string) =
  assert have.len == want.len, what & ": len " & $have.len & " want " & $want.len
  for i in 0 ..< have.len:
    assert have[i] == want[i], what & ": idx " & $i & " = " & $have[i] & " want " & $want[i]

proc buildSet(patterns: seq[string]): GlobSet =
  result = initGlobSet()
  for i in 0 ..< patterns.len:
    assert result.add(patterns[i]), "set add failed: " & patterns[i]

proc crossCheck(pattern, path: string) =
  var g = emptyGlob()
  var err = geUnclosedClass
  assert compileGlobWith(pattern, initGlobOptions(), g, err)
  let mine = globsMatch(g, path)
  let theirs = globMatch(pattern, path)
  assert mine == theirs, "divergence with libs/glob: " & pattern & " vs " & path &
    ": globset=" & $mine & " glob=" & $theirs

proc main =
  let CASEI = GlobOptions(caseInsensitive: true, literalSeparator: false,
    backslashEscape: true, emptyAlternates: false, allowUnclosedClass: false)
  let SLASHLIT = GlobOptions(caseInsensitive: false, literalSeparator: true,
    backslashEscape: true, emptyAlternates: false, allowUnclosedClass: false)
  let NOBSESC = GlobOptions(caseInsensitive: false, literalSeparator: false,
    backslashEscape: false, emptyAlternates: false, allowUnclosedClass: false)
  let BSESC = GlobOptions(caseInsensitive: false, literalSeparator: false,
    backslashEscape: true, emptyAlternates: false, allowUnclosedClass: false)
  let EALTRE = GlobOptions(caseInsensitive: false, literalSeparator: false,
    backslashEscape: true, emptyAlternates: true, allowUnclosedClass: false)
  let UNCCLS = GlobOptions(caseInsensitive: false, literalSeparator: false,
    backslashEscape: true, emptyAlternates: false, allowUnclosedClass: true)

  # ---- syntax (the crate's syntax! tests) ----------------------------------
  block:
    syn("a", "lit:a")
    syn("ab", "lit:a lit:b")
    syn("?", "any")
    syn("a?b", "lit:a any lit:b")
    syn("*", "zom")
    syn("a*b", "lit:a zom lit:b")
    syn("*a*b*", "zom lit:a zom lit:b zom")
    syn("**", "rpre")
    syn("**/", "rpre")
    syn("/**", "rsuf")
    syn("/**/", "rzom")
    syn("a/**/b", "lit:a rzom lit:b")
    syn("[a]", "class[a]")
    syn("[!a]", "class![a]")
    syn("[a-z]", "class[a-z]")
    syn("[!a-z]", "class![a-z]")
    syn("[-]", "class[-]")
    syn("[]]", "class[]]")
    syn("[*]", "class[*]")
    syn("[!!]", "class![!]")
    syn("[a-]", "class[a -]")
    syn("[-a-z]", "class[- a-z]")
    syn("[a-z-]", "class[a-z -]")
    syn("[-a-z-]", "class[- a-z -]")
    syn("[]-z]", "class[]-z]")
    syn("[--z]", "class[--z]")
    syn("[ --]", "class[\\x20--]")
    syn("[0-9a-z]", "class[0-9 a-z]")
    syn("[a-z0-9]", "class[a-z 0-9]")
    syn("[!0-9a-z]", "class![0-9 a-z]")
    syn("[!a-z0-9]", "class![a-z 0-9]")
    syn("[^a]", "class![a]")
    syn("[^a-z]", "class![a-z]")
    # POSIX character classes expand into ranges at parse time
    syn("[[:digit:]]", "class[0-9]")
    syn("[[:alpha:]]", "class[A-Z a-z]")
    syn("[[:space:]]", "class[\\x09-\\x0d \\x20]")
    syn("[^[:digit:]]", "class![0-9]")
    syn("[a-f[:digit:]]", "class[a-f 0-9]")
    syn("[[:digit:][:alpha:]]", "class[0-9 A-Z a-z]")
    # an unknown class name consumes the whole `[:name:]` and leaves `[`
    syn("[[:bogus:]]", "class[[]")
    # alternates
    syn("{a,b}", "alts[lit:a|lit:b]")
    syn("{a,{b,c}}", "alts[lit:a|alts[lit:b|lit:c]]")
    syn("{{a,b},{c,d}}", "alts[alts[lit:a|lit:b]|alts[lit:c|lit:d]]")

  # ---- syntax errors (the crate's syntaxerr! tests) -------------------------
  block:
    synerr("[", geUnclosedClass)
    synerr("[]", geUnclosedClass)
    synerr("[!", geUnclosedClass)
    synerr("[!]", geUnclosedClass)
    synerr("[z-a]", geInvalidRange)
    synerr("[z--]", geInvalidRange)
    synerr("{a,b", geUnclosedAlternates)
    synerr("{a,{b,c}", geUnclosedAlternates)
    synerr("a,b}", geUnopenedAlternates)
    synerr("{a,b}}", geUnopenedAlternates)

  # ---- basic matching (the crate's matches! tests) --------------------------
  block:
    m("a", "a")
    m("a*b", "a_b")
    m("a*b*c", "abc")
    m("a*b*c", "a_b_c")
    m("a*b*c", "a___b___c")
    m("abc*abc*abc", "abcabcabcabcabcabcabc")
    m("a*a*a*a*a*a*a*a*a", rep("a", 31))
    m("a*b[xyz]c*d", "abxcdbxcddd")
    m("*.rs", ".rs")
    m("\xe2\x98\x83", "\xe2\x98\x83") # the snowman: byte literals match

  # ---- recursive matching (matchrec*) ----------------------------------------
  block:
    m("some/**/needle.txt", "some/needle.txt")
    m("some/**/needle.txt", "some/one/needle.txt")
    m("some/**/needle.txt", "some/one/two/needle.txt")
    m("some/**/needle.txt", "some/other/needle.txt")
    m("**", "abcde")
    m("**", "")
    m("**", ".asdf")
    m("**", "/x/.asdf")
    m("some/**/**/needle.txt", "some/needle.txt")
    m("some/**/**/needle.txt", "some/one/needle.txt")
    m("some/**/**/needle.txt", "some/one/two/needle.txt")
    m("some/**/**/needle.txt", "some/other/needle.txt")
    m("**/test", "one/two/test")
    m("**/test", "one/test")
    m("**/test", "test")
    m("/**/test", "/one/two/test")
    m("/**/test", "/one/test")
    m("/**/test", "/test")
    m("**/.*", ".abc")
    m("**/.*", "abc/.abc")
    m("**/foo/bar", "foo/bar")
    m(".*/**", ".abc/abc")
    m("test/**", "test/")
    m("test/**", "test/one")
    m("test/**", "test/one/two")
    m("some/*/needle.txt", "some/one/needle.txt")

  # ---- basename-aware matching under literal_separator ------------------------
  block:
    mWith("**/*", "", SLASHLIT)
    mWith("**/*", "foo/", SLASHLIT)
    mWith("**/.*", "foo/..", SLASHLIT)
    mWith("**/*.py[cod]", "src/module.pyc", SLASHLIT)
    mWith("**/[!/]", "foo/a", SLASHLIT)
    m("**/[!a]", "/") # a negated class can match the separator by default
    m("**/[.-0]", "/") # a range covering it likewise
    nmWith("**/[!a]", "/", SLASHLIT)
    nmWith("**/[.-0]", "/", SLASHLIT)
    nmWith("**/*.py[cod]", "src/module.pyi", SLASHLIT)

  # ---- character ranges (matchrange*) -----------------------------------------
  block:
    m("a[0-9]b", "a0b")
    m("a[0-9]b", "a9b")
    m("a[!0-9]b", "a_b")
    m("[a-z123]", "1")
    m("[1a-z23]", "1")
    m("[123a-z]", "1")
    m("[abc-]", "-")
    m("[-abc]", "-")
    m("[-a-c]", "b")
    m("[a-c-]", "b")
    m("[-]", "-")
    m("a[^0-9]b", "a_b")

  # ---- literal prefix paths (matchpat*) ----------------------------------------
  block:
    m("*hello.txt", "hello.txt")
    m("*hello.txt", "gareth_says_hello.txt")
    m("*hello.txt", "some/path/to/hello.txt")
    m("*hello.txt", "some\\path\\to\\hello.txt")
    m("*hello.txt", "/an/absolute/path/to/hello.txt")
    m("*some/path/to/hello.txt", "some/path/to/hello.txt")
    m("*some/path/to/hello.txt", "a/bigger/some/path/to/hello.txt")

  # ---- bracket escaping (matchescape) ------------------------------------------
  m("_[[]_[]]_[?]_[*]_!_", "_[_]_?_*_!_")

  # ---- case insensitivity (matchcasei*) ------------------------------------------
  block:
    mWith("aBcDeFg", "aBcDeFg", CASEI)
    mWith("aBcDeFg", "abcdefg", CASEI)
    mWith("aBcDeFg", "ABCDEFG", CASEI)
    mWith("aBcDeFg", "AbCdEfG", CASEI)

  # ---- alternates (matchalt*) ----------------------------------------------------
  block:
    m("a,b", "a,b")
    m(",", ",")
    m("{a,b}", "a")
    m("{a,b}", "b")
    m("{**/src/**,foo}", "abc/src/bar")
    m("{**/src/**,foo}", "foo")
    m("{[}],foo}", "}")
    m("{foo}", "foo")
    m("{}", "")
    m("{,}", "")
    m("{*.foo,*.bar,*.wat}", "test.foo")
    m("{*.foo,*.bar,*.wat}", "test.bar")
    m("{*.foo,*.bar,*.wat}", "test.wat")
    m("foo{,.txt}", "foo.txt")
    nm("foo{,.txt}", "foo") # the empty alternate is dropped by default
    mWith("foo{,.txt}", "foo", EALTRE)
    m("{a,b{c,d}}", "bc")
    m("{a,b{c,d}}", "bd")
    m("{a,b{c,d}}", "a")

  # ---- separator literals (matchslash*) --------------------------------------------
  block:
    mWith("abc/def", "abc/def", SLASHLIT)
    nmWith("abc?def", "abc/def", SLASHLIT)
    nmWith("abc*def", "abc/def", SLASHLIT)
    nmWith("abc[/]def", "abc/def", SLASHLIT)
    nmWith("abc\\def", "abc/def", SLASHLIT)

  # ---- backslash escapes (matchbackslash*) --------------------------------------------
  block:
    mWith("\\[", "[", BSESC)
    mWith("\\?", "?", BSESC)
    mWith("\\*", "*", BSESC)
    mWith("\\[a-z]", "\\a", NOBSESC)
    mWith("\\?", "\\a", NOBSESC)
    mWith("\\*", "\\\\", NOBSESC)
    m("\\a", "a") # on unix backslash escapes are on by default

  # ---- negative matches (the crate's nmatches! table) -----------------------------------
  block:
    nm("a*b*c", "abcd")
    nm("abc*abc*abc", "abcabcabcabcabcabcabca")
    nm("some/**/needle.txt", "some/other/notthis.txt")
    nm("some/**/**/needle.txt", "some/other/notthis.txt")
    nm("/**/test", "test")
    nm("/**/test", "/one/notthis")
    nm("/**/test", "/notthis")
    nm("**/.*", "ab.c")
    nm("**/.*", "abc/ab.c")
    nm(".*/**", "a.bc")
    nm(".*/**", "abc/a.bc")
    nm("a[0-9]b", "a_b")
    nm("a[!0-9]b", "a0b")
    nm("a[!0-9]b", "a9b")
    nm("[!-]", "-")
    nm("*hello.txt", "hello.txt-and-then-some")
    nm("*hello.txt", "goodbye.txt")
    nm("*some/path/to/hello.txt", "some/path/to/hello.txt-and-then-some")
    nm("*some/path/to/hello.txt", "some/other/path/to/hello.txt")
    nm("a", "foo/a")
    nm("./foo", "foo")
    nm("**/foo", "foofoo")
    nm("**/foo/bar", "foofoo/bar")
    nm("/*.c", "mozilla-sha1/sha1.c")
    nmWith("*.c", "mozilla-sha1/sha1.c", SLASHLIT)
    nmWith("**/m4/ltoptions.m4", "csharp/src/packages/repositories.config", SLASHLIT)
    nm("a[^0-9]b", "a0b")
    nm("a[^0-9]b", "a9b")
    nm("[^-]", "-")
    nm("some/*/needle.txt", "some/needle.txt")
    nmWith("some/*/needle.txt", "some/one/two/needle.txt", SLASHLIT)
    nmWith("some/*/needle.txt", "some/one/two/three/needle.txt", SLASHLIT)
    nm(".*/**", ".abc")
    nm("foo/**", "foo")

  # ---- POSIX character classes ------------------------------------------------
  block:
    m("[[:space:]]", " ")
    m("[[:space:]]", "\t")
    m("[[:digit:]]", "5")
    m("[[:digit:]]", "0")
    m("[[:alpha:]]", "a")
    m("[[:alpha:]]", "Z")
    m("[[:lower:]]", "a")
    m("[[:upper:]]", "Z")
    m("[[:alnum:]]", "a")
    m("[[:alnum:]]", "3")
    m("[[:xdigit:]]", "f")
    m("[[:xdigit:]]", "A")
    nm("[[:space:]]", "a")
    nm("[[:digit:]]", "x")
    nm("[[:lower:]]", "Z")
    nm("[[:upper:]]", "a")
    m("[^[:digit:]]", "a")
    nm("[^[:digit:]]", "5")
    m("[![:space:]]", "x")
    nm("[![:space:]]", " ")
    m("[[:digit:]a-f]", "c")
    m("[[:digit:]a-f]", "7")
    nm("[[:digit:]a-f]", "g")
    m("[a[:space:]]", " ")
    m("[a[:space:]]", "a")
    m("foo[[:space:]]bar.txt", "foo bar.txt")
    m("foo[[:space:]]bar.txt", "foo\tbar.txt")
    nm("foo[[:space:]]bar.txt", "fooXbar.txt")
    m("test[[:digit:]].txt", "test9.txt")
    nm("test[[:digit:]].txt", "testa.txt")
    m("[[:digit:][:alpha:]]", "a")
    m("[[:digit:][:alpha:]]", "5")
    nm("[[:digit:][:alpha:]]", " ")
    m("[-[:digit:]]", "-")
    m("[-[:digit:]]", "3")
    m("[[:digit:]-]", "8")
    m("[[:digit:]-]", "-")

  # ---- class/separator interplay (class_literal_separator) ---------------------
  block:
    nmWith("*[/]*", "a/b", SLASHLIT)
    nmWith("[^a]*", "/b", SLASHLIT)
    nmWith("[ -~]", "/", SLASHLIT)
    mWith("[ -~]", "a", SLASHLIT)

  # ---- allow_unclosed_class ----------------------------------------------------
  block:
    mWith("[", "[", UNCCLS)
    mWith("[abc", "[abc", UNCCLS)
    mWith("[]", "[]", UNCCLS)
    mWith("][", "][", UNCCLS)
    mWith("[!", "[!", UNCCLS)
    mWith("[!]", "[!]", UNCCLS)
    mWith("{[abc,xyz}", "[abc", UNCCLS)
    mWith("{[abc,xyz}", "xyz", UNCCLS)
    mWith("{[abc,[xyz}", "[abc", UNCCLS)
    mWith("{[abc,[xyz}", "[xyz", UNCCLS)
    mWith("{[abc],[xyz}", "a", UNCCLS)
    mWith("{[abc],[xyz}", "b", UNCCLS)
    mWith("{[abc],[xyz}", "[xyz", UNCCLS)

  # ---- nested alternates depth limit --------------------------------------------
  block:
    let okPat = rep("{", 100) & "a" & rep("}", 100)
    var g = emptyGlob()
    var err = geUnclosedClass
    assert compileGlobWith(okPat, initGlobOptions(), g, err)
    assert globsMatch(g, "a")
    assert not globsMatch(g, "b")
    let overPat = rep("{", 101) & "a" & rep("}", 101)
    var g2 = emptyGlob()
    assert not compileGlobWith(overPat, initGlobOptions(), g2, err)
    assert err == geTooManyNestedAlternates
    let deepPat = rep("{", 14000) & "a" & rep("}", 14000)
    var g3 = emptyGlob()
    assert not compileGlobWith(deepPat, initGlobOptions(), g3, err)
    assert err == geTooManyNestedAlternates

  # ---- strategy accessors (the crate's extract_* vectors) -----------------------
  block:
    exLit("foo", "foo")
    exLit("foo", "", CASEI)
    exLit("/foo", "/foo")
    exLit("/foo/", "/foo/")
    exLit("/foo/bar", "/foo/bar")
    exLit("*.foo", "")
    exLit("foo/bar", "foo/bar")
    exLit("**/foo/bar", "")
    exExt("**/*.rs", ".rs")
    exExt("**/*.rs.bak", "")
    exExt("*.rs", ".rs")
    exExt("a*.rs", "")
    exExt("/*.c", "")
    exExt("*.c", "", SLASHLIT)
    exExt("*.c", ".c")
    exReqExt("*.rs", ".rs")
    exReqExt("/foo/bar/*.rs", ".rs")
    exReqExt("/foo/bar/.rs", ".rs")
    exReqExt(".rs", ".rs")
    exReqExt("./rs", "")
    exReqExt("foo", "")
    exReqExt(".foo/", "")
    exReqExt("foo/", "")
    exPrefix("/foo", "/foo")
    exPrefix("/foo/*", "/foo/")
    exPrefix("**/foo", "")
    exPrefix("foo/**", "foo/")
    exSuffix("**/foo/bar", "/foo/bar", true)
    exSuffix("*/foo/bar", "/foo/bar", false)
    exSuffix("*/foo/bar", "", false, SLASHLIT)
    exSuffix("foo/bar", "foo/bar", false)
    exSuffix("*.foo", ".foo", false)
    exSuffix("*.foo", "", false, SLASHLIT)
    exSuffix("**/*_test", "_test", false)
    exBaseLit("**/foo", "foo")
    exBaseLit("foo", "")
    exBaseLit("*foo", "")
    exBaseLit("*/foo", "")
    # strategy selection (the crate's MatchStrategy::new order)
    exStrat("**/foo", gsBasenameLiteral)
    exStrat("**/a.c", gsBasenameLiteral)
    exStrat("foo", gsLiteral)
    exStrat("foo/bar", gsLiteral)
    exStrat("**/*.rs", gsExtension)
    exStrat("*.rs", gsExtension)
    exStrat("/foo/*", gsPrefix)
    exStrat("foo/**", gsPrefix)
    exStrat("**/foo/bar", gsSuffix)
    exStrat("*/foo/bar", gsSuffix)
    exStrat("*.foo", gsExtension)
    exStrat("**/m*.rs", gsRequiredExtension)
    exStrat("a*.rs", gsRequiredExtension)
    # under default options `*` may cross `/` so the basename is not
    # authoritative; under literal_separator it is
    exStrat("**/*.py[cod]", gsRegex)
    exStrat("**/*.py[cod]", gsBasenameRegex, SLASHLIT)
    exStrat("**/fo*o", gsBasenameRegex, SLASHLIT)
    exStrat("*foo", gsSuffix)
    exStrat("c*", gsPrefix)
    exStrat("*{rs,c}", gsRegex)

  # ---- GlobSet (the crate's lib.rs tests) ----------------------------------------
  block:
    # set_works
    var pats = newSeq[string]()
    pats.add "src/**/*.rs"
    pats.add "*.c"
    pats.add "src/lib.rs"
    let set = buildSet(pats)
    assert set.isMatch("foo.c")
    assert set.isMatch("src/foo.c")
    assert not set.isMatch("foo.rs")
    assert not set.isMatch("tests/foo.rs")
    assert set.isMatch("src/foo.rs")
    assert set.isMatch("src/grep/src/main.rs")
    assert not set.matchesAll("src/lib.rs")
    assert not set.matchesAll("src/a/b.c")
    var want = newSeq[int]()
    want.add 0
    want.add 2
    checkIdx(set.matches("src/lib.rs"), want, "set_works")

    # empty_set_works
    let empty = initGlobSet()
    assert not empty.isMatch("")
    assert not empty.isMatch("a")
    assert empty.matchesAll("a")
    assert empty.isEmpty()
    assert empty.len == 0

    # matches_all_literals
    var p2 = newSeq[string]()
    p2.add "abc"
    p2.add "def"
    assert not buildSet(p2).matchesAll("abc")
    assert not buildSet(p2).matchesAll("def")
    var p3 = newSeq[string]()
    p3.add "abc"
    assert buildSet(p3).matchesAll("abc")

    # matches_all_basename_literals
    var p4 = newSeq[string]()
    p4.add "**/abc"
    p4.add "**/a.c"
    assert not buildSet(p4).matchesAll("foo/abc")
    assert not buildSet(p4).matchesAll("foo/a.c")
    var p5 = newSeq[string]()
    p5.add "**/a.c"
    assert buildSet(p5).matchesAll("foo/a.c")

    # matches_all_extensions
    var p6 = newSeq[string]()
    p6.add "**/*.rs"
    p6.add "**/*.c"
    assert not buildSet(p6).matchesAll("foo/a.rs")
    assert not buildSet(p6).matchesAll("foo/a.c")
    var p7 = newSeq[string]()
    p7.add "**/*.rs"
    p7.add "*.rs"
    assert buildSet(p7).matchesAll("foo/a.rs")

    # matches_all_required_extensions
    var p8 = newSeq[string]()
    p8.add "*.rs"
    p8.add "**/m*.rs"
    p8.add "a/*.rs"
    let reqSet = buildSet(p8)
    assert reqSet.matchesAll("a/main.rs")
    assert not reqSet.matchesAll("main.rs")
    assert not reqSet.matchesAll("a/lib.rs")
    var p9 = newSeq[string]()
    p9.add "x/m*.a"
    p9.add "y/n*.b"
    let reqSet2 = buildSet(p9)
    var w0 = newSeq[int]()
    w0.add 0
    checkIdx(reqSet2.matches("x/mt.a"), w0, "req x/mt.a")
    assert not reqSet2.matchesAll("x/mt.a")
    var w1 = newSeq[int]()
    w1.add 1
    checkIdx(reqSet2.matches("y/nz.b"), w1, "req y/nz.b")
    assert not reqSet2.matchesAll("y/nz.b")

    # matches_all_prefix
    var p10 = newSeq[string]()
    p10.add "a*"
    p10.add "ab*"
    p10.add "ab/c*"
    let preSet = buildSet(p10)
    assert preSet.matchesAll("ab/c/def")
    assert preSet.matchesAll("ab/cd")
    assert not preSet.matchesAll("abc")
    assert not preSet.matchesAll("ab/x")
    assert not preSet.matchesAll("a")

    # matches_all_suffix
    var p11 = newSeq[string]()
    p11.add "*.rs"
    p11.add "*s"
    p11.add "*/main.rs"
    let sufSet = buildSet(p11)
    assert sufSet.matchesAll("a/b/c/main.rs")
    assert not sufSet.matchesAll("foo.rs")
    assert not sufSet.matchesAll("as")

    # matches_all_regex (one case-insensitive glob)
    var gs = initGlobSet()
    var gCasei = emptyGlob()
    var err = geUnclosedClass
    assert compileGlobWith("c*", CASEI, gCasei, err)
    gs.addGlob(gCasei)
    assert gs.add("*{rs,c}")
    assert gs.matchesAll("c/main.rs")
    assert gs.matchesAll("C/main.c")
    assert not gs.matchesAll("Ca")
    assert not gs.matchesAll("foo.c")

    # basename_regex_with_path_rules
    var globs = newSeq[Glob]()
    var gA = emptyGlob()
    discard compileGlobWith("**/.venv*", SLASHLIT, gA, err)
    globs.add gA
    var gB = emptyGlob()
    discard compileGlobWith("**/*.py[cod]", SLASHLIT, gB, err)
    globs.add gB
    var gC = emptyGlob()
    discard compileGlobWith("src/*", SLASHLIT, gC, err)
    globs.add gC
    var gs2 = initGlobSet()
    for i in 0 ..< globs.len:
      gs2.addGlob(globs[i])
    var w12 = newSeq[int]()
    w12.add 1
    w12.add 2
    checkIdx(gs2.matches("src/module.pyc"), w12, "basename_regex 1")
    var w1b = newSeq[int]()
    w1b.add 1
    checkIdx(gs2.matches("src/nested/module.pyc"), w1b, "basename_regex 2")
    var w02 = newSeq[int]()
    w02.add 0
    w02.add 2
    checkIdx(gs2.matches("src/.venv-new"), w02, "basename_regex 3")
    assert gs2.matchesAll("src/.venv.pyc")
    assert not gs2.matchesAll("src/nested/.venv.pyc")

    # basename_regex_parent_component
    var gs3 = initGlobSet()
    var gD = emptyGlob()
    discard compileGlobWith("**/.*", SLASHLIT, gD, err)
    gs3.addGlob(gD)
    assert gs3.add("**/[.][.]")
    for i in 0 ..< 3:
      let p = ["..", "foo/..", "foo/bar/.."][i]
      assert gs3.isMatch(p), "parent_component isMatch " & p
      assert gs3.matchesAll(p), "parent_component matchesAll " & p
      var w01 = newSeq[int]()
      w01.add 0
      w01.add 1
      checkIdx(gs3.matches(p), w01, "parent_component " & p)
    assert not gs3.matchesAll("foo/.")
    assert not gs3.matchesAll("foo/a..")

    # set_does_not_remember
    var p12 = newSeq[string]()
    p12.add "*foo*"
    p12.add "*bar*"
    p12.add "*quux*"
    let rem = buildSet(p12)
    var w02b = newSeq[int]()
    w02b.add 0
    w02b.add 2
    checkIdx(rem.matches("ZfooZquuxZ"), w02b, "set_does_not_remember")
    var wnone = newSeq[int]()
    checkIdx(rem.matches("nada"), wnone, "set does not remember nada")

  # ---- escape (the crate's escape vectors) ---------------------------------------
  block:
    assert globsetEscape("foo") == "foo"
    assert globsetEscape("foo*") == "foo[*]"
    assert globsetEscape("foo?") == "foo[?]"
    assert globsetEscape("foo[") == "foo[[]"
    assert globsetEscape("foo]") == "foo[]]"
    assert globsetEscape("foo{") == "foo[{]"
    assert globsetEscape("foo}") == "foo[}]"
    assert globsetEscape("[]") == "[[][]]"
    assert globsetEscape("*?") == "[*][?]"
    assert globsetEscape("src/**/*.rs") == "src/[*][*]/[*].rs"
    assert globsetEscape("bar[ab]baz") == "bar[[]ab[]]baz"
    assert globsetEscape("bar[!!]!baz") == "bar[[]!![]]!baz"

  # ---- literal_length_filter ------------------------------------------------------
  block:
    let lengths = [0, 1, 63, 64, 65, 127, 128, 129]
    var pats = newSeq[string]()
    for i in 0 ..< lengths.len:
      pats.add rep("a", lengths[i])
    pats.add "\xc3\xa9.py"
    pats.add "foo\\*bar"
    var gs = initGlobSet()
    for i in 0 ..< pats.len:
      var g = emptyGlob()
      var err = geUnclosedClass
      assert compileGlobWith(pats[i], BSESC, g, err), "literal filter compile"
      gs.addGlob(g)
    for i in 0 ..< lengths.len:
      let path = rep("a", lengths[i])
      assert gs.isMatch(path), "literal filter isMatch len " & $lengths[i]
      var wi = newSeq[int]()
      wi.add i
      checkIdx(gs.matches(path), wi, "literal filter len " & $lengths[i])
    var w8 = newSeq[int]()
    w8.add 8
    checkIdx(gs.matches("\xc3\xa9.py"), w8, "literal filter utf8")
    var w9 = newSeq[int]()
    w9.add 9
    checkIdx(gs.matches("foo*bar"), w9, "literal filter escaped star")
    for i in 0 ..< 5:
      let bad = [2, 62, 66, 126, 130][i]
      assert not gs.isMatch(rep("a", bad)), "literal filter bad len " & $bad
    let literal = rep("a", 65)
    var dups = initGlobSet()
    var gd = emptyGlob()
    var err = geUnclosedClass
    discard compileGlobWith(literal, initGlobOptions(), gd, err)
    dups.addGlob(gd)
    dups.addGlob(gd)
    assert dups.matchesAll(literal)
    var w01 = newSeq[int]()
    w01.add 0
    w01.add 1
    checkIdx(dups.matches(literal), w01, "literal filter duplicates")
    assert not dups.isMatch("a")
    assert not dups.matchesAll("a")
    assert not dups.isMatch(rep("b", 65))

  # ---- basename_literal_length_filter ----------------------------------------------
  block:
    let lengths = [1, 63, 64, 65, 127, 128, 129]
    var pats = newSeq[string]()
    for i in 0 ..< lengths.len:
      pats.add "**/" & rep("a", lengths[i])
    pats.add "**/\xc3\xa9.py"
    pats.add "**/foo\\*bar"
    var gs = initGlobSet()
    for i in 0 ..< pats.len:
      var g = emptyGlob()
      var err = geUnclosedClass
      assert compileGlobWith(pats[i], BSESC, g, err), "basename filter compile"
      gs.addGlob(g)
    for i in 0 ..< lengths.len:
      let path = "parent/" & rep("a", lengths[i])
      assert gs.isMatch(path), "basename filter isMatch len " & $lengths[i]
      var wi = newSeq[int]()
      wi.add i
      checkIdx(gs.matches(path), wi, "basename filter len " & $lengths[i])
    var w7 = newSeq[int]()
    w7.add 7
    checkIdx(gs.matches("parent/\xc3\xa9.py"), w7, "basename filter utf8")
    var w8 = newSeq[int]()
    w8.add 8
    checkIdx(gs.matches("parent/foo*bar"), w8, "basename filter star")
    let literal = rep("a", 65)
    var dups = initGlobSet()
    var gd = emptyGlob()
    var err = geUnclosedClass
    discard compileGlobWith("**/" & literal, initGlobOptions(), gd, err)
    dups.addGlob(gd)
    dups.addGlob(gd)
    let path = "parent/" & literal
    assert dups.matchesAll(path)
    var w01 = newSeq[int]()
    w01.add 0
    w01.add 1
    checkIdx(dups.matches(path), w01, "basename filter duplicates")
    assert not dups.isMatch("parent/a")
    assert not dups.isMatch("parent/" & rep("b", 65))
    var parent = initGlobSet()
    assert parent.add("**/..")
    assert not parent.isMatch("parent/..")
    assert not parent.matchesAll("parent/..")

  # ---- pathutil semantics (via candidates) -------------------------------------------
  block:
    let c1 = newCandidate("foo/bar")
    assert c1.basename == "bar"
    assert c1.ext == ""
    let c2 = newCandidate("foo.rs")
    assert c2.basename == "foo.rs"
    assert c2.ext == ".rs"
    let c3 = newCandidate(".rs")
    assert c3.basename == ".rs"
    assert c3.ext == ".rs"
    let c4 = newCandidate("..rs")
    assert c4.ext == ".rs"
    let c5 = newCandidate("foo/..")
    assert c5.basename == "" # `..` has no file name
    let c6 = newCandidate("foo")
    assert c6.ext == "" # no dot, no extension
    let c7 = newCandidate("foo/")
    assert c7.basename == "" # trailing separator: empty name

  # ---- add() rejecting invalid patterns ------------------------------------------------
  block:
    var gs = initGlobSet()
    assert not gs.add("[z-a]"), "invalid pattern must be rejected"
    assert gs.len == 0
    assert not gs.isMatch("anything")
    assert gs.add("a")
    assert gs.len == 1

  # ---- cross-check against NimCrates/glob (same lineage, shared semantics) -------------------
  block:
    crossCheck("a*b", "a_b")
    crossCheck("a*b*c", "a___b___c")
    crossCheck("[a-z123]", "1")
    crossCheck("a[0-9]b", "a5b")
    crossCheck("a[!0-9]b", "a_b")
    crossCheck("some/**/needle.txt", "some/one/two/needle.txt")
    crossCheck("**/test", "one/two/test")
    crossCheck("**/test", "test")
    crossCheck("**", "abcde")
    crossCheck("*hello.txt", "some/path/to/hello.txt")
    crossCheck("?at", "cat")
    crossCheck("[!a]", "b")
    crossCheck("abc*abc*abc", "abcabcabcabcabcabcabc")
    crossCheck("[abc]", "b")
    crossCheck("some/**/needle.txt", "some/other/notthis.txt")

  echo "globset: all tests passed"

main()
