"""Flag possible fly-tipping in dashcam parking-mode time-lapse footage.

Purpose:
    Scan VIOFO parking-mode clips (static camera, ~2 fps time-lapse) for
    "something was left behind": a burst of activity after which the scene is
    persistently different from how it looked before. Each hit is written out
    as an evidence bundle (before/after stills, filmstrip of the activity,
    short clip, JSON) and can optionally be triaged by a local vision LLM that
    separates dumped waste from parked cars, lights and other benign changes.
    index.html in the output folder lists every hit for a quick human skim.

Dependencies:
    python3 with numpy and opencv (cv2); ffmpeg/ffprobe on PATH (or --ffmpeg).
    Optional: an OpenAI-compatible vision endpoint (--vlm-url) for triage.

Author: AI (Claude)
"""

from __future__ import annotations

import argparse
import base64
import concurrent.futures
import dataclasses
import datetime as dt
import html
import json
import pathlib
import pickle
import re
import subprocess
import sys
import urllib.request

import cv2
import numpy as np

NAME_RE = re.compile(r"(\d{4})_(\d{4})_(\d{6})_(\d+)P([FR])\.MP4$", re.I)
W, H = 640, 360  # analysis resolution
GRID = 8  # px per cell of the coarse motion maps


@dataclasses.dataclass
class Clip:
    """One recorded file plus what its name tells us."""

    path: pathlib.Path
    start: dt.datetime
    cam: str  # "F" or "R"


@dataclasses.dataclass
class Keyframe:
    """Median of a run of motion-free frames: the scene with noise averaged out."""

    img: np.ndarray  # uint8, analysis size
    clip: Clip
    first: int  # frame index of the first frame in the run
    last: int  # frame index of the last frame in the run
    time: dt.datetime
    busy: list  # [(clip, idx, motion)] busiest frames since the previous keyframe
    # [(clip, idx, grid)]: where things moved in each non-quiet frame since the
    # previous keyframe, as a coarse GRID-cell boolean map.
    moves: list = dataclasses.field(default_factory=list)


def parse_clip(path: pathlib.Path) -> Clip | None:
    """Turn a VIOFO parking-mode file name into a Clip; None for anything else.

    Only names with the P marker qualify: driving clips have a moving camera
    and would be nothing but "changes".
    """
    m = NAME_RE.search(path.name)
    if not m:
        return None
    start = dt.datetime.strptime(m[1] + m[2] + m[3], "%Y%m%d%H%M%S")
    return Clip(path, start, m[5].upper())


def frames(clip: Clip, ffmpeg: str):
    """Yield (index, gray analysis-size frame) for every frame of a clip."""
    cmd = [
        ffmpeg, "-v", "error", "-i", str(clip.path), "-an",
        "-vf", f"scale={W}:{H}:flags=area,format=gray",
        "-f", "rawvideo", "-",
    ]  # fmt: skip
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE)
    size = W * H
    idx = 0
    try:
        while True:
            buf = proc.stdout.read(size)
            if len(buf) < size:
                break
            yield idx, np.frombuffer(buf, np.uint8).reshape(H, W)
            idx += 1
    finally:
        proc.stdout.close()
        proc.wait()
    # A card pulled mid-scan must not be recorded as "scanned": fail loudly so
    # the state file is left alone and the clip is retried next time.
    if not clip.path.exists():
        raise RuntimeError(f"{clip.path} vanished while being read")


def grab(clip: Clip, idx: int, ffmpeg: str, fps: float = 30.0) -> np.ndarray | None:
    """Decode one full-resolution frame (BGR) from a clip."""
    cmd = [
        ffmpeg, "-v", "error", "-ss", f"{idx / fps:.3f}", "-i", str(clip.path),
        "-frames:v", "1", "-f", "image2pipe", "-vcodec", "bmp", "-",
    ]  # fmt: skip
    out = subprocess.run(cmd, capture_output=True).stdout
    if not out:
        return None
    return cv2.imdecode(np.frombuffer(out, np.uint8), cv2.IMREAD_COLOR)


def changed_regions(before, after, raw_before, raw_after, mask, args):
    """Return boxes (x, y, w, h, peak, area) where after differs from before.

    Both inputs are temporal medians, so sensor noise and swaying foliage are
    already averaged out. A global brightness offset (auto-exposure settling
    differently) is removed before thresholding.
    """
    d = after - before
    d -= np.median(d[mask > 0])
    ad = np.abs(d) * (mask > 0)
    binm = (ad > args.diff_thresh).astype(np.uint8)
    binm = cv2.morphologyEx(binm, cv2.MORPH_OPEN, np.ones((3, 3), np.uint8))
    binm = cv2.morphologyEx(binm, cv2.MORPH_CLOSE, np.ones((9, 9), np.uint8))
    n, _, stats, _ = cv2.connectedComponentsWithStats(binm, connectivity=8)
    boxes = []
    for i in range(1, n):
        x, y, w, h, area = stats[i]
        if area < args.min_area:
            continue
        # Peak brightness the spot reaches in either state. Lamps, lit windows,
        # headlights and their reflections come close to clipping; things that
        # only reflect street lighting at night stay well below.
        peak = float(max(raw_before[y : y + h, x : x + w].max(), raw_after[y : y + h, x : x + w].max()))
        if not args.min_peak <= peak <= args.max_peak:
            continue  # too dark to show anything, or a light source
        # A patch that merely got brighter or dimmer keeps its pattern; a new
        # object replaces it. Drop near-perfect before/after correlation.
        px, py = max(6, w // 2), max(6, h // 2)
        sl = np.s_[max(y - py, 0) : y + h + py, max(x - px, 0) : x + w + px]
        p, q = before[sl] - before[sl].mean(), after[sl] - after[sl].mean()
        if float((p * q).sum()) > args.max_similarity * float(np.linalg.norm(p) * np.linalg.norm(q)):
            continue
        boxes.append((int(x), int(y), int(w), int(h), peak, int(area)))
    return boxes


def box_changed(before, now, box, offset, args) -> bool:
    """True when the box region of `now` differs from `before`."""
    x, y, w, h = box[:4]
    d = now[y : y + h, x : x + w] - before[y : y + h, x : x + w]
    return float((np.abs(d - offset) > args.diff_thresh).mean()) > 0.15


def box_holds(before, after, now, box) -> bool:
    """True when `now` still shows the same change that `after` introduced.

    Correlates (now - before) with (after - before) around the box. High means
    the new thing is still there looking the same; low means the spot reverted
    or changed in some unrelated way (a window light going out later does not
    line up with the original step, so it is not that step persisting).
    """
    x, y, w, h = box[:4]
    # Pad the box so the new thing is seen against its surroundings, then
    # compare zero-mean patterns: street lighting drifts by several grey
    # levels over a night, which shifts a whole patch but not its structure.
    px, py = max(4, w // 2), max(4, h // 2)
    sl = np.s_[max(y - py, 0) : y + h + py, max(x - px, 0) : x + w + px]
    step = after[sl] - before[sl]
    cur = now[sl] - before[sl]
    step = step - step.mean()
    cur = cur - cur.mean()
    ns, nc = float(np.linalg.norm(step)), float(np.linalg.norm(cur))
    if ns <= 0 or nc <= 0:
        return False
    return float((cur * step).sum()) / (ns * nc) >= 0.5 and 0.4 <= nc / ns <= 3.0


def activity_near(moves, box, args):
    """Frames in which something moved up to and around a changed spot.

    Waste does not arrive by itself: somebody walks or drives up, stays a
    moment and leaves. That shows as movement next to the spot (not only on
    it) over several frames. A lamp or window switching, a shadow shifting or
    the exposure stepping changes the spot itself in a single frame with
    nothing moving around it, which is what this rejects.

    Returns the (clip, idx, strength) of qualifying frames, strongest first,
    or [] when the change happened with nobody there.
    """
    x, y, w, h = box[:4]
    gh, gw = H // GRID, W // GRID
    bx0, by0 = x // GRID, y // GRID
    bx1, by1 = (x + w) // GRID + 1, (y + h) // GRID + 1
    r = max(args.activity_radius // GRID, max(bx1 - bx0, by1 - by0))
    nx0, ny0, nx1, ny1 = max(bx0 - r, 0), max(by0 - r, 0), min(bx1 + r, gw), min(by1 + r, gh)
    around = np.zeros((gh, gw), bool)
    around[ny0:ny1, nx0:nx1] = True
    around[max(by0 - 1, 0) : by1 + 1, max(bx0 - 1, 0) : bx1 + 1] = False  # the spot itself
    hits = []
    for clip, idx, cells in moves:
        n = int((cells & around).sum())
        if n >= args.activity_cells:
            hits.append((clip, idx, n))
    if len(hits) < args.min_activity:
        return []
    return sorted(hits, key=lambda t: -t[2])


class Session:
    """One camera's view while the car stays parked in one spot.

    Frames are reduced to keyframes (medians of motion-free runs). Fly-tipping
    then shows up as a step between two consecutive keyframes that never
    reverts for the rest of the session; headlights, security lights and
    vehicles that stop briefly all revert and are dropped.
    """

    def __init__(self, args, mask):
        self.args = args
        self.mask = mask
        self.prev = None
        self.quiet = []  # [(idx, blurred frame)]
        self.busy = []
        self.moves = []
        self.keys: list[Keyframe] = []
        self.since_key = 10**9
        self.dirty = True  # motion seen since the last keyframe

    def feed(self, clip: Clip, idx: int, gray: np.ndarray):
        """Consume one frame."""
        a = self.args
        g = cv2.GaussianBlur(gray, (5, 5), 0)
        if self.prev is None:
            self.prev = g
            return
        diff = cv2.absdiff(g, self.prev)
        self.prev = g
        moving = (diff > a.motion_thresh) & (self.mask > 0)
        motion = float(moving.mean())
        self.since_key += 1
        if motion > a.motion_frac:
            self.quiet = []
            self.dirty = True
            if len(self.moves) < a.max_moves:
                cells = moving.reshape(H // GRID, GRID, W // GRID, GRID).sum(axis=(1, 3)) >= 4
                self.moves.append((clip, idx, cells))
            self.busy.append((clip, idx, motion))
            if len(self.busy) > 64:  # keep the busiest, bounded
                self.busy = sorted(self.busy, key=lambda t: -t[2])[:32]
            return
        if self.quiet and self.quiet[0][0] > idx:
            self.quiet = []  # run would straddle a file boundary; restart it
        self.quiet.append((idx, g))
        if len(self.quiet) < a.quiet_frames:
            return
        if self.dirty or self.since_key >= a.key_every:
            img = np.median(np.stack([f for _, f in self.quiet]), axis=0).astype(np.uint8)
            first = self.quiet[0][0]
            self.keys.append(
                Keyframe(
                    img, clip, first, idx, real_time(clip, first, a.capture_fps), self.busy, self.moves
                )
            )
            self.busy = []
            self.moves = []
            self.dirty = False
            self.since_key = 0
        self.quiet = []

    def candidates(self):
        """Yield (before, after, latest, boxes, info) for steps that never revert."""
        a = self.args
        keys = self.keys
        blur = [cv2.GaussianBlur(k.img, (0, 0), 2).astype(np.float32) for k in keys]
        m = self.mask > 0
        level = [float(np.median(b[m])) for b in blur]
        # How often each pixel changed between consecutive keyframes over the
        # whole session. Trees in the wind, the sky and rain on the glass
        # change again and again; a dumped object changes its spot once.
        churn = np.zeros(blur[0].shape, np.float32) if blur else None
        for j in range(len(blur) - 1):
            churn += np.abs(blur[j + 1] - blur[j] - (level[j + 1] - level[j])) > a.diff_thresh
        for i in range(len(keys) - 1):
            boxes = changed_regions(blur[i], blur[i + 1], keys[i].img, keys[i + 1].img, self.mask, a)
            if not boxes:
                continue
            later = range(i + 2, len(keys))
            # Global brightness drift (auto-exposure) between keyframes, taken
            # as the difference of scene medians: cheap enough for every pair.
            offsets = {j: level[j] - level[i] for j in range(max(0, i - a.stable_keys), len(keys))}
            observed = (keys[-1].time - keys[i + 1].time).total_seconds()
            kept = []
            active = []
            for b in boxes:
                # Only the ground can be fly-tipped: skip spots up in the sky,
                # treetops and house fronts, and (front camera) our own bonnet,
                # which mirrors the sky.
                x, y, w, h = b[:4]
                cy = (y + h / 2) / H
                floor = a.bonnet_line if keys[i].clip.cam == "F" else 1.0
                if not a.horizon <= cy <= floor:
                    continue
                # Changes other than this step at the spot, over the session.
                c = float(churn[y : y + h, x : x + w].mean()) - 1
                if c > a.max_churn:
                    continue
                # The spot must have been stable beforehand ...
                past = range(max(0, i - a.stable_keys), i)
                flicker = sum(box_changed(blur[i], blur[j], b, offsets[j], a) for j in past)
                if past and flicker > len(past) * 0.34:
                    continue
                # ... and keep showing the same change in (nearly) every later keyframe.
                hits = sum(box_holds(blur[i], blur[i + 1], blur[j], b) for j in later)
                if hits < a.persist_frac * len(later):
                    continue
                seen = activity_near(keys[i + 1].moves, b, a)
                if seen or a.no_activity_check:
                    kept.append(b)
                    active += seen
            if kept and (observed >= a.min_persist or a.include_unconfirmed):
                info = {
                    "observed_after_s": observed,
                    "confirmed_persistent": observed >= a.min_persist,
                    "later_keyframes": len(later),
                    "activity_frames": len({(c.path.name, n) for c, n, _ in active}),
                    "_active": active,
                }
                yield keys[i], keys[i + 1], keys[-1], kept, info


def real_time(clip: Clip, idx: int, capture_fps: float) -> dt.datetime:
    """Wall-clock time of a frame in a time-lapse clip."""
    return clip.start + dt.timedelta(seconds=idx / capture_fps)


def crop_triptych(stills: dict, box) -> np.ndarray | None:
    """Zoomed before/after/latest crops of one changed spot, side by side."""
    x, y, w, h = box[:4]
    sx, sy = 1920 / W, 1080 / H
    cx, cy = (x + w / 2) * sx, (y + h / 2) * sy
    r = max(max(w * sx, h * sy) * 0.9, 130)
    x0, x1 = int(max(cx - r * 4 / 3, 0)), int(min(cx + r * 4 / 3, 1920))
    y0, y1 = int(max(cy - r, 0)), int(min(cy + r, 1080))
    row = []
    for label in ("before", "after", "latest"):
        img = stills.get(label)
        if img is None:
            return None
        c = cv2.resize(img[y0:y1, x0:x1], (448, 336), interpolation=cv2.INTER_CUBIC)
        cv2.putText(c, label.upper(), (6, 22), cv2.FONT_HERSHEY_SIMPLEX, 0.7, (0, 255, 255), 2)
        row.append(c)
    return np.hstack(row)


def vlm_triage(images: list[np.ndarray], args) -> dict:
    """Ask a vision LLM what happened at a spot; returns its parsed verdict."""
    content = [{"type": "text", "text": args.vlm_prompt}]
    for image in images:
        ok, jpg = cv2.imencode(".jpg", image, [cv2.IMWRITE_JPEG_QUALITY, 90])
        b64 = base64.b64encode(jpg.tobytes()).decode()
        content.append({"type": "image_url", "image_url": {"url": f"data:image/jpeg;base64,{b64}"}})
    body = {
        "model": args.vlm_model,
        "temperature": 0,
        "messages": [{"role": "user", "content": content}],
    }
    req = urllib.request.Request(
        args.vlm_url.rstrip("/") + "/chat/completions",
        json.dumps(body).encode(),
        {"Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=args.vlm_timeout) as r:
            text = json.load(r)["choices"][0]["message"]["content"]
        m = re.search(r"\{.*\}", text, re.S)
        return json.loads(m[0]) if m else {"verdict": "unclear", "change": text[:300]}
    except Exception as e:  # triage is best-effort; never lose a candidate over it
        return {"verdict": "unclear", "change": f"triage failed: {e}"}


VLM_PROMPT = (
    "You are reviewing stills from a parked car's dashcam (day or night), looking "
    "for fly-tipping or littering: waste such as bin bags, boxes, furniture, "
    "mattresses, rubble or tyres left on the ground, verge or pavement. "
    "Image 1 shows one spot three times: BEFORE (left), AFTER (middle) and LATER "
    "(right); something in the centre changed between BEFORE and AFTER. Image 2, "
    "if present, is a grid of whole-scene frames captured in between, while "
    "something was moving near that spot. Most of these changes are harmless, so "
    "be sceptical. Describe who or what was there and what differs afterwards, "
    "then classify. Reply with JSON only: "
    '{"activity": "<who/what was at the spot, one sentence>", "change": "<what '
    'differs afterwards, one sentence>", "verdict": "dumped_object"|'
    '"person_no_object"|"vehicle"|"light"|"shadow"|"unreadable"|"moved_object"|'
    '"nothing_visible", "confidence": <0-1>}. '
    '"dumped_object": an object with a clear outline, which you can name, is '
    "resting on the ground in both AFTER and LATER and is absent in BEFORE. "
    '"person_no_object": a person was at the spot but nothing new is left. '
    '"vehicle": a vehicle arrived, left or moved. "light": lamps, windows, '
    'headlights or reflections changed. "shadow": shade or sunlight moved. '
    '"unreadable": the crops are too dark, grainy, blurred or wet to make out '
    "objects. A darker or lighter patch, a smudge or grain is not an object. If "
    "you cannot name a distinct new object, do not choose dumped_object."
)

SUSPICIOUS = {"dumped_object", "unclear"}  # unclear = triage failed; never drop those silently


def scan_camera(clips: list[Clip], args, mask) -> list[Session]:
    """Decode one camera's clips in order and split them into parking sessions."""
    sessions = []
    cur = None
    prev_end = None
    for clip in clips:
        if prev_end is None or abs((clip.start - prev_end).total_seconds()) > args.session_gap:
            cur = Session(args, mask)  # not contiguous: the car was driven in between
            sessions.append(cur)
        n = 0
        for idx, gray in frames(clip, args.ffmpeg):
            cur.feed(clip, idx, gray)
            n = idx + 1
        prev_end = clip.start + dt.timedelta(seconds=n / args.capture_fps)
        if args.debug:
            print(f"# {clip.path.name}: {n} frames, {len(cur.keys)} keyframes", file=sys.stderr, flush=True)
    return sessions


def write_event(before, after, latest, boxes, info, args) -> dict | None:
    """Write the evidence bundle for one candidate and return its metadata."""
    area = sum(b[5] for b in boxes)
    if area > args.max_area_frac * W * H:
        return None  # whole scene changed: exposure jump, car nudged
    clip = after.clip
    name = f"{before.time:%Y%m%d_%H%M%S}_{clip.cam}"
    d = args.out / name
    d.mkdir(parents=True, exist_ok=True)

    stills = {
        "before": grab(before.clip, before.last, args.ffmpeg),
        "after": grab(after.clip, after.first, args.ffmpeg),
        "latest": grab(latest.clip, latest.last, args.ffmpeg),
    }
    for label, img in stills.items():
        if img is not None:
            cv2.imwrite(str(d / f"{label}.jpg"), img)  # untouched frames: the evidence
    if stills["after"] is not None:
        marked = stills["after"].copy()
        sx, sy = 1920 / W, 1080 / H
        for x, y, w, h, *_ in boxes:
            p1 = (int(x * sx) - 12, int(y * sy) - 12)
            p2 = (int((x + w) * sx) + 12, int((y + h) * sy) + 12)
            cv2.rectangle(marked, p1, p2, (0, 0, 255), 3)
        cv2.imwrite(str(d / "where.jpg"), marked)

    # Filmstrip: the frames with the most going on between the two states.
    # Prefer frames with movement right by the spot over the globally busiest.
    seen = {(c.path.name, n): (c, n, m) for c, n, m in info.pop("_active", [])}
    ranked = sorted(seen.values(), key=lambda t: -t[2]) or sorted(after.busy, key=lambda t: -t[2])
    picks = sorted(ranked[:6], key=lambda t: (t[0].start, t[1]))
    tiles = [t for t in (grab(c, i, args.ffmpeg) for c, i, _ in picks) if t is not None]
    strip = None
    if tiles:
        tiles = [cv2.resize(t, (960, 540)) for t in tiles]
        while len(tiles) % 3:
            tiles.append(np.zeros_like(tiles[0]))
        strip = np.vstack([np.hstack(tiles[i : i + 3]) for i in range(0, len(tiles), 3)])
        cv2.imwrite(str(d / "during.jpg"), strip)

    # One zoomed before/after/latest strip per changed spot (largest first),
    # judged together with the frames of whoever was there.
    verdicts = []
    for n, box in enumerate(sorted(boxes, key=lambda b: -b[5])[: args.max_spots]):
        trip = crop_triptych(stills, box)
        if trip is None:
            continue
        cv2.imwrite(str(d / f"spot{n}.jpg"), trip)
        if args.vlm_url:
            images = [trip]
            if strip is not None:
                images.append(cv2.resize(strip, (1344, strip.shape[0] * 1344 // strip.shape[1])))
            verdicts.append(vlm_triage(images, args))

    # The original footage of the activity, stream-copied (no re-encode).
    if before.clip is after.clip:
        ss = max(before.last / 30 - 1, 0)
        dur = (after.first - before.last) / 30 + 2
        subprocess.run(
            [args.ffmpeg, "-v", "error", "-y", "-ss", f"{ss:.2f}", "-i", str(clip.path),
             "-t", f"{dur:.2f}", "-c", "copy", str(d / "event.mp4")],
        )  # fmt: skip

    meta = {
        "id": name,
        "camera": "front" if clip.cam == "F" else "rear",
        "start": real_time(before.clip, before.last, args.capture_fps).isoformat(timespec="seconds"),
        "end": after.time.isoformat(timespec="seconds"),
        "source": sorted({before.clip.path.name, after.clip.path.name}),
        "source_offset_s": round(before.last / 30, 1),
        "changed_px": area,
        "boxes": [dict(zip(("x", "y", "w", "h", "peak"), b[:5])) for b in boxes],
        **info,
    }
    if verdicts:
        meta["triage"] = verdicts
        meta["suspicious"] = any(v.get("verdict") in SUSPICIOUS for v in verdicts)
    else:
        meta["suspicious"] = True  # no triage available: a human has to look
    (d / "event.json").write_text(json.dumps(meta, indent=2))
    return meta


def write_index(out: pathlib.Path):
    """Rebuild index.html: every event ever found, newest first, for a quick skim."""
    events = []
    for f in out.glob("*/event.json"):
        try:
            events.append(json.loads(f.read_text()))
        except ValueError:
            continue
    events.sort(key=lambda e: e["start"], reverse=True)
    flagged, cleared = [], []
    for e in events:
        d = html.escape(e["id"])
        note = "<br>".join(
            html.escape(f'{v.get("verdict")}: {v.get("activity", "")} {v.get("change", "")}')
            for v in e.get("triage", [])
        )
        imgs = "".join(
            f'<a href="{d}/where.jpg"><img loading="lazy" src="{d}/{p.name}"></a>'
            for p in sorted((out / e["id"]).glob("spot*.jpg"))
        )
        if (out / e["id"] / "during.jpg").exists():
            imgs += f'<a href="{d}/during.jpg"><img loading="lazy" src="{d}/during.jpg"></a>'
        row = (
            f'<section><h2>{html.escape(e["start"].replace("T", " "))} &middot; {e["camera"]}'
            f' <small><a href="{d}/event.mp4">clip</a> <a href="{d}/">files</a></small></h2>'
            f"<p>{note}</p>{imgs}</section>"
        )
        (flagged if e.get("suspicious", True) else cleared).append(row)
    page = (
        "<!doctype html><meta charset=utf-8><title>Dashcam: possible fly-tipping</title>"
        "<style>body{background:#111;color:#ddd;font:14px sans-serif;margin:16px;max-width:1344px}"
        "img{max-width:100%;display:block;margin:4px 0}a{color:#8cf}h2{font-size:15px;margin:18px 0 2px}"
        "small{font-weight:normal;margin-left:8px}details{margin-top:32px;opacity:.6}</style>"
        "<h1>Possible fly-tipping</h1>"
        "<p>Someone was at a spot and it looked different afterwards. Top strip: the spot before / "
        "after / at the end of that parking session. Below it: frames of whoever was there.</p>"
        + ("".join(flagged) or "<p>Nothing flagged.</p>")
        + (f"<details><summary>{len(cleared)} cleared by triage</summary>{''.join(cleared)}</details>" if cleared else "")
    )
    (out / "index.html").write_text(page)


def main() -> int:
    """CLI entry point."""
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("inputs", nargs="+", type=pathlib.Path, help="clips or folders")
    ap.add_argument("-o", "--out", type=pathlib.Path, required=True)
    ap.add_argument("--state", type=pathlib.Path, help="JSON list of clips already scanned")
    ap.add_argument("--ffmpeg", default="ffmpeg")
    ap.add_argument("--capture-fps", type=float, default=2.0, help="real frames/s of the time-lapse")
    ap.add_argument("--session-gap", type=float, default=20, help="s between files that means the car moved")
    ap.add_argument("--motion-thresh", type=int, default=14)
    ap.add_argument("--motion-frac", type=float, default=0.0015)
    ap.add_argument("--quiet-frames", type=int, default=16)
    ap.add_argument("--key-every", type=int, default=120, help="frames between keyframes when nothing moves")
    ap.add_argument("--stable-keys", type=int, default=5)
    ap.add_argument("--persist-frac", type=float, default=0.9)
    ap.add_argument("--min-persist", type=float, default=600, help="s a change must be observed to count as confirmed")
    ap.add_argument("--diff-thresh", type=float, default=9.0)
    ap.add_argument("--include-unconfirmed", action="store_true", help="also report changes seen for less than --min-persist")
    ap.add_argument("--min-peak", type=float, default=64, help="ignore spots darker than this in both states")
    ap.add_argument("--max-peak", type=float, default=235, help="ignore spots this bright in either state (lights)")
    ap.add_argument("--max-similarity", type=float, default=0.95, help="before/after correlation above which a spot is only a lighting change")
    ap.add_argument("--min-activity", type=int, default=3, help="frames with movement next to a spot for it to count")
    ap.add_argument("--activity-radius", type=int, default=48, help="px (at 640x360) around a spot searched for movement")
    ap.add_argument("--activity-cells", type=int, default=2, help="moving 8px cells next to the spot for a frame to count")
    ap.add_argument("--max-moves", type=int, default=1200, help="motion maps kept per gap between keyframes")
    ap.add_argument("--no-activity-check", action="store_true", help="also report changes nobody was seen making")
    ap.add_argument("--horizon", type=float, default=0.45, help="fraction of the height above which spots are ignored (sky, trees)")
    ap.add_argument("--bonnet-line", type=float, default=0.80, help="fraction of the height below which front-camera spots are ignored (own bonnet)")
    ap.add_argument("--max-churn", type=float, default=3, help="other keyframe steps a spot may change in over the session")
    ap.add_argument("--min-area", type=int, default=60, help="px at 640x360")
    ap.add_argument("--max-area-frac", type=float, default=0.35)
    ap.add_argument("--osd-top", type=float, default=0.93)
    ap.add_argument("--max-spots", type=int, default=3, help="changed spots triaged per event")
    ap.add_argument("--vlm-url", help="OpenAI-compatible base URL, e.g. http://host:11434/v1")
    ap.add_argument("--vlm-model", default="")
    ap.add_argument("--vlm-timeout", type=int, default=300)
    ap.add_argument("--vlm-prompt", default=VLM_PROMPT)
    ap.add_argument("--cache", type=pathlib.Path, help="pickle of decoded sessions (tuning aid)")
    ap.add_argument("--debug", action="store_true")
    args = ap.parse_args()

    clips = []
    for p in args.inputs:
        files = sorted(p.rglob("*")) if p.is_dir() else [p]
        clips += [c for c in map(parse_clip, files) if c]
    done = set()
    if args.state and args.state.exists():
        done = set(json.loads(args.state.read_text()))
    clips = sorted((c for c in clips if c.path.name not in done), key=lambda c: c.start)
    args.out.mkdir(parents=True, exist_ok=True)

    mask = np.ones((H, W), np.uint8)
    mask[int(H * args.osd_top) :, :] = 0  # burnt-in OSD strip

    if args.cache and args.cache.exists():
        sessions = pickle.loads(args.cache.read_bytes())
        for s in sessions:
            s.args = args
    else:
        cams = sorted({c.cam for c in clips})
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            parts = pool.map(lambda cam: scan_camera([c for c in clips if c.cam == cam], args, mask), cams)
        sessions = [s for part in parts for s in part]
        if args.cache:
            for s in sessions:
                s.prev, s.quiet = None, []
            args.cache.write_bytes(pickle.dumps(sessions))

    found = []
    for s in sessions:
        for before, after, latest, boxes, info in s.candidates():
            meta = write_event(before, after, latest, boxes, info, args)
            if meta:
                found.append(meta)
                print(json.dumps(meta), flush=True)

    if args.state:
        args.state.write_text(json.dumps(sorted(done | {c.path.name for c in clips})))
    (args.out / "last-run.json").write_text(json.dumps({"clips": len(clips), "events": found}, indent=2))
    write_index(args.out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
