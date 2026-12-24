#!/usr/bin/env python3
"""Measure dropped Metal allocations against a baseline on the same checkpoint."""
import argparse
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import time
from urllib.error import HTTPError
from urllib.request import Request, urlopen


def probe(binary, args, name):
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        port = listener.getsockname()[1]
    base = f"http://127.0.0.1:{port}"

    def request(path, data=None):
        body = None if data is None else json.dumps(data).encode()
        return urlopen(Request(base + path, body, {"Content-Type": "application/json"}), timeout=35)

    def health():
        with request("/health") as response:
            return json.load(response)

    def wait_for(predicate, timeout):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                result = health()
                if predicate(result):
                    return result
            except OSError:
                pass
            if child.poll() is not None:
                raise RuntimeError(f"{name} exited with {child.returncode}")
            time.sleep(.25)
        raise RuntimeError(f"{name} did not reach expected health")

    def chat(prompt, tokens):
        started = time.monotonic()
        data = dict(model=args.model_dir.name, messages=[dict(role="user", content=prompt)],
                    temperature=0, max_tokens=tokens, stream=True, enable_thinking=False,
                    stream_options={"include_usage": True})
        output, first, usage = [], None, None
        with request("/v1/chat/completions", data) as response:
            for line in response:
                if not line.startswith(b"data: "):
                    continue
                if line.strip() == b"data: [DONE]":
                    break
                event = json.loads(line[6:])
                assert "error" not in event, event
                usage = event.get("usage") or usage
                for choice in event.get("choices", []):
                    chunk = choice.get("delta", {}).get("content")
                    if chunk:
                        first = first or time.monotonic()
                        output.append(chunk)
            else:
                raise RuntimeError("Incomplete stream")
        assert first and usage
        return "".join(output), first-started, usage["completion_tokens"] / max(.001, time.monotonic()-first)

    def swapouts():
        return int(re.search(r"Swapouts:\s*(\d+)", subprocess.check_output(["/usr/bin/vm_stat"], text=True))[1])

    swap_before = swapouts()
    assert subprocess.check_output(["/usr/sbin/sysctl", "-n", "kern.memorystatus_vm_pressure_level"], text=True).strip() == "1"
    flags = ["--dflash-dir", str(args.dflash_dir)] if args.dflash_dir else []
    with (args.out / f"{name}.log").open("x") as log:
        child = subprocess.Popen([binary, "--model-dir", str(args.model_dir), "--port", str(port),
                                  "--vision", "off", "--idle-unload-secs", "7",
                                  "--external-reserve-bytes", "0", *flags],
                                 env=dict(os.environ, MICROMLX_EXPERT_SLOTS="64"), stdout=log, stderr=subprocess.STDOUT)
        try:
            wait_for(lambda h: h["gpu_active_bytes"] > 0, 40)
            answer, _, _ = chat("What is 4 plus 5? Answer with just the number.", 32)
            assert answer.strip().rstrip(".") == "9", answer
            _, warm_ttft, rate = chat("List 180 numbered names of common plants. Start with 1.", 144)
            idle = wait_for(lambda h: h["gpu_active_bytes"] == 0, 18)
            footprint = subprocess.check_output(["/usr/bin/footprint", "-p", str(child.pid)], text=True)
            (args.out / f"{name}-footprint.txt").write_text(footprint)
            answer, recovery, _ = chat("What is 4 plus 5? Answer with just the number.", 32)
            assert answer.strip().rstrip(".") == "9", answer
            wait_for(lambda h: h["gpu_active_bytes"] > 0, 5)
            with request("/v1/memory/reservation", {"reserve_bytes": (1 << 64)-1}) as response:
                assert json.load(response)["reserve_bytes"] == (1 << 64)-1
            try:
                chat("Reply 9", 8)
            except HTTPError as error:
                assert error.code == 503 and error.headers.get("Retry-After"), error
            else:
                raise RuntimeError("Hard pressure admitted a request")
            with request("/v1/memory/reservation", {"reserve_bytes": 0}) as response:
                assert json.load(response)["reserve_bytes"] == 0
            answer, _, _ = chat("What is 4 plus 5? Answer with just the number.", 32)
            assert answer.strip().rstrip(".") == "9", answer
            return dict(idle_phys_bytes=idle["phys_footprint_bytes"], warm_ttft=warm_ttft,
                        tok_per_second=rate, reload_ttft=recovery, swapout_pages=swapouts()-swap_before)
        finally:
            child.terminate()
            try:
                child.wait(timeout=6)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model-dir", type=Path, required=True)
    parser.add_argument("--dflash-dir", type=Path)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("baseline")
    parser.add_argument("candidate")
    args = parser.parse_args()
    args.model_dir = args.model_dir.resolve(strict=True)
    if args.dflash_dir:
        args.dflash_dir = args.dflash_dir.resolve(strict=True)
        assert args.dflash_dir != args.model_dir
    args.out.mkdir()
    results = {name: probe(binary, args, name)
               for name, binary in (("baseline", args.baseline), ("candidate", args.candidate))}
    (args.out / "result.json").write_text(json.dumps(results, indent=2) + "\n")
    print(json.dumps(results))
    before, after = results.values()
    assert after["idle_phys_bytes"] < before["idle_phys_bytes"] * .75, results
    assert all(data["swapout_pages"] == 0 for data in results.values()), results


if __name__ == "__main__":
    main()
