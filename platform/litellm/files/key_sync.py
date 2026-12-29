"""Creates or updates each agent's LiteLLM virtual key (phase 2 plan, T4).

The key values come from OpenBao (mounted files, one per agent); the alias, budget, rate
limit and allowed models come from values.yaml (agents.json). Idempotent: a key whose
settings already match is left alone (so a sync never moves its budget reset), a changed
one is updated, a missing one is created with that exact value.

Never puts a key in a URL (uvicorn's access log prints paths with their query string) and
never prints one: keys are looked up by alias, and only their SHA-256 (LiteLLM's token)
is compared.
"""
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

BASE = "http://litellm:4000"
MASTER = os.environ["LITELLM_MASTER_KEY"]
AGENTS = json.load(open("/etc/key-sync/agents.json"))
# The only API an agent's key may call (its subpaths too: count_tokens). Without it a key also
# reaches the provider's own API through the proxy, where "models" does not hold (lesson 0064).
# LiteLLM always lets a key read its own rows of /spend/logs too (the cost of a run, plan §5).
ROUTES = ["/v1/messages"]
SETTINGS = ("max_budget", "budget_duration", "rpm_limit", "models", "allowed_routes")
LISTS = ("models", "allowed_routes")  # compared without their order


def call(method, path, body=None):
    req = urllib.request.Request(
        BASE + path, method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Authorization": f"Bearer {MASTER}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return resp.status, json.load(resp)
    except urllib.error.HTTPError as e:
        return e.code, {}


for _ in range(60):  # the proxy may still be starting
    try:
        with urllib.request.urlopen(BASE + "/health/readiness", timeout=5) as r:
            if r.status == 200:
                break
    except Exception:
        pass
    time.sleep(5)
else:
    sys.exit("litellm not ready after 5 minutes")

failed = False
for agent in AGENTS:
    name = agent["name"]
    key = open(f"/etc/agent-keys/{name}").read().strip()
    token = hashlib.sha256(key.encode()).hexdigest()  # what LiteLLM stores
    want = {"max_budget": agent["maxBudget"], "budget_duration": agent["budgetDuration"],
            "rpm_limit": agent["rpmLimit"], "models": agent["models"],
            "allowed_routes": ROUTES}

    code, listing = call("GET", "/key/list?return_full_object=true&size=100&key_alias="
                         + urllib.parse.quote(name))
    if code != 200:
        print(f"{name}: FAILED to list keys (HTTP {code})")
        failed = True
        continue
    existing = [k for k in listing.get("keys", []) if isinstance(k, dict) and k.get("key_alias") == name]
    mine = next((k for k in existing if k.get("token") == token), None)

    # Keys with this alias but another value (for example, OpenBao recreated while
    # LiteLLM's database survived) are removed: only the value in OpenBao is valid.
    stale = [k["token"] for k in existing if k.get("token") != token]
    if stale:
        code, _ = call("POST", "/key/delete", {"keys": stale})
        print(f"{name}: removed {len(stale)} stale key(s) (HTTP {code})")
        failed |= code != 200

    if mine is None:
        code, _ = call("POST", "/key/generate", {"key": key, "key_alias": name, **want,
                                                 "metadata": {"managed_by": "kruzer-platform key-sync"}})
        action = "created"
    else:
        changed = {f: want[f] for f in SETTINGS
                   if (sorted(mine.get(f) or []) if f in LISTS else mine.get(f)) !=
                   (sorted(want[f]) if f in LISTS else want[f])}
        if not changed:
            print(f"{name}: unchanged")
            continue
        code, _ = call("POST", "/key/update", {"key": key, **changed})
        action = "updated " + ",".join(sorted(changed))
    ok = code == 200
    failed |= not ok
    print(f"{name}: {action if ok else 'FAILED (HTTP %d)' % code}"
          f" budget={agent['maxBudget']}/{agent['budgetDuration']} models={agent['models']}")
sys.exit(1 if failed else 0)
