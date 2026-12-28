"""Stand-in for Ollama, so CI needs no model. Usage: mock_ollama.py PORT

Embeddings are zeros (nomic-embed-text's 768 dimensions): retrieval answers, but
its ranking means nothing. Chat repeats the prompt it was given, which shows what
Open WebUI and the filter really sent to the model.
"""
from __future__ import annotations

import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODELS = [{"name": n, "model": n} for n in ("nomic-embed-text:latest", "echo:latest")]
ZEROS = [0.0] * 768


def reply(path: str, request: dict) -> dict | None:
    if path == "/api/tags":
        return {"models": MODELS}
    if path == "/api/version":
        return {"version": "0.0.0"}
    if path == "/api/embeddings":
        return {"embedding": ZEROS}
    if path == "/api/embed":
        texts = request.get("input")
        return {"embeddings": [ZEROS] * (len(texts) if isinstance(texts, list) else 1)}
    if path == "/api/chat":
        prompt = "\n".join(m["content"] for m in request["messages"])
        return {
            "model": request["model"],
            "message": {"role": "assistant", "content": prompt},
            "done": True,
        }
    return None


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = reply(self.path, json.loads(self.rfile.read(length) or b"{}"))
        data = json.dumps(body).encode()
        self.send_response(404 if body is None else 200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    do_POST = do_GET


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", int(sys.argv[1])), Handler).serve_forever()
