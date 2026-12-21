#!/usr/bin/env python3
"""
Local mock backend simulator for verifying ModelMemBar attribution & quick actions
without downloading large model weights.

Modes:
  1. llama-cpp : Binds 127.0.0.1:<port> exposing /v1/models, /props, /metrics (45.2 tok/s)
                 and holds an mmap'd dummy .gguf file in /tmp.
  2. ollama    : Binds 127.0.0.1:<port> (default 11434) exposing /api/ps and /api/generate
                 (supports keep_alive=0 unload testing!).
"""

import argparse
import http.server
import json
import mmap
import os
import signal
import sys
import tempfile

STATE = {
    "ollama_models": [
        {
            "name": "qwen3:32b",
            "model": "qwen3:32b",
            "size": 19800000000,
            "size_vram": 19800000000,
            "digest": "sha256:99887766554433221100aabbccddeeff00112233445566778899aabbccddeeff",
            "context_length": 32768,
            "details": {
                "format": "gguf",
                "family": "qwen3",
                "parameter_size": "32.8B",
                "quantization_level": "Q4_K_M",
            },
        }
    ]
}


class MockHandler(http.server.BaseHTTPRequestHandler):
    mode = "llama-cpp"
    model_path = ""

    def log_message(self, fmt, *args):
        sys.stderr.write(f"[mock-{self.mode}] {fmt % args}\n")

    def _send_json(self, payload, status=200):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _send_text(self, text, status=200):
        body = text.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.mode == "ollama" and self.path == "/api/ps":
            self._send_json({"models": STATE["ollama_models"]})
            return

        if self.mode == "llama-cpp":
            if self.path == "/v1/models":
                self._send_json(
                    {
                        "object": "list",
                        "data": [{"id": "Qwen3-14B-Instruct-Q4_K_M.gguf", "object": "model"}],
                    }
                )
                return
            if self.path == "/props":
                self._send_json(
                    {
                        "model_path": self.model_path,
                        "default_generation_settings": {"n_ctx": 16384},
                    }
                )
                return
            if self.path == "/metrics":
                self._send_text(
                    "# HELP llamacpp:predicted_tokens_seconds Generation speed\n"
                    "llamacpp:predicted_tokens_seconds 45.2\n"
                    "llamacpp:prompt_tokens_seconds 380.0\n"
                    "llamacpp:requests_processing 1\n"
                )
                return

        self.send_response(404)
        self.end_headers()

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length) if length > 0 else b"{}"
        if self.mode == "ollama" and self.path == "/api/generate":
            payload = json.loads(raw.decode("utf-8"))
            if payload.get("keep_alive") == 0:
                target = payload.get("model")
                STATE["ollama_models"] = [
                    m for m in STATE["ollama_models"] if m["name"] != target
                ]
                self.log_message("Unloaded model via keep_alive=0: %s", target)
            self._send_json({"done": True})
            return

        self.send_response(404)
        self.end_headers()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--mode", choices=["llama-cpp", "ollama"], default="llama-cpp")
    parser.add_argument("--port", type=int, default=None)
    parser.add_argument("--model", default=None, help="Optional extra --model flag for argv testing")
    args = parser.parse_args()

    port = args.port or (11434 if args.mode == "ollama" else 18080)
    tmp_file = None
    mapped = None

    if args.mode == "llama-cpp":
        tmp_path = os.path.join(tempfile.gettempdir(), "Qwen3-14B-Instruct-Q4_K_M.gguf")
        with open(tmp_path, "wb") as f:
            f.write(b"GGUF" + b"\x00" * (4 * 1024 * 1024 - 4))
        tmp_file = open(tmp_path, "rb")
        mapped = mmap.mmap(tmp_file.fileno(), 0, access=mmap.ACCESS_READ)
        MockHandler.model_path = tmp_path
        # Intentionally keep mmap active and close FD to verify PROC_PIDREGIONPATHINFO detection
        tmp_file.close()

    MockHandler.mode = args.mode
    server = http.server.ThreadingHTTPServer(("127.0.0.1", port), MockHandler)
    print(f"Mock {args.mode} running on http://127.0.0.1:{port} (PID {os.getpid()})", flush=True)

    def handle_sig(_signum, _frame):
        sys.exit(0)

    signal.signal(signal.SIGTERM, handle_sig)
    signal.signal(signal.SIGINT, handle_sig)

    try:
        server.serve_forever()
    finally:
        if mapped is not None:
            mapped.close()


if __name__ == "__main__":
    main()
