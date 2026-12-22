from freefall.brain.loop import first_spoken_sentence, unspoken_tail


def test_first_spoken_sentence_waits_for_a_finished_clause():
    assert first_spoken_sentence('say "FixtureApp is open') == ""
    assert first_spoken_sentence('say "FixtureApp is open. Search is') == "FixtureApp is open."
    assert first_spoken_sentence('answer "The Search button is visible. OPTICAL') == "The Search button is visible."
    assert first_spoken_sentence('click 10 10\n') == ""


def test_unspoken_tail_keeps_only_what_was_not_said_yet():
    assert unspoken_tail("FixtureApp is open. Search is visible.", "FixtureApp is open.") == "Search is visible."
    assert unspoken_tail("FixtureApp is open.", "FixtureApp is open.") == ""
    assert unspoken_tail("Search is visible.", "") == "Search is visible."
