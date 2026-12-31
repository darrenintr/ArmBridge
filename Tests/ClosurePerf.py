#!/usr/bin/env python3
"""Compare optimized HAO binaries using synthetic arm64e Swift closure literals."""

import argparse
import os
from pathlib import Path
import re
from statistics import median
from string import Template
import subprocess
from tempfile import TemporaryDirectory


DRIVER = Template(r"""
#include <inttypes.h>
#include <ptrauth.h>
#include <stdint.h>
#include <stdio.h>
#include <time.h>

typedef uint64_t (*closure_fn)(void);
$declarations
static void (*const makers[])(closure_fn *) = {
    $makers
};

int main(void)
{
    uint64_t checksum = 0;
    uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (unsigned i = 0; i < sizeof makers / sizeof makers[0]; i++) {
        closure_fn values[$slots];
        makers[i](values);
        for (unsigned j = 0; j < $slots; j++) {
            closure_fn value = ptrauth_sign_unauthenticated(
                ptrauth_strip(values[j], ptrauth_key_function_pointer),
                ptrauth_key_function_pointer, 0);
            checksum += value();
        }
    }
    uint64_t duration = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start;
    printf("checksum=%" PRIu64 " duration_ns=%" PRIu64 "\n", checksum, duration);
    return checksum != $checksum;
}
""")


def build_fixture(scratch, groups, slots):
    path = scratch / f"closure-{groups}x{slots}"
    asm = path.with_suffix(".s")
    driver = path.with_suffix(".c")
    makers = [f"make{group}" for group in range(groups)]
    code = [".text", ".subsections_via_symbols"]
    targets = [f"closure{index}" for index in range(groups * slots)]
    targets = [f"_$s11ClosurePerf{len(name)}{name}SiyF" for name in targets]

    # This is the address, discriminator, and signing sequence the JIT recognizes.
    for group, maker in enumerate(makers):
        code.extend((f".globl _{maker}", f"_{maker}:"))
        for slot in range(slots):
            target = targets[group * slots + slot]
            code.extend((f"adrp x9, {target}@PAGE", f"add x9, x9, {target}@PAGEOFF",
                         "mov x10, #12345", "pacia x9, x10", f"str x9, [x0, #{slot * 8}]"))
        code.append("ret")
    for result, target in enumerate(targets, 1):
        code.extend((f".globl {target}", f"{target}:", f"mov x0, #{result}", "ret"))

    asm.write_text("\n".join(code) + "\n")
    count = groups * slots
    driver.write_text(DRIVER.substitute(
        declarations="\n".join(f"void {maker}(closure_fn *out);" for maker in makers),
        makers=",\n    ".join(makers), slots=slots, checksum=count * (count + 1) // 2,
    ))
    subprocess.run(["xcrun", "clang", "-target", "arm64e-apple-macos26.0", "-O2",
                    asm, driver, "-o", path], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", path], check=True)
    return path


def run_fixture(engine, fixture, cache):
    result = subprocess.run([engine, "--stats", "--", fixture],
                            env=dict(os.environ, HAO_CACHE=str(cache)), text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
    fields = ("aot_blocks", "jit_blocks", "closure_entries", "wx_writes", "checksum", "duration_ns")
    stats = {name: int(value) for name, value in re.findall(r"\b(\w+)=(\d+)", result.stdout)}
    if result.returncode or any(name not in stats for name in fields):
        raise RuntimeError(f"{engine} exited {result.returncode}\n{result.stdout}")
    return {name: stats[name] for name in fields}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--pairs", type=int, default=8)
    parser.add_argument("--aot", action="store_true", help="generate and compare each engine's AOT cache")
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("--pairs must be positive")

    engines = (args.baseline.resolve(strict=True), args.candidate.resolve(strict=True))
    with TemporaryDirectory(prefix="armbridge-closure-", dir="/private/tmp") as work:
        scratch = Path(work)
        caches = (scratch / "baseline-cache", scratch / "candidate-cache")
        for cache in caches:
            cache.mkdir(mode=0o700)
        print("Mode  Shape    Patched  Baseline writes/ms    Candidate writes/ms", flush=True)
        for groups, slots in [(1000, 16), (256, 4), (1000, 1)]:
            fixture = build_fixture(scratch, groups, slots)
            if args.aot:
                for engine, cache in zip(engines, caches):
                    subprocess.run([engine, "--aot", "--cache", cache, "--", fixture], check=True)

            samples = ([], [])
            for pair in range(args.pairs):
                for index in (range(2) if pair % 2 == 0 else reversed(range(2))):
                    samples[index].append(run_fixture(engines[index], fixture, caches[index]))
                baseline, candidate = (runs[-1] for runs in samples)
                entries = baseline["closure_entries"]
                match_fields = ("aot_blocks", "jit_blocks", "closure_entries", "checksum")
                if not entries or any(baseline[field] != candidate[field] for field in match_fields):
                    raise RuntimeError(f"translation or checksum mismatch\n{baseline}\n{candidate}")
                if args.aot and (not baseline["aot_blocks"] or baseline["jit_blocks"]):
                    raise RuntimeError("fixture did not run entirely from AOT")
                if not args.aot and (baseline["aot_blocks"] or entries != groups * slots):
                    raise RuntimeError("JIT fixture did not patch all closure literals")

            results = [(median(row["wx_writes"] for row in runs),
                        median(row["duration_ns"] for row in runs) / 1e6) for runs in samples]
            (base_writes, base_ms), (candidate_writes, candidate_ms) = results
            mode = "AOT" if args.aot else "JIT"
            print(f"{mode:<5} {groups:>4}x{slots:<2} {entries:>7}  {base_writes:>8.0f} / {base_ms:>7.2f}"
                  f"      {candidate_writes:>8.0f} / {candidate_ms:>7.2f}", flush=True)


if __name__ == "__main__":
    main()
