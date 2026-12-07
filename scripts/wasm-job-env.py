#!/usr/bin/env python3
"""Print the environment for an integer-native wasm32-wasi GHC build.

Reads the GHC checkout's own CI definition (.gitlab/jobs.yaml and
.gitlab-ci.yml), finds the x86_64-linux wasm release job that upstream uses to
produce ghc-wasm-meta's bindists, and changes only the bignum backend. Output
is KEY=VALUE lines suitable for $GITHUB_ENV or `docker run --env-file`.

Usage: wasm-job-env.py GHC_CHECKOUT
"""

import json
import re
import sys
from pathlib import Path

JOB_RE = re.compile(
    r"^x86_64-linux-alpine[0-9_]+-wasm-cross_wasm32-wasi-release\+host_fully_static\+text_simdutf$"
)


def main() -> None:
    root = Path(sys.argv[1])

    # jobs.yaml is JSON behind a one-line "generated file" comment.
    text = (root / ".gitlab/jobs.yaml").read_text()
    jobs = json.loads(text[text.index("{"):])
    names = [n for n in jobs if JOB_RE.match(n)]
    if len(names) != 1:
        sys.exit(f"expected exactly one upstream wasm job, found {names}")
    name = names[0]
    job = jobs[name]
    var = dict(job["variables"])

    ci = (root / ".gitlab-ci.yml").read_text()
    m = re.search(r"^\s+DOCKER_REV:\s*(\S+)", ci, re.M)
    if not m:
        sys.exit("DOCKER_REV not found in .gitlab-ci.yml")
    image = job["image"].replace("$DOCKER_REV", m.group(1))

    # The only intended differences from upstream.
    if var.get("BIGNUM_BACKEND") != "gmp":
        sys.exit(f"unexpected upstream BIGNUM_BACKEND: {var.get('BIGNUM_BACKEND')}")
    var["BIGNUM_BACKEND"] = "native"
    args = var["CONFIGURE_ARGS"].split()
    if "--with-intree-gmp" not in args:
        sys.exit("upstream CONFIGURE_ARGS lacks --with-intree-gmp; recheck the recipe")
    var["CONFIGURE_ARGS"] = " ".join(a for a in args if a != "--with-intree-gmp")
    # Same convention as upstream's own int_native wasm job.
    var["BIN_DIST_NAME"] = var["BIN_DIST_NAME"].replace("-wasm-cross_", "-wasm-int_native-cross_")
    var["TEST_ENV"] = var["BIN_DIST_NAME"].removeprefix("ghc-")

    out = {"UPSTREAM_JOB": name, "CI_IMAGE": image, **var}
    for k, v in out.items():
        if "\n" in v:
            sys.exit(f"multi-line value for {k}")
        print(f"{k}={v}")


if __name__ == "__main__":
    main()
