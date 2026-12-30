import json
from pathlib import Path

import httpx
import pytest

from newsly_evals.onboarding import News, Prompt, Result, capture, score


def test_smoke_pairs_real_contract_and_scores_only_reviewed_feeds(tmp_path: Path) -> None:
    prompts_path = Path(__file__).resolve().parents[1] / "datasets/onboarding/prompts.jsonl"
    prompts = [Prompt.model_validate_json(line) for line in prompts_path.read_text().splitlines()]
    requests: list[str] = []

    def handler(request: httpx.Request) -> httpx.Response:
        if request.method == "POST":
            assert request.url.path == "/api/onboarding/audio-discover"
            requests.append(json.loads(request.content)["transcript"])
            return httpx.Response(200, json={"run_id": len(requests)})
        assert request.url.path == "/api/onboarding/discovery-status"
        assert int(request.url.params["run_id"]) == len(requests)
        feeds = [{"feed_url": "https://example.org/feed", "title": "Arts", "site_url": None}]
        return httpx.Response(
            200,
            json={
                "run_id": len(requests),
                "run_status": "completed",
                "original_input_text": requests[-1],
                "suggestions": {
                    "recommended_substacks": feeds if request.url.host == "candidate" else [],
                    "recommended_pods": [],
                    "recommended_subreddits": [],
                },
            },
        )

    transport = httpx.MockTransport(handler)
    output = tmp_path / "runs.jsonl"
    with (
        httpx.Client(base_url="http://baseline", transport=transport) as a,
        httpx.Client(base_url="http://candidate", transport=transport) as b,
    ):
        capture({"baseline": a, "candidate": b}, prompts, output)
    rows = [Result.model_validate_json(line) for line in output.read_text().splitlines()]
    assert len(rows) == 72
    assert requests == [p.text for p in prompts for _ in range(2)] * 3
    assert [r.arm for r in rows[:4]] == ["baseline", "candidate", "candidate", "baseline"]
    assert "coverage" not in score(rows)
    first = [row for row in rows if row.prompt.key == "mixed"]
    for row in first:
        for feed in row.feeds:
            feed.topics = {"art"}
    assert score(first)["coverage"] == {
        "n_prompts": 1,
        "n_pairs": 3,
        "baseline": 0.0,
        "candidate": 1 / 3,
        "delta": 1 / 3,
        "ci95": None,
        "relative_delta": None,
    }
    with pytest.raises(ValueError, match="incomplete"):
        score(rows[:-1])
    with pytest.raises(ValueError, match="duplicate"):
        score(rows + [rows[0]])


def test_category_scoring_is_independent_of_titles_and_counts_lost_stories() -> None:
    report = News(
        expected={"1": "music", "2": "music", "3": "music", "4": "art", "5": "misc"},
        groups={"Pianos": ["1", "2", "4", "4"], "misc": ["5"]},
    ).metrics()
    assert report == {
        "missing": 1,
        "duplicates": 1,
        "briefs_share": 0.2,
        "pair_precision": 1 / 3,
        "pair_recall": 1 / 3,
    }
    with pytest.raises(ValueError, match="outside"):
        News(expected={"1": "music"}, groups={"music": ["9"]}).metrics()


def test_discovery_checks_identity_and_does_not_retry_unknown_writes() -> None:
    from newsly_evals.onboarding import discover

    prompt = Prompt(key="piano", text="I play piano.", topics=["piano"])
    calls: list[str] = []

    def wrong_id(request: httpx.Request) -> httpx.Response:
        calls.append(request.method)
        if request.method == "POST":
            return httpx.Response(200, json={"run_id": 3})
        return httpx.Response(
            200,
            json={
                "run_id": 4,
                "run_status": "failed",
                "suggestions": None,
                "original_input_text": prompt.text,
            },
        )

    with (
        httpx.Client(base_url="http://localhost", transport=httpx.MockTransport(wrong_id)) as c,
        pytest.raises(ValueError, match="does not match"),
    ):
        discover(c, prompt, "candidate", 1)
    assert calls == ["POST", "GET"]

    def disconnected(request: httpx.Request) -> httpx.Response:
        calls.append(request.method)
        raise httpx.ReadError("lost response")

    with (
        httpx.Client(base_url="http://localhost", transport=httpx.MockTransport(disconnected)) as c,
        pytest.raises(httpx.ReadError, match="lost response"),
    ):
        discover(c, prompt, "candidate", 1)
    assert calls == ["POST", "GET", "POST"]


def test_preselection_yield_and_audio_only_success() -> None:
    result = Result(
        arm="candidate",
        prompt=Prompt(key="audio", text="Only podcasts", topics=[]),
        trial=1,
        run_id=2,
        completed=True,
        elapsed_ms=50,
        proposed=8,
        validated=6,
        feeds=[],
        podcasts=0,
        subreddits=0,
    )
    assert result.metrics()["audio_only_success"] == 0
    assert result.metrics()["validation_yield"] == 0.75
    assert result.metrics()["delivery_yield"] == 0
    result.podcasts = 1
    assert result.metrics()["audio_only_success"] == 1
    result.subreddits = 1
    assert result.metrics()["audio_only_success"] == 0
