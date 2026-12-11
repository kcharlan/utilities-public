from datetime import datetime, timedelta

import pytest

from helpers import model


def snap(models, version=5, fetched="2026-11-01T12:00:00+00:00"):
    return {"schema": 1, "fetched_at": fetched, "last_checked": fetched,
            "index_version": version, "rate_limit": {}, "models": models}


def test_diff_none_without_previous(ml):
    assert ml.diff_rows(None, snap([])) is None


def test_first_answer_wait_alone_is_not_a_change(ml):
    assert ml.diff_rows(snap([model("Invented", 5, 1, wait=2)]),
                        snap([model("Invented", 5, 1, wait=3)]))["changed"] == []


def test_first_answer_wait_is_left_out_of_reported_axes(ml):
    diff = ml.diff_rows(snap([model("Invented", 5, 1, wait=2)]),
                        snap([model("Invented", 5, 2, wait=3)]))
    assert diff["changed"][0]["axes"] == {"cost": [1, 2]}


def test_diff_added_removed_changed(ml):
    old = snap([model("Alpha Test 1 (high)", 50.04, 1.5), model("Beta Test 2", 30, 2.0),
                model("Gamma Test 3", 20, 1.0)])
    new = snap([model("Alpha Test 1 (high)", 51.26, 1.75), model("Gamma Test 3", 20, 1.0),
                model("Delta Test 4", 10, 0.5)], fetched="2026-11-02T12:00:00+00:00")
    diff = ml.diff_rows(old, new)
    assert diff["from"] == "2026-11-01T12:00:00+00:00" and diff["to"] == "2026-11-02T12:00:00+00:00"
    assert diff["version"] is None
    assert diff["added"] == ["Delta Test 4"] and diff["removed"] == ["Beta Test 2"]
    assert diff["changed"] == [{"id": "id-alpha-test-1--high-", "name": "Alpha Test 1 (high)",
                                "scores": {key: [50.04, 51.26] if key == "intelligence" else [None, None]
                                           for key, *_ in ml.INDEXES}, "axes": {"cost": [1.5, 1.75]}, "extras": {}}]


def test_domain_changes_and_disappearing_score(ml):
    old = snap([model("Example", 50, scores={"finance": 10})])
    for value in (11, None):
        new = snap([model("Example", 50, scores={"finance": value})])
        assert ml.diff_rows(old, new)["changed"][0]["scores"]["finance"] == [10, value]


def test_diff_ignores_unscored_and_identical(ml):
    old = snap([model("Alpha Test 1", 50, 1.0), model("Unscored One")])
    new = snap([model("Alpha Test 1", 50, 1.0), model("Unscored One"), model("Unscored Two")])
    diff = ml.diff_rows(old, new)
    assert diff["added"] == diff["removed"] == diff["changed"] == []


def test_diff_cost_appearing_counts_as_change(ml):
    diff = ml.diff_rows(snap([model("Alpha Test 1", 50)]), snap([model("Alpha Test 1", 50, 1.0)]))
    assert diff["changed"][0]["axes"]["cost"] == [None, 1.0]


def test_maxima_only_change(ml, tmp_path):
    old = {**snap([]), "index_maxima": {"intelligence": 100}}
    new = {**snap([]), "index_maxima": {"intelligence": 120}}
    diff = ml.diff_rows(old, new)
    assert diff["maxima"] == {"intelligence": [100, 120]}
    assert ml._shows_a_change(diff)
    path = tmp_path / "old.json.gz"
    ml._write_snapshot(path, old)
    assert ml._last_real_change([path], new) == old
    entry = ml.build_payload({"aa": (new, old)}, {"max_age_hours": 12})["sources"]["aa"]
    assert entry["changes"]["maxima"] == {"intelligence": [100, 120]}
    assert entry["indexes"][0]["max"] == 120


def test_displayed_extras_only_change(ml, monkeypatch, tmp_path):
    spec = {**ml.SOURCE_SPECS["aa"], "extras": [{"key": "grade", "label": "Grade", "kind": "text", "path": "extras.grade"},
                                               {"key": "tested", "label": "Tested", "kind": "text", "path": "extras.tested"},
                                               {"key": "framework", "label": "Framework", "kind": "number", "path": "scores.framework"}],
            "classify": lambda models: models}
    monkeypatch.setitem(ml.SOURCE_SPECS, "aicd", spec)
    base = {"id": "synthetic", "name": "Synthetic", "scores": {"intelligence": 5}, "axes": {"cost": 1}, "extras": {"grade": "A"}}
    old = snap([base])
    new = snap([{**base, "extras": {"grade": "B"}}], fetched="2026-11-02T12:00:00+00:00")
    diff = ml.diff_rows(old, new, "aicd")
    assert diff["changed"][0]["extras"] == {"extras.grade": ["A", "B"]}
    assert ml._shows_a_change(diff)
    older = tmp_path / "old.json.gz"
    ml._write_snapshot(older, old)
    assert ml._last_real_change([older], new, "aicd") == old
    payload = ml.build_payload({"aicd": (new, old)}, {"max_age_hours": 12})
    assert payload["sources"]["aicd"]["changes"] == diff
    tested_only = {**old, "models": [{**base, "extras": {"grade": "A", "tested": "synthetic"}}]}
    assert not ml._shows_a_change(ml.diff_rows(old, tested_only, "aicd"))
    score_extra = {**old, "models": [{**base, "scores": {"intelligence": 5, "framework": 7}}]}
    assert ml.diff_rows(old, score_extra, "aicd")["changed"][0]["extras"] == {"scores.framework": [None, 7]}


def test_diff_version_change(ml):
    diff = ml.diff_rows(snap([], version=5), snap([], version=6))
    assert diff["version"] == [5, 6]


def test_diff_follows_id_when_a_new_version_takes_the_slug(ml):
    old = snap([model("Alpha Test 1", 50, 1.0, slug="alpha-test-1", model_id="id-first")])
    new = snap([model("Alpha Test 1 0101", 50, 1.0, slug="alpha-test-1-0101", model_id="id-first"),
                model("Alpha Test 1", 60, 2.0, slug="alpha-test-1", model_id="id-second")])
    diff = ml.diff_rows(old, new)
    assert diff["added"] == ["Alpha Test 1"]
    assert diff["removed"] == [] and diff["changed"] == []


def test_diff_reports_a_change_across_a_slug_rename(ml):
    old = snap([model("Beta Test 2", 30, 2.0, slug="beta-test-2-0101", model_id="id-beta")])
    new = snap([model("Beta Test 2", 31, 2.0, slug="beta-test-2", model_id="id-beta")])
    diff = ml.diff_rows(old, new)
    assert diff["added"] == [] and diff["removed"] == []
    assert [(item["id"], item["scores"]["intelligence"]) for item in diff["changed"]] == [("id-beta", [30, 31])]


def test_slug_only_change_keeps_the_last_real_change(ml, tmp_path):
    item = model("Gamma Test 3", 20, 1.0, slug="gamma-test-3", model_id="id-gamma")
    older = snap([model("Gamma Test 3", 19, 1.0, slug="gamma-test-3", model_id="id-gamma")])
    previous = snap([item], fetched="2026-11-02T12:00:00+00:00")
    current = snap([{**item, "slug": "gamma-test-3-0101"}], fetched="2026-11-03T12:00:00+00:00")
    previous_path = tmp_path / "previous.json.gz"
    older_path = tmp_path / "older.json.gz"
    ml._write_snapshot(previous_path, previous)
    ml._write_snapshot(older_path, older)
    assert ml._last_real_change([previous_path, older_path], current) == older


def test_name_only_change_is_omitted(ml):
    item = model("Invented Name", 50, 1)
    old = snap([item])
    new = snap([{**item, "name": "Invented Renamed"}], fetched="2026-11-02T12:00:00+00:00")
    assert not ml._shows_a_change(ml.diff_rows(old, new))


def aicd_snapshot(scores, categories=None, *, version=100, maxima=None):
    row = {"model": "Example Model (High)", "href": "/example-model", "harness": "Example Harness",
           "scores": {"total": 30, **scores}, "cost": 1, "time": 60, "tested": None, "penalty": 0}
    snapshot = {**snap([row], version=version), "index_maxima": maxima or {}}
    if categories is not None:
        snapshot["categories"] = [{"key": key, "label": label, "short": label} for key, label in categories]
    return snapshot


def test_aicd_legacy_to_feed_category_add(ml):
    old = aicd_snapshot({"laravel": 10})
    new = {**old, "categories": [{"key": key, "label": label, "short": label}
                                for key, label in [("laravel", "Laravel code quality"),
                                                   ("react_ts", "React-TS code quality"),
                                                   ("bug_finding", "Bug finding"),
                                                   ("python", "Python code quality"),
                                                   ("edge_cases", "Edge-case testing"),
                                                   ("example", "Example category")]]}
    diff = ml.diff_rows(old, new, "aicd")
    assert diff["categories"] == {"added": ["Example category"], "removed": []}
    assert not diff["changed"]
    assert ml._shows_a_change(diff)


@pytest.mark.parametrize("remaining", [[], [("other", "Other category")]])
def test_aicd_category_drop(ml, remaining):
    old = aicd_snapshot({"example": 12, **{key: 0 for key, _ in remaining}},
                        [("example", "Example category"), *remaining])
    new = aicd_snapshot({key: 0 for key, _ in remaining}, remaining)
    diff = ml.diff_rows(old, new, "aicd")
    assert diff["categories"] == {"added": [], "removed": ["Example category"]}
    assert not diff["changed"]
    assert ml._shows_a_change(diff)


def test_aicd_category_add_does_not_count_as_row_change(ml):
    shared = [("shared", "Shared category")]
    old = aicd_snapshot({"shared": 10}, shared)
    new = aicd_snapshot({"shared": 11, "new": 12}, [*shared, ("new", "New category")])
    diff = ml.diff_rows(old, new, "aicd")
    assert diff["categories"] == {"added": ["New category"], "removed": []}
    row, = diff["changed"]
    assert row["scores"] == {"total": [30, 30], "shared": [10, 11], "new": [None, None]}
    assert row["extras"] == {"scores.shared": [10, 11]}


@pytest.mark.parametrize("known_first", [True, False])
def test_aicd_unknown_version_and_maxima_are_not_changes(ml, known_first):
    known = aicd_snapshot({}, [], version=100, maxima={"total": 100})
    unknown = aicd_snapshot({}, [], version=None)
    old, new = (known, unknown) if known_first else (unknown, known)
    diff = ml.diff_rows(old, new, "aicd")
    assert diff["version"] is None
    assert diff["maxima"] == {}
    assert not ml._shows_a_change(diff)


def test_aicd_category_change_survives_unchanged_refresh(ml, tmp_path):
    old = aicd_snapshot({}, [])
    new = aicd_snapshot({"example": 0}, [("example", "Example category")])
    now = datetime.fromisoformat(old["fetched_at"])
    older = ml.save_snapshot(tmp_path, old, now, "aicd")
    latest = ml.save_snapshot(tmp_path, new, now + timedelta(days=1), "aicd")
    assert ml.save_snapshot(tmp_path, new, now + timedelta(days=2), "aicd") == latest
    newest = ml.read_snapshot(latest, "aicd")
    previous = ml._last_real_change([older], newest, "aicd")
    assert previous == ml.read_snapshot(older, "aicd")
    assert ml.diff_rows(previous, newest, "aicd")["categories"] == {"added": ["Example category"], "removed": []}


def test_frontiercode_dotted_versions_still_compare(ml):
    assert ml.diff_rows(snap([], version="2.0"), snap([], version="2.1"), "fc")["version"] == ["2.0", "2.1"]


@pytest.mark.parametrize("categories", [None, {}, [None], [{"key": "example"}],
                                         [{"key": "example", "label": " ", "short": "Example"}],
                                         [{"key": "total", "label": "Total", "short": "Total"}],
                                         [{"key": "example", "label": "Example", "short": "Example"}] * 2])
def test_aicd_rejects_malformed_stored_categories(ml, tmp_path, categories):
    path = tmp_path / "invalid.json.gz"
    ml._write_snapshot(path, {**aicd_snapshot({}), "categories": categories})
    with pytest.raises(ml.StoreError, match="categor"):
        ml.read_snapshot(path, "aicd")


def test_aicd_legacy_snapshot_remains_readable(ml, tmp_path):
    path = tmp_path / "legacy.json.gz"
    legacy = aicd_snapshot({"laravel": 0}, maxima={"total": 100, "laravel": 50})
    ml._write_snapshot(path, legacy)
    result = ml.read_snapshot(path, "aicd")
    assert result == legacy
    indexes = ml.build_payload({"aicd": (result, None)}, ml.DEFAULT_CONFIG)["sources"]["aicd"]["indexes"]
    assert [(item["key"], item["max"]) for item in indexes] == [("total", 100), ("laravel", 50)]


def test_aicd_category_metadata_change_saves_new_snapshot(ml, tmp_path):
    old = aicd_snapshot({"example": 1}, [("example", "Original label")])
    new = aicd_snapshot({"example": 1}, [("example", "Updated label")])
    now = datetime.fromisoformat(old["fetched_at"])
    first = ml.save_snapshot(tmp_path, old, now, "aicd")
    second = ml.save_snapshot(tmp_path, new, now + timedelta(days=1), "aicd")
    assert first != second
    assert ml.read_snapshot(second, "aicd")["categories"] == new["categories"]


def test_aicd_unknown_version_offline_build(ml, tmp_path):
    snapshot = aicd_snapshot({"example": 0}, [("example", "Example category")], version=None)
    now = datetime.fromisoformat(snapshot["fetched_at"])
    path = ml.save_snapshot(tmp_path, snapshot, now, "aicd")
    saved = ml.read_snapshot(path, "aicd")
    assert saved["index_version"] is None
    source = ml.build_payload({"aicd": (saved, None)}, ml.DEFAULT_CONFIG)["sources"]["aicd"]
    assert source["version_label"] == ""
    assert [index["max"] for index in source["indexes"]] == [None, None]
    output = tmp_path / "offline.html"
    ml.build_page(tmp_path, output)
    assert output.is_file()
