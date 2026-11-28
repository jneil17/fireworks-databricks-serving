"""Send chat requests to the Unity Gateway model service and print the answers.

    UC_SCHEMA=main.fireworks_demo python3 scripts/query_gateway.py ["What is 42 - 20?" ...]

Free to run apart from per-token billing at Fireworks (cents for a handful of questions).
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from _gateway import chat, host, service, token  # noqa: E402

h, t, model = host(), token(), service()
failed = False
for q in sys.argv[1:] or ["What is 42 - 20? Answer with just the number."]:
    status, ms, text = chat(h, t, model, q)
    print(f"Q: {q}\n{status} in {ms} ms: {text!r}\n", flush=True)
    failed |= status != 200
sys.exit(1 if failed else 0)
