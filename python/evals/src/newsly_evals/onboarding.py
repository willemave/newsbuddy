"""Score paired onboarding exports and optionally capture local discovery runs."""

import argparse
import json
import os
import time
from collections import defaultdict
from itertools import combinations
from pathlib import Path
from typing import Literal

import httpx
import numpy as np
from pydantic import BaseModel, ConfigDict, Field, model_validator

from newsly_evals.chat.runtime import local_url

type Arm = Literal["baseline", "candidate"]


class Prompt(BaseModel):
    key: str
    text: str
    topics: list[str]
    locale: str = "en-US"


class Feed(BaseModel):
    feed_url: str = Field(min_length=1)
    title: str | None
    site_url: str | None
    # Empty means reviewed and off-topic. Null means not reviewed yet.
    topics: set[str] | None = None


class Suggestions(BaseModel):
    recommended_substacks: list[Feed]
    recommended_pods: list[dict[str, object]]
    recommended_subreddits: list[dict[str, object]]


class Start(BaseModel):
    run_id: int = Field(gt=0)


class Status(Start):
    run_status: str
    suggestions: Suggestions | None
    original_input_text: str | None


class News(BaseModel):
    expected: dict[str, str] = Field(min_length=1)
    groups: dict[str, list[str]]

    def metrics(self) -> dict[str, float]:
        ids = [story for members in self.groups.values() for story in members]
        if set(ids) - self.expected.keys():
            raise ValueError("unexpected story outside labeled cohort")
        predicted = {
            tuple(sorted(pair))
            for name, members in self.groups.items()
            if name != "misc"
            for pair in combinations(set(members), 2)
        }
        truth = {
            (a, b)
            for a, b in combinations(sorted(self.expected), 2)
            if self.expected[a] != "misc" and self.expected[a] == self.expected[b]
        }
        matched = len(predicted & truth)
        return {
            "missing": len(self.expected.keys() - set(ids)),
            "duplicates": len(ids) - len(set(ids)),
            "briefs_share": len(set(self.groups.get("misc", []))) / len(self.expected),
            **({"pair_precision": matched / len(predicted)} if predicted else {}),
            **({"pair_recall": matched / len(truth)} if truth else {}),
        }


class Result(BaseModel):
    model_config = ConfigDict(extra="forbid", allow_inf_nan=False)
    prompt: Prompt
    arm: Arm
    trial: int = Field(ge=1, le=3)
    run_id: int = Field(gt=0)
    elapsed_ms: int = Field(ge=0)
    completed: bool
    feeds: list[Feed]
    podcasts: int = Field(ge=0)
    subreddits: int = Field(ge=0)
    news: News | None = None
    proposed: int | None = Field(default=None, ge=0)
    validated: int | None = Field(default=None, ge=0)
    cost_usd: float | None = Field(default=None, ge=0)
    retries: int | None = Field(default=None, ge=0)
    first_list_ms: int | None = Field(default=None, ge=0)
    first_topic_ms: int | None = Field(default=None, ge=0)

    @model_validator(mode="after")
    def check_labels(self) -> "Result":
        if any((feed.topics or set()) - set(self.prompt.topics) for feed in self.feeds):
            raise ValueError("unknown topic label")
        if self.proposed is not None and self.proposed < len(self.feeds):
            raise ValueError("more feeds than proposals")
        if self.validated is not None and (
            self.proposed is None or not len(self.feeds) <= self.validated <= self.proposed
        ):
            raise ValueError("expected delivered <= validated <= proposed")
        return self

    def metrics(self) -> dict[str, float]:
        unique = {feed.feed_url for feed in self.feeds}
        scores: dict[str, float] = {
            "completed": int(self.completed),
            "unique_feeds": len(unique),
            "duplicate_feeds": len(self.feeds) - len(unique),
            "elapsed_ms": self.elapsed_ms,
            "podcasts": self.podcasts,
            "subreddits": self.subreddits,
        }
        if self.proposed is not None and self.proposed > 0:
            scores["delivery_yield"] = len(unique) / self.proposed
            if self.validated is not None:
                scores["validation_yield"] = self.validated / self.proposed
        if not self.prompt.topics:
            scores["audio_only_success"] = int(
                self.completed and self.podcasts > 0 and not self.feeds and self.subreddits == 0
            )
        elif all(f.topics is not None for f in self.feeds):
            covered = {topic for f in self.feeds for topic in f.topics or ()}
            scores["coverage"] = len(covered) / len(set(self.prompt.topics))
            scores["relevant_feeds"] = len({f.feed_url for f in self.feeds if f.topics})
        if self.news:
            scores.update(self.news.metrics())
        for key, value in (
            ("cost_usd", self.cost_usd),
            ("retries", self.retries),
            ("first_list_ms", self.first_list_ms),
            ("first_topic_ms", self.first_topic_ms),
        ):
            if value is not None:
                scores[key] = value
        return scores


def score(rows: list[Result]) -> dict[str, object]:
    indexed = {(r.prompt.key, r.trial, r.arm): r for r in rows}
    if not rows or len(indexed) != len(rows):
        raise ValueError("empty or duplicate runs")
    if len({(r.arm, r.run_id) for r in rows}) != len(rows):
        raise ValueError("reused discovery run")
    prompts = {r.prompt.key: r.prompt for r in rows}
    samples: dict[str, dict[str, list[tuple[float, float]]]] = defaultdict(
        lambda: defaultdict(list)
    )
    for key, prompt in prompts.items():
        for trial in range(1, 4):
            a = indexed.get((key, trial, "baseline"))
            b = indexed.get((key, trial, "candidate"))
            if not a or not b or a.prompt != prompt or b.prompt != prompt:
                raise ValueError(f"incomplete or mismatched pair {key}/{trial}")
            if a.news and b.news and a.news.expected != b.news.expected:
                raise ValueError("different labeled cohorts")
            left, right = a.metrics(), b.metrics()
            for name in left.keys() & right.keys():
                samples[name][key].append((left[name], right[name]))

    report: dict[str, object] = {"runs": len(rows), "prompts": len(prompts)}
    for name, by_prompt in sorted(samples.items()):
        # Resample prompts, keeping repeated trials together.
        complete = [group for group in by_prompt.values() if len(group) == 3]
        if not complete:
            continue
        means = np.array([np.mean(group, axis=0) for group in complete])
        base, candidate = means.mean(axis=0)
        delta = means[:, 1] - means[:, 0]
        interval = None
        if len(delta) > 1:
            draws = np.random.default_rng(42).choice(delta, size=(2000, len(delta)))
            interval = np.quantile(draws.mean(axis=1), [0.025, 0.975]).tolist()
        report[name] = dict(
            n_prompts=len(delta),
            n_pairs=sum(map(len, complete)),
            baseline=float(base),
            candidate=float(candidate),
            delta=float(delta.mean()),
            relative_delta=float(delta.mean() / base) if base else None,
            ci95=interval,
        )
    return report


def discover(client: httpx.Client, prompt: Prompt, arm: Arm, trial: int) -> Result:
    start = time.monotonic()
    response = client.post(
        "/api/onboarding/audio-discover",
        json={"input_kind": "typed", "transcript": prompt.text, "locale": prompt.locale},
    )
    run = Start.model_validate_json(response.raise_for_status().content)
    for _ in range(90):
        response = client.get("/api/onboarding/discovery-status", params={"run_id": run.run_id})
        status = Status.model_validate_json(response.raise_for_status().content)
        if status.run_id != run.run_id or status.original_input_text != prompt.text:
            raise ValueError("discovery response does not match request")
        if status.run_status in ("completed", "failed"):
            picks = status.suggestions
            complete = status.run_status == "completed"
            if complete and picks is None:
                raise ValueError("missing completed suggestions")
            return Result(
                prompt=prompt,
                arm=arm,
                trial=trial,
                run_id=run.run_id,
                elapsed_ms=round((time.monotonic() - start) * 1000),
                completed=complete,
                feeds=picks.recommended_substacks if picks and complete else [],
                podcasts=len(picks.recommended_pods) if picks and complete else 0,
                subreddits=len(picks.recommended_subreddits) if picks and complete else 0,
            )
        if time.monotonic() - start >= 90:
            break
        time.sleep(1)
    raise RuntimeError(f"unfinished discovery {arm}/{run.run_id}")


def capture(clients: dict[Arm, httpx.Client], prompts: list[Prompt], output: Path) -> None:
    if len(prompts) != 12 or len({p.key for p in prompts}) != 12:
        raise ValueError("expected 12 distinct prompts")
    arms: tuple[Arm, Arm] = ("baseline", "candidate")
    with output.open("x", encoding="utf-8") as stream:
        for trial in range(1, 4):
            for index, prompt in enumerate(prompts):
                for arm in arms if (trial + index) % 2 else arms[::-1]:
                    result = discover(clients[arm], prompt, arm, trial)
                    stream.write(result.model_dump_json() + "\n")
                    stream.flush()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="mode", required=True)
    sub.add_parser("score").add_argument("results", type=Path)
    live = sub.add_parser("live")
    live.add_argument("--baseline", required=True)
    live.add_argument("--candidate", required=True)
    default_prompts = Path(__file__).resolve().parents[2] / "datasets/onboarding/prompts.jsonl"
    live.add_argument("--prompts", type=Path, default=default_prompts)
    live.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.mode == "score":
        rows = [Result.model_validate_json(line) for line in args.results.read_text().splitlines()]
        print(json.dumps(score(rows), indent=2))
        return
    prompts = [Prompt.model_validate_json(line) for line in args.prompts.read_text().splitlines()]

    def client(url: str, arm: str) -> httpx.Client:
        return httpx.Client(
            base_url=local_url(url, {"http", "https"}),
            trust_env=False,
            headers={"Authorization": "Bearer " + os.environ[f"NEWSLY_{arm}_TOKEN"]},
            timeout=20,
        )

    with client(args.baseline, "BASELINE") as a, client(args.candidate, "CANDIDATE") as b:
        if a.base_url == b.base_url:
            raise ValueError("use separate local stacks")
        capture({"baseline": a, "candidate": b}, prompts, args.output)


if __name__ == "__main__":
    main()
