#!/usr/bin/env python3
"""Collect the license and notice files of every Rust crate in docs/dependency-licenses.tsv.
Release machine only. Usage: collect-notices.py <out.txt> <patched-src-dir>[:<cargo flags>]...
Run with the pinned, patched ZeroStack checkout and pinned microMLX checkout (their crates must be fetched)."""
import hashlib, json, os, subprocess, sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
wanted = {}
for line in open(os.path.join(root, "docs/dependency-licenses.tsv")).read().splitlines()[1:]:
    name, ver, lic, _ = line.split("\t")
    wanted[(name, ver)] = lic
MIT_BODY = """Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE."""
BSD3_BODY = """Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.
3. Neither the name of the copyright holder nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE."""
found = {}
info = {}
for arg in sys.argv[2:]:
    src, _, features = arg.partition(":")   # "dir" or "dir:cargo feature flags"
    meta = json.loads(subprocess.check_output(
        ["cargo", "metadata", "--format-version", "1", "--locked", "--filter-platform", "aarch64-apple-darwin"]
        + features.split(), cwd=src))
    for p in meta["packages"]:
        key = (p["name"], p["version"])
        if key in wanted and key not in found:
            found[key] = os.path.dirname(p["manifest_path"])
            info[key] = p
missing = sorted(set(wanted) - set(found))
if missing:
    sys.exit("crates not found in the given checkouts: %s" % missing[:5])
texts = {}  # sha -> (text, [crates])
nofile = []
for (name, ver), d in sorted(found.items()):
    files = sorted(f for f in os.listdir(d) if f.upper().startswith(("LICENSE", "LICENCE", "COPYING", "NOTICE", "UNLICENSE", "COPYRIGHT"))
                   and os.path.isfile(os.path.join(d, f)))
    if not files:
        # The crate ships no license file: record its declared terms, authors and source.
        i = info[(name, ver)]
        lic = wanted[(name, ver)]
        who = ", ".join(a.split("<")[0].strip() for a in i.get("authors", [])) or "the %s authors" % name
        if "Apache-2.0" in lic:
            body = "Licensed under the Apache License, Version 2.0; the full text is in the metal-cpp Apache-2.0 license file of this bundle.\n"
        elif "MIT" in lic:
            body = "MIT License\n\nCopyright (c) %s\n\n%s\n" % (who, MIT_BODY)
        else:
            body = "Copyright (c) %s\n\n%s\n" % (who, BSD3_BODY)
        nofile.append("%s %s (%s), %s\n%s\n%s" % (name, ver, lic, i.get("repository") or "", "-" * 40, body))
    for f in files:
        t = open(os.path.join(d, f), encoding="utf-8", errors="replace").read().strip()
        texts.setdefault(hashlib.sha256(t.encode()).hexdigest(), (t, []))[1].append("%s %s" % (name, ver))
with open(sys.argv[1], "w") as out:
    out.write("Rust crates in the Mocal engine and agent binaries (ZeroStack and microMLX).\n"
              "Each text is printed once, followed by the crates that ship it.\n")
    for t, crates in sorted(texts.values(), key=lambda x: x[1][0]):
        out.write("\n" + "=" * 78 + "\nUsed by: " + ", ".join(crates) + "\n" + "=" * 78 + "\n" + t + "\n")
    if nofile:
        out.write("\n" + "=" * 78 + "\nCrates that ship no license file; declared license, authors and source:\n" + "=" * 78 + "\n")
        out.write("\n".join(nofile) + "\n")
print(len(found), "crates,", len(texts), "distinct texts,", len(nofile), "without a file")
