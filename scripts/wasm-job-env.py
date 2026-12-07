#!/usr/bin/env python3
"""Print the environment for an integer-native wasm32-wasi GHC build.

Reads the GHC checkout's own CI definition (.gitlab/jobs.yaml and
.gitlab-ci.yml), finds the x86_64-linux wasm release job that upstream uses to
produce ghc-wasm-meta's bindists, and changes only the bignum backend. Output
is KEY=VALUE lines suitable for $GITHUB_ENV or `docker run --env-file`.

Also writes the job's script lines that come before its ci.sh phases (e.g.
the Darwin config.sub refresh) to PRE_SCRIPT, and fails if the phases
themselves are not the ones build-wasm-bindist.sh runs.

Usage: wasm-job-env.py GHC_CHECKOUT SYSTEM PRE_SCRIPT
SYSTEM is x86_64-linux or aarch64-darwin.
"""

import json
import re
import sys
from pathlib import Path

JOB_RES = {
    "x86_64-linux": re.compile(
        r"^x86_64-linux-alpine[0-9_]+-wasm-cross_wasm32-wasi-release\+host_fully_static\+text_simdutf$"
    ),
    "aarch64-darwin": re.compile(r"^aarch64-darwin-cross_wasm32-wasi-release\+text_simdutf$"),
}
PHASES = [
    ".gitlab/ci.sh setup",
    ".gitlab/ci.sh configure",
    ".gitlab/ci.sh build_hadrian",
    ".gitlab/ci.sh test_hadrian",
]


def main() -> None:
    root = Path(sys.argv[1])
    job_re = JOB_RES[sys.argv[2]]
    pre_script = Path(sys.argv[3])

    # jobs.yaml is JSON behind a one-line "generated file" comment.
    text = (root / ".gitlab/jobs.yaml").read_text()
    jobs = json.loads(text[text.index("{"):])
    names = [n for n in jobs if job_re.match(n)]
    if len(names) != 1:
        sys.exit(f"expected exactly one upstream wasm job, found {names}")
    name = names[0]
    job = jobs[name]
    var = dict(job["variables"])

    ci = (root / ".gitlab-ci.yml").read_text()
    m = re.search(r"^\s+DOCKER_REV:\s*(\S+)", ci, re.M)
    if not m:
        sys.exit("DOCKER_REV not found in .gitlab-ci.yml")
    image = (job["image"] or "").replace("$DOCKER_REV", m.group(1))

    script = job["script"]
    if script[-len(PHASES):] != PHASES:
        sys.exit(f"unexpected job script phases: {script}")
    pre = script[: -len(PHASES)]
    pre_script.write_text("".join(line + "\n" for line in pre))

    # The only intended differences from upstream.
    if var.get("BIGNUM_BACKEND") != "gmp":
        sys.exit(f"unexpected upstream BIGNUM_BACKEND: {var.get('BIGNUM_BACKEND')}")
    var["BIGNUM_BACKEND"] = "native"
    args = var["CONFIGURE_ARGS"].split()
    if "--with-intree-gmp" not in args:
        sys.exit("upstream CONFIGURE_ARGS lacks --with-intree-gmp; recheck the recipe")
    var["CONFIGURE_ARGS"] = " ".join(a for a in args if a != "--with-intree-gmp")
    # Same convention as upstream's own int_native wasm job.
    var["BIN_DIST_NAME"] = var["BIN_DIST_NAME"].replace("-cross_wasm32", "-int_native-cross_wasm32")
    var["TEST_ENV"] = var["BIN_DIST_NAME"].removeprefix("ghc-")

    out = {"UPSTREAM_JOB": name, "CI_IMAGE": image, **var}
    for k, v in out.items():
        if "\n" in v:
            sys.exit(f"multi-line value for {k}")
        print(f"{k}={v}")


if __name__ == "__main__":
    main()
