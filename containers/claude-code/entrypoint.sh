#!/usr/bin/env bash
# claude-code container entrypoint.
#
# This runs on EVERY pod start against a persistent volume mounted at
# /home/developer that may already be fully populated from previous runs.
# Two hard rules follow from that:
#   1. Every step is idempotent — re-running must converge, never duplicate.
#   2. Nothing here ever deletes, truncates or overwrites user state. In
#      particular ~/.claude is created if missing and otherwise left alone.
#
# Failure policy is explicit rather than implied, because fail-silent shell is a
# defect class this project has already been bitten by:
#   FATAL   — missing/empty GitHub token (the workspace is useless unauthenticated)
#   DEGRADE — GSD install, sshd/mosh startup (each emits a visible warning)
set -euo pipefail

readonly GITHUB_TOKEN_FILE="${GITHUB_TOKEN_FILE:-/var/run/secrets/claude-code/github-token}"
readonly SSH_AUTHORIZED_KEYS_FILE="${SSH_AUTHORIZED_KEYS_FILE:-/var/run/secrets/claude-code/ssh-authorized-keys}"
readonly GIT_USER_NAME="${GIT_USER_NAME:-}"
readonly GIT_USER_EMAIL="${GIT_USER_EMAIL:-}"
readonly TMUX_SESSION="${TMUX_SESSION:-claude}"
readonly SSHD_PORT="${SSHD_PORT:-2222}"
readonly GSD_INSTALL_TIMEOUT="${GSD_INSTALL_TIMEOUT:-300}"

readonly WORKSPACE_DIR="${HOME}/workspace"
readonly CLAUDE_STATE_DIR="${HOME}/.claude"
readonly SSH_DIR="${HOME}/.ssh"
readonly SSH_HOST_KEY_DIR="${SSH_DIR}/host_keys"
readonly SSHD_LOG="${SSH_DIR}/sshd.log"

log() {
    printf '➡️  %s\n' "$*" >&2
}

warn() {
    printf '⚠️  WARNING: %s\n' "$*" >&2
}

die() {
    printf '❌ ERROR: %s\n' "$*" >&2
    exit 1
}

# Creates the directory skeleton with mkdir -p only. Never rm, never cp, never
# redirect over anything that already exists under ~/.claude.
ensure_directories() {
    if [[ -d "${CLAUDE_STATE_DIR}" ]]; then
        log "Existing ${CLAUDE_STATE_DIR} found on the persistent volume — leaving it completely untouched."
    else
        log "No existing ${CLAUDE_STATE_DIR} — this looks like a first boot."
    fi
    mkdir -p \
        "${CLAUDE_STATE_DIR}" \
        "${HOME}/.config" \
        "${HOME}/.local/bin" \
        "${WORKSPACE_DIR}"
    mkdir -p "${SSH_DIR}"
    chmod 0700 "${SSH_DIR}"
}

# Global git identity. Missing identity degrades (commits are simply unattributed)
# rather than blocking the whole workspace.
configure_git() {
    if [[ -n "${GIT_USER_NAME}" && -n "${GIT_USER_EMAIL}" ]]; then
        git config --global user.name "${GIT_USER_NAME}"
        git config --global user.email "${GIT_USER_EMAIL}"
        log "Git identity set to ${GIT_USER_NAME} <${GIT_USER_EMAIL}>."
    else
        warn "GIT_USER_NAME and GIT_USER_EMAIL are not both set — git commits will be unattributed."
    fi
    git config --global init.defaultBranch main
    if git config --global --get-all safe.directory 2>/dev/null | grep -qxF "${WORKSPACE_DIR}"; then
        log "safe.directory already contains ${WORKSPACE_DIR}."
    else
        git config --global --add safe.directory "${WORKSPACE_DIR}"
        log "Added ${WORKSPACE_DIR} to git safe.directory."
    fi
}

# The GitHub PAT arrives as a FILE from a mounted secret, never as an environment
# variable. It is never echoed and never exported.
configure_github_auth() {
    if [[ ! -f "${GITHUB_TOKEN_FILE}" ]]; then
        die "GitHub token file not found at ${GITHUB_TOKEN_FILE}. Expected it from the claude-code-secret volume; check the ExternalSecret has synced."
    fi
    if [[ ! -s "${GITHUB_TOKEN_FILE}" ]]; then
        die "GitHub token file ${GITHUB_TOKEN_FILE} exists but is empty. Check CLAUDE_CODE_GITHUB_TOKEN in Doppler."
    fi
    if ! gh auth login --with-token < "${GITHUB_TOKEN_FILE}"; then
        die "gh auth login rejected the token in ${GITHUB_TOKEN_FILE}. The PAT is likely expired or missing the 'repo' scope."
    fi
    if ! gh auth setup-git; then
        die "gh auth setup-git failed — git push over HTTPS would not be authenticated."
    fi
    log "GitHub CLI authenticated and the git credential helper is configured."
}

# Optional and network-dependent. A registry outage must not crash-loop the pod,
# so a non-zero exit degrades to a warning. The `if !` form is used deliberately:
# a bare command is subject to `set -e`, a command in an if-condition is not.
#
# The hard timeout matters: with no network, npm's retry backoff stalls for
# minutes. This step therefore runs LAST (see main), after tmux and sshd are
# already up, and is bounded so it can never hold the workspace hostage.
install_gsd() {
    log "Installing/refreshing GSD (get-shit-done-cc) — optional, requires network, bounded to ${GSD_INSTALL_TIMEOUT}s."
    local rc=0
    timeout "${GSD_INSTALL_TIMEOUT}" npx --yes get-shit-done-cc --claude --global || rc=$?
    if [[ ${rc} -eq 124 ]]; then
        warn "GSD install exceeded ${GSD_INSTALL_TIMEOUT}s and was killed — continuing without it."
    elif [[ ${rc} -ne 0 ]]; then
        warn "GSD install failed with exit ${rc} (network, registry or npx error) — continuing without it."
    else
        log "GSD installed."
        return 0
    fi
    warn "Re-run 'npx --yes get-shit-done-cc --claude --global' inside the pod to retry."
}

# Host keys are generated once into the persistent volume so the fingerprint is
# stable across restarts. Without this every restart looks like a MITM to ssh.
ensure_ssh_host_keys() {
    mkdir -p "${SSH_HOST_KEY_DIR}"
    chmod 0700 "${SSH_HOST_KEY_DIR}"
    local key_type key_path
    for key_type in ed25519 rsa; do
        key_path="${SSH_HOST_KEY_DIR}/ssh_host_${key_type}_key"
        if [[ -f "${key_path}" ]]; then
            continue
        fi
        log "Generating persistent ${key_type} host key (first boot only)."
        if ! ssh-keygen -q -t "${key_type}" -N '' -f "${key_path}"; then
            warn "ssh-keygen failed for ${key_type}."
            return 1
        fi
    done
    return 0
}

# sshd is what makes the installed openssh-server/mosh-server reachable over the
# tailnet. It runs unprivileged on a high port; absence of an authorized-keys file
# disables it with a warning rather than failing the pod.
start_sshd() {
    if [[ ! -s "${SSH_AUTHORIZED_KEYS_FILE}" ]]; then
        warn "No authorized keys at ${SSH_AUTHORIZED_KEYS_FILE} — ssh and mosh access are DISABLED. Use 'kubectl -n tools exec' instead, or set CLAUDE_CODE_SSH_AUTHORIZED_KEYS in Doppler."
        return 0
    fi
    install -m 0600 "${SSH_AUTHORIZED_KEYS_FILE}" "${SSH_DIR}/authorized_keys"
    if ! ensure_ssh_host_keys; then
        warn "Could not provision ssh host keys — ssh and mosh access are unavailable this boot."
        return 0
    fi
    if pgrep -u "$(id -u)" -x sshd >/dev/null 2>&1; then
        log "sshd is already running on port ${SSHD_PORT}."
        return 0
    fi
    local -a sshd_args=(
        -f /dev/null
        -p "${SSHD_PORT}"
        -h "${SSH_HOST_KEY_DIR}/ssh_host_ed25519_key"
        -h "${SSH_HOST_KEY_DIR}/ssh_host_rsa_key"
        -E "${SSHD_LOG}"
        -o "PidFile=${SSH_DIR}/sshd.pid"
        -o "AuthorizedKeysFile=${SSH_DIR}/authorized_keys"
        -o "PasswordAuthentication=no"
        -o "PermitRootLogin=no"
        -o "PubkeyAuthentication=yes"
        -o "UsePAM=no"
        -o "X11Forwarding=no"
    )
    if /usr/sbin/sshd "${sshd_args[@]}"; then
        log "sshd listening on port ${SSHD_PORT}; mosh-server is available to logged-in sessions."
    else
        warn "sshd failed to start — ssh and mosh access are unavailable. See ${SSHD_LOG}."
    fi
}

# Create the long-lived tmux session only when it is genuinely absent, so a
# restart reattaches to one session instead of accumulating duplicates.
ensure_tmux_session() {
    if tmux has-session -t "${TMUX_SESSION}" 2>/dev/null; then
        log "tmux session '${TMUX_SESSION}' already exists — reattaching is enough."
        return 0
    fi
    tmux new-session -d -s "${TMUX_SESSION}" -c "${WORKSPACE_DIR}"
    log "tmux session '${TMUX_SESSION}' created in ${WORKSPACE_DIR}."
}

main() {
    log "claude-code starting: uid=$(id -u) gid=$(id -g) HOME=${HOME}"
    ensure_directories
    configure_git
    configure_github_auth
    # tmux and sshd come up BEFORE the optional network step so a slow or dead
    # npm registry can never delay the liveness signal or shell access.
    start_sshd
    ensure_tmux_session
    install_gsd
    log "Startup complete. Attach with: kubectl -n tools exec -it deploy/claude-code -c app -- tmux attach -t ${TMUX_SESSION}"
    # Keep PID 1 alive. Do NOT exec into tmux attach — there is no TTY at pod start.
    exec sleep infinity
}

main "$@"
