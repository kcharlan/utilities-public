from helpers import model


def test_effort_and_tags(ml):
    r = ml.split_name("Alpha Test 1 (Max, Some Tag)")
    assert (r["family"], r["rung"], r["tags"], r["problem"]) == ("Alpha Test 1", "max", ["Some Tag"], None)


def test_effort_case_insensitive(ml):
    assert ml.split_name("Alpha Test 1 (XHIGH)")["rung"] == "xhigh"


def test_non_reasoning_is_lowest_rung(ml):
    r = ml.split_name("Alpha Test 1 (Non-reasoning)")
    assert r["rung"] == "non-reasoning" and r["tags"] == []


def test_reasoning_is_only_a_tag(ml):
    r = ml.split_name("Alpha Test 1 (Reasoning)")
    assert r["rung"] is None and r["tags"] == ["Reasoning"]


def test_no_parentheses(ml):
    r = ml.split_name("Alpha Test 1")
    assert (r["family"], r["rung"], r["tags"]) == ("Alpha Test 1", None, [])


def test_group_not_at_end(ml):
    r = ml.split_name("Alpha (x) Test")
    assert (r["family"], r["rung"], r["problem"]) == ("Alpha (x) Test", None, None)


def test_two_groups_unclassified(ml):
    r = ml.split_name("Alpha (Beta) Test (High)")
    assert (r["family"], r["rung"], r["problem"]) == ("Alpha (Beta) Test (High)", None, "more than one group")


def test_last_group_option(ml):
    r = ml.split_name("Example (Tag) (High)", last_group=True)
    assert (r["family"], r["rung"], r["problem"]) == ("Example (Tag)", "high", None)


def test_two_efforts_unclassified(ml):
    r = ml.split_name("Alpha Test 1 (High, Low)")
    assert (r["family"], r["rung"], r["problem"]) == ("Alpha Test 1 (High, Low)", None, "two effort words")


def test_classify_skips_unscored(ml):
    rows = ml.classify([model("Alpha Test 2"), model("Finance Test", scores={"finance": 42})])
    assert len(rows) == 1 and rows[0]["name"] == "Finance Test"
    assert rows[0]["scores"]["intelligence"] is None and rows[0]["cost"] is None


def test_classify_row_shape(ml):
    (row,) = ml.classify([model("Alpha Test 1 (High, Tag)", index=50, cost=2.5, total=9.0, release="2026-02-03", slug="s1")])
    assert row == {
        "id": "id-s1", "name": "Alpha Test 1 (High, Tag)", "maker": "Example Lab", "family": "Alpha Test 1",
        "family_key": '["Example Lab", "Alpha Test 1"]', "rung": "high", "tags": ["Tag"],
        "scores": {key: 50 if key == "intelligence" else None for key, *_ in ml.INDEXES},
        "cost": 2.5, "axes": {"cost": 2.5, "time": None}, "extras": {}, "total_cost": 9.0, "release_date": "2026-02-03", "problem": None,
    }


def test_first_answer_wait_is_read_or_none(ml):
    assert ml.classify([model("Invented", 1, wait=2.5)])[0]["axes"]["time"] == 2.5
    for value in (0, -1, None, "3", True, float("nan"), float("inf"), 10**400):
        item = model("Invented", 1)
        item["performance_v3"] = {"mean_time_to_first_answer_token_seconds": value}
        assert ml.classify([item])[0]["axes"]["time"] is None
    for block in ({}, None, []):
        item = model("Invented", 1)
        item["performance_v3"] = block
        assert ml.classify([item])[0]["axes"]["time"] is None
    del item["performance_v3"]
    assert ml.classify([item])[0]["axes"]["time"] is None


def test_cost_zero_and_null_are_none(ml):
    rows = ml.classify([model("A", 1, cost=0), model("B", 1, cost=None), model("C", 1, cost=1.5)])
    assert [r["cost"] for r in rows] == [None, None, 1.5]


def test_duplicate_rung_unclassified(ml):
    rows = ml.classify([model("Alpha Test 1 (High)", 1), model("Alpha Test 1 (High, Tag)", 2)])
    for row in rows:
        assert row["rung"] is None and row["family"] == row["name"] and row["problem"] == "duplicate rung"
        assert row["family_key"] == f'["Example Lab", "{row["name"]}"]'


def test_same_family_different_makers_do_not_collide(ml):
    rows = ml.classify([model("Alpha Test 1 (High)", 1), model("Alpha Test 1 (High)", 2, maker="Sample Works", slug="x")])
    assert [r["rung"] for r in rows] == ["high", "high"]
    assert rows[0]["family_key"] != rows[1]["family_key"]


def test_two_rungless_rows_are_not_duplicates(ml):
    rows = ml.classify([model("Alpha Test 1 (Reasoning)", 1), model("Alpha Test 1 (Tag)", 2)])
    assert [r["problem"] for r in rows] == [None, None]


def test_pipe_and_markup_in_names(ml):
    rows = ml.classify([model("C<b> (High)", 1, maker="A|B"), model("B|C<b> (High)", 2, maker="A", slug="y")])
    assert rows[0]["family_key"] != rows[1]["family_key"]
    assert [r["family"] for r in rows] == ["C<b>", "B|C<b>"]


def test_row_id_is_the_api_id_with_slug_for_rows_without_one(ml):
    with_id = model("Alpha Test 1", 1, slug="alpha", model_id="id-1")
    missing = model("Beta Test 1", 1, slug="beta")
    del missing["id"]
    empty = model("Gamma Test 1", 1, slug="gamma")
    empty["id"] = ""
    invalid = model("Delta Test 1", 1, slug="delta", model_id=7)
    rows = ml.classify([with_id, missing, empty, invalid])
    assert [row["id"] for row in rows] == ["id-1", "beta", "gamma", "delta"]
