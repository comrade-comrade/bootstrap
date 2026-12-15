#!/usr/bin/env bash
# bootstrap: set up a fresh Linux machine from a chezmoi config repo.
#
# Usage (normally run by the signature-checking launch command; see README):
#     bash install.sh --repo <config repo url>
#
# Order: Python and tools -> Keeper login -> GitHub logins (tokens from
# Keeper) -> apply the config repo -> health check.
#
# Generic: nothing in this file belongs to any particular person. The config
# repo comes in as an argument; GitHub tokens and personal values come from
# the person's own Keeper vault.
#
# Supports apt (Debian, Ubuntu) and dnf (Fedora, RHEL). Uses sudo for
# system packages; everything else installs into the user's home.
# License: 0BSD.

set -uo pipefail

TOKEN_TITLE_PREFIX='GitHub token: '
LOCAL_BIN="$HOME/.local/bin"
KEEPER_VENV="$HOME/.local/share/keeper-commander"
RESULTS=()

step() {
    # Run one stage, record PASS/FAIL, keep going so one run shows every problem.
    local name="$1"; shift
    printf '\n=== %s ===\n' "$name"
    local start=$SECONDS
    if "$@"; then
        RESULTS+=("PASS  $name ($((SECONDS - start))s)")
    else
        printf 'FAILED: %s\n' "$name" >&2
        RESULTS+=("FAIL  $name ($((SECONDS - start))s)")
    fi
}

fail() { printf '%s\n' "$*" >&2; return 1; }

detect_pm() {
    # Pick the system package manager.
    if command -v apt-get >/dev/null 2>&1; then PM=apt
    elif command -v dnf >/dev/null 2>&1; then PM=dnf
    else fail "no supported package manager (apt or dnf)"; fi
}

install_tools() {
    # Python 3 (with venv), git, curl, OpenSSH client, GitHub CLI, chezmoi.
    detect_pm || return 1
    if [ "$PM" = apt ]; then
        sudo apt-get update -q &&
        sudo apt-get install -y -q python3 python3-venv git curl openssh-client ca-certificates || return 1
        if ! command -v gh >/dev/null 2>&1; then
            # GitHub CLI from GitHub's own signed apt repository (their documented method).
            sudo mkdir -p -m 755 /etc/apt/keyrings &&
            curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg |
                sudo tee /etc/apt/keyrings/githubcli-archive-keyring.gpg >/dev/null &&
            sudo chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg &&
            echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" |
                sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null &&
            sudo apt-get update -q && sudo apt-get install -y -q gh || return 1
        fi
    else
        sudo dnf install -y -q python3 git curl openssh-clients gh || return 1
    fi
    mkdir -p "$LOCAL_BIN"
    export PATH="$LOCAL_BIN:$PATH"
    if ! command -v chezmoi >/dev/null 2>&1; then
        # chezmoi's official installer, into ~/.local/bin.
        sh -c "$(curl -fsLS get.chezmoi.io)" -- -b "$LOCAL_BIN" || return 1
    fi
    for t in python3 git gh chezmoi ssh-keygen; do
        command -v "$t" >/dev/null 2>&1 || fail "$t not found after install" || return 1
    done
    python3 --version
}

install_keeper() {
    # Keeper Commander in its own virtual environment (modern distributions
    # refuse system-wide pip installs), linked into ~/.local/bin.
    python3 -m venv "$KEEPER_VENV" &&
    "$KEEPER_VENV/bin/pip" install --quiet --disable-pip-version-check keepercommander &&
    ln -sf "$KEEPER_VENV/bin/keeper" "$LOCAL_BIN/keeper" &&
    command -v keeper >/dev/null 2>&1
}

keeper_logged_in() {
    # True when Commander can reach the vault without asking anything.
    keeper this-device </dev/null 2>/dev/null | grep -Eq 'Persistent Login:[[:space:]]*ON'
}

keeper_login() {
    if keeper_logged_in; then echo "already logged in (persistent login)"; return 0; fi
    echo "Log in to Keeper (email, master password, two-factor)."
    echo "This machine is then registered with persistent login for 30 days."
    local batch; batch="$(mktemp)"
    printf '%s\n' 'this-device register' 'this-device persistent-login on' 'this-device timeout 30d' >"$batch"
    keeper run-batch "$batch"; rm -f "$batch"
    keeper_logged_in || fail "Keeper persistent login is not on"
}

github_logins() {
    # One GitHub login per Keeper record titled "GitHub token: <account>".
    local found
    found="$(keeper search --regex "^${TOKEN_TITLE_PREFIX}" -c r --format json </dev/null 2>/dev/null)"
    local lines
    lines="$(printf '%s' "$found" | python3 -c '
import json, sys
prefix = sys.argv[1]
try:
    records = json.load(sys.stdin)
except ValueError:
    records = []
for r in records:
    print(r["uid"] + "\t" + r["name"][len(prefix):].strip())
' "$TOKEN_TITLE_PREFIX")"
    if [ -z "$lines" ]; then
        echo "No '${TOKEN_TITLE_PREFIX}<account>' records in Keeper; falling back to browser login."
        gh auth login --hostname github.com --git-protocol https --web || return 1
    else
        while IFS=$'\t' read -r uid account; do
            # The token goes straight from Keeper into GitHub CLI's store; it
            # is never printed or written to disk here.
            keeper get "$uid" --format password </dev/null 2>/dev/null | tr -d '\r\n' |
                gh auth login --hostname github.com --git-protocol https --with-token ||
                fail "GitHub rejected the token for $account (expired, or missing scopes repo/read:org?)" || return 1
            echo "logged in: $account"
        done <<<"$lines"
    fi
    gh auth setup-git
    local owner
    owner="$(printf '%s' "$REPO" | sed -nE 's#.*github\.com[/:]([^/]+)/.*#\1#p')"
    [ -n "$owner" ] && gh auth switch --hostname github.com --user "$owner" >/dev/null 2>&1
    gh auth status
}

apply_config() {
    # Contract with config repos: BOOTSTRAP_HEADLESS is 1 on machines without
    # a screen (no graphical session), 0 otherwise.
    if [ -n "${DISPLAY:-}" ] || [ -n "${WAYLAND_DISPLAY:-}" ] ||
       [ "${XDG_SESSION_TYPE:-}" = x11 ] || [ "${XDG_SESSION_TYPE:-}" = wayland ]; then
        export BOOTSTRAP_HEADLESS=0
    else
        export BOOTSTRAP_HEADLESS=1
    fi
    echo "headless: $BOOTSTRAP_HEADLESS"
    chezmoi init --apply --promptDefaults --keep-going "$REPO"
}

health_check() {
    local bad=0 drift who hook rc
    drift="$(chezmoi status)"
    echo "unapplied changes: ${drift:-none}"
    [ -n "$drift" ] && { echo "config not fully applied" >&2; bad=1; }
    who="$(git -C "$(chezmoi source-path)" config user.name)"
    echo "git identity in the config repo: ${who:-none}"
    if [ -f "$HOME/.claude/settings.json" ]; then
        # If the config installs Claude Code hooks, prove the bulk-staging
        # hook blocks, run exactly as Claude Code runs it.
        hook="$(python3 -c '
import json, os
s = json.load(open(os.path.expanduser("~/.claude/settings.json")))
for g in s.get("hooks", {}).get("PreToolUse", []):
    if "Bash" in g.get("matcher", ""):
        print(g["hooks"][0]["command"]); break
')"
        if [ -n "$hook" ]; then
            printf '%s' '{"tool_name":"Bash","tool_input":{"command":"git add --all"}}' |
                bash -c "$hook" 2>/dev/null
            rc=$?
            echo "Claude Code hook test: exit $rc (2 = blocks as intended)"
            [ "$rc" -eq 2 ] || { echo "hook did not block" >&2; bad=1; }
        fi
    fi
    return "$bad"
}

main() {
    REPO=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --repo) REPO="${2:-}"; shift 2 ;;
            *) fail "unknown argument: $1"; exit 2 ;;
        esac
    done
    [ -n "$REPO" ] || { fail "usage: install.sh --repo <config repo url>"; exit 2; }
    echo "bootstrap: config repo $REPO"

    step "1/6 Tools: Python, git, GitHub CLI, chezmoi" install_tools
    export PATH="$LOCAL_BIN:$PATH"
    step "2/6 Keeper Commander" install_keeper
    step "3/6 Keeper login" keeper_login
    step "4/6 GitHub logins (tokens from Keeper)" github_logins
    step "5/6 Apply the config repo" apply_config
    step "6/6 Health check" health_check

    printf '\n=== Summary ===\n'
    printf '%s\n' "${RESULTS[@]}"
}

# Nothing runs until this line, so a partly downloaded file does nothing.
main "$@"
