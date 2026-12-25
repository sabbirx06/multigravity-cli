"""Run agy as the first multigravity profile that still has quota.

Hermes' antigravity-oauth plugin starts agy through ANTIGRAVITY_COMMAND, so
pointing that at agy-rotate.cmd makes every hermes worker pick an account here:

  AGY_ROTATE_PROFILES  comma-separated profiles to try, in order (required)
  AGY_ROTATE_AGY       real agy binary (default: agy on PATH)
  MULTIGRAVITY_HOME    profile folder (default: ~/AntigravityProfiles)

The plugin's quota watchdog kills agy (and this script) the moment a quota
error shows in agy's log, so a failure is recorded at the *next* launch: the
log of the previous run is checked and that profile rests until its reset.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

TOKEN_NAMES = ("jetski-standalone-oauth-token", "antigravity-oauth-token")
MARKER = ".agy_rotate_last"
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
    tmp = path.with_name(f"{path.name}.{os.getpid()}.tmp")
    tmp.write_bytes(data)
    os.replace(tmp, path)  # replaces the name only, so a hard link's other file is untouched


def rest_until(log_text: str, log_mtime: float) -> float | None:
    """When a profile that wrote this agy log may be tried again, or None if it did not fail."""
    if re.search(r"not eligible|Account ineligible", log_text):
        return time.time() + INELIGIBLE_REST
    # Only this account's own limit; agy retries a busy-server 429 by itself.
    if not re.search(r"Individual quota reached|quota exceeded", log_text, re.I):
        return None
    m = re.search(r"Resets in (?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?", log_text)
    if m and any(m.groups()):
        h, mi, s = (int(g or 0) for g in m.groups())
        return log_mtime + h * 3600 + mi * 60 + s
    return time.time() + UNKNOWN_REST


def record_last_failure(gemini_dir: Path, state: dict) -> str | None:
    """Mark the previous run's profile as resting if its log shows a quota or eligibility error."""
    try:
        last = json.loads((gemini_dir / MARKER).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    for log in (gemini_dir / "log").glob("cli-*.log"):
        mtime = log.stat().st_mtime
        if mtime < last["started"] - 2:
            continue
        until = rest_until(log.read_text(encoding="utf-8", errors="ignore"), mtime)
        if until:
            state[last["profile"]] = max(until, state.get(last["profile"], 0))
            return last["profile"]
    return None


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
    # shortcut: two workers failing at the same instant can drop one mark; it is re-learned on its next failure.
    state = load_state(state_path)
    failed = record_last_failure(gemini_dir, state)
    profile = pick(names, state, base)
    if not profile:
        print(f"agy-rotate: none of {', '.join(names)} has a saved login in {base}", file=sys.stderr)
        return 2
    write_atomic(state_path, json.dumps(state, indent=2).encode())

    vault = (base / profile / ".auth_vault").read_bytes()
    for name in TOKEN_NAMES:
        write_atomic(gemini_dir / name, vault)
    write_atomic(gemini_dir / MARKER, json.dumps({"profile": profile, "started": time.time()}).encode())
    with open(base / ".agy_rotate.log", "a", encoding="utf-8") as f:
        rested = f" ({failed} resting until {time.strftime('%m-%d %H:%M', time.localtime(state[failed]))})" if failed else ""
        f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} using {profile}{rested}\n")

    env["SSH_CONNECTION"] = "127.0.0.1 0 127.0.0.1 0"  # agy then reads the token file, not the shared Windows login
    try:
        return subprocess.call([agy, *argv], env=env)
    finally:
        if scratch:
            shutil.rmtree(scratch, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
