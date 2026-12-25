"""Run agy as the first multigravity profile that still has quota.

Hermes' antigravity-oauth plugin starts agy through ANTIGRAVITY_COMMAND, so
pointing that at agy-rotate.cmd makes every hermes worker pick an account here:

  AGY_ROTATE_PROFILES  comma-separated profiles to try, in order (required)
  AGY_ROTATE_AGY       real agy binary (default: agy on PATH)
  MULTIGRAVITY_HOME    profile folder (default: ~/AntigravityProfiles)

Hermes retries a failed request with a new client and a new temp home, and its
quota watchdog kills agy together with this script as soon as agy logs a quota
error. So agy's log is watched while it runs, and a profile that hits its limit
is marked in a shared state file at once, resting until its reset.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

TOKEN_NAMES = ("jetski-standalone-oauth-token", "antigravity-oauth-token")
INELIGIBLE_REST = 3600  # needs a browser verification; retry hourly
UNKNOWN_REST = 3600


def profiles_base() -> Path:
    if os.environ.get("MULTIGRAVITY_HOME"):
        return Path(os.environ["MULTIGRAVITY_HOME"])
    # The plugin points USERPROFILE at a temp home, so find the real one from LOCALAPPDATA.
    return Path(os.environ["LOCALAPPDATA"]).parents[1] / "AntigravityProfiles"


def load_state(path: Path) -> dict:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def write_atomic(path: Path, data: bytes) -> None:
    tmp = path.with_name(f"{path.name}.{os.getpid()}.{threading.get_ident()}.tmp")
    tmp.write_bytes(data)
    os.replace(tmp, path)  # replaces the name only, so a hard link's other file is untouched


def rest_until(log_text: str) -> float | None:
    """When a profile whose agy logged this may be tried again, or None if it did not fail."""
    if re.search(r"not eligible|Account ineligible", log_text):
        return time.time() + INELIGIBLE_REST
    # Only this account's own limit; agy retries a busy-server 429 by itself.
    if not re.search(r"Individual quota reached|quota exceeded", log_text, re.I):
        return None
    m = re.search(r"Resets in (?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?", log_text)
    if m and any(m.groups()):
        h, mi, s = (int(g or 0) for g in m.groups())
        return time.time() + h * 3600 + mi * 60 + s
    return time.time() + UNKNOWN_REST


class LogWatch:
    """Reads only what agy appends to its logs since launch."""

    def __init__(self, log_dir: Path, started: float):
        self.log_dir, self.started, self.offsets = log_dir, started, {}

    def scan(self) -> float | None:
        for log in self.log_dir.glob("cli-*.log"):
            try:
                if log.stat().st_mtime < self.started - 2:
                    continue
                with open(log, "rb") as f:
                    f.seek(max(0, self.offsets.get(log, 0) - 512))  # overlap: a line may have been half-written
                    chunk = f.read()
                    self.offsets[log] = f.tell()
            except OSError:
                continue
            until = rest_until(chunk.decode("utf-8", "ignore"))
            if until:
                return until
        return None


def mark_resting(state_path: Path, profile: str, until: float) -> None:
    # shortcut: read-modify-write without a lock; two marks at the same instant can drop one, re-learned on its next failure.
    state = load_state(state_path)
    state[profile] = max(until, state.get(profile, 0))
    write_atomic(state_path, json.dumps(state, indent=2).encode())
    with open(state_path.with_name(".agy_rotate.log"), "a", encoding="utf-8") as f:
        f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {profile} resting until {time.strftime('%m-%d %H:%M', time.localtime(until))}\n")


def pick(names: list[str], state: dict, base: Path) -> str | None:
    usable = [n for n in names if (base / n / ".auth_vault").is_file()]
    if not usable:
        return None
    now = time.time()
    ready = [n for n in usable if state.get(n, 0) <= now]
    # Everyone resting: use the one that resets first, so agy reports the real error.
    return ready[0] if ready else min(usable, key=lambda n: state.get(n, 0))


def main(argv: list[str]) -> int:
    names = [n.strip() for n in os.environ.get("AGY_ROTATE_PROFILES", "").split(",") if n.strip()]
    if not names:
        print("agy-rotate: set AGY_ROTATE_PROFILES to a comma-separated list of profiles", file=sys.stderr)
        return 2
    agy = os.environ.get("AGY_ROTATE_AGY") or shutil.which("agy")
    if not agy:
        print("agy-rotate: agy not found; set AGY_ROTATE_AGY", file=sys.stderr)
        return 2

    base = profiles_base()
    env = dict(os.environ)
    home = Path(env.get("USERPROFILE") or env["HOME"])
    scratch = None
    if Path(tempfile.gettempdir()).resolve() not in home.resolve().parents:
        # Called with the real home (e.g. hermes' /usage): never write tokens there.
        scratch = tempfile.mkdtemp(prefix="agy_rotate_")
        home = Path(scratch)
        env["USERPROFILE"] = env["HOME"] = scratch
    gemini_dir = home / ".gemini" / "antigravity-cli"
    gemini_dir.mkdir(parents=True, exist_ok=True)

    state_path = base / ".agy_rotate_state.json"
    profile = pick(names, load_state(state_path), base)
    if not profile:
        print(f"agy-rotate: none of {', '.join(names)} has a saved login in {base}", file=sys.stderr)
        return 2
    vault = (base / profile / ".auth_vault").read_bytes()
    for name in TOKEN_NAMES:
        write_atomic(gemini_dir / name, vault)
    with open(base / ".agy_rotate.log", "a", encoding="utf-8") as f:
        f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} using {profile}\n")

    env["SSH_CONNECTION"] = "127.0.0.1 0 127.0.0.1 0"  # agy then reads the token file, not the shared Windows login
    watch = LogWatch(gemini_dir / "log", time.time())
    done = threading.Event()

    def watcher() -> None:
        # Poll faster than the plugin's watchdog (0.3 s), which kills this process too.
        while not done.wait(0.05):
            if until := watch.scan():
                mark_resting(state_path, profile, until)
                return

    threading.Thread(target=watcher, daemon=True).start()
    try:
        return subprocess.call([agy, *argv], env=env)
    finally:
        done.set()
        if until := watch.scan():  # agy exited by itself (e.g. ineligible) before the next poll
            mark_resting(state_path, profile, until)
        if scratch:
            shutil.rmtree(scratch, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
