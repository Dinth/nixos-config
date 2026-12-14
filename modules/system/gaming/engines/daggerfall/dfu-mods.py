#!/usr/bin/env python3
"""Keep Daggerfall Unity's mods in sync with a curated Nexus Mods list.

Purpose:
    The list is a Nexus Mods collection (pinned to a revision) plus extra
    mods, both given in a JSON config built by Nix. Daggerfall Unity mods are
    Unity asset bundles built per platform, so every file the collection pins
    for Windows is swapped for the same mod's Linux build. Without Nexus
    Premium archives cannot be fetched by API, so each missing one is opened
    in the browser for a manual "Slow download" and picked up from the
    downloads folder. With a Premium account's API key (NEXUS_API_KEY, else
    the one umo stored in ~/.config/umomwd/config.json) archives are fetched
    directly instead, and only what that fails for is opened in the browser
    (not at all with DFU_MODS_NO_BROWSER=1). Archives are unpacked into a staging area
    ($XDG_DATA_HOME/daggerfall-unity/mods); the daggerfall-unity launcher
    calls `dfu-mods deploy` to link them into its per-user game tree.

    Commands:
        plan            show what the list resolves to and what is missing
        sync            download and unpack missing mods, drop unlisted ones
        deploy GAMEDIR  link staged mods into a Daggerfall Unity install

Dependencies:
    Python 3 standard library, 7zz (with RAR support) and xdg-open on PATH.
    Network access to api.nexusmods.com for plan/sync.

Author: AI (Claude), for nixos-config.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from pathlib import Path

API = "https://api.nexusmods.com/v2/graphql"
API_V1 = "https://api.nexusmods.com/v1"
USER_AGENT = "dfu-mods/1.0 (nixos-config)"
# File categories that are still offered for download.
LIVE = {"MAIN", "OPTIONAL", "UPDATE", "MISCELLANEOUS"}
PLATFORM_OTHER = re.compile(r"windows|win64|win32|\bwin\b|osx|macos|\bmac\b|android", re.I)
PLATFORM_LINUX = re.compile(r"linux", re.I)
# StreamingAssets folders mods may drop loose files into, keyed by lower-case
# name, with the spelling Daggerfall Unity expects on a case-sensitive disk.
LOOSE_DIRS = {
    name.lower(): name
    for name in (
        "BIOGs", "Books", "Factions", "Fonts", "Models", "Presets",
        "QuestPacks", "Quests", "Sound", "SoundFonts", "SpellIcons",
        "Tables", "Text", "Textures", "WorldData",
    )
}
STATE_FILE = ".dfu-mods.json"


def xdg(var: str, default: str) -> Path:
    """Return an XDG base directory, honouring the environment override."""
    return Path(os.environ.get(var) or Path.home() / default)


DATA = xdg("XDG_DATA_HOME", ".local/share") / "daggerfall-unity"
STAGING = DATA / "mods"
ORDER_FILE = STAGING / "order.json"
ARCHIVES = xdg("XDG_CACHE_HOME", ".cache") / "dfu-mods" / "archives"


def downloads_dir() -> Path:
    """Locate the browser download folder (xdg-user-dirs, else ~/Downloads)."""
    try:
        out = subprocess.run(
            ["xdg-user-dir", "DOWNLOAD"], capture_output=True, text=True, check=True
        ).stdout.strip()
        if out and out != str(Path.home()):
            return Path(out)
    except (OSError, subprocess.CalledProcessError):
        pass
    return Path.home() / "Downloads"


@dataclass
class NexusFile:
    """One downloadable file of a Nexus mod."""

    file_id: int
    name: str
    uri: str
    category: str
    date: int

    @staticmethod
    def parse(raw: dict) -> "NexusFile":
        """Build from a GraphQL file node."""
        return NexusFile(
            int(raw["fileId"]), raw["name"], raw["uri"], raw.get("category") or "", int(raw.get("date") or 0)
        )

    @property
    def legacy_name(self) -> str | None:
        """The download's file name, for files whose uri still carries it.

        Newer uploads have an opaque storage path as uri instead.
        """
        return None if "/" in self.uri else self.uri


@dataclass
class Mod:
    """A mod in the resolved list and the files chosen for it."""

    mod_id: int
    name: str
    files: list[NexusFile] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)
    # For archives of bare loose files (no StreamingAssets-style folder): the
    # StreamingAssets subfolder their contents go into ("looseTo" in config).
    loose_to: str | None = None


def api_key() -> str | None:
    """The Nexus API key: NEXUS_API_KEY, else the one umo (OpenMW) stored."""
    key = os.environ.get("NEXUS_API_KEY")
    if key:
        return key
    try:
        cfg = json.loads((xdg("XDG_CONFIG_HOME", ".config") / "umomwd" / "config.json").read_text())
    except (OSError, ValueError):
        return None
    return cfg.get("NEXUS_API_KEY") or None


def v1(path: str, key: str) -> object:
    """GET a Nexus v1 API path with the API key."""
    req = urllib.request.Request(f"{API_V1}/{path}", headers={"apikey": key, "User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=60) as resp:
        return json.load(resp)


def is_premium(key: str) -> bool:
    """True when the key's account may fetch download links by API."""
    try:
        return bool(v1("users/validate.json", key).get("is_premium"))  # type: ignore[union-attr]
    except (urllib.error.URLError, TimeoutError, ValueError):
        return False


def api_download(game: str, mod: Mod, f: NexusFile, key: str) -> Path | None:
    """Fetch one file straight into the archive cache (Premium only).

    Saved as <file id>--<file name>, the name the browser route gets too.
    """
    base = f"games/{game}/mods/{mod.mod_id}/files/{f.file_id}"
    part: Path | None = None
    try:
        name = v1(f"{base}.json", key)["file_name"]  # type: ignore[index]
        links = v1(f"{base}/download_link.json", key)
        # The CDN link carries the raw file name, spaces included.
        url = urllib.parse.quote(links[0]["URI"], safe=":/?&=%+@")  # type: ignore[index]
        target = ARCHIVES / f"{f.file_id}--{name}"
        part = target.with_name(target.name + ".part")
        req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        with urllib.request.urlopen(req, timeout=120) as resp, open(part, "wb") as out:
            shutil.copyfileobj(resp, out, 1 << 20)
        part.rename(target)
        return target
    except (urllib.error.URLError, TimeoutError, OSError, ValueError, KeyError, IndexError) as err:
        # A half-written .part must not survive: cached_archive would never
        # pick it, but the NAS mirror sync would keep a copy forever.
        if part is not None:
            part.unlink(missing_ok=True)
        print(f"  API download failed for {mod.name}: {f.name}: {err}")
        return None


def graphql(query: str, variables: dict | None = None) -> dict:
    """Run a Nexus Mods GraphQL query (public, no API key), retrying briefly."""
    body = json.dumps({"query": query, "variables": variables or {}}).encode()
    for attempt in range(4):
        req = urllib.request.Request(
            API, data=body, headers={"Content-Type": "application/json", "User-Agent": USER_AGENT}
        )
        try:
            with urllib.request.urlopen(req, timeout=60) as resp:
                data = json.load(resp)
        except (urllib.error.URLError, TimeoutError) as err:
            if attempt == 3:
                sys.exit(f"dfu-mods: Nexus API unreachable: {err}")
            time.sleep(2 * (attempt + 1))
            continue
        if data.get("errors"):
            sys.exit(f"dfu-mods: Nexus API error: {data['errors'][0].get('message')}")
        return data["data"]
    raise AssertionError("unreachable")


def platform(name: str) -> str:
    """Classify a file or path name as built for linux, another OS, or any."""
    if PLATFORM_LINUX.search(name):
        return "linux"
    if PLATFORM_OTHER.search(name):
        return "other"
    return "any"


def base_name(name: str) -> str:
    """Strip platform words, versions and punctuation to compare file variants."""
    name = PLATFORM_LINUX.sub("", PLATFORM_OTHER.sub("", name.lower()))
    return re.sub(r"[^a-z]+", "", name)


def mod_files(game_id: int, mod_ids: list[int]) -> dict[int, list[NexusFile]]:
    """Fetch the file lists of many mods, batching aliased queries."""
    result: dict[int, list[NexusFile]] = {}
    for start in range(0, len(mod_ids), 25):
        chunk = mod_ids[start:start + 25]
        fields = " ".join(
            f"m{m}: modFiles(modId: {m}, gameId: {game_id}) {{ fileId name uri category date }}" for m in chunk
        )
        data = graphql(f"query {{ {fields} }}")
        for m in chunk:
            result[m] = [NexusFile.parse(f) for f in data.get(f"m{m}") or []]
    return result


def mod_meta(game_id: int, mod_ids: list[int]) -> dict[int, tuple[str, list[tuple[int, str]]]]:
    """Fetch each mod's name and Nexus requirements (same game only)."""
    result: dict[int, tuple[str, list[tuple[int, str]]]] = {}
    # The API returns at most 20 nodes per legacyMods call.
    for start in range(0, len(mod_ids), 20):
        ids = ", ".join(f"{{gameId: {game_id}, modId: {m}}}" for m in mod_ids[start:start + 20])
        data = graphql(
            f"query {{ legacyMods(ids: [{ids}]) {{ nodes {{ modId name modRequirements"
            " { nexusRequirements { nodes { modId modName gameId } } } } } }"
        )
        for node in data["legacyMods"]["nodes"]:
            reqs = node["modRequirements"]["nexusRequirements"]["nodes"]
            result[int(node["modId"])] = (
                node["name"],
                [(int(r["modId"]), r["modName"]) for r in reqs if int(r.get("gameId") or game_id) == game_id],
            )
    return result


def current_build(pinned: NexusFile, candidates: list[NexusFile]) -> NexusFile | None:
    """Pick what to install for a file a collection pins.

    That is the pinned file itself unless it is built for Windows/macOS (then
    the mod's Linux build) or has since been superseded (then the current
    release of the same file). None if the mod has no Linux build at all.
    """
    needs_linux = platform(pinned.name) == "other"
    if not needs_linux and pinned.category in LIVE:
        return pinned

    def fits(f: NexusFile) -> bool:
        return platform(f.name) == "linux" if needs_linux else platform(f.name) != "other"

    want = base_name(pinned.name)
    same = [f for f in candidates if fits(f) and base_name(f.name) == want]
    live_same = [f for f in same if f.category in LIVE]
    if live_same:
        return max(live_same, key=lambda f: f.date)
    if not needs_linux:
        return pinned
    if same:
        return max(same, key=lambda f: f.date)
    # A Linux build named differently from the pinned Windows one.
    linux = [f for f in candidates if platform(f.name) == "linux"]
    live = [f for f in linux if f.category in LIVE] or linux
    return max(live, key=lambda f: f.date) if live else None


def pick_extra_files(spec: dict, files: list[NexusFile]) -> list[NexusFile]:
    """Choose the files of an extra mod: by name regex, else its newest MAIN file."""
    live = [f for f in files if f.category in LIVE]
    if spec.get("file"):
        rx = re.compile(spec["file"], re.I)
        live = [f for f in live if rx.search(f.name)]
    else:
        live = [f for f in live if f.category == "MAIN"]
    usable = [f for f in live if platform(f.name) != "other"]
    if any(platform(f.name) == "linux" for f in usable):
        usable = [f for f in usable if platform(f.name) == "linux"]
    if not usable:
        return []
    if spec.get("all"):
        return sorted(usable, key=lambda f: f.date)
    return [max(usable, key=lambda f: f.date)]


def resolve(cfg: dict) -> list[Mod]:
    """Turn the config into an ordered list of mods with Linux files."""
    game, game_id = cfg["game"], cfg["gameId"]
    coll = cfg["collection"]
    data = graphql(
        "query ($slug: String!, $rev: Int, $game: String!) { collectionRevision(slug: $slug,"
        " revision: $rev, domainName: $game, viewAdultContent: true) { revisionNumber modFiles"
        " { optional file { fileId name uri category date mod { modId name } } } } }",
        {"slug": coll["slug"], "rev": coll.get("revision"), "game": game},
    )["collectionRevision"]
    optional, exclude = set(cfg.get("optional", [])), set(cfg.get("exclude", []))

    mods: dict[int, Mod] = {}
    for entry in data["modFiles"]:
        raw = entry["file"]
        mod_id = int(raw["mod"]["modId"])
        if mod_id in exclude or (entry["optional"] and mod_id not in optional):
            continue
        mod = mods.setdefault(mod_id, Mod(mod_id, raw["mod"]["name"]))
        mod.files.append(NexusFile.parse(raw))

    extras = [e for e in cfg.get("extra", []) if e["modId"] not in exclude]
    all_files = mod_files(game_id, list(mods) + [e["modId"] for e in extras])

    for mod in mods.values():
        chosen = []
        for f in mod.files:
            pick = current_build(f, all_files.get(mod.mod_id, []))
            if pick is None:
                mod.warnings.append(f"no Linux build of '{f.name}', skipped")
                continue
            if pick.file_id != f.file_id:
                mod.notes.append(f"collection pins '{f.name}' ({f.category}), using file {pick.file_id}")
            chosen.append(pick)
        mod.files = list({f.file_id: f for f in chosen}.values())

    for spec in extras:
        files = all_files.get(spec["modId"], [])
        picked = pick_extra_files(spec, files)
        mod = mods.setdefault(spec["modId"], Mod(spec["modId"], spec.get("name") or f"mod {spec['modId']}"))
        if not picked:
            mod.warnings.append("no matching downloadable file")
        mod.files.extend(f for f in picked if f.file_id not in {g.file_id for g in mod.files})
        mod.loose_to = spec.get("looseTo")

    listed = set(mods)
    for mod_id, (name, reqs) in mod_meta(game_id, list(mods)).items():
        mod = mods[mod_id]
        if mod.name.startswith("mod "):
            mod.name = name
        for req_id, req_name in reqs:
            if req_id not in listed:
                mod.warnings.append(f"Nexus lists requirement {req_id} '{req_name}', not in the list")
    return list(mods.values())


def staged_state(mod_id: int) -> dict | None:
    """Return what is staged for a mod, or None."""
    path = STAGING / str(mod_id) / STATE_FILE
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return None


def is_current(mod: Mod) -> bool:
    """True if exactly this mod's chosen files are already unpacked."""
    state = staged_state(mod.mod_id)
    return bool(state) and sorted(state.get("fileIds", [])) == sorted(f.file_id for f in mod.files)


# Nexus names downloads <name>-<modId>-<version>-<upload time>.<ext>; a
# browser may append " (1)" to a name that already exists.
DOWNLOAD_TAIL = r"-.*-(?P<ts>\d{9,11})(?: \(\d+\))?\.(?:zip|7z|rar)$"


def norm(text: str) -> str:
    """Lower-case alphanumerics only, to compare names browsers may mangle."""
    return re.sub(r"[^a-z0-9]+", "", text.lower())


def cached_archive(f: NexusFile) -> Path | None:
    """Return the archive of a file already moved into the cache."""
    hits = sorted(
        p for p in ARCHIVES.glob(f"{f.file_id}--*") if p.is_file() and p.suffix != ".part"
    ) if ARCHIVES.is_dir() else []
    return hits[0] if hits else None


def find_download(mod_id: int, f: NexusFile, downloads: Path) -> Path | None:
    """Find a finished browser download of a Nexus file."""
    if not downloads.is_dir():
        return None
    by_name = []
    for p in downloads.iterdir():
        if not p.is_file():
            continue
        if f.legacy_name and (p.name == f.legacy_name or norm(p.name) == norm(f.legacy_name)):
            return p
        m = re.search(f"-{mod_id}" + DOWNLOAD_TAIL, p.name, re.I)
        if not m:
            continue
        if int(m["ts"]) == f.date:
            return p
        if norm(p.name[:m.start()]) == norm(f.name):
            by_name.append(p)
    # Same mod and file name but an unexpected time stamp: take the newest.
    return max(by_name, key=lambda p: p.stat().st_mtime) if by_name else None


def find_archive(mod_id: int, f: NexusFile, downloads: Path) -> Path | None:
    """Find a file's archive in the cache or the downloads folder."""
    return cached_archive(f) or find_download(mod_id, f, downloads)


def stable(path: Path) -> bool:
    """True once a download has stopped growing (browsers write in place)."""
    try:
        size = path.stat().st_size
        time.sleep(1)
        return size > 0 and path.stat().st_size == size
    except OSError:
        return False


def pick_dfmods(root: Path) -> list[Path]:
    """Select the .dfmod files for Linux out of an unpacked archive."""
    found = [p for p in root.rglob("*") if p.is_file() and p.name.lower().endswith(".dfmod")]
    rel = {p: str(p.relative_to(root)) for p in found}
    linux = [p for p in found if platform(rel[p]) == "linux"]
    neutral = [p for p in found if platform(rel[p]) == "any"]
    return linux + neutral if linux else neutral


def loose_roots(root: Path) -> list[tuple[Path, str]]:
    """Find StreamingAssets-style folders of loose files in an unpacked archive."""
    roots: list[tuple[Path, str]] = []
    sa_dirs = [p for p in root.rglob("*") if p.is_dir() and p.name.lower() == "streamingassets"]
    if sa_dirs:
        for sa in sa_dirs:
            if platform(str(sa.relative_to(root))) == "other":
                continue
            roots += [(c, LOOSE_DIRS[c.name.lower()]) for c in sa.iterdir() if c.is_dir() and c.name.lower() in LOOSE_DIRS]
        return roots
    for p in root.rglob("*"):
        rel = p.relative_to(root)
        if p.is_dir() and p.name.lower() in LOOSE_DIRS and len(rel.parts) <= 3 and platform(str(rel)) != "other":
            # Skip nested hits (Textures/Sound) once the outer one is taken.
            if not any(r in p.parents for r, _ in roots):
                roots.append((p, LOOSE_DIRS[p.name.lower()]))
    return roots


def unpack(mod: Mod, archives: dict[int, Path]) -> list[str]:
    """Unpack a mod's archives into its staging folder, replacing the old one."""
    STAGING.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix=f".{mod.mod_id}-", dir=STAGING))
    notes: list[str] = []
    try:
        out = work / "stage"
        (out / "Mods").mkdir(parents=True)
        for f in mod.files:
            src = work / f"x{f.file_id}"
            proc = subprocess.run(
                ["7zz", "x", "-y", "-bso0", "-bsp0", f"-o{src}", str(archives[f.file_id])],
                capture_output=True, text=True,
            )
            if proc.returncode != 0:
                raise RuntimeError(f"7zz failed on {archives[f.file_id].name}: {proc.stderr.strip()[-300:]}")
            dfmods = pick_dfmods(src)
            for p in dfmods:
                shutil.copy2(p, out / "Mods" / p.name)
            loose = loose_roots(src)
            for folder, canonical in loose:
                shutil.copytree(folder, out / "StreamingAssets" / canonical, dirs_exist_ok=True)
            if not dfmods and not loose and mod.loose_to:
                # Everything but the archive's read-me, as laid out.
                shutil.copytree(
                    src, out / "StreamingAssets" / mod.loose_to, dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns("readme*", "Readme*", "README*"),
                )
            elif not dfmods and not loose:
                notes.append(f"'{f.name}' contained no .dfmod or loose assets")
        state = {
            "modId": mod.mod_id,
            "name": mod.name,
            "fileIds": [f.file_id for f in mod.files],
            "uris": [f.uri for f in mod.files],
        }
        (out / STATE_FILE).write_text(json.dumps(state, indent=2))
        dest = STAGING / str(mod.mod_id)
        if dest.exists():
            shutil.rmtree(dest)
        out.rename(dest)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    return notes


def nexus_url(game: str, mod_id: int, file_id: int) -> str:
    """Link to a file's download page on Nexus Mods."""
    return f"https://www.nexusmods.com/{game}/mods/{mod_id}?tab=files&file_id={file_id}"


def cmd_plan(cfg: dict) -> int:
    """Print the resolved list with per-mod status."""
    mods = resolve(cfg)
    downloads = downloads_dir()
    for i, mod in enumerate(mods, 1):
        if not mod.files:
            status = "unavailable"
        elif is_current(mod):
            status = "installed"
        elif all(find_archive(mod.mod_id, f, downloads) for f in mod.files):
            status = "downloaded"
        else:
            status = "missing"
        print(f"{i:3d} {mod.mod_id:5d} {status:11s} {mod.name}")
        for f in mod.files:
            print(f"                  {f.file_id:6d} {f.category:8s} {f.name}")
        for n in mod.notes:
            print(f"                  - {n}")
        for w in mod.warnings:
            print(f"                  ! {w}")
    return 0


def cmd_sync(cfg: dict, batch: int) -> int:
    """Download what is missing, unpack it, and drop mods no longer listed."""
    mods = resolve(cfg)
    STAGING.mkdir(parents=True, exist_ok=True)
    ARCHIVES.mkdir(parents=True, exist_ok=True)
    listed = {str(m.mod_id) for m in mods}
    for d in STAGING.iterdir():
        if d.is_dir() and d.name.isdigit() and d.name not in listed:
            print(f"removing unlisted mod {d.name}")
            shutil.rmtree(d)
    ORDER_FILE.write_text(json.dumps([m.mod_id for m in mods]))
    for mod in mods:
        for w in mod.warnings:
            print(f"warning: {mod.name}: {w}")

    todo = [m for m in mods if m.files and not is_current(m)]
    downloads = downloads_dir()
    pending = [(m, f) for m in todo for f in m.files if not find_archive(m.mod_id, f, downloads)]
    key = api_key()
    if pending and key and is_premium(key):
        print(f"\nPremium account: fetching {len(pending)} file(s) by API")

        def fetch(item: tuple[Mod, NexusFile]) -> bool:
            path = api_download(cfg["game"], item[0], item[1], key)
            if path:
                print(f"  got {path.name}")
            return path is not None

        with ThreadPoolExecutor(max_workers=4) as pool:
            done = list(pool.map(fetch, pending))
        pending = [item for item, ok in zip(pending, done) if not ok]
    if pending and os.environ.get("DFU_MODS_NO_BROWSER"):
        print(f"\n{len(pending)} file(s) left; not opening pages (DFU_MODS_NO_BROWSER)")
        pending = []
    if pending:
        print(
            f"\n{len(pending)} file(s) to download. Pages open {batch} at a time; on each click"
            f" 'Manual download' (if shown), then 'Slow download'. Files are picked up from"
            f" {downloads}. Ctrl-C stops; run dfu-mods sync again to resume.\n"
        )
    opened: list[tuple[Mod, NexusFile]] = []
    try:
        while pending or opened:
            while pending and len(opened) < batch:
                mod, f = pending.pop(0)
                print(f"  opening {mod.name}: {f.name}")
                subprocess.Popen(
                    ["xdg-open", nexus_url(cfg["game"], mod.mod_id, f.file_id)],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True,
                )
                opened.append((mod, f))
            for item in list(opened):
                path = find_download(item[0].mod_id, item[1], downloads)
                if path and stable(path):
                    print(f"  got {path.name}")
                    opened.remove(item)
            time.sleep(2)
    except KeyboardInterrupt:
        print("\nstopped; already downloaded files are kept")

    failures = 0
    for mod in todo:
        found = {f.file_id: find_archive(mod.mod_id, f, downloads) for f in mod.files}
        if not all(found.values()):
            continue
        archives: dict[int, Path] = {}
        for fid, path in found.items():
            assert path is not None
            if path.parent != ARCHIVES:
                # Keyed by file id: newer uploads have no usable name in the API.
                target = ARCHIVES / f"{fid}--{path.name}"
                shutil.move(path, target)
                path = target
            archives[fid] = path
        try:
            for note in unpack(mod, archives):
                print(f"warning: {mod.name}: {note}")
            print(f"installed {mod.name}")
        except RuntimeError as err:
            failures += 1
            print(f"error: {mod.name}: {err}")
    missing = [m.name for m in mods if m.files and not is_current(m)]
    if missing:
        print(f"\n{len(missing)} mod(s) still missing: " + ", ".join(missing))
    return 1 if failures or missing else 0


def cmd_deploy(game: Path) -> int:
    """Link staged mods into a game tree (run by the launcher on every start)."""
    sa = game / "DaggerfallUnity_Data" / "StreamingAssets"
    if not sa.is_dir():
        sys.exit(f"dfu-mods: {sa} is not a Daggerfall Unity install")
    try:
        order = json.loads(ORDER_FILE.read_text())
    except (OSError, ValueError):
        return 0
    for idx, mod_id in enumerate(order):
        stage = STAGING / str(mod_id)
        if not (stage / STATE_FILE).is_file():
            continue
        mods_dir = stage / "Mods"
        if mods_dir.is_dir() and any(mods_dir.iterdir()):
            target = sa / "Mods" / f"{idx:03d}-{mod_id}"
            target.mkdir(parents=True, exist_ok=True)
            for p in mods_dir.iterdir():
                (target / p.name).symlink_to(p)
        loose = stage / "StreamingAssets"
        if loose.is_dir():
            for p in loose.rglob("*"):
                if p.is_dir():
                    continue
                dest = sa / p.relative_to(loose)
                dest.parent.mkdir(parents=True, exist_ok=True)
                if dest.is_symlink() or dest.exists():
                    dest.unlink()
                dest.symlink_to(p)
    return 0


def main(argv: list[str]) -> int:
    """Dispatch the subcommands."""
    cfg_path = os.environ.get("DFU_MODS_CONFIG")
    if len(argv) >= 2 and argv[1] == "deploy":
        if len(argv) != 3:
            sys.exit("usage: dfu-mods deploy GAMEDIR")
        return cmd_deploy(Path(argv[2]))
    if not cfg_path:
        sys.exit("dfu-mods: DFU_MODS_CONFIG is not set")
    cfg = json.loads(Path(cfg_path).read_text())
    cmd = argv[1] if len(argv) > 1 else "sync"
    if cmd == "plan":
        return cmd_plan(cfg)
    if cmd == "sync":
        return cmd_sync(cfg, int(os.environ.get("DFU_MODS_BATCH", "4")))
    sys.exit(f"usage: dfu-mods [plan|sync|deploy GAMEDIR]  (unknown command: {cmd})")


if __name__ == "__main__":
    sys.exit(main(sys.argv))
