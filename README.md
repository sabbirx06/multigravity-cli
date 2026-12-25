![Multigravity](assets/multigravity-logo.jpg)

# Multigravity

**Run multiple Antigravity IDE profiles simultaneously — each with its own accounts, extensions, and settings.**

No more logging in and out. Launch as many profiles as you need, all at once.

[![GitHub repository](https://img.shields.io/badge/GitHub-Repository-blue?logo=github)](https://github.com/sujitagarwal/multigravity-cli)
[![GitHub profile](https://img.shields.io/badge/GitHub-Profile-lightgrey?logo=github)](https://github.com/sujitagarwal)
[![GitHub stars](https://img.shields.io/github/stars/sujitagarwal/multigravity-cli?style=social)](https://github.com/sujitagarwal/multigravity-cli/stargazers)
[![Platform](https://img.shields.io/badge/platform-macOS%20%7C%20Linux%20%7C%20Windows-lightgrey)](#install)

---

## Install

**macOS / Linux**

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/sabbirx06/multigravity-cli/main/install.sh)"
```

**Windows** — open PowerShell and run:

```powershell
irm https://raw.githubusercontent.com/sabbirx06/multigravity-cli/main/install.ps1 | iex
```

---

## Quick Start

```bash
# Create profiles
multigravity new work
multigravity new personal

# 1. Launch in Antigravity IDE (VS Code-like IDE, default)
multigravity work
multigravity work .
multigravity work path/to/project

# 2. Launch in Antigravity 2.0 desktop app
multigravity work --app
# or
multigravity app work

# 3. Launch agy CLI in terminal (no GUI app)
multigravity agy work
# or
multigravity work --cli
# or (Windows wrapper)
agy-profile work
```

Each profile gets an automatic clickable launcher:

| Platform | Location | Launches |
|----------|----------|----------|
| macOS    | `~/Applications/Multigravity <name>.app` | Antigravity IDE |
| Windows  | Start Menu → Programs | Antigravity IDE |
| Linux    | `~/.local/share/applications/multigravity-<name>.desktop` | Antigravity IDE |

---

## Commands

### Profile Management & Launching

| Command | Description |
|---------|-------------|
| `multigravity new <name>` | Create a new full profile |
| `multigravity new <name> --shared` | Create a lightweight profile (shared extensions & settings, isolated accounts) |
| `multigravity new <name> --from <template>` | Create a profile from a saved template |
| `multigravity <name> [args]` | **Launch in Antigravity IDE** (VS Code-like IDE, default) |
| `multigravity <name> --app [args]` | **Launch in Antigravity 2.0 app** |
| `multigravity app <name> [args]` | Alias to launch in Antigravity 2.0 app |
| `multigravity agy <name> [args]` | **Launch agy CLI in terminal** (isolated credentials & history) |
| `multigravity <name> --cli [args]` | Alias to launch agy CLI in terminal |
| `multigravity list` | List all profiles |
| `multigravity status` | Show running state, type, last used, and size per profile |
| `multigravity clone <src> <dest>` | Copy an existing profile's settings and extensions (the copy starts signed out) |
| `multigravity rename <old> <new>` | Rename a profile |
| `multigravity delete <name>` | Delete a profile and all its data |

### Templates

| Command | Description |
|---------|-------------|
| `multigravity template save <profile> <name>` | Save a profile as a reusable template |
| `multigravity template list` | List saved templates |
| `multigravity template delete <name>` | Remove a template |

### Authentication & Session Vaults

| Command | Description |
|---------|-------------|
| `multigravity auth status` | Show saved accounts and active session status across all profiles |
| `multigravity auth save <name>` | Save currently active system session to a profile's vault |
| `multigravity auth load <name>` | Activate a profile's vault session into the system keyring |
| `multigravity auth clear <name>` | Clear a profile's saved authentication vault |

Account columns in `auth status` and `status` are read from the saved `.auth_vault`,
not the cached `.account` file. `UNPARSED!` means the vault could not be read or its
account could not be identified. `active` means the saved account matches the
shared Windows login; it does not verify the account of an already running app
or confirm model availability or quota.

### Backup & Transfer

| Command | Description |
|---------|-------------|
| `multigravity export <name> [path]` | Archive a profile to `.tar.gz` (`.zip` on Windows); the archive includes its saved login, so keep it private |
| `multigravity import <archive> [name]` | Restore a profile from an archive |

### Utilities

| Command | Description |
|---------|-------------|
| `multigravity stats` | Show disk usage per profile |
| `multigravity doctor` | Diagnose your environment |
| `multigravity update` | Update Multigravity to the latest version |
| `multigravity completion` | Set up shell tab-completion |
| `multigravity help` | Show help |

### Authentication diagnostics on Windows

`multigravity doctor` shows the shared Windows login and the default CLI
authentication mode, including isolation environment settings and an inherited
`SSH_CONNECTION`. A per-launch `--isolated` flag overrides the default mode.

These checks do not send a model request or measure quota or server capacity.
For provider failures, keep the exact error message: a `429 RESOURCE_EXHAUSTED`
alone does not establish that every account has exhausted its quota, and a
`503` reporting no capacity can occur while quota remains. An already running
app may also retain credentials loaded before the shared Windows login changed.

---

## Shared Profiles

Full profiles are fully isolated — separate extensions, settings, and accounts. That's the default.

**Shared profiles** go lighter: they symlink extensions and settings from your main Antigravity install, isolating only the account/auth layer. Useful when you need a second account but don't want to duplicate gigabytes of extensions.

```bash
multigravity new client-x --shared
```

---

## Templates

Save a configured profile as a template, then spin up new profiles from it instantly. Templates keep settings and extensions but never the saved login, so each new profile signs in on its own:

```bash
# Save your ideal setup as a template
multigravity template save work base

# Create new profiles from it
multigravity new project-a --from base
multigravity new project-b --from base

# See what templates you have
multigravity template list
```

---

## Terminal `agy` Sessions

When you want to work purely in your terminal with isolated `agy` accounts/history (without opening the desktop GUI):

```bash
# Launch agy in current terminal
multigravity agy work
# or
multigravity work --cli
```

### Profile Account Isolation & Credential Vaulting

Antigravity stores Google OAuth authentication tokens in the operating system keyring (Windows Credential Manager / macOS Keychain) under a global key (`gemini:antigravity`). Normally, logging into a second profile overwrites your first profile's session.

**Multigravity solves this with Automatic Credential Vaulting:**
- **On launch:** Multigravity automatically restores the target profile's session (`<profile>/.auth_vault`) into the system keyring. If the profile is brand new, it provides a clean login environment without leaking your existing account.
- **On exit (`agy`):** Multigravity automatically captures any new or refreshed OAuth token, writes it to the profile's `.auth_vault`, auto-detects your email for `.account`, and restores your previous session.
- **Check status anytime:** Run `multigravity auth status` or `multigravity status` to see the logged-in email and vault status for every profile.

### Concurrent Isolated CLI Sessions (Opt-In)

By default, launching `multigravity agy <profile>` manages credentials through the OS keyring sequentially. To run **multiple `agy` CLI sessions simultaneously** without cross-profile authentication interference or touching the shared Windows Credential Manager:

```bash
# Launch with opt-in isolation
multigravity agy work --isolated
# or via environment variable
$env:MULTIGRAVITY_ISOLATED = "1"; multigravity agy work
```

**How It Works & Safety Invariants:**
- Uses `agy`'s native file-based token storage (`.gemini/antigravity-cli/antigravity-oauth-token`) by scoping `SSH_CONNECTION` to the child session, bypassing the shared `gemini:antigravity` Windows Credential Manager entry.
- **Fail-Closed Protection:** Verifies profile identity and binary capability before execution. Refuses to run if credentials mismatch or if the binary lacks file-based authentication support, preventing silent fallback to the shared keyring.
- **Scoped Environment:** The `SSH_CONNECTION` override is strictly limited to isolated sessions and restored in the caller shell upon exit. Note that subprocesses spawned by `agy` within that session inherit this environment variable.


### Direct `agy <profile>` shell integration

If you'd like to type `agy <profile-name>` directly in your terminal to launch a profile:

**PowerShell (`notepad $PROFILE`):**
```powershell
function agy {
    param([Parameter(ValueFromRemainingArguments = $true)]$args)
    $base = if ($env:MULTIGRAVITY_HOME) { $env:MULTIGRAVITY_HOME } else { "$env:USERPROFILE\AntigravityProfiles" }
    if ($args.Count -gt 0 -and (Test-Path "$base\$($args[0])")) {
        multigravity agy @args
    } else {
        $realAgy = (Get-Command agy.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
        if ($realAgy) {
            & $realAgy @args
        } else {
            & "$env:LOCALAPPDATA\agy\bin\agy.EXE" @args
        }
    }
}
```

**macOS / Linux (`~/.zshrc` or `~/.bashrc`):**
```bash
agy() {
  local base="${MULTIGRAVITY_HOME:-$HOME/AntigravityProfiles}"
  if [ -n "${1-}" ] && [ -d "$base/$1" ]; then
    multigravity agy "$@"
  else
    command agy "$@"
  fi
}
```

Now `agy work` starts the isolated `work` profile in your terminal, while normal commands like `agy --help` or `agy -c` work as usual.

### Rotating accounts for Hermes (Windows)

`extras/hermes/agy-rotate.cmd` lets the Hermes `antigravity-oauth` plugin use several profiles. Each time Hermes starts agy, it picks the first listed profile that hasn't hit its limit and leaves the shared Windows login alone. A profile that hits its quota, or needs account verification, is skipped until its reset. Add this to Hermes' `.env` and restart the gateway:

```ini
ANTIGRAVITY_COMMAND=C:\path\to\multigravity-cli\extras\hermes\agy-rotate.cmd
AGY_ROTATE_PROFILES=work,personal
# Python 3.10+ to run it (default: python on PATH)
AGY_ROTATE_PYTHON=C:\path\to\python.exe
```

Each pick is logged in `AntigravityProfiles\.agy_rotate.log`.

---

## Environment Configuration

You can override executable locations or storage paths via environment variables:

| Variable | Description |
|----------|-------------|
| `MULTIGRAVITY_IDE` | Override Antigravity IDE (VS Code-like) executable path |
| `MULTIGRAVITY_APP` | Override Antigravity 2.0 app executable path |
| `MULTIGRAVITY_AGY` | Override `agy` CLI binary path |
| `MULTIGRAVITY_HOME` | Override profile storage root (default: `~/AntigravityProfiles`) |

---

## Shell Completion

Enable tab-completion for commands and profile names:

```bash
multigravity completion
```

Follow the instructions to add it to your `.zshrc`, `.bashrc`, or PowerShell `$PROFILE`.

---

## Uninstall

**macOS / Linux**

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/sabbirx06/multigravity-cli/main/uninstall.sh)"
```

**Windows**

```powershell
irm https://raw.githubusercontent.com/sabbirx06/multigravity-cli/main/uninstall.ps1 | iex
```

You'll be asked whether to remove your profile data — nothing is deleted without confirmation.

---

## Profile Name Rules

Letters, numbers, and hyphens only. Must start with a letter or number.

```
✅  work   client-a   test1
❌  -name  my_profile
```

---

## Credits

- **Windows support** — [Samin Yeasar](https://github.com/Solez-ai)
- **Linux support** — [Md Rayyan Nawaz](https://github.com/therayyanawaz)
