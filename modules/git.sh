# modules/git.sh
# Helper features for git.

# gwt-add my-feature
# - New branch `my-feature` from `origin/main`
#
# gwt-add fix-1 dev-base
# - New branch `fix-1` from `dev-base`
#
# gwt-add experiment --upstream_current
# - New branch `experiment` from your current HEAD
gwt-add() {
    # 1. Check for arguments: Display help if empty
    if [[ $# -eq 0 ]]; then
        echo "Git Worktree Helper"
        echo "-------------------"
        echo "Usage: gwt-add <new-branch-name> [parent-branch] [--upstream_current]"
        echo ""
        echo "Options:"
        echo "  new-branch-name     The name of the new branch and folder."
        echo "  parent-branch       (Optional) Branch to derive from. Defaults to 'origin/main'."
        echo "  --upstream_current  Use the branch you are currently on as the parent."
        echo ""
        echo "Example:"
        echo "  gwt-add feature-login develop"
        return 0
    fi

    local NEW_BRANCH=""
    local PARENT_BRANCH="origin/main"
    local UPSTREAM_CURRENT=false
    local ARGS=()

    # 2. Parse Flags
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --upstream_current)
                UPSTREAM_CURRENT=true
                shift
                ;;
            *)
                ARGS+=("$1")
                shift
                ;;
        esac
    done

    # 3. Assign positional variables
    NEW_BRANCH="${ARGS[1]}"
    [[ -n "${ARGS[2]}" ]] && PARENT_BRANCH="${ARGS[2]}"

    # 4. Handle --upstream_current
    if [ "$UPSTREAM_CURRENT" = true ]; then
        PARENT_BRANCH=$(git branch --show-current)
        echo "➜ Using current branch '$PARENT_BRANCH' as parent."
    fi

    # 5. Get Git Root
    local GIT_ROOT
    GIT_ROOT=$(git rev-parse --show-toplevel 2>/dev/null)
    if [[ $? -ne 0 ]]; then
        echo "Error: Not in a git repository."
        return 1
    fi

    # 6. Setup Path
    local WT_PATH="$GIT_ROOT/.worktrees/$NEW_BRANCH"

    # 7. Safety: check if .worktrees is ignored
    if ! git check-ignore -q "$GIT_ROOT/.worktrees/"; then
        echo "Warning: '$GIT_ROOT/.worktrees/' is not in your .gitignore."
        echo "You should add it to prevent Git from tracking your worktree folders."
    fi

    # 8. Execute
    echo "➜ Creating worktree: $WT_PATH"
    echo "➜ Branching '$NEW_BRANCH' from '$PARENT_BRANCH'..."
    
    git worktree add -b "$NEW_BRANCH" "$WT_PATH" "$PARENT_BRANCH"

    # 9. Completion
    if [[ $? -eq 0 ]]; then
        echo "Done! You can access it at: cd $WT_PATH"
    fi
}

gcdw() {
  local name="$1"
  local wt_path
  wt_path=$(git worktree list --porcelain | awk -v n="$name" '
    /^worktree / { p = $2 }
    /^branch / {
      sub("refs/heads/", "", $2)
      if ($2 == n || p ~ n"$") { print p; exit }
    }
  ')
  if [[ -n "$wt_path" ]]; then
    cd "$wt_path"
  else
    echo "No worktree matching: $name" >&2
    return 1
  fi
}

_gcdw() {
  local -a worktrees
  worktrees=(${(f)"$(git worktree list 2>/dev/null | awk '{print $1}' | xargs -n1 basename)"})
  compadd -a worktrees
}
compdef _gcdw gcdw

# Run depot_tools `git rebase-update`, then sync Claude Code routine SKILL.md files from the
# personal-tracking registry. A pure fast-forward `git rebase-update` fires no git hook, so the
# personal-tracking post-merge/post-rewrite hooks miss it; this wrapper runs the sync afterward.
# The sync script is idempotent and the `-f` guard makes `rbu` a no-op in repos that don't have
# it, so `rbu` is safe to use anywhere. Use `rbu` in place of `git rebase-update`.
rbu() {
  local root
  git rebase-update "$@"
  root=$(git rev-parse --show-toplevel 2>/dev/null) || return
  [ -f "$root/scripts/sync-routines.mjs" ] && node "$root/scripts/sync-routines.mjs"
}

# gsync — sync allowlisted local checkouts with their remotes.
#
# For every repo on the allowlist (or just the ones named as arguments) this
# runs depot_tools' `git rebase-update`, which fetches each remote and rebases
# every local branch onto its upstream.
#
# Merge conflicts are handled with `--keep-going`: a branch that can't be
# cleanly rebased has its rebase aborted — so that branch is left exactly as it
# was — and the remaining branches are still updated. The untouched branches are
# listed at the end so you know what to resolve by hand.
#
# `git rebase-update` deletes any fully-merged branch that isn't the one checked
# out — `main` included, when a sync runs from a feature branch. gsync recreates
# `main` from `origin/main` afterward so a repo is never left without it, and
# checks `main` out if rebase-update left HEAD detached.
#
# rebase-update leaves two kinds of local branch behind, and gsync cleans up both.
# A branch whose remote upstream was deleted (its PR merged and the remote head
# reaped) is removed outright. A branch that never had an upstream is removed once
# it is contained in `origin/main` — by ancestry or by squash-merge. A branch
# checked out in a worktree, or an untracked branch with unmerged commits, is
# always left alone.
#
# Once a repo settles on `main`, gsync runs `npm install` for it — but only when
# the sync changed the lockfile (or `node_modules` is missing). Node projects
# whose dependencies didn't move, and checkouts left on a feature branch, are
# untouched.
#
# Usage:
#   gsync                  # sync the whole allowlist
#   gsync orrery lift-api  # sync only these (must be on the allowlist)
#
# Override the search root with GSYNC_ROOT; edit GSYNC_REPOS for the allowlist.
GSYNC_ROOT="${GSYNC_ROOT:-$HOME/workspace}"
GSYNC_REPOS=(zsh gmail-filters lift-api personal-tracking orrery)

# _gsync-deps-id <repo-dir>
# Blob id of the main branch's npm manifest, used to detect dependency changes
# across a sync. Prefers package-lock.json (what `npm install` resolves from) and
# falls back to package.json. Empty when main has neither — i.e. not a Node repo.
_gsync-deps-id() {
    local dir="$1" id
    id="$(git -C "$dir" rev-parse refs/heads/main:package-lock.json 2>/dev/null)"
    [[ -n "$id" ]] || id="$(git -C "$dir" rev-parse refs/heads/main:package.json 2>/dev/null)"
    print -r -- "$id"
}

# _gsync-maybe-npm-install <repo-dir> <deps-id-before>
# Install npm dependencies for the main checkout when the sync changed them (or
# they were never installed). No-op for non-Node repos and for checkouts left on
# a branch other than main.
_gsync-maybe-npm-install() {
    local dir="$1" deps_before="$2"
    local name="${dir:t}"

    # Only the primary checkout (on main) gets dependencies installed.
    [[ "$(git -C "$dir" branch --show-current)" == "main" ]] || return 0

    # Not a Node project — nothing to install.
    [[ -f "$dir/package.json" ]] || return 0

    # Needed when the manifest moved during the sync, or nothing is installed yet.
    local deps_after
    deps_after="$(_gsync-deps-id "$dir")"
    [[ "$deps_before" != "$deps_after" || ! -d "$dir/node_modules" ]] || return 0

    if ! command -v npm >/dev/null 2>&1; then
        echo "    Warning: dependencies changed but npm is not installed."
        return 0
    fi

    echo "    ➜ Installing npm dependencies ..."
    local nout
    if nout="$(cd "$dir" && npm install 2>&1)"; then
        echo "    ➜ npm dependencies installed."
    else
        echo "    Warning: npm install failed in $name:"
        print -r -- "$nout" | sed 's/^/    /'
    fi
}

# _gsync-is-merged <repo-dir> <branch>
# True if <branch> is already contained in origin/main, either by ancestry (a
# merge commit or fast-forward landed its commits) or by patch-equivalence (a
# squash merge replayed its diff under a new commit). The squash check builds a
# throwaway commit holding the branch's tree on top of its merge-base with main,
# then asks `git cherry` whether main already carries an equivalent patch. The
# probe commit's identity is pinned so the check never depends on repo git config.
_gsync-is-merged() {
    local dir="$1" branch="$2"

    # Fast path: the branch tip is already an ancestor of origin/main.
    git -C "$dir" merge-base --is-ancestor "$branch" origin/main 2>/dev/null && return 0

    # Squash-merge path: compare the branch's cumulative diff against origin/main.
    local base tree probe
    base="$(git -C "$dir" merge-base "$branch" origin/main 2>/dev/null)" || return 1
    [[ -n "$base" ]] || return 1
    tree="$(git -C "$dir" rev-parse "$branch^{tree}" 2>/dev/null)" || return 1
    probe="$(GIT_AUTHOR_NAME=gsync GIT_AUTHOR_EMAIL=gsync@local \
             GIT_COMMITTER_NAME=gsync GIT_COMMITTER_EMAIL=gsync@local \
             git -C "$dir" commit-tree "$tree" -p "$base" -m squash-probe 2>/dev/null)" || return 1
    # `git cherry` prefixes a commit with '-' when an equivalent patch is upstream.
    [[ "$(git -C "$dir" cherry origin/main "$probe" 2>/dev/null)" == -* ]]
}

# _gsync-prune-branches <repo-dir>
# Clean up the local branches rebase-update won't:
#
#   * Branches whose remote upstream was deleted (:gone). A reaped upstream means
#     the PR merged or closed and the remote head was removed, so the local copy
#     is force-deleted regardless of merge status.
#   * Branches that never had an upstream but are already contained in origin/main
#     (by ancestry or squash-merge). Untracked branches with unmerged work survive.
#
# A branch checked out in any worktree (the current branch included) can't be
# deleted, so it is always skipped. Branches with a live upstream belong to
# rebase-update and are left untouched.
_gsync-prune-branches() {
    local dir="$1"

    local has_main=false
    git -C "$dir" show-ref --verify --quiet refs/remotes/origin/main && has_main=true

    # Branches checked out in a worktree can't be deleted — collect them to skip.
    local -a checked_out
    checked_out=( ${(f)"$(git -C "$dir" worktree list --porcelain |
        awk '/^branch refs\/heads\// { sub("refs/heads/", "", $2); print $2 }')"} )

    local name upstream track
    git -C "$dir" for-each-ref \
        --format='%(refname:short)%09%(upstream)%09%(upstream:track,nobracket)' refs/heads |
    while IFS=$'\t' read -r name upstream track; do
        [[ -n "$name" ]] || continue
        (( ${checked_out[(Ie)$name]} )) && continue        # can't delete a checked-out branch

        if [[ -n "$upstream" ]]; then
            # Tracked branch: rebase-update owns it unless its upstream is gone.
            [[ "$track" == "gone" ]] || continue
            if git -C "$dir" branch -D "$name" >/dev/null 2>&1; then
                echo "    ➜ Pruned (upstream gone): $name"
            fi
            continue
        fi

        # Untracked branch: prune only when provably contained in origin/main.
        $has_main || continue
        _gsync-is-merged "$dir" "$name" || continue
        if git -C "$dir" branch -D "$name" >/dev/null 2>&1; then
            echo "    ➜ Pruned (merged): $name"
        fi
    done
}

# _gsync-one <repo-dir>
# Sync a single checkout. Returns 1 if any branch was left untouched.
_gsync-one() {
    local dir="$1"
    local name="${dir:t}"

    if ! git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
        echo "Warning: skipping $name — not a git repository ($dir)"
        return 0
    fi

    echo "➜ Syncing $name ..."

    # Fingerprint main's dependency manifest before the sync so we can tell
    # afterward whether `git rebase-update` pulled in any dependency changes.
    local deps_before
    deps_before="$(_gsync-deps-id "$dir")"

    # `rbu` runs `git rebase-update` and then syncs Claude Code routines — a no-op outside
    # personal-tracking — closing the gap where a fast-forward rebase fires no git hook.
    # `--keep-going` aborts a conflicting branch's rebase (leaving it untouched) and carries
    # on, instead of stopping at the first conflict.
    local out
    out="$(cd "$dir" && rbu --keep-going 2>&1)"
    [[ -n "$out" ]] && print -r -- "$out" | sed 's/^/    /'

    # The branches rebase-update reported as not cleanly rebased. The array
    # literal context naturally drops the empty result when there were none.
    local -a failed
    failed=( ${(f)"$(print -r -- "$out" | awk '
        /could not be cleanly rebased:/ { grab = 1; next }
        grab && /^  / { print $1; next }
        grab { grab = 0 }
    ')"} )

    # rebase-update reaps any fully-merged branch that isn't currently checked
    # out — main included. When a sync runs from a feature branch, main is both
    # merged and not current, so it gets deleted. Recreate it from origin/main so
    # the repo is never left without its main branch.
    if ! git -C "$dir" show-ref --verify --quiet refs/heads/main \
       && git -C "$dir" show-ref --verify --quiet refs/remotes/origin/main; then
        if git -C "$dir" branch main origin/main >/dev/null 2>&1; then
            echo "    ➜ Recreated main (rebase-update had deleted it)."
        fi
    fi

    # Land on main if rebase-update left HEAD detached (no current branch).
    if [[ -z "$(git -C "$dir" branch --show-current)" ]]; then
        if git -C "$dir" checkout main >/dev/null 2>&1; then
            echo "    ➜ No branch was checked out; switched to main."
        else
            echo "    Warning: no branch checked out and could not switch to main."
        fi
    fi

    # rebase-update never reaps a branch whose remote upstream was deleted, nor a
    # squash-merged branch (its commits never land verbatim on main), so these pile
    # up forever. Prune branches with a gone upstream, plus untracked branches now
    # contained in origin/main.
    _gsync-prune-branches "$dir"

    # Refresh dependencies if the sync moved them (main checkout only).
    _gsync-maybe-npm-install "$dir" "$deps_before"

    if (( ${#failed} )); then
        echo "    Left untouched (conflicts): ${failed[*]}"
        return 1
    fi
    echo "    Up to date."
    return 0
}

gsync() {
    local -a targets
    if (( $# )); then
        local arg
        for arg in "$@"; do
            if (( ${GSYNC_REPOS[(Ie)$arg]} )); then
                targets+=("$arg")
            else
                echo "Warning: $arg is not on the gsync allowlist; skipping."
            fi
        done
    else
        targets=("${GSYNC_REPOS[@]}")
    fi
    (( ${#targets} )) || { echo "Nothing to sync."; return 0; }

    local -a problems
    local repo
    for repo in "${targets[@]}"; do
        _gsync-one "$GSYNC_ROOT/$repo" || problems+=("$repo")
        echo
    done

    echo "---"
    if (( ${#problems} )); then
        echo "Synced with conflicts in: ${problems[*]}"
        echo "Their conflicting branches were left untouched — resolve them by hand."
        return 1
    fi
    echo "All repos synced cleanly."
    return 0
}

# Tab-complete gsync with the allowlisted repo names.
_gsync() { compadd -a GSYNC_REPOS }
compdef _gsync gsync
