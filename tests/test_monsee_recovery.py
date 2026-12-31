"""Real session and wire dispatch with deterministic planner and client acknowledgements."""

import asyncio
from dataclasses import replace

import pytest

from brain_host import as_brain_host
from test_background_recovery import planner
from test_server import client


@pytest.mark.parametrize(
    ("turns", "error", "expected", "reason"),
    [
        (
            [["click 10 10", 'type "never sent"'], ["click 32 32", 'done "opened"']],
            "off_target_window", ["click 10 10", "click 32 32", 'done "opened"'], None,
        ),
        (
            [['type "sample"'], ["click 32 32", 'done "opened"']],
            "ax_focus_failed", ['type "sample"', "click 32 32", 'done "opened"'], None,
        ),
        (
            [["click 10 10"], ["click  10  10"], ["click 32 32"]],
            "off_target_window", ["click 10 10"], "same action proposed again",
        ),
        (
            [["click 10 10"], ["click 20 20"], ["click 30 30"], ["click 40 40"]],
            "element_disabled", ["click 10 10", "click 20 20", "click 30 30"], "two alternate routes",
        ),
        (
            [['type "sample"'], ['type "sample"']],
            "no acknowledgement", ['type "sample"'], "action outcome is unknown",
        ),
        (
            [[f"click {x} {x}" for x in range(10, 20)]],
            None, [f"click {x} {x}" for x in range(10, 18)], "eight actions reached",
        ),
        (
            [["click 10 10"], ["click 32 32"]],
            "no fresh frame", ["click 10 10"], "no fresh frame after the refusal",
        ),
    ],
)
def test_bounded_drive_recovery(monkeypatch, turns, error, expected, reason):
    as_brain_host(monkeypatch, "macos")
    seen, sent = [], []
    planner(monkeypatch, turns, seen)

    async def run():
        async with client("drive", platform="macos", drive_consent=True, capabilities=["route_transcript"]) as (_, session):
            session.cfg.provider = "openrouter:test/planner"
            session.cfg.app_response_timeout_s = 0.01
            brain = session.brain(planning=True)
            assert brain.monsee_recovery

            async def request(key, kind, timeout, *, cmds):
                line = cmds[0]["line"]
                sent.append(line)
                if error and (len(sent) == 1 or error == "element_disabled"):
                    if error == "no acknowledgement":
                        return None
                    if error != "no fresh frame":
                        old = session.ring.newest()
                        asyncio.get_running_loop().call_later(
                            0.02, lambda: session.ring.push(replace(old, changed=False, t=session.clock.now()))
                        )
                    return {"ok": False, "error": "stale_target" if error == "no fresh frame" else error}
                old = session.ring.newest()
                session.ring.push(replace(old, changed=True, t=session.clock.now()))
                return {"ok": True}

            monkeypatch.setattr(session, "request", request)
            return await brain.run("Open the private messages panel and check the selected conversation")

    result = asyncio.run(run())
    assert sent == expected
    if reason:
        assert result.status == "stopped"
        assert reason in result.summary
    else:
        assert result.status == "done"
        assert f"Action refused before input ({error})" in seen[1][1]
