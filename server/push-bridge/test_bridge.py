#!/usr/bin/env python3
"""Tests for bridge.py with a fake relay and a fake APNs sender. No network.
Run: python3 server/push-bridge/test_bridge.py"""
import asyncio
import json
import os
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import websockets  # noqa: E402
from aiohttp.test_utils import TestClient, TestServer  # noqa: E402

import bridge as B  # noqa: E402

KEY = "dc" * 32          # the KEY's pubkey
OTHER = "ab" * 32
TOK = "20ff43ed267737978f8071cccdfc9711b874e473ad105b39c2fdd205dae12dc7"
fails = 0


def ok(c, name):
    global fails
    print(("ok   " if c else "FAIL ") + name)
    if not c:
        fails += 1


def ev(i, kind=24133, p=KEY, size=None):
    content = "nip44-ciphertext" if size is None else "x" * size
    if kind == 21059 and size is None:
        content = "x" * 4500          # an offer-sized wrap
    return {"id": f"{i:064x}", "pubkey": "11" * 32, "created_at": int(time.time()), "kind": kind,
            "tags": [["p", p]], "content": content, "sig": "00" * 64}


async def main():
    reqs = []            # filters the fake relay was asked for
    clients = []

    async def relay(ws):
        clients.append(ws)
        async for raw in ws:
            m = json.loads(raw)
            if m[0] == "REQ":
                reqs.append(m[2])

    srv = await websockets.serve(relay, "127.0.0.1", 0)
    url = f"ws://127.0.0.1:{srv.sockets[0].getsockname()[1]}"

    pushes = []

    async def sender(token, env, pk, n, round_=0, events=None):
        pushes.append((token, env, pk, n, time.time(), round_, events))
        return 200, ""

    rings = []

    async def ringer(token, env, pk, ev):
        rings.append((token, pk, ev["id"]))
        return 200, ""

    d = tempfile.mkdtemp()
    store = B.Store(os.path.join(d, "devices.json"))
    br = B.Bridge(store, B.Pending(), sender, ringer)

    # register straight in the store (the HTTP route only allows wss://)
    store.add(KEY, TOK, "production", [url])
    br.sync()
    for _ in range(50):
        if reqs:
            break
        await asyncio.sleep(0.05)
    ok(reqs and reqs[0]["kinds"] == [24133, 21059] and reqs[0]["#p"] == [KEY], "subscribes for kind 24133 #p the KEY")

    ws = clients[0]
    await ws.send(json.dumps(["EVENT", "fvpush", ev(1)]))
    await ws.send(json.dumps(["EVENT", "fvpush", ev(1)]))            # duplicate
    await ws.send(json.dumps(["EVENT", "fvpush", ev(2, kind=1)]))    # not a request
    await ws.send(json.dumps(["EVENT", "fvpush", ev(3, p=OTHER)]))   # not our KEY
    await asyncio.sleep(0.3)
    ok([e["id"] for e in br.pending.get(KEY)] == [f"{1:064x}"], "keeps one request; drops duplicate, other kinds, other keys")
    ok(len(pushes) == 1 and pushes[0][:4] == (TOK, "production", KEY, 1), "one push to the phone with the waiting count")
    ok([e["id"] for e in pushes[0][6]] == [f"{1:064x}"], "the request rides in the push")
    big = [dict(ev(i), content="x" * 1200) for i in range(5)]
    fit = B.fit_events(big)
    ok(len(fit) == 2 and fit[-1]["id"] == big[-1]["id"], "only the newest requests that fit 4 KB ride along")

    # a burst: one trailing push after the gap, not one per request
    for i in range(10, 15):
        await ws.send(json.dumps(["EVENT", "fvpush", ev(i)]))
    await asyncio.sleep(1.5)
    ok(len(pushes) == 2 and pushes[1][3] == 6, "a burst of 5 gives one trailing push, counting 6 waiting")
    ok(pushes[1][4] - pushes[0][4] >= B.PUSH_GAP_S - 0.05, "pushes at least a second apart")

    # a second KEY on the same relay: resubscribes with both
    n0 = len(reqs)
    store.add(OTHER, "aa" * 32, "development", [url])
    br.sync()
    await asyncio.sleep(0.5)
    ok(len(reqs) > n0 and sorted(reqs[-1]["#p"]) == sorted([KEY, OTHER]), "resubscribes when a KEY registers")

    # expiry
    B.KEEP_S, keep = 0, B.KEEP_S
    ok(br.pending.get(KEY) == [], "requests expire")
    B.KEEP_S = keep

    # a dead token is dropped
    async def gone(token, env, pk, n, round_=0, events=None):
        return 410, "Unregistered"
    br.sender = gone
    br.last_push.clear()
    await ws.send(json.dumps(["EVENT", "fvpush", ev(99)]))
    await asyncio.sleep(0.3)
    ok(TOK not in store.reg.get(KEY, {}), "an unregistered phone is removed")
    br.sender = sender

    # HTTP
    client = TestClient(TestServer(B.make_app(br)))
    await client.start_server()
    r = await client.post("/push/register", json={"pubkey": "nothex", "token": TOK, "relays": [url]})
    ok(r.status == 400, "register: bad pubkey refused")
    r = await client.post("/push/register", json={"pubkey": KEY, "token": TOK, "relays": ["http://evil"]})
    ok(r.status == 400, "register: non-wss relay refused")
    r = await client.post("/push/register", json={"pubkey": KEY, "token": TOK, "env": "production",
                                                  "relays": ["wss://relay.favillakey.io", "wss://nos.lol"]})
    ok(r.status == 200 and TOK in store.reg[KEY], "register: ok")
    ok(json.load(open(os.path.join(d, "devices.json")))[KEY][TOK]["relays"] == ["wss://nos.lol", "wss://relay.favillakey.io"], "registration saved to disk")
    r = await client.get("/push/pending", params={"pubkey": KEY})
    evs = (await r.json())["events"]
    ok(r.status == 200 and [e["id"] for e in evs] == [f"{99:064x}"], "pending returns what is still waiting (the earlier ones expired above)")
    r = await client.get("/push/health")
    h = await r.json()
    ok(h["ok"] and h["requests"] >= 7, "health reports counts")
    # follow-up push: only for a registered phone, rounds 1..AGAIN_MAX, at most one per 10 s
    B.AGAIN_DELAY_S = 0
    n0 = len(pushes)
    r = await client.post("/push/again", json={"pubkey": KEY, "token": TOK, "round": 1})
    ok((await r.json())["ok"] is True, "again: accepted for a registered phone")
    await asyncio.sleep(0.2)
    ok(len(pushes) == n0 + 1 and pushes[-1][5] == 1, "again: one follow-up push, round 1")
    r = await client.post("/push/again", json={"pubkey": KEY, "token": TOK, "round": 2})
    ok((await r.json())["ok"] is False, "again: a second within 3 s is refused")
    r = await client.post("/push/again", json={"pubkey": KEY, "token": "ab" * 32, "round": 1})
    ok((await r.json())["ok"] is False, "again: an unknown phone gets nothing")
    r = await client.post("/push/again", json={"pubkey": KEY, "token": TOK, "round": 99})
    ok(r.status == 400, "again: round out of range refused")

    # path B: a phone asking on KEY nudges takes the request itself; no push
    B.LINK_GRACE_S = 0.3
    br.last_push.clear()
    store.add(KEY, TOK, "production", [url])
    br.sync()
    await asyncio.sleep(0.5)
    ws = clients[-1]
    await client.get("/push/pending", params={"pubkey": KEY, "via": "link"})
    n0 = len(pushes)
    await ws.send(json.dumps(["EVENT", "fvpush", ev(200)]))
    await asyncio.sleep(0.1)
    await client.get("/push/pending", params={"pubkey": KEY, "via": "link"})
    await asyncio.sleep(0.5)
    ok(len(pushes) == n0 and [e["id"] for e in br.pending.get(KEY)][-1] == f"{200:064x}", "linked phone took the request: no push")
    await ws.send(json.dumps(["EVENT", "fvpush", ev(201)]))
    await asyncio.sleep(0.6)
    ok(len(pushes) == n0 + 1, "linked phone didn't take it in time: pushed")

    # calls: a 21059 wrap rings the phone that registered a VoIP token, once per 20 s, not during a call
    ok(reqs[-1]["kinds"] == [24133, 21059], "calls: subscribed for 21059 too")
    r = await client.post("/push/register", json={"pubkey": KEY, "token": TOK, "env": "production",
                                                  "relays": ["wss://relay.favillakey.io"], "voip": "cd" * 32})
    store.reg[KEY][TOK]["relays"] = [url]; br.sync()
    ok(r.status == 200 and store.reg[KEY][TOK]["voip"] == "cd" * 32, "calls: VoIP token saved with the registration: " + str(r.status) + " " + str(store.reg.get(KEY, {}).get(TOK)))
    await asyncio.sleep(0.3)
    ws = clients[-1]
    await ws.send(json.dumps(["EVENT", "fvpush", ev(300, kind=21059)]))
    await ws.send(json.dumps(["EVENT", "fvpush", ev(301, kind=21059)]))
    await asyncio.sleep(0.3)
    ok(rings == [("cd" * 32, KEY, f"{300:064x}")], "calls: one ring per 20 s, to the VoIP token")
    ok(not [e for e in br.pending.get(KEY) if e["kind"] == 21059], "calls: wraps never enter the request queue")
    br.last_ring.clear()
    r = await client.post("/push/incall", json={"pubkey": KEY})
    await ws.send(json.dumps(["EVENT", "fvpush", ev(302, kind=21059)]))
    await asyncio.sleep(0.3)
    ok(len(rings) == 1, "calls: no ring while the app says it is in a call")
    r = await client.post("/push/incall", json={"pubkey": KEY, "live": False})
    await ws.send(json.dumps(["EVENT", "fvpush", ev(303, kind=21059)]))
    await asyncio.sleep(0.3)
    ok(len(rings) == 1, "calls: no ring in the quiet period after a call ends (the hang-up looks like a call)")
    br.call_over.clear()
    await ws.send(json.dumps(["EVENT", "fvpush", ev(304, kind=21059)]))
    await asyncio.sleep(0.3)
    ok(len(rings) == 2, "calls: rings again after the quiet period")
    await ws.send(json.dumps(["EVENT", "fvpush", ev(305, kind=21059, size=600)]))
    await asyncio.sleep(0.3)
    br.last_ring.clear()
    await ws.send(json.dumps(["EVENT", "fvpush", ev(306, kind=21059, size=600)]))
    await asyncio.sleep(0.3)
    ok(len(rings) == 2 and any(w["id"] == f"{306:064x}" for w in br.call_wraps[KEY]), "calls: a small wrap (hang-up, candidate) is kept but never rings")
    r = await client.get("/push/calls", params={"pubkey": KEY})
    ok(sorted(e["id"] for e in (await r.json())["events"]) == sorted(f"{i:064x}" for i in (300, 301, 302, 303, 304, 305, 306)), "calls: the wraps are kept for the phone to fetch")

    r = await client.post("/push/unregister", json={"pubkey": KEY, "token": TOK})
    ok(r.status == 200 and TOK not in store.reg.get(KEY, {}), "unregister")

    # limits (firmware issue #189): a count for each route, a refused call not counted, lists of keys
    r = await client.get("/push/health")
    ok((await r.json()).get("v") == 2, "health says which version runs")
    many = [f"{i:064x}" for i in range(1000, 1012)]
    for _ in range(4):                         # 12 keys asked four times over: 48 calls
        for k in many:
            r = await client.get("/push/pending", params={"pubkey": k})
    ok(r.status == 200, "limits: 48 pending calls in a minute are fine")
    r = await client.post("/push/register", json={"pubkey": many[0], "token": TOK, "relays": ["wss://relay.favillakey.io"]})
    ok(r.status == 200, "limits: pending calls do not use up register's count")
    r = await client.post("/push/register", json={"pubkeys": many, "token": TOK, "env": "production", "relays": ["wss://relay.favillakey.io"]})
    ok(r.status == 200 and (await r.json()).get("n") == 12 and all(TOK in store.reg.get(k, {}) for k in many), "register: twelve keys in one call")
    r = await client.post("/push/register", json={"pubkeys": many + ["nothex"], "token": TOK, "relays": ["wss://relay.favillakey.io"]})
    ok(r.status == 400, "register: one bad key in a list refuses the call")
    r = await client.post("/push/register", json={"pubkeys": [], "token": TOK, "relays": ["wss://relay.favillakey.io"]})
    ok(r.status == 400, "register: an empty list is refused")
    r = await client.post("/push/register", json={"pubkeys": [f"{i:064x}" for i in range(2000, 2065)], "token": TOK, "relays": ["wss://relay.favillakey.io"]})
    ok(r.status == 400, "register: more than 64 keys are refused")
    for k in many:
        store.reg[k][TOK]["relays"] = [url]
    br.sync()
    await asyncio.sleep(0.5)
    ws = clients[-1]
    await ws.send(json.dumps(["EVENT", "fvpush", ev(400, p=many[3])]))
    await ws.send(json.dumps(["EVENT", "fvpush", ev(401, p=many[7])]))
    await asyncio.sleep(0.3)
    r = await client.get("/push/pending", params={"pubkeys": ",".join(many)})
    ok(r.status == 200 and sorted(e["id"] for e in (await r.json())["events"]) == [f"{400:064x}", f"{401:064x}"], "pending: every key's requests in one call")
    r = await client.get("/push/pending", params={"pubkeys": "nothex"})
    ok(r.status == 400, "pending: a bad list is refused")
    B.LIMITS["register"], keep = 3, B.LIMITS["register"]
    codes = []
    for _ in range(6):
        r = await client.post("/push/register", json={"pubkey": many[1], "token": TOK, "relays": ["wss://relay.favillakey.io"]}, headers={"X-Real-IP": "10.9.9.9"})
        codes.append(r.status)
    ok(codes == [200, 200, 200, 429, 429, 429], "limits: over the count is refused: " + str(codes))
    r = await client.get("/push/pending", params={"pubkey": many[1]}, headers={"X-Real-IP": "10.9.9.9"})
    ok(r.status == 200, "limits: a refused register does not stop pending")
    B.LIMITS["register"] = 4
    r = await client.post("/push/register", json={"pubkey": many[1], "token": TOK, "relays": ["wss://relay.favillakey.io"]}, headers={"X-Real-IP": "10.9.9.9"})
    ok(r.status == 200, "limits: the three refused calls were not counted (with room for a fourth, the fourth is taken)")
    B.LIMITS["register"] = keep
    await client.close()

    for t in br.listeners.values():
        t.cancel()
    srv.close()
    print("ALL PASSED" if not fails else f"{fails} FAILED")
    return fails


if __name__ == "__main__":
    sys.exit(1 if asyncio.run(main()) else 0)
