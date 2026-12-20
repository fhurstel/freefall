"""Drive navigation recognizes whole requests only. No network or desktop."""

import asyncio

import pytest

from brain_host import as_brain_host
from freefall.mac_navigation import match
from test_instant import NoNetwork, ack, client, send, until


@pytest.mark.parametrize(
    ("request_text", "destination"),
    [
        (
            "Open up System Settings, find the Wi-Fi I'm connected to and circle my MAC address.",
            "Wi-Fi Address (circle)",
        ),
        (
            "Open System Settings and find the WiFi network I’m currently connected to, then circle my MAC address",
            "Wi-Fi Address (circle)",
        ),
        ("Find my current Wi-Fi network and highlight the MAC address", "Wi-Fi Address (circle)"),
        ("Open up a new tab, do like a simple search for the weather.", "https://www.google.com/search?q=the+weather"),
        ("Open a new tab and search for rock climbing", "https://www.google.com/search?q=rock+climbing"),
        ("Find the weather in Seattle.", "https://www.google.com/search?q=weather+in+Seattle"),
        ("Open up a new tab!", "New Browser Tab"),
        ("Open up my System Settings", "System Settings"),
        ("Open System Settings and then find Wi‑Fi", "Wi-Fi Settings"),
        ("Um can you open up uh system settings and then circle wifi?", "Wi-Fi Settings (circle)"),
        ("Circle the connected Wi-Fi network", "Wi-Fi Network (circle)"),
        (
            "Open System Settings to check Wi-Fi connection, find the MAC address, and circle the MAC address on screen.",
            "Wi-Fi Address (circle)",
        ),
    ],
)
def test_single_destination(request_text, destination):
    result = match(request_text)
    assert result and result.verified and result.kind == "open" and result.text == destination


@pytest.mark.parametrize(
    "text",
    [
        "Open System Settings, find the Wi-Fi I'm connected to and change my MAC address",
        "Find the Wi-Fi I'm connected to and circle my MAC address and disconnect",
        "open a new tab and send this",
        "open a new tab and search for rain then download the results",
        "find my emails",
        "open wifi and turn it off",
        "open wifi and forget this network",
        "search for salaries",
        "google my password",
        "open a new tab and search for x&url=bad",
        "open a new tab\nand search for weather",
        "open system settings and change my password",
    ],
)
def test_other_tasks_are_not_verified_opens(text):
    assert match(text) is None


@pytest.mark.parametrize("ok", [True, False])
def test_verified_open_runs_once_through_drive_gate(monkeypatch, ok):
    as_brain_host(monkeypatch, "macos")
    NoNetwork(monkeypatch)

    async def run():
        async with client("drive") as (ws, s):
            s.capabilities.add("mac.verified-open")
            s.platform = "macos"
            await send(ws, "input.text.append", text="Open System Settings and go to Wi-Fi.")
            assert (await until(ws, "computer.safety.finished"))["outcome"] == "allow"
            c = (await until(ws, "computer.commands"))["cmds"][0]
            assert c["verified_open"] and c["line"] == 'open "Wi-Fi Settings"'
            await ack(ws, c, ok=ok, error=None if ok else "Could not verify Wi-Fi")
            if ok:
                await until(ws, "task.updated", state="done")
            else:
                error = await until(ws, "error", code="instant")
                assert "Could not verify Wi-Fi" in error["message"]
            await asyncio.wait_for(s.job, 2)
            assert s.serial == 1

    asyncio.run(run())


def test_frozen_preview_waits_briefly_and_refuses_to_act(monkeypatch):
    from freefall.providers.fake import FakeProvider

    as_brain_host(monkeypatch, "macos")
    NoNetwork(monkeypatch)

    async def run():
        async with client("drive") as (_, s):
            s.capabilities.add("mac.verified-open")
            s.platform = "macos"
            b = s.brain(model=FakeProvider(script=['open "System Settings"']))
            monkeypatch.setattr(s.clock, "now", lambda: s.ring.newest().t + 14)

            async def expired(predicate, timeout, poll=None):
                assert timeout <= 2
                return None

            monkeypatch.setattr(s.ring, "wait_for", expired)
            assert "Screen updates stopped" in await b._wait_frames()
            assert not s.acted

    asyncio.run(run())


def test_already_frontmost_app_is_not_reopened_even_during_animation(monkeypatch):
    from freefall.providers.fake import FakeProvider
    from freefall.commands import parse_line

    as_brain_host(monkeypatch, "macos")
    NoNetwork(monkeypatch)

    async def run():
        async with client("drive") as (_, s):
            s.capabilities.add("mac.verified-open")
            s.platform = "macos"
            b = s.brain(model=FakeProvider(script=[]))
            s.state["frontmost_app"] = "System Settings"
            cmd = parse_line('open "System Settings"')
            assert not b._repeats(cmd)
            b._prev_actions, b._turn_actions = b._turn_actions, []
            assert b._repeats(cmd)
            s.state["frontmost_app"] = "Finder"
            b._turn_actions = []
            assert not b._repeats(cmd)

    asyncio.run(run())


@pytest.mark.parametrize("ok", [True, False])
def test_live_navigation_waits_for_client_and_deduplicates_within_turn(monkeypatch, ok):
    from freefall.live import LiveAgent, LiveEvent
    from freefall.live.fake import FakeLiveBackend

    as_brain_host(monkeypatch, "macos")
    NoNetwork(monkeypatch)

    async def run():
        async with client("drive", decider="local") as (ws, s):
            s.capabilities.add("mac.verified-open")
            s.platform = "macos"
            backend = FakeLiveBackend()
            backend.name = "test:transport"
            agent = s.live = LiveAgent(s, backend, None, None)
            await agent.start()
            try:
                assert "navigate" in backend.tools
                req = "Open System Settings, find the Wi-Fi I'm connected to and circle my MAC address"
                first = asyncio.create_task(agent.tool_navigate(req))
                assert (await until(ws, "computer.safety.finished"))["outcome"] == "allow"
                c = (await until(ws, "computer.commands"))["cmds"][0]
                assert not first.done()
                assert c["verified_open"] and c["line"] == 'open "Wi-Fi Address (circle)"'
                await ack(ws, c, ok=ok, error=None if ok else "Could not verify the address")
                result = await asyncio.wait_for(first, 2)
                assert result["ok"] is ok
                assert not (await agent.tool_navigate(req))["ok"]
                assert not (await agent.tool_act(["press cmd+t"]))["ok"]
                assert s.serial == 1 and not s.user_tasks
                await agent._on_event(LiveEvent("turn_complete"))
                second = asyncio.create_task(agent.tool_task("delegate", "open a new tab"))
                c = (await until(ws, "computer.commands"))["cmds"][0]
                assert c["verified_open"] and c["line"] == 'open "New Browser Tab"'
                await ack(ws, c)
                assert (await asyncio.wait_for(second, 2))["verified"]
                assert s.serial == 2
            finally:
                await agent.close()
                s.live = None

    asyncio.run(run())


def test_live_navigation_respects_mode_target_and_uncertain_answers(monkeypatch):
    from freefall.live import LiveAgent
    from freefall.live.fake import FakeLiveBackend
    from freefall.decide.local import LocalDecider

    as_brain_host(monkeypatch, "macos")
    NoNetwork(monkeypatch)

    async def run():
        async with client("drive") as (_, s):
            backend = FakeLiveBackend()
            agent = s.live = LiveAgent(s, backend, None, LocalDecider())
            s.platform = "macos"
            assert not agent.mac_navigation_enabled()
            s.capabilities.add("mac.verified-open")
            for mode, target in [("guide", None), ("dry-run", None), ("background", None), ("drive", "Safari")]:
                s.mode, s.target_app = mode, target
                assert not (await agent.tool_navigate("open a new tab"))["ok"]
            s.mode, s.target_app = "drive", None
            assert not (await agent.tool_navigate("change my Wi-Fi password"))["ok"]
            assert not (await agent.tool_navigate("open a new tab"))["ok"]  # scripted backend
            assert not (await agent.tool_check("Is the tab open?"))["ok"]
            assert not s.acted and s.serial == 0
            s.live = None

    asyncio.run(run())
