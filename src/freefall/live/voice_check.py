"""Optional Gemini Live check using a fixed phrase and generated audio only."""

from __future__ import annotations

import asyncio
import contextlib
import json
import os
from array import array

from .gemini import GeminiLiveBackend

PHRASE = "The quick brown fox jumps over the lazy dog and then walks home before dinner."


async def check(backend, echo: bool) -> dict:
    # A simple reproducible speaker leak. No microphone, screen, tools, files or user data.
    reply = bytearray()
    text = ""

    async def simulate_input():
        while not reply:
            await asyncio.sleep(0.01)
        await asyncio.sleep(0.12)
        cursor = 0
        while True:
            block = reply[cursor : cursor + 1920]
            cursor += len(block)
            pcm = bytes(1920)
            if echo and block:
                pcm = array("h", (v // 4 for v in array("h", block))).tobytes().ljust(1920, b"\0")
            await backend.send_audio(pcm, 24000)
            await asyncio.sleep(0.04)

    result = "closed"
    worker = None
    try:
        async with asyncio.timeout(18):
            await backend.connect("Read only the supplied sentence verbatim, once. No commentary.", [])
            await backend.send_text("Read aloud exactly this sentence: " + PHRASE)
            worker = asyncio.create_task(simulate_input())
            async for event in backend.events():
                if event.kind == "audio_out":
                    reply.extend(event.audio)
                elif event.kind == "transcript_out":
                    text += event.text
                elif event.kind in ("turn_complete", "closed", "error", "interrupted"):
                    result = event.kind
                    break
    except TimeoutError:
        result = "timeout"
    except Exception:
        result = "connection_failed"
    finally:
        if worker:
            worker.cancel()
            with contextlib.suppress(asyncio.CancelledError, Exception):
                await worker
        with contextlib.suppress(Exception):
            await asyncio.wait_for(backend.close(), 2)
    return {
        "input": "echo" if echo else "silence",
        "outcome": result,
        "audio_seconds": round(len(reply) / 48000, 2),
        "transcript_words": len(text.split()),
        "reached_last_word": "dinner" in text.lower(),
    }


async def main():
    key = os.environ.pop("GEMINI_API_KEY", "")
    if not key:
        return 2
    for echo in (False, True):
        backend = GeminiLiveBackend("gemini-live-1", api_key=key)
        result = await check(backend, echo)
        print(json.dumps(result), flush=True)
        if result["outcome"] in ("connection_failed", "error", "timeout"):
            return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(asyncio.run(main()))
