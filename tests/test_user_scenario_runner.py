from scripts.check_user_scenarios import evaluate
from scripts.user_scenarios import SCENARIOS


def test_acceptance_inventory_has_exactly_thirty_complete_definitions():
    assert [case.id for case in SCENARIOS] == [f"{number:02}" for number in range(1, 31)]
    assert all(case.command and case.variant and case.setup and case.expected for case in SCENARIOS)
    assert all(bool(case.group) == bool(case.evidence) for case in SCENARIOS)


def test_missing_check_is_blocked_and_negative_check_is_failed():
    case = SCENARIOS[1]
    assert evaluate(case, {"product": {"checks": {}}})["status"] == "blocked"
    failure = {"product": {"checks": {case.evidence[0]: False}}}
    assert evaluate(case, failure)["status"] == "failed"


def test_component_evidence_cannot_pass_whole_scenario():
    case = next(case for case in SCENARIOS if case.remaining)
    evidence = {case.group: {"checks": dict.fromkeys(case.evidence, True)}}
    assert evaluate(case, evidence)["status"] == "partial"


def test_scenario_with_no_driver_is_reported_as_pending():
    case = next(case for case in SCENARIOS if not case.group)
    assert evaluate(case, {})["status"] == "pending"
