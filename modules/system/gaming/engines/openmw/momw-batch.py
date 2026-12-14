"""Batch Nexus downloads for a Modding-OpenMW.com mod list on a free account.

Purpose:
    umo (the MOMW installer) opens one Nexus page at a time on a free account
    and waits, with no timeout, for that file's "Slow download" link, so one
    missed page stalls the whole list. This tool moves the clicking out of
    umo's loop so many pages can be worked through in parallel:

    open LIST [N]   Open the Nexus pages of the next N files of LIST that are
                    neither in umo's archive cache nor downloaded yet.
    status LIST     Count cached / downloaded / downloading / missing files.
    nxm URL         nxm:// link handler. While umo runs, the link goes to it;
                    otherwise the file is fetched into the download directory
                    under its Nexus archive name, which is where umo looks for
                    archives the user downloaded (it copies them into its cache
                    on the next `umo install`).
    cleanup LIST    Delete downloads that umo has already copied into its cache.

    Every file still needs its own click on Nexus: a free account may not
    download without one, and nothing here clicks for the user.

Dependencies:
    python3 (stdlib only), curl, xdg-open, xdg-user-dir, notify-send
    (optional), umo, and the Nexus API key that `umo setup` stores in
    ~/.config/umomwd/config.json.

Author:
    AI (Claude), for the nixos-config gaming module.
"""

import concurrent.futures
import fcntl
import json
import os
import re
import socket
import subprocess
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

HOME = Path.home()
XDG_CONFIG = Path(os.environ.get("XDG_CONFIG_HOME", HOME / ".config"))
XDG_CACHE = Path(os.environ.get("XDG_CACHE_HOME", HOME / ".cache"))
XDG_STATE = Path(os.environ.get("XDG_STATE_HOME", HOME / ".local/state"))

UMO_CONFIG = XDG_CONFIG / "umomwd/config.json"
UMO_SOCKET = ("127.0.0.1", 6666)
MOMW_LIST_API = "https://modding-openmw.com/api/lists/"
NEXUS_API = "https://api.nexusmods.com/v1"
USER_AGENT = "openmw-modlist-batch/1"

STATE_DIR = XDG_STATE / "openmw-modlist"
OPENED_FILE = STATE_DIR / "batch-opened.json"
NEXUS_CACHE = XDG_CACHE / "openmw-modlist/nexus"
NEXUS_CACHE_TTL = 6 * 3600
# A page opened this recently is still being worked on: don't reopen it.
REOPEN_AFTER = 30 * 60
# A .part file untouched this long belongs to a download that died.
STALE_PART = 120

# Nexus file categories umo never picks for a named file.
RETIRED = {"OLD_VERSION", "ARCHIVED", "DELETED", "REMOVED"}
# umo's helper.sanitize(): drops these characters from cache names.
SANITIZE_DROP = " -_()'.:"


def log(msg):
    """Print a progress line (journald picks it up for the nxm handler)."""
    print(msg, flush=True)


def die(msg):
    """Exit with an error message on stderr."""
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def notify(title, body):
    """Best-effort desktop notification (the nxm handler has no terminal)."""
    try:
        subprocess.run(
            ["notify-send", "--app-name=openmw-modlist", title, body],
            check=False,
            timeout=10,
        )
    except (OSError, subprocess.SubprocessError):
        pass


def umo_config():
    """Read umo's config.json (API key, cache dir); umo setup writes it."""
    try:
        cfg = json.loads(UMO_CONFIG.read_text())
    except (OSError, ValueError):
        die(f"no umo config at {UMO_CONFIG}; run openmw-modlist once first")
    if not cfg.get("NEXUS_API_KEY"):
        die("umo has no Nexus API key; run `umo setup`")
    return cfg


def download_dir():
    """umo's USER_DOWNLOAD_DIR default: the XDG download directory."""
    try:
        out = subprocess.run(
            ["xdg-user-dir", "DOWNLOAD"], capture_output=True, text=True, check=True
        ).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        out = ""
    return Path(out or HOME / "Downloads")


def http_json(url, api_key=None):
    """GET a JSON document, with the Nexus API key header when given."""
    headers = {"User-Agent": USER_AGENT, "Accept": "application/json"}
    if api_key:
        headers["apikey"] = api_key
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=60) as resp:
        return json.load(resp)


def sanitize(name):
    """Mirror umo's helper.sanitize() for archive-cache names."""
    return "".join(c for c in name if c not in SANITIZE_DROP)


def nexus_files(game, mod_id, api_key):
    """The mod's Nexus file list, cached for a few hours between runs."""
    path = NEXUS_CACHE / f"{game}-{mod_id}.json"
    try:
        if time.time() - path.stat().st_mtime < NEXUS_CACHE_TTL:
            return json.loads(path.read_text())
    except (OSError, ValueError):
        pass
    data = http_json(f"{NEXUS_API}/games/{game}/mods/{mod_id}/files.json", api_key)
    files = data.get("files", [])
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(files))
    tmp.replace(path)
    return files


def pick_file(files, info):
    """The Nexus file umo would take for one download_info entry.

    A pinned entry names its file id. Otherwise umo matches the file's name,
    and of several files with that name the newest current one wins.
    """
    if info.get("nexus_file_id"):
        want = int(info["nexus_file_id"])
        return next((f for f in files if f["file_id"] == want), None)
    name = info["file_name"].strip().casefold()
    same = [f for f in files if f["name"].strip().casefold() == name]
    current = [f for f in same if f.get("category_name") not in RETIRED]
    pool = current or same
    return max(pool, key=lambda f: f.get("uploaded_timestamp", 0), default=None)


NEXUS_URL = re.compile(r"nexusmods\.com/([^/]+)/mods/(\d+)")


def resolve(list_slug, api_key):
    """Every Nexus-hosted file of the list, with its archive name and version.

    Returns (entries, unresolved names). Direct downloads are left to umo.
    """
    try:
        mods = http_json(MOMW_LIST_API + urllib.parse.quote(list_slug))
    except OSError as e:
        die(f"cannot fetch mod list {list_slug!r} from modding-openmw.com: {e}")
    wanted = []
    for mod in mods:
        m = NEXUS_URL.search(mod.get("url") or "")
        if not m:
            continue
        for info in mod.get("download_info") or []:
            if info.get("direct_download"):
                continue
            wanted.append((mod, m.group(1), int(m.group(2)), info))

    pairs = {(game, mod_id) for _, game, mod_id, _ in wanted}
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        futures = {p: pool.submit(nexus_files, *p, api_key) for p in pairs}
    listing = {}
    for p, fut in futures.items():
        try:
            listing[p] = fut.result()
        except OSError as e:
            log(f"warning: no Nexus file list for {p[0]} mod {p[1]}: {e}")
            listing[p] = []

    entries, unresolved = [], []
    for mod, game, mod_id, info in wanted:
        f = pick_file(listing[(game, mod_id)], info)
        if f is None:
            unresolved.append(f"{mod['name']}: {info['file_name']}")
            continue
        entries.append(
            {
                "mod": mod["name"],
                "game": game,
                "mod_id": mod_id,
                "file_id": f["file_id"],
                "name": info["file_name"],
                "version": f.get("version") or "",
                "archive": f["file_name"],
                "size_kb": f.get("size_kb") or 0,
            }
        )
    return entries, unresolved


def cache_name(entry):
    """umo's archive-cache path for an entry: <mod>/<file>_<version>.archive."""
    stem = sanitize(entry["name"])
    if entry["version"]:
        stem += "_" + entry["version"]
    return Path(sanitize(entry["mod"])) / f"{stem}.archive"


def classify(entries, cache_dir, dl_dir):
    """Split entries into cached / downloaded / downloading / missing."""
    archive_cache = Path(cache_dir) / "archive-cache"
    now = time.time()
    groups = {"cached": [], "downloaded": [], "downloading": [], "missing": []}
    for e in entries:
        target = dl_dir / e["archive"]
        part = target.with_name(target.name + ".part")
        if (archive_cache / cache_name(e)).exists():
            groups["cached"].append(e)
        elif target.exists():
            groups["downloaded"].append(e)
        elif part.exists() and now - part.stat().st_mtime < STALE_PART:
            groups["downloading"].append(e)
        else:
            groups["missing"].append(e)
    return groups


def load_opened():
    """file_id -> when its page was last opened by `open`."""
    try:
        return {int(k): v for k, v in json.loads(OPENED_FILE.read_text()).items()}
    except (OSError, ValueError):
        return {}


def save_opened(opened):
    """Persist the opened-page timestamps, dropping expired ones."""
    now = time.time()
    keep = {k: v for k, v in opened.items() if now - v < REOPEN_AFTER}
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    tmp = OPENED_FILE.with_suffix(".tmp")
    tmp.write_text(json.dumps(keep))
    tmp.replace(OPENED_FILE)


def umo_running():
    """True while an umo install is listening for nxm links."""
    try:
        with socket.create_connection(UMO_SOCKET, timeout=1):
            return True
    except OSError:
        return False


def summary(groups, unresolved):
    """Print where the list stands."""
    total = sum(len(v) for v in groups.values())
    gb = sum(e["size_kb"] for e in groups["missing"]) / 1024 / 1024
    log(
        f"{total} Nexus files: {len(groups['cached'])} in umo's cache, "
        f"{len(groups['downloaded'])} downloaded, "
        f"{len(groups['downloading'])} downloading, "
        f"{len(groups['missing'])} to go ({gb:.1f} GB)"
    )
    if unresolved:
        log(f"{len(unresolved)} files not matched on Nexus (umo will ask for these):")
        for name in unresolved:
            log(f"  {name}")


def cmd_status(list_slug):
    """status LIST: counts only."""
    cfg = umo_config()
    entries, unresolved = resolve(list_slug, cfg["NEXUS_API_KEY"])
    groups = classify(entries, cfg.get("CACHE_DIR", XDG_CACHE / "umomwd"), download_dir())
    summary(groups, unresolved)


def cmd_open(list_slug, count):
    """open LIST [N]: open the next N pages that still need a click."""
    if umo_running():
        die(
            "umo is running and would take these links itself; stop it "
            "(Ctrl-C in its terminal), then run this again"
        )
    cfg = umo_config()
    entries, unresolved = resolve(list_slug, cfg["NEXUS_API_KEY"])
    dl_dir = download_dir()
    groups = classify(entries, cfg.get("CACHE_DIR", XDG_CACHE / "umomwd"), dl_dir)
    summary(groups, unresolved)

    opened = load_opened()
    now = time.time()
    todo = [
        e
        for e in groups["missing"]
        if now - opened.get(e["file_id"], 0) >= REOPEN_AFTER
    ][:count]
    if not todo:
        if groups["missing"]:
            log(
                "Every remaining page was opened in the last "
                f"{REOPEN_AFTER // 60} minutes; finish those tabs first."
            )
        else:
            log("Nothing left to click. Run openmw-modlist to install the list.")
        return

    log(f"Opening {len(todo)} Nexus pages; downloads go to {dl_dir}.")
    for e in todo:
        url = (
            f"https://www.nexusmods.com/{e['game']}/mods/{e['mod_id']}"
            f"?tab=files&file_id={e['file_id']}&nmm=1"
        )
        subprocess.run(["xdg-open", url], check=False)
        opened[e["file_id"]] = now
        # Keep the tabs in list order; Chrome reorders a burst.
        time.sleep(0.4)
    save_opened(opened)


def cmd_cleanup(list_slug):
    """cleanup LIST: drop downloads umo has copied into its cache."""
    cfg = umo_config()
    entries, _ = resolve(list_slug, cfg["NEXUS_API_KEY"])
    dl_dir = download_dir()
    groups = classify(entries, cfg.get("CACHE_DIR", XDG_CACHE / "umomwd"), dl_dir)
    freed = 0
    for e in groups["cached"]:
        path = dl_dir / e["archive"]
        if path.exists():
            freed += path.stat().st_size
            path.unlink()
    if freed:
        log(f"Removed {freed / 1024**3:.1f} GB of downloads umo has cached.")


NXM_URL = re.compile(r"^nxm://([^/]+)/mods/(\d+)/files/(\d+)\?(.*)$")


def cmd_nxm(url):
    """nxm URL: hand the link to a running umo, else download it ourselves."""
    m = NXM_URL.match(url)
    if umo_running() or not m:
        os.execvp("umo", ["umo", url])

    game, mod_id, file_id, query = m.groups()
    params = urllib.parse.parse_qs(query)
    key = params.get("key", [""])[0]
    expires = params.get("expires", [""])[0]
    cfg = umo_config()
    api_key = cfg["NEXUS_API_KEY"]
    base = f"{NEXUS_API}/games/{game}/mods/{mod_id}/files/{file_id}"
    try:
        info = http_json(f"{base}.json", api_key)
        links = http_json(
            f"{base}/download_link.json?"
            + urllib.parse.urlencode({"key": key, "expires": expires}),
            api_key,
        )
    except OSError as e:
        notify("Nexus download failed", f"{game} mod {mod_id} file {file_id}: {e}")
        die(f"Nexus API: {e}")
    if not links:
        notify("Nexus download failed", f"no download link for file {file_id}")
        die("Nexus returned no download link")

    dl_dir = download_dir()
    dl_dir.mkdir(parents=True, exist_ok=True)
    # The archive name umo looks for; never a path from the API.
    name = Path(info["file_name"]).name
    target = dl_dir / name
    part = target.with_name(name + ".part")
    # A second click on the same link must not run a second curl into the
    # same .part: hold a lock for the download, and step aside if taken.
    lock = open(target.with_name(name + ".lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        log(f"{name} is already downloading")
        return
    log(f"downloading {name}")
    res = subprocess.run(
        [
            "curl", "--fail", "--location", "--silent", "--show-error",
            "--retry", "5", "--retry-delay", "5", "--continue-at", "-",
            # A stalled transfer (under 1 KiB/s for a minute) counts as
            # failed, so it is retried instead of hanging for good.
            "--connect-timeout", "30", "--speed-limit", "1024", "--speed-time", "60",
            "--user-agent", USER_AGENT, "--output", str(part), links[0]["URI"],
        ],
        check=False,
    )
    if res.returncode != 0:
        notify("Nexus download failed", f"{name} (curl exit {res.returncode})")
        die(f"curl failed with exit code {res.returncode}")
    part.replace(target)
    Path(lock.name).unlink(missing_ok=True)
    log(f"done {name}")


def main(argv):
    """Dispatch the subcommands described in the module docstring."""
    if len(argv) < 3:
        die("usage: momw-batch open LIST [N] | status LIST | cleanup LIST | nxm URL")
    cmd, arg = argv[1], argv[2]
    if cmd == "open":
        cmd_open(arg, int(argv[3]) if len(argv) > 3 else 25)
    elif cmd == "status":
        cmd_status(arg)
    elif cmd == "cleanup":
        cmd_cleanup(arg)
    elif cmd == "nxm":
        cmd_nxm(arg)
    else:
        die(f"unknown command {cmd!r}")


if __name__ == "__main__":
    main(sys.argv)
