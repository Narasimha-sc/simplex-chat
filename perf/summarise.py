import collections
import re
import sys

trace_file, phases_file = sys.argv[1], sys.argv[2]
plain_phases_file = sys.argv[3] if len(sys.argv) > 3 else None
names = {"start": "startup", "connect": "connect", "messages": "messages", "done": "after"}


def read_phases(path):
    out = []
    for line in open(path):
        parts = line.split()
        cpu = {p.split(":")[0]: float(p.split(":")[1]) for p in parts[2:]}
        out.append((parts[0], int(parts[1]), cpu))
    return out


phases = read_phases(phases_file)
line_re = re.compile(r"\s(\d+\.\d+): (mo|avx|sse): \(0x[0-9a-f]+\)(?: len=(\d+) cnt=(\d+))?")
calls = []
impl = collections.Counter()
for line in open(trace_file, errors="replace"):
    m = line_re.search(line)
    if not m:
        continue
    t = int(round(float(m.group(1)) * 1e9))
    if m.group(2) == "mo":
        calls.append((t, int(m.group(3)), int(m.group(4))))
    else:
        impl[m.group(2)] += 1
print(f"implementation calls: AVX-512 {impl['avx']}, SSE {impl['sse']}")


def phase_of(t):
    name = "before"
    for p, ts, _ in phases:
        if t >= ts:
            name = names.get(p, p)
    return name


by_phase = collections.defaultdict(list)
for t, ln, cnt in calls:
    by_phase[phase_of(t)].append((ln, cnt))

LENGTH = 1 << 62
print(f"total calls: {len(calls)}")
for name in ["before", "startup", "connect", "messages", "after"]:
    cs = by_phase.get(name, [])
    if not cs:
        continue
    hist = collections.Counter()
    for ln, _ in cs:
        hist[0 if ln == 0 else 1 << (ln - 1).bit_length()] += 1
    lengths = sum(1 for _, cnt in cs if cnt >= LENGTH)
    print(f"\n== {name}: {len(cs)} calls, {sum(ln for ln, _ in cs)} bytes passed, "
          f"{lengths} count all characters (T.length), {len(cs) - lengths} count up to n (take/drop/splitAt)")
    print("   bytes <=  calls")
    for b in sorted(hist):
        print(f"   {b:>9} {hist[b]:>7}")


def cpu_report(label, ph):
    for i in range(len(ph) - 1):
        p0, t0, c0 = ph[i]
        p1, t1, c1 = ph[i + 1]
        if c0 and c1:
            cpu = sum(c1[k] - c0.get(k, 0) for k in c1)
            print(f"{label}: CPU seconds of both clients, {names.get(p0, p0)} ({(t1 - t0) / 1e9:.1f} s wall): {cpu:.2f}")


print()
cpu_report("with probes", phases)
if plain_phases_file:
    cpu_report("without probes", read_phases(plain_phases_file))

with open("calls-all.txt", "w") as f:
    for _, ln, cnt in calls:
        f.write(f"{ln} {cnt}\n")
with open("calls-messages.txt", "w") as f:
    for ln, cnt in by_phase.get("messages", []):
        f.write(f"{ln} {cnt}\n")
