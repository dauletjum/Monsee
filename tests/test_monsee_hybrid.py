"""Synthetic frames, in-memory GPT, no GUI or external model."""

import asyncio
import json
import uuid
from types import SimpleNamespace

import pytest

from monsee.brain import hybrid
from test_chatgpt_provider import MemoryTransport, fake_codex, note
from test_instant import ack, client, send, until


def abstract(route="complex"):
    return dict(route=route, goals=["locate", "compare"], objects=["message"], constraints=["latest"])


def local(task="Compare messages for SECRET"):
    return SimpleNamespace(
        task=task, hints=[], private_hints=[], _stopping=lambda: False, _repeat_streak=0, _recoveries=0
    )


def test_closed_boundaries():
    for invalid in [dict(abstract(), ocr="SECRET"), dict(abstract(), goals=["SECRET"]), dict(abstract(), objects=[7])]:
        with pytest.raises(ValueError):
            hybrid.Brief.parse(invalid, False)
    for route in ("ambiguous", "sensitive", "unknown"):
        assert hybrid.Brief.parse(abstract(route), True) is None
    for raw in ['{"strategy":["click 3 5"]}', '{"strategy":["sort"],"command":"send"}', "press return", "{}"]:
        with pytest.raises(ValueError):
            hybrid.local_strategy(raw)


def test_strategy_rpc_contains_no_local_data(monkeypatch):
    async def run():
        transport = MemoryTransport()

        async def answer(t):
            await t.from_codex.put(note("item/agentMessage/delta", delta='{"strategy":["filter","compare"]}'))
            await t.from_codex.put(note("turn/completed", turn={"status": "completed"}))

        peer = asyncio.create_task(fake_codex(transport, answer))
        advisor = hybrid.Advisor(argv=["codex", "app-server"], transport_factory=lambda argv, cwd: transport)
        monkeypatch.setattr(hybrid, "Advisor", lambda **kw: advisor)
        monkeypatch.setattr(hybrid.chatgpt, "find_codex", lambda: None)
        statuses = []

        async def status(value):
            statuses.append(value)

        async def classify(text):
            assert "SECRET" in text
            return abstract()

        monkeypatch.setattr(hybrid, "classify", classify)
        brain = local()
        brain.hints.append("SCREEN_SECRET")
        planner = hybrid.HybridPlanner(status)
        try:
            await planner.before_turn(brain, 1)
            await planner.before_turn(brain, 2)
            sent = json.dumps(transport.sent)
            assert "SECRET" not in sent and "image" not in sent
            turns = [m for m in transport.sent if m["method"] == "turn/start"]
            assert len(turns) == 1
            assert json.loads(turns[0]["params"]["input"][0]["text"]) == {
                "goals": ["locate", "compare"],
                "objects": ["message"],
                "constraints": ["latest"],
                "previous_strategy_failed": False,
            }
            assert hybrid.METHODS["compare"] in brain.private_hints[0]
            assert statuses == ["monsee.gpt", "monsee.applied"]
        finally:
            peer.cancel()

    asyncio.run(run())


@pytest.mark.parametrize("fail", [False, True])
@pytest.mark.parametrize("spoken", [False, True])
def test_real_wire_planner_receives_private_hint_or_falls_back(monkeypatch, spoken, fail):
    prompts, sent = [], []

    async def classify(text):
        return abstract()

    async def consult(brief):
        sent.append(brief.payload())
        if fail:
            raise TimeoutError()
        return hybrid.local_strategy('{"strategy":["compare"]}')

    class Planner:
        name = hybrid.MODEL
        timing = None

        async def stream(self, messages, **kw):
            prompts.append(messages[-1].content)
            yield 'done "ok"\n'

        async def warm(self):
            pass

    monkeypatch.setenv("MONSEE_LOCAL_APP", "1")
    monkeypatch.setattr(hybrid, "classify", classify)
    monkeypatch.setattr(hybrid, "consult", consult)
    monkeypatch.setattr("monsee.server.session.get_provider", lambda *a: Planner())

    async def run():
        async with client("drive", provider=hybrid.MODEL, decider="fake") as (ws, s):
            rid = str(uuid.uuid4())
            await send(
                ws, "input.text.append", text="Compare messages for SECRET", request_id=rid, hybrid=True, spoken=spoken
            )
            active = await until(ws, "task.updated", state="active")
            assert active["request_id"] == rid
            await until(ws, "computer.label.updated", detail="monsee.fallback" if fail else "monsee.applied")
            command = (await until(ws, "computer.commands"))["cmds"][0]
            assert command["line"].startswith("done")
            await ack(ws, command)
            final = await until(ws, "task.updated", state="done")
            assert final["request_id"] == rid
            await asyncio.wait_for(s.job, 3)
            assert not s.request_ids
            assert len(sent) == 1 and "SECRET" not in sent[0]
            assert (hybrid.METHODS["compare"] in prompts[0]) is not fail

    asyncio.run(run())


def test_private_and_cancel(monkeypatch):
    async def run():
        called = asyncio.Event()

        async def classify(text):
            return abstract()

        async def consult(brief):
            called.set()
            await asyncio.sleep(60)

        async def status(detail):
            pass

        monkeypatch.setattr(hybrid, "classify", classify)
        monkeypatch.setattr(hybrid, "consult", consult)
        await hybrid.HybridPlanner(status).before_turn(local("Сравни пароли"), 1)
        assert not called.is_set()
        brain = local()
        job = asyncio.create_task(hybrid.HybridPlanner(status).before_turn(brain, 1))
        await asyncio.wait_for(called.wait(), 1)
        job.cancel()
        with pytest.raises(asyncio.CancelledError):
            await job
        assert brain.hints == []

    asyncio.run(run())


def test_simple_request_only_escalates_on_retry(monkeypatch):
    async def run():
        calls = []

        async def classify(text):
            return abstract("local")

        async def consult(brief):
            calls.append(brief.retry)
            return hybrid.METHODS["alternate"]

        async def status(detail):
            pass

        monkeypatch.setattr(hybrid, "classify", classify)
        monkeypatch.setattr(hybrid, "consult", consult)
        brain = local()
        planner = hybrid.HybridPlanner(status)
        await planner.before_turn(brain, 1)
        assert calls == []
        brain._recoveries = 1
        await planner.before_turn(brain, 2)
        await planner.before_turn(brain, 3)
        assert calls == [True]

    asyncio.run(run())


def test_instant_repeated_ids(monkeypatch):
    async def run():
        async with client("dry-run") as (ws, s):
            for _ in range(100):
                rid = str(uuid.uuid4())
                await send(ws, "input.text.append", text="scroll down", request_id=rid)
                await ack(ws, (await until(ws, "computer.commands"))["cmds"][0])
                final = await until(ws, "task.updated", state="done")
                assert final["request_id"] == rid
                await asyncio.wait_for(s.job, 2)
                assert not s.request_ids

    asyncio.run(run())


def test_grounding_strips_invented_constraints_and_targets():
    data = dict(abstract(), constraints=["duplicates", "preserve_original", "latest"])
    grounded = hybrid.ground(data, "Сравни цены двух вариантов")
    assert grounded["objects"] == ["data", "item"]
    assert grounded["constraints"] == []
    assert hybrid.ground(data, "Compare latest messages")["constraints"] == ["latest"]
    assert hybrid.ground(data, "Открой почту и сравни вложения")["objects"] == ["message", "attachment"]


def test_wire_stop_while_waiting_for_gpt(monkeypatch):
    async def run():
        started = asyncio.Event()
        cancelled = asyncio.Event()

        async def classify(text):
            return abstract()

        async def consult(brief):
            started.set()
            try:
                await asyncio.sleep(60)
            finally:
                cancelled.set()

        monkeypatch.setenv("MONSEE_LOCAL_APP", "1")
        monkeypatch.setattr(hybrid, "classify", classify)
        monkeypatch.setattr(hybrid, "consult", consult)
        monkeypatch.setattr("monsee.server.session.get_provider", lambda *a: SimpleNamespace(name=hybrid.MODEL))
        async with client("drive", provider=hybrid.MODEL, decider="fake") as (ws, s):
            rid = str(uuid.uuid4())
            await send(ws, "input.text.append", text="Compare the messages", request_id=rid, hybrid=True)
            await asyncio.wait_for(started.wait(), 2)
            await send(ws, "computer.input.nack", scope="escape")
            await asyncio.wait_for(cancelled.wait(), 2)
            await until(ws, "task.updated", state="stopped", request_id=rid)
            assert not s.request_ids

    asyncio.run(run())


@pytest.mark.parametrize(
    "bad",
    [
        {"request_id": "x" * 1000},
        {"request_id": 12},
        {"hybrid": True},
        {"request_id": str(uuid.uuid4()), "hybrid": "yes"},
        {"request_id": str(uuid.uuid4()), "hybrid": True, "replay": True},
    ],
)
def test_invalid_routing_flags(bad):
    async def run():
        async with client("dry-run") as (_, session):
            with pytest.raises(ValueError):
                await session.receive(json.dumps({"type": "input.text.append", "data": dict(text="hello", **bad)}))

    asyncio.run(run())


@pytest.mark.parametrize("fail", [False, True])
def test_cloud_context_routes_a_screen_turn_on_the_wire(monkeypatch, fail):
    transport = MemoryTransport()

    async def classify(text):
        return abstract()

    async def answer(t):
        if not fail:
            await t.from_codex.put(note("item/agentMessage/delta", delta='done "from GPT"\n'))
        await t.from_codex.put(note("turn/completed", turn={"status": "completed"}))

    class Planner:
        name = hybrid.MODEL
        timing = None

        async def stream(self, messages, **kw):
            yield 'done "from Qwen"\n'

        async def warm(self):
            pass

    monkeypatch.setenv("MONSEE_LOCAL_APP", "1")
    monkeypatch.setattr(hybrid, "classify", classify)
    monkeypatch.setattr(hybrid.chatgpt, "find_codex", lambda: None)
    monkeypatch.setattr("monsee.server.session.get_provider", lambda *a: Planner())
    monkeypatch.setattr("monsee.server.dispatch.SessionBrain.frontmost_app", lambda self: "Safari")
    hybrid_advisor = hybrid.Advisor(argv=["codex", "app-server"], transport_factory=lambda argv, cwd: transport)
    monkeypatch.setattr(hybrid, "Advisor", lambda **kw: hybrid_advisor)

    async def run():
        peer = asyncio.create_task(fake_codex(transport, answer))
        try:
            async with client("drive", provider=hybrid.MODEL, decider="fake") as (ws, s):
                await send(ws, "input.text.append", text="Open the visible catalog",
                           request_id=str(uuid.uuid4()), hybrid=True, cloud_context=True, plan_open=True)
                await until(ws, "computer.label.updated", detail="monsee.gpt")
                await until(ws, "computer.label.updated", detail="monsee.fallback" if fail else "monsee.applied")
                command = (await until(ws, "computer.commands"))["cmds"][0]
                assert command["line"] == ('done "from Qwen"' if fail else 'done "from GPT"')
                await ack(ws, command)
                await asyncio.wait_for(s.job, 3)
                turns = [m for m in transport.sent if m["method"] == "turn/start"]
                assert len(turns) == 1
                image, task = turns[0]["params"]["input"]
                assert image["url"].startswith("data:image/jpeg;base64,")
                assert "Open the visible catalog" in task["text"]
        finally:
            peer.cancel()

    asyncio.run(run())


@pytest.mark.parametrize("spoken,goal", [(True, "Открой лекцию о звёздах"), (False, "open jazz concert")])
def test_unresolved_open_preserves_goal(monkeypatch, spoken, goal):
    prompts = []

    class Planner:
        name = hybrid.MODEL
        timing = None

        async def stream(self, messages, **kw):
            prompts.append(messages[-1].content)
            yield 'done "ok"\n'

        async def warm(self):
            pass

    monkeypatch.setattr("monsee.server.session.get_provider", lambda *a: Planner())

    async def run():
        async with client("dry-run", provider=hybrid.MODEL, decider="fake") as (ws, s):
            rid = str(uuid.uuid4())
            await send(ws, "input.text.append", text=goal, request_id=rid, spoken=spoken, plan_open=True)
            command = (await until(ws, "computer.commands"))["cmds"][0]
            assert command["line"].startswith("done")
            await ack(ws, command)
            final = await until(ws, "task.updated", state="done")
            assert final["request_id"] == rid
            await asyncio.wait_for(s.job, 3)
            assert len(prompts) == 1 and goal in prompts[0] and "whole user goal" in prompts[0]

    asyncio.run(run())
