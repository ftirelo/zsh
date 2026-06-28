# Prompt: add a git-safe secrets/API-key loader to my shell config repo (zsh + bash)

Paste everything below into Claude Code (or your assistant of choice) from inside
the target repo. Fill in the `<<… >>` blanks first — they're the only things that
differ between machines/orgs. Anything you leave blank, ask me before guessing.

I use **zsh on macOS** (`~/.zshrc`) and **bash on Linux** (`~/.bashrc`). I want the
**same secrets file** to work from both shells, with a small loader in each rc.

---

## Blanks to fill in

- **Repo / config root**: `<<REPO_PATH e.g. ~/work/dotfiles or ~/.config/shell>>`
- **How shell config is loaded today**: `<<e.g. ~/.zshrc and ~/.bashrc each source modules/*.sh, or single rc files, or chezmoi/stow>>`
- **Where the loader should live**: `<<e.g. modules/secrets.sh sourced by both rc files, or inline in each rc>>`
- **Default secrets file location (OUTSIDE the repo, shared by both shells)**: `<<e.g. ~/.config/<org>/secrets.env>>`
- **Override env var name**: `<<e.g. WORK_SECRETS_FILE>>` (lets the file live elsewhere per machine)
- **Secrets I actually need exported** (names only, no values): `<<e.g. ARTIFACTORY_TOKEN, OKTA_CLIENT_SECRET, OPENAI_API_KEY, …>>`

---

## What I want

I have a shell-config repo. I want it to resolve secrets and API keys from a file
kept **outside** the repo (so values are never tracked by git), while guaranteeing
those keys are loaded into the environment on every shell startup — under **both**
zsh (macOS) and bash (Linux). Only the *loaders* and a *value-free template* get
committed — never the real values.

The secrets file itself must be **shell-agnostic**: plain `export NAME="value"`
lines and nothing else (no zsh- or bash-specific syntax), so both shells can
`source` the identical file. Pick a neutral name/extension for it (e.g.
`secrets.env`) rather than `.zsh`.

Replicate this proven design (adapted from a personal zsh dotfiles repo), but
provide **two loaders that behave identically** — one for each shell.

### Core behavior (both loaders)

- Resolve the secrets file path from an env var with a sensible default:
  `"${<<OVERRIDE_VAR>>:-<<DEFAULT_SECRETS_PATH>>}"`.
- Silently do nothing if the file doesn't exist or isn't readable, so a fresh
  machine without secrets still gets a working shell.
- **Refuse to source the file if it is group- or world-readable.** Permissions
  must be `600` (owner read/write only). On a too-open file, print a clear stderr
  warning telling me to run `chmod 600`, then return non-zero **without** sourcing.
- Wrap the logic in a function, call it, then unset the function so it doesn't
  linger in the shell namespace.

### zsh loader (macOS)

Use zsh's `zstat` builtin for the permission check rather than shelling out to
`stat`, so we don't spawn a process on every shell startup. Mask the mode with
`0077` to isolate the group/other bits.

```zsh
# Loads machine-local secrets into the environment from a file kept OUTSIDE this
# repo, so secret values are never tracked by git. Only this loader is committed.
#
# Default location:  <<DEFAULT_SECRETS_PATH>>   (override with $<<OVERRIDE_VAR>>)
# Required perms:     600 — refuses to load if group/world-readable.
# Format:             plain `export NAME="value"` lines (shared with bash).

_load_secrets() {
    local file="${<<OVERRIDE_VAR>>:-<<DEFAULT_SECRETS_PATH>>}"
    [[ -r "$file" ]] || return 0

    # zsh stat builtin — no subprocess. st[1] is numeric st_mode; 0077 masks the
    # group/other permission bits.
    zmodload -F zsh/stat b:zstat 2>/dev/null
    local -a st
    if zstat -A st +mode "$file" 2>/dev/null && (( (st[1] & 0077) != 0 )); then
        print -ru2 -- "secrets: refusing to load ${file/#$HOME/~} — permissions too open."
        print -ru2 -- "         run: chmod 600 \"${file/#$HOME/~}\""
        return 1
    fi

    source "$file"
}
_load_secrets
unset -f _load_secrets
```

### bash loader (Linux)

bash has no `zstat`; use `stat` to read the octal mode. GNU coreutils (Linux) uses
`stat -c %a`. Guard the permission test so a missing/oddly-formatted mode never
blocks startup.

```bash
# Loads machine-local secrets into the environment from a file kept OUTSIDE this
# repo, so secret values are never tracked by git. Only this loader is committed.
#
# Default location:  <<DEFAULT_SECRETS_PATH>>   (override with $<<OVERRIDE_VAR>>)
# Required perms:     600 — refuses to load if group/world-readable.
# Format:             plain `export NAME="value"` lines (shared with zsh).

_load_secrets() {
    local file="${<<OVERRIDE_VAR>>:-<<DEFAULT_SECRETS_PATH>>}"
    [[ -r "$file" ]] || return 0

    # GNU stat (Linux): %a = octal permission bits. Refuse if group/other have
    # any bits set (i.e. mode is not 6xx/4xx/2xx/0xx with last two digits 00).
    local mode
    mode=$(stat -c '%a' "$file" 2>/dev/null) || return 0
    if (( 8#$mode & 8#077 )); then
        printf '%s\n' "secrets: refusing to load ${file/#$HOME/~} — permissions too open." >&2
        printf '%s\n' "         run: chmod 600 \"${file/#$HOME/~}\"" >&2
        return 1
    fi

    source "$file"
}
_load_secrets
unset -f _load_secrets
```

> If any Linux box might be non-GNU (e.g. BusyBox/Alpine where `stat -c` is absent),
> tell me and fall back to `stat -f '%Lp'` (BSD) detection or a portable `ls -l`
> parse. Default to the GNU form above unless I say otherwise.

### Value-free template (committed)

A `secrets.env.example` file (committed, documentation only — zero real values) that:

- Explains one-time setup (`mkdir -p`, `cp` the template to the real path,
  `chmod 600`, `$EDITOR` it).
- Notes it's loaded automatically on startup by **both** shells, and the path is
  overridable via `$<<OVERRIDE_VAR>>`.
- Lists one commented `export` per secret I named above.

### Wire it into shell startup

Source the matching loader from each rc — the zsh loader from `~/.zshrc`, the bash
loader from `~/.bashrc` — however this repo organizes shell config (see "How shell
config is loaded today"). If both rc files already source a shared module dir,
prefer a single guarded file that picks the right path per shell; otherwise add two
small loaders. Confirm the approach with me.

### `.gitignore` — defense in depth

Add patterns so a stray copy of real secrets inside the repo can never be
committed, while the `.example` template is **not** matched. Adapt to the filename
we pick:

```gitignore
# Local secrets — defense in depth. Real values live OUTSIDE this repo
# (default <<DEFAULT_SECRETS_PATH>>, loaded by the secrets loader). These patterns
# ensure even a stray copy is never tracked. The *.example template is not matched.
secrets.env
*.secret.env
*.secrets.env
```

---

## Constraints & checks

- **Never** write real secret values into any committed file. Use obvious
  placeholders for examples, and don't echo my real values back to me.
- Keep the secrets file shell-agnostic — only `export NAME="value"` lines, no
  zsh/bash-only syntax — so the identical file loads under both shells.
- After implementing, verify on **each** shell:
  - (a) a `600` secrets file loads and the vars appear in a new shell
    (`exec zsh` / `exec bash`),
  - (b) a `644` file is refused with the warning and nothing is sourced,
  - (c) `git check-ignore` confirms the real secrets file and stray
    `*.secret.env` copies are ignored, but the `.example` template is tracked.
- Match the existing repo's conventions (file naming, comment style, module
  layout) rather than imposing a foreign structure.
