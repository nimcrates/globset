## globset — a port of the Rust `globset` crate (BurntSushi/globset) to Nimony.
##
## Cross-platform single glob and glob set matching:
##
## - `compileGlob` — compile one pattern (the crate's `Glob::new`), with the
##   crate's error kinds surfaced as the `GlobErrorKind` enum
## - `globsMatch`/`isMatch` — does this complete path match one glob? (the
##   crate's `GlobMatcher::is_match`)
## - `GlobSet` — `initGlobSet`/`add`/`isMatch`/`matches`/`matchesAll` (the
##   crate's `GlobSetBuilder`/`GlobSet`)
## - `globsetEscape` — the crate's `escape`
## - per-glob strategy accessors (`globLiteral`, `globBasenameLiteral`,
##   `globExt`, `globPrefix`, `globSuffix`, `globRequiredExt`) and the
##   strategy selector (`strategyOf`) mirroring the crate's internal
##   `MatchStrategy` fast paths
##
## Syntax (the crate's exact semantics):
##
## - `?` matches any single character (never `/` when `literalSeparator`).
## - `*` matches zero or more characters (never `/` when `literalSeparator`).
## - `**` recursively matches directories; legal as a leading `**/`, a
##   trailing `/**`, or a middle `/**/`; a lone `**` matches everything.
##   Elsewhere `**` degrades to two `*` (the crate's current behavior —
##   `InvalidRecursive` is a deprecated error kind that no longer fires).
## - `{a,b}` alternation, arbitrarily nested (up to 100 levels deep).
## - `[ab]`/`[!ab]`/`[^ab]` classes with `a-z` ranges, POSIX classes
##   `[[:alpha:]]` etc. (ASCII definitions), `[]]`-style escapes.
## - `\` escapes the next character when `backslashEscape` is enabled
##   (the default, as on the crate's unix target).
##
## Implementation note: the crate compiles globs to regular expressions and
## matches with a regex engine; this port compiles the same token tree to a
## small backtracking matcher program whose instructions mirror the crate's
## regex translation one for one (`*` -> `.*`/`[^/]*`, `**/` prefix ->
## `(?:/?|.*/)`, etc.), so the semantics are identical. The crate's regex
## STRINGS are therefore not part of this port's API.
##
## Deviations (see status.md): matching is byte-oriented rather than
## Unicode-codepoint-oriented — identical for ASCII and for UTF-8 literals,
## but character-class RANGES spanning non-ASCII codepoints are interpreted
## bytewise; `Candidate::from_bytes`/Windows separator normalization and
## the serde/arbitrary features are not ported.

# ---------------------------------------------------------------------------
# Options and errors
# ---------------------------------------------------------------------------

type
  GlobErrorKind* = enum
    ## The crate's `ErrorKind` (minus the deprecated `InvalidRecursive` and
    ## `NestedAlternates` variants, which can no longer occur, and minus
    ## `Regex(..)` which is engine-specific).
    geUnclosedClass          ## `[` without a closing `]` (`UnclosedClass`)
    geInvalidRange           ## a range like `[z-a]` (`InvalidRange`)
    geUnopenedAlternates      ## `}` without `{` (`UnopenedAlternates`)
    geUnclosedAlternates      ## `{` without `}` (`UnclosedAlternates`)
    geTooManyNestedAlternates ## more than 100 nested alternate groups
    geDanglingEscape          ## a trailing `\` (`DanglingEscape`)

  GlobOptions* = object
    ## The crate's `GlobBuilder` settings.
    caseInsensitive*: bool    ## `case_insensitive` (default false)
    literalSeparator*: bool   ## `literal_separator`: `*`/`?` never match `/`
    backslashEscape*: bool    ## `backslash_escape` (default true on unix)
    emptyAlternates*: bool    ## `empty_alternates`: keep `{,a}`'s empty branch
    allowUnclosedClass*: bool ## `allow_unclosed_class`: `[abc` is a literal

func initGlobOptions*(): GlobOptions =
  ## The crate's `GlobOptions::default()` on a unix target: only
  ## `backslash_escape` is on (`\` is not a separator there).
  GlobOptions(caseInsensitive: false, literalSeparator: false,
    backslashEscape: true, emptyAlternates: false, allowUnclosedClass: false)

func errName*(e: GlobErrorKind): string =
  ## A human-readable name for an error kind (the crate's Display strings).
  case e
  of geUnclosedClass: "unclosed character class; missing ']'"
  of geInvalidRange: "invalid character range"
  of geUnopenedAlternates: "unopened alternate group; missing '{'"
  of geUnclosedAlternates: "unclosed alternate group; missing '}'"
  of geTooManyNestedAlternates: "alternate groups nested too deeply"
  of geDanglingEscape: "dangling '\\'"

# ---------------------------------------------------------------------------
# Token representation (the crate's Token enum)
# ---------------------------------------------------------------------------

type
  ClassRange* = object
    ## One inclusive range of a character class (a single char has a == b).
    a*: char
    b*: char

  GlobTokenKind* = enum
    gtkLiteral               ## `Token::Literal`
    gtkAny                   ## `Token::Any` (`?`)
    gtkZeroOrMore            ## `Token::ZeroOrMore` (`*`)
    gtkRecursivePrefix       ## `Token::RecursivePrefix` (leading `**/`)
    gtkRecursiveSuffix       ## `Token::RecursiveSuffix` (trailing `/**`)
    gtkRecursiveZeroOrMore   ## `Token::RecursiveZeroOrMore` (`/**/`)
    gtkClass                 ## `Token::Class` (`[...]`)
    gtkAlternates            ## `Token::Alternates` (`{a,b}`)

  GlobToken* = object
    ## One token of a compiled glob.
    kind*: GlobTokenKind
    c*: char                          ## payload of `gtkLiteral`
    negated*: bool                    ## `[!...]` / `[^...]`
    ranges*: seq[ClassRange]          ## payload of `gtkClass`
    branches*: seq[seq[GlobToken]]    ## payload of `gtkAlternates`

# ---------------------------------------------------------------------------
# Compiled matcher program (mirrors the crate's regex translation)
# ---------------------------------------------------------------------------

type
  InstOp = enum
    ioChar     ## one literal byte
    ioClass    ## one byte from a class (also `?` and `.`)
    ioStar     ## `.*` or `[^/]*` (greedy, with backtrack points)
    ioSplit    ## try `x` first, keep `y` as a backtrack alternative
    ioJmp      ## jump to `x`
    ioMatch    ## end of pattern; requires sp == len (the regex `$`)

  Inst = object
    op: InstOp
    c: char              ## ioChar
    negated: bool       ## ioClass
    ranges: seq[ClassRange] # ioClass
    exclSlash: bool     ## ioClass/ioStar: `/` never matched
    x: int              ## ioSplit/ioJmp target
    y: int              ## ioSplit alternative

func newInst(op: InstOp): Inst =
  Inst(op: op, negated: false, exclSlash: false, x: 0, y: 0)

# ---------------------------------------------------------------------------
# Glob and Candidate
# ---------------------------------------------------------------------------

type
  Glob* = object
    ## A successfully parsed glob (the crate's `Glob`).
    glob*: string         ## the original pattern text
    options*: GlobOptions ## the options it was compiled under
    tokens*: seq[GlobToken]
    prog: seq[Inst]       ## full-path matcher program
    bprog: seq[Inst]      ## basename-only program (when it determines a match)
    hasBprog: bool

  Candidate* = object
    ## The crate's `Candidate`: a path plus the precomputed basename and
    ## extension used by the fast strategies.
    path*: string
    basename*: string
    ext*: string

func emptyGlob*(): Glob =
  ## A zero-token glob used to initialize compile targets.
  Glob(glob: "", options: initGlobOptions(), tokens: newSeq[GlobToken](),
    prog: newSeq[Inst](), bprog: newSeq[Inst](), hasBprog: false)

func newCandidate*(path: string): Candidate =
  ## The crate's `Candidate::new`: path plus `file_name`/`file_name_ext`
  ## (the basename is empty when the path is empty or ends in `..`; the
  ## extension includes the `.` and `.rs`-style dotted names count).
  var base = ""
  if path.len > 0:
    var lastSlash = -1
    var i = path.len - 1
    while i >= 0:
      if path[i] == '/':
        lastSlash = i
        break
      dec i
    var k = lastSlash + 1
    while k < path.len:
      base.add path[k]
      inc k
  if base == "..":
    base = ""
  var ext = ""
  if base.len > 0:
    var lastDot = -1
    var i = base.len - 1
    while i >= 0:
      if base[i] == '.':
        lastDot = i
        break
      dec i
    if lastDot >= 0:
      var k = lastDot
      while k < base.len:
        ext.add base[k]
        inc k
  Candidate(path: path, basename: base, ext: ext)

# ---------------------------------------------------------------------------
# Small char helpers (ASCII, like the crate's unix behavior)
# ---------------------------------------------------------------------------

func isLowerAscii(c: char): bool = c >= 'a' and c <= 'z'

func foldAscii(c: char): char =
  ## ASCII case flip; other bytes unchanged (the regex engine's `(?i)`
  ## without unicode only folds ASCII).
  if c >= 'a' and c <= 'z': char(int(c) - 32)
  elif c >= 'A' and c <= 'Z': char(int(c) + 32)
  else: c

func toLowerAsciiCh(c: char): char =
  if c >= 'A' and c <= 'Z': char(int(c) + 32) else: c

func charEqFold(a, b: char; ci: bool): bool =
  if not ci: a == b
  else: toLowerAsciiCh(a) == toLowerAsciiCh(b)

# ---------------------------------------------------------------------------
# Parser (the crate's `Parser` in glob.rs, ported statement for statement)
# ---------------------------------------------------------------------------

const MaxAlternatesDepth = 100 ## the crate's `MAX_ALTERNATES_DEPTH`

type
  ParserState = object
    pat: string
    pos: int                    # index of the next unread byte
    altStack: seq[int]          # where each open alternate began in `branches`
    branches: seq[seq[GlobToken]]
    foundUnclosed: bool
    opts: GlobOptions
    err: GlobErrorKind
    bad: bool

func newParser(pat: string; opts: GlobOptions): ParserState =
  result = ParserState(pat: pat, pos: 0, altStack: newSeq[int](),
    branches: newSeq[seq[GlobToken]](), foundUnclosed: false,
    opts: opts, err: geUnclosedClass, bad: false)
  result.branches.add newSeq[GlobToken]()

func pushTok(p: var ParserState; t: GlobToken): bool =
  if p.branches.len == 0:
    p.err = geUnopenedAlternates
    p.bad = true
    return false
  p.branches[p.branches.len - 1].add t
  true

func popTok(p: var ParserState; t: out GlobToken): bool =
  t = GlobToken(kind: gtkLiteral)
  if p.branches.len == 0 or p.branches[p.branches.len - 1].len == 0:
    p.err = geUnopenedAlternates
    p.bad = true
    return false
  t = p.branches[p.branches.len - 1].pop()
  true

func pushAlternate(p: var ParserState): bool =
  if p.altStack.len >= MaxAlternatesDepth:
    p.err = geTooManyNestedAlternates
    p.bad = true
    return false
  p.altStack.add p.branches.len
  p.branches.add newSeq[GlobToken]()
  true

func popAlternate(p: var ParserState): bool =
  if p.altStack.len == 0:
    p.err = geUnopenedAlternates
    p.bad = true
    return false
  let start = p.altStack.pop()
  var alts = newSeq[seq[GlobToken]]()
  var i = start
  while i < p.branches.len:
    alts.add p.branches[i]
    inc i
  var kept = newSeq[seq[GlobToken]]()
  var k = 0
  while k < start:
    kept.add p.branches[k]
    inc k
  p.branches = kept
  result = pushTok(p, GlobToken(kind: gtkAlternates, branches: alts))

func parseComma(p: var ParserState): bool =
  ## Outside an alternate group commas are literal; inside one they start a
  ## new branch (the crate's `parse_comma`).
  if p.altStack.len == 0:
    result = pushTok(p, GlobToken(kind: gtkLiteral, c: ','))
  else:
    p.branches.add newSeq[GlobToken]()
    result = true

func parseBackslash(p: var ParserState): bool =
  ## The crate's `parse_backslash`; on unix a lone `\` is a literal since it
  ## is not a path separator.
  if p.opts.backslashEscape:
    if p.pos >= p.pat.len:
      p.err = geDanglingEscape
      p.bad = true
      return false
    let c = p.pat[p.pos]
    inc p.pos
    result = pushTok(p, GlobToken(kind: gtkLiteral, c: c))
  else:
    result = pushTok(p, GlobToken(kind: gtkLiteral, c: '\\'))

func parseStar(p: var ParserState): bool =
  ## The crate's `parse_star`, including the `**` placement rules: a
  ## `**` at a component boundary is RecursivePrefix/Suffix/ZeroOrMore;
  ## anywhere else it degrades to two `ZeroOrMore` tokens. `p.pos` is just
  ## past the first `*`.
  let prevIsSep = p.pos >= 2 and p.pat[p.pos - 2] == '/'
  let prevIsComma = p.pos >= 2 and p.pat[p.pos - 2] == ','
  let prevIsBrace = p.pos >= 2 and p.pat[p.pos - 2] == '{'
  if not (p.pos < p.pat.len and p.pat[p.pos] == '*'):
    return pushTok(p, GlobToken(kind: gtkZeroOrMore))
  inc p.pos # consume the second `*`
  var have = false
  if p.branches.len > 0:
    have = p.branches[p.branches.len - 1].len > 0
  if not have:
    # empty branch: `**` (possibly with a following separator) is a prefix
    let peekNone = p.pos >= p.pat.len
    let peekSep = p.pos < p.pat.len and p.pat[p.pos] == '/'
    if not (peekNone or peekSep):
      if not pushTok(p, GlobToken(kind: gtkZeroOrMore)): return false
      return pushTok(p, GlobToken(kind: gtkZeroOrMore))
    if not pushTok(p, GlobToken(kind: gtkRecursivePrefix)): return false
    if p.pos < p.pat.len:
      inc p.pos # absorb the `/` of `**/`
    return true
  if not prevIsSep:
    if p.branches.len <= 1 or (not prevIsComma and not prevIsBrace):
      if not pushTok(p, GlobToken(kind: gtkZeroOrMore)): return false
      return pushTok(p, GlobToken(kind: gtkZeroOrMore))
  var isSuffix = false
  if p.pos >= p.pat.len:
    isSuffix = true
  elif (p.pat[p.pos] == ',' or p.pat[p.pos] == '}') and p.branches.len >= 2:
    isSuffix = true
  elif p.pos < p.pat.len and p.pat[p.pos] == '/':
    inc p.pos # consume the separator of `/**/`
    isSuffix = false
  else:
    if not pushTok(p, GlobToken(kind: gtkZeroOrMore)): return false
    return pushTok(p, GlobToken(kind: gtkZeroOrMore))
  var popped = GlobToken(kind: gtkLiteral)
  if not popTok(p, popped): return false
  case popped.kind
  of gtkRecursivePrefix:
    result = pushTok(p, GlobToken(kind: gtkRecursivePrefix))
  of gtkRecursiveSuffix:
    result = pushTok(p, GlobToken(kind: gtkRecursiveSuffix))
  else:
    if isSuffix:
      result = pushTok(p, GlobToken(kind: gtkRecursiveSuffix))
    else:
      result = pushTok(p, GlobToken(kind: gtkRecursiveZeroOrMore))

func addToLastRange(p: var ParserState; ranges: var seq[ClassRange];
                    add: char): bool =
  ## The crate's `add_to_last_range`: extend the last range; a reversed
  ## range is an `InvalidRange` error.
  let i = ranges.len - 1
  ranges[i].b = add
  if ranges[i].b < ranges[i].a:
    p.err = geInvalidRange
    p.bad = true
    return false
  true

func posixClassRanges(name: string; res: var seq[ClassRange]): bool =
  ## The crate's `posix_class_ranges`: ASCII-only definitions.
  res = newSeq[ClassRange]()
  if name == "alnum":
    res.add ClassRange(a: '0', b: '9')
    res.add ClassRange(a: 'A', b: 'Z')
    res.add ClassRange(a: 'a', b: 'z')
  elif name == "alpha":
    res.add ClassRange(a: 'A', b: 'Z')
    res.add ClassRange(a: 'a', b: 'z')
  elif name == "blank":
    res.add ClassRange(a: char(9), b: char(9))
    res.add ClassRange(a: ' ', b: ' ')
  elif name == "cntrl":
    res.add ClassRange(a: char(0), b: char(31))
    res.add ClassRange(a: char(127), b: char(127))
  elif name == "digit":
    res.add ClassRange(a: '0', b: '9')
  elif name == "graph":
    res.add ClassRange(a: '!', b: '~')
  elif name == "lower":
    res.add ClassRange(a: 'a', b: 'z')
  elif name == "print":
    res.add ClassRange(a: ' ', b: '~')
  elif name == "punct":
    res.add ClassRange(a: '!', b: '/')
    res.add ClassRange(a: ':', b: '@')
    res.add ClassRange(a: '[', b: '`')
    res.add ClassRange(a: '{', b: '~')
  elif name == "space":
    res.add ClassRange(a: char(9), b: char(13))
    res.add ClassRange(a: ' ', b: ' ')
  elif name == "upper":
    res.add ClassRange(a: 'A', b: 'Z')
  elif name == "xdigit":
    res.add ClassRange(a: '0', b: '9')
    res.add ClassRange(a: 'A', b: 'F')
    res.add ClassRange(a: 'a', b: 'f')
  else:
    return false
  true

func tryParsePosixClass(p: var ParserState; outRanges: var seq[ClassRange]): bool =
  ## The crate's `try_parse_posix_class`: called with `p.pos` just past a
  ## `[` whose next byte is `:`. On a syntactically valid but UNKNOWN class
  ## name the input is consumed but NOT restored (the crate's behavior); on
  ## invalid syntax the cursor is restored.
  let savedPos = p.pos
  if p.pos >= p.pat.len or p.pat[p.pos] != ':':
    p.pos = savedPos
    return false
  inc p.pos
  var name = ""
  while true:
    if p.pos >= p.pat.len:
      p.pos = savedPos
      return false
    let c = p.pat[p.pos]
    inc p.pos
    if c == ':' and p.pos < p.pat.len and p.pat[p.pos] == ']':
      inc p.pos # consume `]`
      if posixClassRanges(name, outRanges):
        return true
      return false
    if isLowerAscii(c) and name.len < 8:
      name.add c
    else:
      p.pos = savedPos
      return false

func parseClass(p: var ParserState): bool =
  ## The crate's `parse_class`: `[`, `[!...]`/`[^...]`, ranges, POSIX
  ## classes, and the `allow_unclosed_class` rollback to a literal `[`.
  let savedPos = p.pos
  var ranges = newSeq[ClassRange]()
  var negated = false
  if p.pos < p.pat.len and (p.pat[p.pos] == '!' or p.pat[p.pos] == '^'):
    negated = true
    inc p.pos
  var first = true
  var inRange = false
  var done = false
  while not done:
    if p.pos >= p.pat.len:
      if p.opts.allowUnclosedClass:
        p.pos = savedPos
        p.foundUnclosed = true
        return pushTok(p, GlobToken(kind: gtkLiteral, c: '['))
      p.err = geUnclosedClass
      p.bad = true
      return false
    let c = p.pat[p.pos]
    inc p.pos
    case c
    of ']':
      if first:
        ranges.add ClassRange(a: ']', b: ']')
      else:
        done = true
    of '-':
      if first:
        ranges.add ClassRange(a: '-', b: '-')
      elif inRange:
        if not addToLastRange(p, ranges, '-'): return false
        inRange = false
      else:
        inRange = true
    of '[':
      if not inRange and p.pos < p.pat.len and p.pat[p.pos] == ':':
        var clsRanges = newSeq[ClassRange]()
        if tryParsePosixClass(p, clsRanges):
          for i in 0 ..< clsRanges.len:
            ranges.add clsRanges[i]
          inRange = false
        else:
          ranges.add ClassRange(a: '[', b: '[')
          inRange = false
      else:
        if inRange:
          if not addToLastRange(p, ranges, c): return false
        else:
          ranges.add ClassRange(a: c, b: c)
        inRange = false
    else:
      if inRange:
        if not addToLastRange(p, ranges, c): return false
      else:
        ranges.add ClassRange(a: c, b: c)
      inRange = false
    first = false
  if inRange:
    ranges.add ClassRange(a: '-', b: '-')
  result = pushTok(p, GlobToken(kind: gtkClass, negated: negated, ranges: ranges))

func parseAll(p: var ParserState): bool =
  while p.pos < p.pat.len:
    let c = p.pat[p.pos]
    inc p.pos
    case c
    of '?':
      if not pushTok(p, GlobToken(kind: gtkAny)): return false
    of '*':
      if not parseStar(p): return false
    of '[':
      if not p.foundUnclosed:
        if not parseClass(p): return false
      else:
        if not pushTok(p, GlobToken(kind: gtkLiteral, c: '[')): return false
    of '{':
      if not pushAlternate(p): return false
    of '}':
      if not popAlternate(p): return false
    of ',':
      if not parseComma(p): return false
    of '\\':
      if not parseBackslash(p): return false
    else:
      if not pushTok(p, GlobToken(kind: gtkLiteral, c: c)): return false
  true

# ---------------------------------------------------------------------------
# Program compilation (mirrors `Tokens::to_regex_with` / `tokens_to_regex`)
# ---------------------------------------------------------------------------

func rendersEmpty(toks: seq[GlobToken]): bool =
  ## Whether a token sequence compiles to an empty regex string (only
  ## possible for alternations whose branches are all themselves empty).
  for i in 0 ..< toks.len:
    if toks[i].kind != gtkAlternates:
      return false
    for j in 0 ..< toks[i].branches.len:
      if not rendersEmpty(toks[i].branches[j]):
        return false
  true

func compileSeq(pr: var seq[Inst]; opts: GlobOptions; toks: seq[GlobToken]) =
  for i in 0 ..< toks.len:
    let t = toks[i]
    case t.kind
    of gtkLiteral:
      pr.add Inst(op: ioChar, c: t.c, negated: false, exclSlash: false,
        x: 0, y: 0)
    of gtkAny:
      # `?` -> `.` (or `[^/]` with literal_separator)
      pr.add Inst(op: ioClass, negated: true, ranges: newSeq[ClassRange](),
        exclSlash: opts.literalSeparator, x: 0, y: 0)
    of gtkZeroOrMore:
      # `*` -> `.*` (or `[^/]*` with literal_separator)
      pr.add Inst(op: ioStar, negated: false, ranges: newSeq[ClassRange](),
        exclSlash: opts.literalSeparator, x: 0, y: 0)
    of gtkRecursivePrefix:
      # `**/` -> `(?:/?|.*/)`: match nothing, or a prefix ending with `/`
      let s = pr.len
      pr.add newInst(ioSplit)
      pr[s].x = s + 1
      pr.add newInst(ioStar) # `.*`
      pr.add Inst(op: ioChar, c: '/', negated: false, exclSlash: false,
        x: 0, y: 0)
      pr.add newInst(ioJmp)
      let nxt = pr.len
      pr[s].y = nxt
      pr[pr.len - 1].x = nxt
    of gtkRecursiveSuffix:
      # `/**` -> `/.*`
      pr.add Inst(op: ioChar, c: '/', negated: false, exclSlash: false,
        x: 0, y: 0)
      pr.add newInst(ioStar)
    of gtkRecursiveZeroOrMore:
      # `/**/` -> `(?:/|/.*/)`: a `/`, or `/` + anything + `/`
      pr.add Inst(op: ioChar, c: '/', negated: false, exclSlash: false,
        x: 0, y: 0)
      let s = pr.len
      pr.add newInst(ioSplit)
      pr[s].x = s + 1
      pr.add newInst(ioStar)
      pr.add Inst(op: ioChar, c: '/', negated: false, exclSlash: false,
        x: 0, y: 0)
      pr.add newInst(ioJmp)
      let nxt = pr.len
      pr[s].y = nxt
      pr[pr.len - 1].x = nxt
    of gtkClass:
      pr.add Inst(op: ioClass, negated: t.negated, ranges: t.ranges,
        exclSlash: opts.literalSeparator, x: 0, y: 0)
    of gtkAlternates:
      compileAlternates(pr, opts, t)

func compileAlternates(pr: var seq[Inst]; opts: GlobOptions; t: GlobToken) =
  ## `{a,b}` -> `(?:a|b)`; branches that render to the empty regex are
  ## dropped unless `empty_alternates` is on (then the whole group matches
  ## nothing, exactly as the crate's `(?:)` elision).
  var kept = newSeq[int]()
  for j in 0 ..< t.branches.len:
    if opts.emptyAlternates or not rendersEmpty(t.branches[j]):
      kept.add j
  if kept.len == 0:
    return
  if kept.len == 1:
    compileSeq(pr, opts, t.branches[kept[0]])
    return
  var jmps = newSeq[int]()
  for k in 0 ..< kept.len - 1:
    let s = pr.len
    pr.add newInst(ioSplit)
    compileSeq(pr, opts, t.branches[kept[k]])
    let j = pr.len
    pr.add newInst(ioJmp)
    pr[s].x = s + 1
    pr[s].y = pr.len # the next alternative starts right after this Jmp
    jmps.add j
  compileSeq(pr, opts, t.branches[kept[kept.len - 1]])
  let theEnd = pr.len
  for i in 0 ..< jmps.len:
    pr[jmps[i]].x = theEnd

func compileProg(opts: GlobOptions; toks: seq[GlobToken]): seq[Inst] =
  ## Compile a token sequence to a program; the special case is the crate's:
  ## a lone `RecursivePrefix` (the glob `**`) compiles to `.*`, matching
  ## everything.
  result = newSeq[Inst]()
  if toks.len == 1 and toks[0].kind == gtkRecursivePrefix:
    result.add newInst(ioStar)
    result.add newInst(ioMatch)
  else:
    compileSeq(result, opts, toks)
    result.add newInst(ioMatch)

# ---------------------------------------------------------------------------
# Matcher (a backtracking VM over the program; memoized failing states so
# worst-case matching stays polynomial)
# ---------------------------------------------------------------------------

func classMatches(inst: Inst; c: char; ci: bool): bool =
  ## One class instruction against one byte: raw range membership (ASCII
  ## case-folded when requested), negation, and the `literal_separator`
  ## exclusion (the crate's range filtering / `[^/...]` behavior).
  var raw = false
  for i in 0 ..< inst.ranges.len:
    let r = inst.ranges[i]
    if c >= r.a and c <= r.b:
      raw = true
      break
    if ci:
      let f = foldAscii(c)
      if f >= r.a and f <= r.b:
        raw = true
        break
  var res = if inst.negated: not raw else: raw
  if inst.exclSlash and c == '/':
    res = false
  res

func matchProg(prog: seq[Inst]; opts: GlobOptions; s: string): bool =
  ## Run the anchored `^prog$` match over `s`.
  let n = s.len
  if prog.len == 0:
    return false
  var stack = newSeq[tuple[pc: int, sp: int]]()
  var seen = newSeq[bool](prog.len * (n + 1))
  var pc = 0
  var sp = 0
  while true:
    if seen[pc * (n + 1) + sp]:
      if stack.len == 0:
        return false
      let top = stack.pop()
      pc = top.pc
      sp = top.sp
      continue
    let inst = prog[pc]
    case inst.op
    of ioMatch:
      if sp == n:
        return true
    of ioChar:
      if sp < n and charEqFold(s[sp], inst.c, opts.caseInsensitive):
        inc pc
        inc sp
        continue
    of ioClass:
      if sp < n and classMatches(inst, s[sp], opts.caseInsensitive):
        inc pc
        inc sp
        continue
    of ioStar:
      if sp < n and (not inst.exclSlash or s[sp] != '/'):
        stack.add (pc + 1, sp) # backtrack point: star stops here
        inc sp                  # greedy: consume one more, loop
        continue
      inc pc
      continue
    of ioSplit:
      stack.add (inst.y, sp)
      pc = inst.x
      continue
    of ioJmp:
      pc = inst.x
      continue
    # instruction failed: mark the state and backtrack
    seen[pc * (n + 1) + sp] = true
    if stack.len == 0:
      return false
    let top = stack.pop()
    pc = top.pc
    sp = top.sp

func globsMatch*(g: Glob; path: string): bool =
  ## The crate's `GlobMatcher::is_match`: full anchored match of `path`.
  matchProg(g.prog, g.options, path)

func isMatch*(g: Glob; path: string): bool =
  ## Alias of `globsMatch` under the crate's method name.
  globsMatch(g, path)

# ---------------------------------------------------------------------------
# Strategy accessors (the crate's Glob::literal/ext/prefix/suffix/
# required_ext/basename_tokens/basename_literal/basename_regex)
# ---------------------------------------------------------------------------

func globLiteral*(g: Glob): string =
  ## The crate's `literal`: the whole pattern iff it is pure literals and
  ## matches the path exactly. Empty string = not available.
  if g.options.caseInsensitive:
    return ""
  var lit = ""
  var i = 0
  while i < g.tokens.len:
    if g.tokens[i].kind != gtkLiteral:
      return ""
    lit.add g.tokens[i].c
    inc i
  if lit == "":
    ""
  else:
    lit

func globExt*(g: Glob): string =
  ## The crate's `ext`: the pattern's extension iff having it is equivalent
  ## to a match (patterns like `**/*.rs`). Includes the leading `.`;
  ## empty string = not available.
  if g.options.caseInsensitive:
    return ""
  if g.tokens.len == 0:
    return ""
  var start = 0
  if g.tokens[0].kind == gtkRecursivePrefix:
    start = 1
  if start >= g.tokens.len:
    return ""
  if g.tokens[start].kind != gtkZeroOrMore:
    return ""
  if start == 0 and g.options.literalSeparator:
    return ""
  if start + 1 >= g.tokens.len:
    return ""
  if g.tokens[start + 1].kind != gtkLiteral or g.tokens[start + 1].c != '.':
    return ""
  var lit = "."
  var i = start + 2
  while i < g.tokens.len:
    if g.tokens[i].kind != gtkLiteral:
      return ""
    if g.tokens[i].c == '.' or g.tokens[i].c == '/':
      return ""
    lit.add g.tokens[i].c
    inc i
  if lit == ".":
    ""
  else:
    lit

func globRequiredExt*(g: Glob): string =
  ## The crate's `required_ext`: the pattern's trailing `.ext` when it is a
  ## necessary but not sufficient condition (used with a full match).
  if g.options.caseInsensitive:
    return ""
  var rev = ""
  var foundDot = false
  var i = g.tokens.len - 1
  while i >= 0:
    if g.tokens[i].kind != gtkLiteral:
      return ""
    if g.tokens[i].c == '/':
      return ""
    rev.add g.tokens[i].c
    if g.tokens[i].c == '.':
      foundDot = true
      break
    dec i
  if not foundDot:
    return ""
  var lit = ""
  var k = rev.len - 1
  while k >= 0:
    lit.add rev[k]
    dec k
  lit

func globPrefix*(g: Glob): string =
  ## The crate's `prefix`: a literal prefix whose match implies a pattern
  ## match (patterns like `/foo/*`). Empty string = not available.
  if g.options.caseInsensitive:
    return ""
  if g.tokens.len == 0:
    return ""
  var endi = g.tokens.len
  var needSep = false
  case g.tokens[g.tokens.len - 1].kind
  of gtkZeroOrMore:
    if g.options.literalSeparator:
      return ""
    endi = g.tokens.len - 1
  of gtkRecursiveSuffix:
    endi = g.tokens.len - 1
    needSep = true
  else:
    endi = g.tokens.len
  var lit = ""
  var i = 0
  while i < endi:
    if g.tokens[i].kind != gtkLiteral:
      return ""
    lit.add g.tokens[i].c
    inc i
  if needSep:
    lit.add '/'
  if lit == "":
    ""
  else:
    lit

func globSuffix*(g: Glob): tuple[suffix: string; entire: bool] =
  ## The crate's `suffix`: a literal suffix whose match implies a pattern
  ## match. `entire` means the suffix may also match the whole path minus
  ## its leading `/` (patterns like `**/foo/bar`). Empty suffix = not
  ## available.
  result = ("", false)
  if g.options.caseInsensitive:
    return result
  if g.tokens.len == 0:
    return result
  var lit = ""
  var start = 0
  var entire = false
  if g.tokens[0].kind == gtkRecursivePrefix:
    start = 1
    if g.tokens.len > 1 and g.tokens[1].kind == gtkLiteral:
      lit.add '/'
      entire = true
  if start >= g.tokens.len:
    return result
  if g.tokens[start].kind == gtkZeroOrMore:
    if g.options.literalSeparator:
      return result
    start = start + 1
  var i = start
  while i < g.tokens.len:
    if g.tokens[i].kind != gtkLiteral:
      return result
    lit.add g.tokens[i].c
    inc i
  if lit == "" or lit == "/":
    return result
  result = (lit, entire)

func basenameRange(toks: seq[GlobToken]; opts: GlobOptions;
                   lo, hiExcl: var int): bool =
  ## The crate's `basename_tokens`: the `**/<tokens>` slice when matching
  ## only the basename determines the whole match.
  if toks.len == 0:
    return false
  if toks[0].kind != gtkRecursivePrefix:
    return false
  if toks.len <= 1:
    return false
  for i in 1 ..< toks.len:
    let t = toks[i]
    case t.kind
    of gtkLiteral:
      if t.c == '/':
        return false
    of gtkAny, gtkZeroOrMore:
      if not opts.literalSeparator:
        return false
    of gtkRecursivePrefix, gtkRecursiveSuffix, gtkRecursiveZeroOrMore:
      return false
    of gtkClass:
      var containsSlash = false
      for j in 0 ..< t.ranges.len:
        if t.ranges[j].a <= '/' and '/' <= t.ranges[j].b:
          containsSlash = true
      if containsSlash != t.negated:
        return false
    of gtkAlternates:
      return false
  lo = 1
  hiExcl = toks.len
  true

func globBasenameLiteral*(g: Glob): string =
  ## The crate's `basename_literal`: the basename-matching literal for
  ## patterns like `**/foo`. Empty string = not available.
  if g.options.caseInsensitive:
    return ""
  var lo = 0
  var hi = 0
  if not basenameRange(g.tokens, g.options, lo, hi):
    return ""
  var lit = ""
  var i = lo
  while i < hi:
    if g.tokens[i].kind != gtkLiteral:
      return ""
    lit.add g.tokens[i].c
    inc i
  lit

# ---------------------------------------------------------------------------
# Strategies (the crate's `MatchStrategy` fast paths)
# ---------------------------------------------------------------------------

type
  GlobStrategy* = enum
    gsLiteral            ## whole path equals a literal
    gsBasenameLiteral    ## basename equals a literal
    gsExtension          ## extension equals `.ext`
    gsPrefix             ## path starts with a literal prefix
    gsSuffix             ## path ends with a literal suffix
    gsRequiredExtension  ## extension gate plus a full match
    gsBasenameRegex      ## full match on the basename only
    gsRegex              ## full match

func strategyOf*(g: Glob): GlobStrategy =
  ## The crate's `MatchStrategy::new` selection order.
  if globBasenameLiteral(g) != "":
    gsBasenameLiteral
  elif globLiteral(g) != "":
    gsLiteral
  elif globExt(g) != "":
    gsExtension
  elif globPrefix(g) != "":
    gsPrefix
  elif globSuffix(g).suffix != "":
    gsSuffix
  elif globRequiredExt(g) != "":
    gsRequiredExtension
  elif g.hasBprog:
    gsBasenameRegex
  else:
    gsRegex

func strStartsWith(h, n: string): bool =
  h.len >= n.len and (n.len == 0 or h[0 ..< n.len] == n)

func strEndsWith(h, n: string): bool =
  h.len >= n.len and (n.len == 0 or h[h.len - n.len ..< h.len] == n)

func dropFirst(s: string): string =
  if s.len <= 1:
    ""
  else:
    s[1 ..< s.len]

func basenameForRegex(c: Candidate): string =
  ## The crate's `basename_for_regex`: `..` for paths ending in `..` (their
  ## basename is empty but a regex can still match it).
  if c.basename.len == 0 and strEndsWith(c.path, ".."):
    ".."
  else:
    c.basename

func stratHit(g: Glob; c: Candidate): bool =
  ## Evaluate one glob through its selected fast path against a candidate
  ## (the crate's `GlobSetMatchStrategy` dispatch).
  case strategyOf(g)
  of gsLiteral:
    c.path == globLiteral(g)
  of gsBasenameLiteral:
    c.basename.len > 0 and c.basename == globBasenameLiteral(g)
  of gsExtension:
    c.ext.len > 0 and c.ext == globExt(g)
  of gsPrefix:
    strStartsWith(c.path, globPrefix(g))
  of gsSuffix:
    let su = globSuffix(g)
    if su.entire and c.path == dropFirst(su.suffix):
      true
    else:
      strEndsWith(c.path, su.suffix)
  of gsRequiredExtension:
    c.ext == globRequiredExt(g) and globsMatch(g, c.path)
  of gsBasenameRegex:
    matchProg(g.bprog, g.options, basenameForRegex(c))
  of gsRegex:
    globsMatch(g, c.path)

func strategicIsMatch*(g: Glob; path: string): bool =
  ## The crate's test-only `GlobStrategic::is_match`: evaluate the pattern
  ## through its selected fast path. Semantically identical to `globsMatch`
  ## (the crate runs both in its own tests to prove it).
  stratHit(g, newCandidate(path))

# ---------------------------------------------------------------------------
# Compilation entry points (the crate's `Glob::new` / `GlobBuilder::build`)
# ---------------------------------------------------------------------------

proc compileGlobWith*(pattern: string; options: GlobOptions;
                      g: out Glob; err: out GlobErrorKind): bool =
  ## The crate's `GlobBuilder::build`. Returns false for an invalid pattern
  ## with the crate's error kind in `err`; `g` is left empty on failure.
  g = emptyGlob()
  err = geUnclosedClass
  var p = newParser(pattern, options)
  if not parseAll(p):
    err = p.err
    return false
  if p.branches.len > 1:
    err = geUnclosedAlternates
    return false
  var toks = newSeq[GlobToken]()
  if p.branches.len == 1:
    for i in 0 ..< p.branches[0].len:
      toks.add p.branches[0][i]
  var res = emptyGlob()
  res.glob = pattern
  res.options = options
  res.tokens = toks
  res.prog = compileProg(options, toks)
  var lo = 0
  var hi = 0
  if basenameRange(toks, options, lo, hi):
    var btoks = newSeq[GlobToken]()
    var i = lo
    while i < hi:
      btoks.add toks[i]
      inc i
    res.bprog = compileProg(options, btoks)
    res.hasBprog = true
  g = res
  true

proc compileGlobErr*(pattern: string; g: out Glob; err: out GlobErrorKind): bool =
  ## `compileGlob` with the error kind; default options.
  compileGlobWith(pattern, initGlobOptions(), g, err)

proc compileGlob*(pattern: string; g: out Glob): bool =
  ## The crate's `Glob::new(pattern)` with default options: compile
  ## `pattern` into `g`; false = invalid pattern (see `GlobErrorKind`).
  var err = geUnclosedClass
  compileGlobErr(pattern, g, err)

# ---------------------------------------------------------------------------
# GlobSet (the crate's `GlobSet`/`GlobSetBuilder`)
# ---------------------------------------------------------------------------

type
  GlobSet* = object
    ## The crate's `GlobSet`: a group of globs matched together. Each glob
    ## keeps its own strategy; the set evaluates them in order, which is
    ## semantically identical to the crate's bucketed strategies (each glob
    ## lands in exactly one bucket there).
    pats*: seq[Glob]

func initGlobSet*(): GlobSet =
  ## The crate's `GlobSet::empty()` / `GlobSetBuilder::new()`.
  GlobSet(pats: newSeq[Glob]())

func addGlob*(gs: var GlobSet; g: Glob) =
  ## The crate's `GlobSetBuilder::add` with a pre-compiled `Glob` (options
  ## travel with the glob).
  gs.pats.add g

proc add*(gs: var GlobSet; pattern: string): bool =
  ## Compile `pattern` with default options and add it; false = invalid.
  var g = emptyGlob()
  if not compileGlob(pattern, g):
    return false
  gs.pats.add g
  true

func len*(gs: GlobSet): int =
  ## The crate's `GlobSet::len`: the number of globs in the set.
  gs.pats.len

func isEmpty*(gs: GlobSet): bool =
  ## The crate's `GlobSet::is_empty`: true when the set matches nothing.
  gs.pats.len == 0

func isMatch*(gs: GlobSet; path: string): bool =
  ## The crate's `GlobSet::is_match`: true when any glob matches `path`.
  if gs.pats.len == 0:
    return false
  let c = newCandidate(path)
  for i in 0 ..< gs.pats.len:
    if stratHit(gs.pats[i], c):
      return true
  false

func matches*(gs: GlobSet; path: string): seq[int] =
  ## The crate's `GlobSet::matches`: the indices (ascending) of every glob
  ## that matches `path`.
  result = newSeq[int]()
  if gs.pats.len == 0:
    return result
  let c = newCandidate(path)
  for i in 0 ..< gs.pats.len:
    if stratHit(gs.pats[i], c):
      result.add i

func matchesAll*(gs: GlobSet; path: string): bool =
  ## The crate's `GlobSet::matches_all`: true when every glob matches
  ## `path` (vacuously true for the empty set).
  let c = newCandidate(path)
  for i in 0 ..< gs.pats.len:
    if not stratHit(gs.pats[i], c):
      return false
  true

# ---------------------------------------------------------------------------
# escape (the crate's free function `escape`)
# ---------------------------------------------------------------------------

func globsetEscape*(s: string): string =
  ## The crate's `escape`: wrap the metacharacters `? * [ ] { }` in brackets
  ## so the result is a glob matching exactly `s`.
  result = ""
  for i in 0 ..< s.len:
    let c = s[i]
    case c
    of '?', '*', '[', ']', '{', '}':
      result.add '['
      result.add c
      result.add ']'
    else:
      result.add c

# ---------------------------------------------------------------------------
# Token dump (for inspecting compiled patterns; replaces the crate's
# Debug output of `Glob::tokens`)
# ---------------------------------------------------------------------------

func hex2(v: int): string =
  const hexdigits = "0123456789abcdef"
  result = ""
  result.add hexdigits[(v shr 4) and 0xF]
  result.add hexdigits[v and 0xF]

func dumpChar(c: char): string =
  if ord(c) >= 0x21 and ord(c) <= 0x7e:
    $c
  else:
    "\\x" & hex2(ord(c))

func dumpTokens*(toks: seq[GlobToken]): string =
  ## A compact, stable description of a token sequence (used by tests to
  ## check the parser's output structure).
  result = ""
  for i in 0 ..< toks.len:
    if i > 0:
      result.add " "
    let t = toks[i]
    case t.kind
    of gtkLiteral:
      result.add "lit:"
      result.add dumpChar(t.c)
    of gtkAny:
      result.add "any"
    of gtkZeroOrMore:
      result.add "zom"
    of gtkRecursivePrefix:
      result.add "rpre"
    of gtkRecursiveSuffix:
      result.add "rsuf"
    of gtkRecursiveZeroOrMore:
      result.add "rzom"
    of gtkClass:
      if t.negated:
        result.add "class!["
      else:
        result.add "class["
      for j in 0 ..< t.ranges.len:
        if j > 0:
          result.add " "
        if t.ranges[j].a == t.ranges[j].b:
          result.add dumpChar(t.ranges[j].a)
        else:
          result.add dumpChar(t.ranges[j].a)
          result.add "-"
          result.add dumpChar(t.ranges[j].b)
      result.add "]"
    of gtkAlternates:
      result.add "alts["
      for j in 0 ..< t.branches.len:
        if j > 0:
          result.add "|"
        result.add dumpTokens(t.branches[j])
      result.add "]"

func describeTokens*(g: Glob): string =
  ## `dumpTokens` over a compiled glob's tokens.
  dumpTokens(g.tokens)
