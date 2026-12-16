"""Independent check for the isolated LiveProject output after source review."""
from itertools import product, groupby
from pathlib import Path
from random import Random
import runpy
import sys

target = Path(sys.argv[1]).resolve()
runpy.run_path(str(target), run_name="__main__")
compress = runpy.run_path(str(target))["compress_pages"]

def expected(raw):
    seq = sorted(set(raw))
    parts = []
    for _, group in groupby(enumerate(seq), key=lambda pair: pair[1] - pair[0]):
        entries = [index for _, index in group]
        parts.append(str(entries[0]) if len(entries) == 1 else f"{entries[0]}-{entries[-1]}")
    return ",".join(parts)

checks = 0
def verify(items):
    global checks
    raw = list(items)
    before = raw[:]
    assert compress(raw) == expected(before), raw
    assert raw == before, raw
    checks += 1

for n in range(6):
    for case in product(range(1, 7), repeat=n):
        verify(case)
rng = Random(20261217)
for _ in range(1000):
    verify(rng.choices(range(1, 60), k=rng.randrange(0, 120)))
verify([10**16, 10**16 - 1, 10**16 + 1, 1])
print(f"PASS · {checks} independent interval-output and input-immutability checks")
