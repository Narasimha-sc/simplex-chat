import collections
import re
import sys

samples_file, phases_file = sys.argv[1], sys.argv[2]
plain_phases_file = sys.argv[3] if len(sys.argv) > 3 else None
names = {"start": "startup", "connect": "connect", "messages": "messages", "done": "after"}
RANGES = {
    "measure_off_avx": (0x4A8B0F0, 0x4A8B280),
    "measure_off_sse": (0x4A8B280, 0x4A8B400),
    "_hs_text_measure_off": (0x4A8B400, 0x4A8B4A0),
}


def read_phases(path):
    out = []
    for line in open(path):
        parts = line.split()
        cpu = {p.split(":")[0]: float(p.split(":")[1]) for p in parts[2:]}
        out.append((parts[0], int(parts[1]), cpu))
    return out


phases = read_phases(phases_file)


def phase_of(t):
    name = "before"
    for p, ts, _ in phases:
        if t >= ts:
            name = names.get(p, p)
    return name


line_re = re.compile(r"^\s*(\d+)\s+(\d+\.\d+):\s+([0-9a-f]+)")
total = collections.Counter()
hits = collections.defaultdict(collections.Counter)
for line in open(samples_file, errors="replace"):
    m = line_re.match(line)
    if not m:
        continue
    ph = phase_of(int(round(float(m.group(2)) * 1e9)))
    ip = int(m.group(3), 16)
    total[ph] += 1
    for fn, (lo, hi) in RANGES.items():
        if lo <= ip < hi:
            hits[ph][fn] += 1

for ph in ["before", "startup", "connect", "messages", "after"]:
    if not total[ph]:
        continue
    inside = sum(hits[ph].values())
    detail = ", ".join(f"{fn} {n}" for fn, n in hits[ph].items()) or "none"
    print(f"{ph}: {total[ph]} samples, {inside} in measure_off code ({100.0 * inside / total[ph]:.4f}%): {detail}")


def cpu_report(label, ph):
    for i in range(len(ph) - 1):
        p0, t0, c0 = ph[i]
        p1, t1, c1 = ph[i + 1]
        if c0 and c1:
            cpu = sum(c1[k] - c0.get(k, 0) for k in c1)
            print(f"{label}: CPU seconds of both clients, {names.get(p0, p0)} ({(t1 - t0) / 1e9:.1f} s wall): {cpu:.2f}")


print()
cpu_report("with perf", phases)
if plain_phases_file:
    cpu_report("without perf", read_phases(plain_phases_file))
