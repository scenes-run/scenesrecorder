"""Studio Recorder bridge to OpenDLE Studio.

The app runs `uv run --quiet --project <studiotools> python recorder_bridge.py
<command> [options]`. Each command prints one JSON object on stdout and exits
0 with `{"ok": true, ...}`, or 1 with `{"ok": false, "error", "status",
"retryable"}`. Logs go to stderr, and so does the progress of an upload:
`progress <sent bytes> <total bytes>`.
"""

import argparse
import contextlib
import json
import sys
import time
from collections.abc import Callable, Iterator, Mapping
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Literal, NoReturn
from urllib.parse import urlsplit

import httpx
from pydantic import ValidationError
from studio_client import StudioClient, StudioError, sha256_file
from studio_client.models import CreateRevisionRequest, RevisionOut, UpsertShotRequest
from studiotools.providers import credential  # type: ignore[import-untyped]
from studiotools.studio_api import media_role_for  # type: ignore[import-untyped]

type Result = dict[str, Any]

TAKE_STAGE = "shots"
KEY_PREFIX = "studiorecorder-take-"
RETRYABLE_STATUS = frozenset({408, 429})
_PROJECT_PAGE = 200
_REVISION_PAGE = 100
_MAX_ERROR = 300
_PROGRESS_INTERVAL_S = 0.25


class BridgeError(Exception):
    """A failure with its HTTP status and whether a retry can fix it."""

    def __init__(
        self, message: str, *, status: int | None = None, retryable: bool = False
    ) -> None:
        super().__init__(message)
        self.status = status
        self.retryable = retryable


def log(message: str) -> None:
    """Write one log line to stderr."""
    print(f"recorder_bridge: {message}", file=sys.stderr, flush=True)


def progress_printer() -> Callable[[int, int], None]:
    """Return a callback that writes upload progress to stderr for the app."""
    printed_at = float("-inf")

    def report(sent: int, total: int) -> None:
        nonlocal printed_at
        now = time.monotonic()
        if sent < total and now - printed_at < _PROGRESS_INTERVAL_S:
            return
        printed_at = now
        print(f"progress {sent} {total}", file=sys.stderr, flush=True)

    return report


def build_client() -> StudioClient:
    """Return Studio's typed client for STUDIO_API_URL and STUDIO_API_TOKEN.

    Each value comes from the environment, else from its studiotools key file.
    The base typed client is used on purpose: the studiotools subclass changes
    revision recipes.
    """
    url, _ = credential("STUDIO_API_URL")
    token, _ = credential("STUDIO_API_TOKEN")
    if not url or not token:
        raise BridgeError(
            "Set STUDIO_API_URL and STUDIO_API_TOKEN "
            "(environment or ~/.config/studiotools)."
        )
    return StudioClient(url, token)


def web_origin(client: StudioClient) -> str:
    """Return the Studio web origin, which is the API URL origin."""
    parts = urlsplit(client.api_url)
    return f"{parts.scheme}://{parts.netloc}"


# Commands


def whoami(client: StudioClient) -> Result:
    """Return the role, user name, and capabilities of the API token."""
    me = client.read_me()
    user = me.get("user") or {}
    return {
        "ok": True,
        "role": str(me.get("role") or ""),
        "user_name": str(user.get("name") or ""),
        "capabilities": [str(c) for c in me.get("capabilities") or []],
        "api_host": urlsplit(client.api_url).netloc,
    }


def projects(client: StudioClient) -> Result:
    """Return all projects that are not discarded, in Home board order."""
    items = [
        {
            "id": row["id"],
            "slug": row.get("slug"),
            "title": row.get("display_title") or row.get("title") or "",
            "kind": row.get("kind"),
            "status": row.get("status"),
            "updated_at": row.get("updated_at"),
        }
        for row in _iter_projects(client)
        if row.get("status") != "discarded"
    ]
    return {"ok": True, "items": items}


def project(client: StudioClient, ref: str) -> Result:
    """Return the project, its recording scripts, voice-over clips, and shots."""
    detail = _read_project(client, ref)
    row = detail["project"]
    pid = str(row["id"])
    origin = web_origin(client)
    takes = _shot_takes(client, pid)
    return {
        "ok": True,
        "project": {
            "id": pid,
            "slug": row.get("slug"),
            "title": row.get("display_title") or row.get("title") or "",
            "kind": row.get("kind"),
            "status": row.get("status"),
            "stages": list(row.get("stages") or []),
        },
        "scripts": _scripts(client, pid),
        "clips": _clips(detail.get("audio_clips") or []),
        "shots": [
            {
                "id": s["id"],
                "code": s.get("code"),
                "title": s.get("title") or "",
                "beat_label": s.get("beat_label") or "",
                "start_s": s.get("start_s"),
                "end_s": s.get("end_s"),
                "takes": takes.get(str(s["id"]), {}),
            }
            for s in detail.get("shots") or []
        ],
        "web_url": origin,
        "project_url": f"{origin}/projects/{pid}",
    }


@dataclass(frozen=True, slots=True)
class Job:
    """One recorded take that the app asks the bridge to upload."""

    take_id: str
    project_id: str
    file: Path
    label: str
    shot: Mapping[str, Any]
    notes: str = ""
    recipe: Mapping[str, Any] = field(default_factory=dict)
    status: Literal["draft", "review"] = "review"

    @classmethod
    def read(cls, path: Path) -> Job:
        """Read and check a job file of the app."""
        data = json.loads(path.read_text("utf-8"))
        if not isinstance(data, dict):
            raise BridgeError("The job file must hold a JSON object.")
        missing = [
            k for k in ("take_id", "project_id", "file", "label") if not data.get(k)
        ]
        raw_shot = data.get("shot")
        shot: dict[str, Any] = raw_shot if isinstance(raw_shot, dict) else {}
        if not shot.get("code"):
            missing.append("shot.code")
        if missing:
            raise BridgeError(f"The job file has no {', '.join(missing)}.")
        recipe = data.get("recipe") or {}
        if not isinstance(recipe, dict):
            raise BridgeError("The job recipe must be a JSON object.")
        status: Literal["draft", "review"]
        match data.get("status") or "review":
            case "draft":
                status = "draft"
            case "review":
                status = "review"
            case _:
                raise BridgeError("The job status must be draft or review.")
        return cls(
            status=status,
            take_id=str(data["take_id"]),
            project_id=str(data["project_id"]),
            file=Path(data["file"]),
            label=str(data["label"]),
            shot=shot,
            notes=str(data.get("notes") or ""),
            recipe=recipe,
        )


def upload(client: StudioClient, job: Job) -> Result:
    """Upload a take as a `shots` revision in review; a repeat gives the same one."""
    if not job.file.is_file():
        raise BridgeError(f"No file at {job.file}.")
    detail = _read_project(client, job.project_id)
    pid = str(detail["project"]["id"])
    _ensure_take_stage(client, pid, list(detail["project"].get("stages") or []))
    shot_id, shot_code = _ensure_shot(client, pid, detail.get("shots") or [], job.shot)

    local_sha = sha256_file(job.file)
    uploaded = client.upload_file(
        job.file,
        media_role=media_role_for(job.file.suffix, TAKE_STAGE),
        on_progress=progress_printer(),
    )
    log(f"{'Reused' if uploaded.reused else 'Uploaded'} media {uploaded.media.id}.")
    answer = client.create_revision(
        pid,
        CreateRevisionRequest(
            stage=TAKE_STAGE,
            shot_id=shot_id,
            revision_kind="take",
            status=job.status,
            label=job.label,
            notes=job.notes,
            recipe=dict(job.recipe),
            media_id=uploaded.media.id,
            idempotency_key=KEY_PREFIX + job.take_id,
        ),
    )
    revision = answer.revision
    audio_replaced = _verify_take_media(client, revision, uploaded.media.id, local_sha)
    log(f"{'Created' if answer.created else 'Found'} revision {revision.id}.")
    return {
        "ok": True,
        "revision_id": revision.id,
        "media_id": revision.media_id,
        "sha256": local_sha,
        "shot_id": shot_id,
        "shot_code": shot_code,
        "created": answer.created,
        "version_number": revision.version_number,
        "audio_replaced": audio_replaced,
    }


# Helpers


def _read_project(client: StudioClient, ref: str) -> dict[str, Any]:
    return client.read_project(ref, revision_limit=1, feedback_limit=1)


def _iter_projects(client: StudioClient) -> Iterator[dict[str, Any]]:
    offset: int | None = 0
    while offset is not None:
        page = client.list_projects(limit=_PROJECT_PAGE, offset=offset)
        items = page.get("items") or []
        yield from items
        nxt = page.get("next_offset")
        offset = int(nxt) if items and nxt is not None and nxt > offset else None


def _iter_revisions(
    client: StudioClient, pid: str, **filters: Any
) -> Iterator[RevisionOut]:
    cursor: str | None = None
    while True:
        page = client.list_revisions(
            pid, cursor=cursor, limit=_REVISION_PAGE, **filters
        )
        yield from page.items
        if not page.items or not page.next_cursor or page.next_cursor == cursor:
            return
        cursor = page.next_cursor


def _shot_takes(client: StudioClient, pid: str) -> dict[str, dict[str, int]]:
    """Count the takes of each shot by status: `{shot_id: {"approved": 1}}`."""
    counts: dict[str, dict[str, int]] = {}
    for rev in _iter_revisions(client, pid, stage=TAKE_STAGE, revision_kind="take"):
        if rev.shot_id:
            by_status = counts.setdefault(rev.shot_id, {})
            by_status[rev.status] = by_status.get(rev.status, 0) + 1
    return counts


def _scripts(client: StudioClient, pid: str) -> list[Result]:
    """Return the script revisions with text that are not rejected, newest first."""
    found: dict[str, RevisionOut] = {}
    for filters in ({"stage": "script"}, {"revision_kind": "script"}):
        for rev in _iter_revisions(client, pid, **filters):
            if rev.status != "rejected":
                found.setdefault(rev.id, rev)
    out = []
    for rev in sorted(found.values(), key=lambda r: r.created_at, reverse=True):
        text = rev.text_content
        if text is None:
            text = client.read_revision(rev.id).revision.text_content
        if not text or not text.strip():
            continue
        out.append(
            {
                "id": rev.id,
                "label": rev.label,
                "status": rev.status,
                "version_number": rev.version_number,
                "created_at": rev.created_at.isoformat(),
                "text": text,
            }
        )
    return out


def _clips(rows: list[dict[str, Any]]) -> list[Result]:
    """Return the voice-over clips that play, by start time."""
    clips = [
        {
            "id": c["id"],
            "line_id": c.get("line_id") or "",
            "label": c.get("label") or "",
            "text": c.get("text") or "",
            "start_s": float(c.get("start_s") or 0),
            "duration_s": float(c.get("duration_s") or 0),
            "end_s": float(c.get("end_s") or 0),
            "media_id": c.get("media_id"),
            "sha256": (c.get("media") or {}).get("sha256"),
            "revision_status": c.get("revision_status"),
        }
        for c in rows
        if c.get("track") == "voiceover" and not c.get("muted")
    ]
    return sorted(clips, key=lambda c: (c["start_s"], c["label"]))


def _ensure_take_stage(client: StudioClient, pid: str, stages: list[str]) -> None:
    """Add the `shots` stage before `edit` (else last) when the project has none."""
    if TAKE_STAGE in stages:
        return
    at = stages.index("edit") if "edit" in stages else len(stages)
    client.update_project(pid, {"stages": [*stages[:at], TAKE_STAGE, *stages[at:]]})
    log(f"Added stage {TAKE_STAGE!r}.")


def _ensure_shot(
    client: StudioClient, pid: str, shots: list[dict[str, Any]], spec: Mapping[str, Any]
) -> tuple[str, str]:
    """Return `(id, code)` of the shot of SPEC; create the shot only when missing."""
    code = str(spec["code"])
    for row in shots:
        if str(row.get("code") or "").casefold() == code.casefold():
            return str(row["id"]), str(row["code"])
    fields = {
        k: spec[k]
        for k in ("title", "beat_label", "start_s", "end_s", "sort_order", "effects")
        if spec.get(k) is not None
    }
    row = client.upsert_shot(pid, UpsertShotRequest(code=code, **fields))["shot"]
    log(f"Created shot {code}.")
    return str(row["id"]), str(row.get("code") or code)


def _verify_take_media(
    client: StudioClient, revision: RevisionOut, uploaded_id: str, local_sha: str
) -> bool:
    """Check that Studio keeps the local file; return True when it replaced the audio.

    For a take in `master` shot-audio mode, Studio stores a copy with the
    project audio and names the uploaded media in `recipe.audio_replacement`.
    """
    stored: str | None
    if revision.media_id == uploaded_id:
        stored = client.read_media(uploaded_id).sha256
        replaced = False
    else:
        rep = revision.recipe.get("audio_replacement") or {}
        stored = (
            rep.get("original_sha256")
            if rep.get("original_media_id") == uploaded_id
            else None
        )
        replaced = True
    if stored != local_sha:
        raise BridgeError(
            f"Studio keeps another file for revision {revision.id}: "
            f"SHA-256 {stored or 'unknown'}, local {local_sha}."
        )
    return replaced


# Output


def failure(exc: BaseException) -> Result:
    """Return the error JSON of EXC with its status and retry class."""
    status: int | None = None
    retryable = False
    match exc:
        case BridgeError():
            message, status, retryable = str(exc), exc.status, exc.retryable
        case StudioError():
            status = exc.status_code or None
            retryable = status is None or status >= 500 or status in RETRYABLE_STATUS
            if status is None:
                message = f"Cannot reach Studio: {exc.detail}"
            elif status == 401:
                message = "Studio refused the API token."
            else:
                message = exc.detail or f"Studio answered {status}."
        case httpx.TransportError() | TimeoutError() | ConnectionError():
            message, retryable = f"Cannot reach Studio: {exc}", True
        case ValidationError():
            first = exc.errors()[0]
            where = ".".join(str(p) for p in first.get("loc") or ())
            message = f"{where}: {first['msg']}" if where else first["msg"]
        case FileNotFoundError():
            message = f"No file at {exc.filename}."
        case json.JSONDecodeError():
            message = f"The job file is not valid JSON: {exc.msg}."
        case _:
            message = str(exc) or type(exc).__name__
    return {
        "ok": False,
        "error": message[:_MAX_ERROR],
        "status": status,
        "retryable": retryable,
    }


class _Parser(argparse.ArgumentParser):
    def error(self, message: str) -> NoReturn:
        raise BridgeError(message)


def _parser() -> argparse.ArgumentParser:
    parser = _Parser(prog="recorder_bridge", description=__doc__)
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("whoami", help="Show the API token identity.")
    sub.add_parser("projects", help="List the projects that are not discarded.")
    p = sub.add_parser("project", help="Read what the recorder needs of one project.")
    p.add_argument("--project", required=True, help="Project ID or slug.")
    u = sub.add_parser("upload", help="Upload a take from a job file.")
    u.add_argument("--job", required=True, type=Path)
    return parser


def run(args: argparse.Namespace, client: StudioClient) -> Result:
    """Run the parsed command with CLIENT."""
    match args.cmd:
        case "whoami":
            return whoami(client)
        case "projects":
            return projects(client)
        case "project":
            return project(client, args.project)
        case "upload":
            return upload(client, Job.read(args.job))
    raise BridgeError(f"Unknown command {args.cmd!r}.")


def main(
    argv: list[str] | None = None,
    *,
    make_client: Callable[[], StudioClient] = build_client,
) -> int:
    """Run one command, print its JSON object on stdout, and return the exit status."""
    stdout = sys.stdout
    try:
        with contextlib.redirect_stdout(sys.stderr):
            args = _parser().parse_args(argv)
            client = make_client()
            try:
                result = run(args, client)
            finally:
                with contextlib.suppress(Exception):
                    client.close()
    except Exception as exc:  # noqa: BLE001 - every failure must become the error JSON
        result = failure(exc)
        log(result["error"])
    print(json.dumps(result, ensure_ascii=False), file=stdout, flush=True)
    return 0 if result.get("ok") else 1


if __name__ == "__main__":
    raise SystemExit(main())
