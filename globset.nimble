# Package

version       = "0.1.0"
author        = "Ghazali"
description   = "Nimony port of Rust's globset crate: Cross-platform single glob and glob set matching"
license       = "Unlicense OR MIT"
srcDir        = "src"

# Dependencies
# Compiler: Nimony 6.0.0 (commit a02d1c5c4). The `nim` bound is for Nimble itself.

requires "nim >= 2.0.0"
requires "https://github.com/NimCrates/glob >= 0.1.0"

# Tasks

import std/[os, strutils]

proc depDir(name: string): string =
  ## Looks in Atlas/CI `deps/`, a sibling checkout, then Nimble's package store.
  for d in ["deps" / name / "src", "deps" / name, ".." / name / "src"]:
    if fileExists(d / name & ".nim"): return d
  let (output, code) = gorgeEx("nimble path " & name)
  if code == 0:
    for line in output.splitLines:
      let p = line.strip
      if p.len > 0:
        for d in [p, p / "src"]:
          if fileExists(d / name & ".nim"): result = d
  if result.len == 0:
    quit "dependency " & name & " not found; run: nimble install -y --depsOnly"

proc pathFlags(): string =
  result = " -p:src"
  for name in ["glob"]:
    result.add " -p:" & quoteShell(depDir(name))

task typecheck, "Type-check the library with Nimony":
  exec "nimony check" & pathFlags() & " src/globset.nim"

task test, "Run test suite":
  exec "nimony c -r" & pathFlags() & " tests/test_globset.nim"

task docs, "Generate HTML documentation":
  exec "nimony doc --outdir:docs" & pathFlags() & " src/globset.nim"

task doctest, "Compile and run every nim block in README.md":
  mkDir "nimcache/readme"
  var inside = false
  var code = ""
  var n = 0
  for line in readFile("README.md").splitLines:
    let fence = line.strip(leading = false)
    if not inside and fence == "```nim":
      inside = true
      code = ""
    elif inside and fence == "```":
      inside = false
      inc n
      let file = "nimcache/readme/ex" & $n & ".nim"
      writeFile(file, code)
      exec "nimony c -r -f" & pathFlags() & " " & file
    elif inside:
      code.add line & "\n"
  echo "README examples passed: " & $n
