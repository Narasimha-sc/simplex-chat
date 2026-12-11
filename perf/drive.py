import asyncio
import json
import random
import sys
import time

import websockets

PHASE_FILE = sys.argv[1]
N = int(sys.argv[2])
PIDS = sys.argv[3:]

random.seed(7)
EN = "the quick brown fox jumps over the lazy dog while we wait for the next train home tonight".split()
RU = "съешь же ещё этих мягких французских булок да выпей чаю пока мы ждём поезд домой".split()
EMOJI = ["🙂", "👍", "🎉", "❤️", "😂"]


def text():
    r = random.random()
    words = random.randint(1, 12) if r < 0.7 else random.randint(12, 90) if r < 0.95 else random.randint(300, 1200)
    lang = random.random()
    pool = EN if lang < 0.5 else RU if lang < 0.85 else EN + RU
    s = " ".join(random.choice(pool) for _ in range(words))
    if random.random() < 0.2:
        s += " " + random.choice(EMOJI)
    if random.random() < 0.1:
        s += " https://example.com/page?id=" + str(random.randint(1, 9999))
    if random.random() < 0.1:
        s = "*" + s + "*"
    return s


class Client:
    def __init__(self, name, port):
        self.name = name
        self.port = port
        self.n = 0
        self.events = []

    async def open(self):
        self.ws = await websockets.connect(f"ws://127.0.0.1:{self.port}", max_size=None)
        asyncio.create_task(self.reader())

    async def reader(self):
        async for m in self.ws:
            self.events.append(json.loads(m))

    async def cmd(self, c, timeout=60):
        self.n += 1
        corr = f"{self.name}{self.n}"
        start = len(self.events)
        await self.ws.send(json.dumps({"corrId": corr, "cmd": c}))
        t = time.time()
        while time.time() - t < timeout:
            for e in self.events[start:]:
                if e.get("corrId") == corr:
                    return e["resp"]
            await asyncio.sleep(0.02)
        raise RuntimeError(f"{self.name}: no response to {c[:60]}")

    async def wait_event(self, typ, timeout=120, since=0):
        t = time.time()
        while time.time() - t < timeout:
            for e in self.events[since:]:
                if e.get("resp", {}).get("type") == typ:
                    return e["resp"]
            await asyncio.sleep(0.1)
        raise RuntimeError(f"{self.name}: no {typ} event")

    def count(self, typ):
        return sum(1 for e in self.events if not e.get("corrId") and e.get("resp", {}).get("type") == typ)


def find(obj, key):
    if isinstance(obj, dict):
        if key in obj:
            return obj[key]
        for v in obj.values():
            r = find(v, key)
            if r is not None:
                return r
    if isinstance(obj, list):
        for v in obj:
            r = find(v, key)
            if r is not None:
                return r
    return None


def cpu_seconds(pid):
    fields = open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()
    return (int(fields[11]) + int(fields[12])) / 100.0


def phase(name):
    cpu = " ".join(f"{pid}:{cpu_seconds(pid):.2f}" for pid in PIDS)
    with open(PHASE_FILE, "a") as f:
        f.write(f"{name} {time.monotonic_ns()} {cpu}\n")
    print("PHASE", name, cpu, flush=True)


async def main():
    a, b = Client("alice", 5225), Client("bob", 5226)
    await a.open()
    await b.open()
    phase("connect")
    inv = await a.cmd("/c")
    link = find(inv, "connFullLink")
    if not link:
        raise RuntimeError("no invitation link: " + json.dumps(inv)[:400])
    await b.cmd(f"/c {link}")
    await a.wait_event("contactConnected")
    await b.wait_event("contactConnected")
    await asyncio.sleep(3)
    phase("messages")
    t0 = time.time()
    for i in range(N):
        sender, to = (a, "bob") if i % 2 == 0 else (b, "alice")
        await sender.cmd(f"@{to} {text()}")
    deadline = time.time() + 300
    while time.time() < deadline and (a.count("newChatItems") < N // 2 or b.count("newChatItems") < N // 2):
        await asyncio.sleep(0.5)
    print("messages sent", N, "received by alice", a.count("newChatItems"), "by bob", b.count("newChatItems"),
          "seconds", round(time.time() - t0, 1), flush=True)
    await asyncio.sleep(5)
    phase("done")


asyncio.run(main())
