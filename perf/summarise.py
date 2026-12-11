import collections
import sys

calls_log, phases_file = sys.argv[1], sys.argv[2]

phases = []
for line in open(phases_file):
    parts = line.split()
    cpu = {p.split(":")[0]: float(p.split(":")[1]) for p in parts[2:]}
    phases.append((parts[0], int(parts[1]), cpu))
names = {"start": "startup", "connect": "connect", "messages": "messages", "done": "after"}

calls = []
for line in open(calls_log):
    parts = line.split()
    if len(parts) == 4 and all(p.isdigit() for p in parts):
        calls.append(tuple(int(p) for p in parts))
    elif line.startswith("@"):
        print(line.strip())


def phase_of(t):
    name = "before"
    for p, ts, _ in phases:
        if t >= ts:
            name = names.get(p, p)
    return name


by_phase = collections.defaultdict(list)
for t, ln, cnt, pid in calls:
    by_phase[phase_of(t)].append((ln, cnt, pid))

LENGTH = 1 << 62
print(f"total calls: {len(calls)}")
for name in ["before", "startup", "connect", "messages", "after"]:
    cs = by_phase.get(name, [])
    if not cs:
        continue
    hist = collections.Counter()
    for ln, cnt, pid in cs:
        b = 0 if ln == 0 else 1 << (ln - 1).bit_length()
        hist[b] += 1
    lengths = sum(1 for _, cnt, _ in cs if cnt >= LENGTH)
    print(f"\n== {name}: {len(cs)} calls, {sum(ln for ln, _, _ in cs)} bytes passed, "
          f"{lengths} T.length-style (count all), {len(cs) - lengths} take/drop-style; pids {sorted(set(p for _, _, p in cs))}")
    print("   bytes <=  calls")
    for b in sorted(hist):
        print(f"   {b:>9} {hist[b]:>7}")

for i in range(len(phases) - 1):
    p0, t0, c0 = phases[i]
    p1, t1, c1 = phases[i + 1]
    if c0 and c1:
        cpu = sum(c1[k] - c0.get(k, 0) for k in c1)
        print(f"\nCPU seconds of both clients, {names.get(p0, p0)} ({(t1 - t0) / 1e9:.1f} s wall): {cpu:.2f}")

with open("calls-all.txt", "w") as f:
    for _, ln, cnt, _ in calls:
        f.write(f"{ln} {cnt}\n")
with open("calls-messages.txt", "w") as f:
    for ln, cnt, _ in by_phase.get("messages", []):
        f.write(f"{ln} {cnt}\n")
