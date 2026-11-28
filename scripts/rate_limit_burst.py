"""Force the model service's requests-per-minute limit and print the 429 body.

Sends N parallel requests (default 70) through the gateway and counts status codes. Requests the
gateway blocks never reach Fireworks and cost nothing; the rest bill per token (about $0.02 for 70).

    UC_SCHEMA=main.fireworks_demo python3 scripts/rate_limit_burst.py [count]
"""
import os
import sys
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from _gateway import chat, host, service, token  # noqa: E402

N = int(sys.argv[1]) if len(sys.argv) > 1 else 70
h, t, model = host(), token(), service()

t0 = time.time()
with ThreadPoolExecutor(max_workers=10) as ex:
    results = list(ex.map(lambda _: chat(h, t, model, "hi", max_tokens=8, timeout=60), range(N)))
print(f"{N} requests in {time.time() - t0:.1f} s -> {dict(Counter(r[0] for r in results))}")
for status, ms, text in results:
    if status == 429:
        print(f"429 body ({ms} ms): {text}")
        break
else:
    print("no 429: the limit was not reached; rerun immediately or raise the count")
