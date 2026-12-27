#!/usr/bin/env python3
"""Rank live machine code in an Apple ld map, not archive or cache sizes.

    cargo rustc --config "$(scripts/cargo-remap-paths.sh)" --locked --profile headless \
        -p harness-engine --bin harness-engine -- -C link-arg=-Wl,-map,$PWD/target/engine.map
    python3 scripts/engine-link-map.py target/engine.map

Use the same HARNESS_FIREC as the build being compared. Fat LTO inlines and
merges functions; assign Rust symbols to their first demangled namespace and
native objects to their containing archive. This estimates attribution, not
removable bytes. Always compare final stripped binaries before and after.
"""
import collections
import re
import subprocess
import sys


def live_code(path):
    archives = {}
    start = end = None
    symbols = False
    with open(path, errors='replace') as lines:
        for line in lines:
            if line.startswith('# Dead Stripped'):
                break
            if line.startswith('# Symbols:'):
                symbols = True
                continue
            if not symbols:
                obj = re.match(r'\[\s*(\d+)\] .*/lib([\w_]+)(?:-[0-9a-f]+\.rlib|\.a)\(', line)
                if obj:
                    archives[int(obj[1])] = obj[2]
                if line.split()[2:] == ['__TEXT', '__text']:
                    start, size = (int(x, 16) for x in line.split()[:2])
                    end = start + size
                continue
            match = re.match(r'(0x\w+)\s+(0x\w+)\s+\[\s*(\d+)\]\s+(.+)', line)
            if match and start <= int(match[1], 16) < end:
                yield int(match[2], 16), archives.get(int(match[3])), match[4].removeprefix('_')


def rank(path):
    rows = list(live_code(path))
    if not rows:
        raise SystemExit('No live __TEXT,__text symbols in map')
    names = subprocess.check_output(['llvm-cxxfilt'], text=True,
                                    input=''.join(name + '\n' for _, _, name in rows)).splitlines()
    if len(names) != len(rows):
        raise SystemExit('Unexpected number of demangled symbols')
    counts = collections.Counter()
    for (size, archive, _), name in zip(rows, names):
        root = re.search(r'\b([a-zA-Z_]\w*)::', name)
        counts[archive or (root[1] if root else '[other]')] += size
    return counts


if __name__ == '__main__':
    counts = rank(sys.argv[1])
    total = sum(counts.values())
    print(f'{total:10d}  live code bytes')
    for name, size in counts.most_common():
        print(f'{size:10d}  {100 * size / total:5.1f}%  {name}')
