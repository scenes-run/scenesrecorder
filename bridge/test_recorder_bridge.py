"""Tests of the Studio Recorder bridge with a fake Studio client."""

import json
from collections.abc import Callable
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import httpx
import pytest
import recorder_bridge as bridge
from studio_client import StudioError, UploadResult, sha256_file
from studio_client.models import (
    CreateRevisionRequest,
    CreateRevisionResponse,
    MediaOut,
    RevisionListResponse,
    RevisionOut,
    UpdateProjectRequest,
    UpsertShotRequest,
)

NOW = datetime(2026, 12, 21, tzinfo=UTC)


def _media(media_id: str, sha: str) -> MediaOut:
    return MediaOut(
        id=media_id,
        sha256=sha,
        content_type="video/mp4",
        created_at=NOW,
        filename="take.mp4",
        media_role="video",
        size_bytes=1,
        url=f"/api/v1/media/{media_id}/content",
    )


def _revision(**fields: Any) -> RevisionOut:
    base: dict[str, Any] = {
        "id": "r1",
        "project_id": "p1",
        "workspace_id": "w1",
        "label": "take",
        "stage": "shots",
        "revision_kind": "take",
        "status": "review",
        "version_number": 1,
        "row_version": 1,
        "created_at": NOW,
        "updated_at": NOW,
        "cost_usd": None,
        "decided_at": None,
        "decided_via": None,
        "decision_notes": "",
        "media_id": None,
        "secondary_media_id": None,
        "shot_id": None,
        "notes": "",
        "recipe": {},
        "selected": False,
        "text_content": None,
    }
    return RevisionOut.model_validate(base | fields)


class FakeStudio:
    """The client methods that the bridge calls, with a record of the writes."""

    api_url = "https://studio.example.com"

    def __init__(
        self,
        *,
        stages: list[str],
        shots: list[dict[str, Any]] | None = None,
        stored_sha: str | None = None,
    ) -> None:
        self.stages = stages
        self.shots = shots or []
        self.stored_sha = stored_sha
        self.stage_updates: list[list[str]] = []
        self.shot_upserts: list[UpsertShotRequest] = []
        self.media_roles: list[str] = []
        self.revisions: dict[str, CreateRevisionResponse] = {}
        self.requests: list[CreateRevisionRequest] = []
        self.sha = ""

    def read_project(self, ref: str, **_: Any) -> dict[str, Any]:
        return {
            "project": {"id": "p1", "slug": ref, "stages": list(self.stages)},
            "shots": list(self.shots),
            "audio_clips": [
                {"id": "c2", "track": "voiceover", "label": "B1-L2-S1", "start_s": 7.0},
                {"id": "c1", "track": "voiceover", "label": "B1-L1-S1", "start_s": 0.4},
                {"id": "c3", "track": "voiceover", "start_s": 1.0, "muted": True},
                {"id": "c4", "track": "music", "start_s": 0.0},
            ],
        }

    def update_project(self, pid: str, body: dict[str, Any]) -> dict[str, Any]:
        UpdateProjectRequest.model_validate(body)
        self.stage_updates.append(body["stages"])
        self.stages = body["stages"]
        return {}

    def upsert_shot(self, pid: str, body: UpsertShotRequest) -> dict[str, Any]:
        self.shot_upserts.append(body)
        row = {"id": f"shot-{body.code}", "code": body.code}
        self.shots.append(row)
        return {"shot": row}

    def upload_file(
        self, path: Path, *, media_role: str, on_progress: Callable[[int, int], None]
    ) -> UploadResult:
        on_progress(1, 2)
        on_progress(2, 2)
        self.media_roles.append(media_role)
        self.sha = sha256_file(path)
        return UploadResult(_media("m1", self.sha), reused=len(self.media_roles) > 1)

    def create_revision(
        self, pid: str, body: CreateRevisionRequest
    ) -> CreateRevisionResponse:
        self.requests.append(body)
        key = body.idempotency_key or ""
        if key in self.revisions:
            return self.revisions[key].model_copy(update={"created": False})
        answer = CreateRevisionResponse(
            created=True,
            revision=_revision(
                id=f"r{len(self.revisions) + 1}",
                media_id=body.media_id,
                shot_id=body.shot_id,
                recipe=body.recipe,
            ),
        )
        self.revisions[key] = answer
        return answer

    def read_media(self, media_id: str) -> MediaOut:
        return _media(media_id, self.stored_sha or self.sha)

    def list_revisions(self, pid: str, **filters: Any) -> RevisionListResponse:
        items = [
            _revision(id="t1", stage="shots", revision_kind="take", shot_id="S01"),
            _revision(
                id="t2",
                stage="shots",
                revision_kind="take",
                shot_id="S01",
                status="approved",
            ),
            _revision(
                id="s1",
                stage="script",
                revision_kind="script",
                status="rejected",
                text_content="old",
            ),
            _revision(
                id="s2",
                stage="script",
                revision_kind="script",
                status="approved",
                text_content="### [8s] Hi",
                created_at=datetime(2026, 12, 22, tzinfo=UTC),
            ),
            _revision(
                id="s3",
                stage="script",
                revision_kind="script",
                status="review",
                text_content="  ",
            ),
        ]
        matching = [
            r
            for r in items
            if all(
                getattr(r, k) == v
                for k, v in filters.items()
                if k in ("stage", "revision_kind")
            )
        ]
        return RevisionListResponse(items=matching, next_cursor=None)

    def close(self) -> None:
        pass


@pytest.fixture
def job(tmp_path: Path) -> Path:
    take = tmp_path / "take.mp4"
    take.write_bytes(b"take bytes")
    path = tmp_path / "job.json"
    path.write_text(
        json.dumps(
            {
                "take_id": "t-1",
                "project_id": "creation-process",
                "file": str(take),
                "label": "B1-L3 · Real revision numbers — take 2",
                "shot": {
                    "code": "B1-L3",
                    "title": "Real revision numbers",
                    "start_s": 19.0,
                    "end_s": 35.0,
                },
                "recipe": {"app": "studiorecorder", "segments": [1, 2]},
            }
        )
    )
    return path


def _run(
    argv: list[str], fake: FakeStudio, capsys: pytest.CaptureFixture[str]
) -> tuple[int, dict[str, Any]]:
    code = bridge.main(argv, make_client=lambda: fake)  # type: ignore[arg-type, return-value]
    out = capsys.readouterr().out
    assert out.count("\n") == 1
    return code, json.loads(out)


def test_upload_adds_missing_stage_and_shot(
    job: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    fake = FakeStudio(stages=["brief", "script", "edit", "release"])
    assert bridge.main(["upload", "--job", str(job)], make_client=lambda: fake) == 0  # type: ignore[arg-type, return-value]
    printed = capsys.readouterr()
    out = json.loads(printed.out)
    assert "progress 2 2" in printed.err.splitlines()
    assert fake.stage_updates == [["brief", "script", "shots", "edit", "release"]]
    assert [s.code for s in fake.shot_upserts] == ["B1-L3"]
    assert fake.media_roles == ["video"]
    request = fake.requests[0]
    assert request.idempotency_key == "studiorecorder-take-t-1"
    assert (request.stage, request.revision_kind, request.status) == (
        "shots",
        "take",
        "review",
    )
    assert request.shot_id == "shot-B1-L3"
    assert request.recipe == {"app": "studiorecorder", "segments": [1, 2]}
    assert out == {
        "ok": True,
        "revision_id": "r1",
        "media_id": "m1",
        "sha256": fake.sha,
        "shot_id": "shot-B1-L3",
        "shot_code": "B1-L3",
        "created": True,
        "version_number": 1,
        "audio_replaced": False,
    }


def test_upload_keeps_existing_shot_and_repeats_safely(
    job: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    fake = FakeStudio(stages=["brief", "shots"], shots=[{"id": "s9", "code": "b1-l3"}])
    _, first = _run(["upload", "--job", str(job)], fake, capsys)
    _, again = _run(["upload", "--job", str(job)], fake, capsys)
    assert fake.stage_updates == []
    assert fake.shot_upserts == []
    assert (first["shot_id"], first["created"]) == ("s9", True)
    assert (again["revision_id"], again["created"]) == (first["revision_id"], False)


def test_upload_refuses_other_stored_file(
    job: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    fake = FakeStudio(stages=["shots"], stored_sha="0" * 64)
    code, out = _run(["upload", "--job", str(job)], fake, capsys)
    assert code == 1
    assert out["ok"] is False
    assert "SHA-256" in out["error"]
    assert out["retryable"] is False


def test_project_filters_scripts_and_clips(capsys: pytest.CaptureFixture[str]) -> None:
    studio = FakeStudio(stages=[], shots=[{"id": "S01", "code": "S01"}])
    code, out = _run(["project", "--project", "creation-process"], studio, capsys)
    assert code == 0
    assert [s["id"] for s in out["scripts"]] == ["s2"]
    assert [c["id"] for c in out["clips"]] == ["c1", "c2"]
    assert out["shots"][0]["takes"] == {"review": 1, "approved": 1}
    assert out["web_url"] == "https://studio.example.com"


@pytest.mark.parametrize(
    ("exc", "status", "retryable"),
    [
        (StudioError("GET", "/x", 503, "down"), 503, True),
        (StudioError("GET", "/x", 429, "slow down"), 429, True),
        (StudioError("GET", "/x", 408, "timeout"), 408, True),
        (StudioError("GET", "/x", 0, "ConnectError"), None, True),
        (StudioError("POST", "/x", 422, "bad label"), 422, False),
        (StudioError("GET", "/x", 401, "bad token"), 401, False),
        (httpx.ReadTimeout("slow"), None, True),
        (FileNotFoundError(2, "No such file", "/missing.mp4"), None, False),
    ],
)
def test_failure_classification(
    exc: Exception, status: int | None, retryable: bool
) -> None:
    out = bridge.failure(exc)
    assert set(out) == {"ok", "error", "status", "retryable"}
    assert out["ok"] is False and out["error"]
    assert (out["status"], out["retryable"]) == (status, retryable)


def test_bad_arguments_and_missing_job_give_error_json(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    fake = FakeStudio(stages=[])
    code, out = _run(["upload"], fake, capsys)
    assert (code, out["ok"], out["retryable"]) == (1, False, False)
    code, out = _run(["upload", "--job", str(tmp_path / "none.json")], fake, capsys)
    assert (code, out["status"], out["retryable"]) == (1, None, False)
