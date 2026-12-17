#!/usr/bin/env python3
"""Prepare the shared audio and Last.fm sources for the serial Mojave worker.

Swift doesn't allow #if in the middle of a function signature. Keep one
implementation of the import transactions and matching rules. The Swift
sources select the appropriate I/O APIs using PODDROP_LEGACY. Here we strip
only the matching async effects and switch cancellation and actor isolation.
"""
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
out = root / ".build" / "legacy" / "audio"
out.mkdir(parents=True, exist_ok=True)


def synchronous(line):
    if line.lstrip().startswith("//"):
        return line
    if line == "actor CoverSearch {":
        return "final class CoverSearch {"
    line = line.replace(") async throws", ") throws")
    line = line.replace("try Task.checkCancellation()", "try LegacyCancellation.check()")
    line = line.replace("catch is CancellationError { throw CancellationError() }",
                        "catch let cancelled as LegacyCancelled { throw cancelled }")
    return re.sub(r"\bawait (?=(?:[\w.]+)?\()", "", line)


files = [root / "Sources" / (name + ".swift") for name in
         ("CoverSearch", "FLACOptions", "Import", "Repair", "LastFMAPI", "Scrobbling")]
if "--test" in sys.argv:
    files += [root / "Tests" / (name + ".swift") for name in ("LastFMAPITests", "ScrobblingTests",
                                                           "OldCatalogTests", "NanoSQLiteTests", "DeviceWriteTests")]

for file in files:
    source = file.read_text(encoding="utf-8")
    lowered = "\n".join(map(synchronous, source.splitlines())) + "\n"
    if file.name == "ScrobblingTests.swift":
        lowered = lowered.replace("private actor Mock {", "private final class Mock: @unchecked Sendable {")
    if file.name == "LastFMAPITests.swift":
        lowered = lowered.replace(") async {", ") {").replace("await ", "")
    path = out / file.name
    if not path.exists() or path.read_text(encoding="utf-8") != lowered:
        path.write_text(lowered, encoding="utf-8")
