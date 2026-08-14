# claude-code — an always-on remote Claude Code workspace.
#
# The pod that runs this image mounts a persistent volume at /home/developer, so
# NOTHING that must survive a restart may live anywhere else, and nothing baked
# into the image under /home/developer is visible at runtime (the mount masks it).
# That constraint is why the Claude CLI is installed under /opt/claude and exposed
# via /usr/local/bin/claude.
FROM node:22-bookworm-slim

# Supplied by the shared build workflow's build-args. Only used as image metadata.
ARG TARGET_VERSION="unknown"
LABEL org.opencontainers.image.title="claude-code" \
      org.opencontainers.image.description="Persistent remote Claude Code workspace" \
      org.opencontainers.image.source="https://github.com/jbaker48/containers" \
      org.opencontainers.image.version="${TARGET_VERSION}"

ENV DEBIAN_FRONTEND=noninteractive

# Base tooling plus the GitHub CLI from GitHub's official apt repository.
# mosh-server ships inside the `mosh` package on bookworm.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        git \
        jq \
        less \
        mosh \
        openssh-server \
        procps \
        ripgrep \
        tmux \
        unzip; \
    install -m 0755 -d /usr/share/keyrings; \
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /usr/share/keyrings/githubcli-archive-keyring.gpg; \
    chmod 0644 /usr/share/keyrings/githubcli-archive-keyring.gpg; \
    printf 'deb [arch=%s signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main\n' \
        "$(dpkg --print-architecture)" > /etc/apt/sources.list.d/github-cli.list; \
    apt-get update; \
    apt-get install -y --no-install-recommends gh; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/*

# node:22-bookworm-slim already ships a `node` user AND group at uid/gid 1000, so
# `useradd -u 1000` fails outright unless they are removed first.
RUN set -eux; \
    userdel -r node 2>/dev/null || true; \
    groupdel node 2>/dev/null || true; \
    groupadd -g 1000 developer; \
    useradd -m -u 1000 -g 1000 -d /home/developer -s /bin/bash developer; \
    chown 1000:1000 /home/developer

# sshd's privilege-separation directory. Created here because the runtime user
# (uid 1000) cannot create anything under /run.
RUN install -o root -g root -m 0755 -d /run/sshd

# Claude Code CLI via the OFFICIAL installer, with HOME pointed at /opt/claude so
# the binary lands OUTSIDE the volume mount point. The installer emits a LAUNCHER
# SYMLINK (.local/bin/claude) pointing at a version-named real binary
# (.local/share/claude/versions/<version>), so the path is discovered and
# dereferenced rather than guessed; the layer fails if either step yields nothing.
RUN set -eux; \
    mkdir -p /opt/claude; \
    HOME=/opt/claude bash -c 'curl -fsSL https://claude.ai/install.sh | bash'; \
    CLAUDE_LAUNCHER="$(find /opt/claude -maxdepth 5 -name claude \( -type f -o -type l \) -print -quit)"; \
    if [ -z "${CLAUDE_LAUNCHER}" ]; then \
        echo "FATAL: the Claude installer produced no 'claude' launcher under /opt/claude" >&2; \
        exit 1; \
    fi; \
    CLAUDE_BIN="$(readlink -f "${CLAUDE_LAUNCHER}")"; \
    if [ -z "${CLAUDE_BIN}" ] || [ ! -x "${CLAUDE_BIN}" ]; then \
        echo "FATAL: ${CLAUDE_LAUNCHER} does not dereference to an executable file" >&2; \
        exit 1; \
    fi; \
    echo "Resolved Claude CLI launcher ${CLAUDE_LAUNCHER} -> ${CLAUDE_BIN}"; \
    ln -sf "${CLAUDE_BIN}" /usr/local/bin/claude; \
    rm -rf /opt/claude/.claude /opt/claude/.claude.json /opt/claude/.cache /opt/claude/.npm; \
    chmod -R a+rX /opt/claude

# Own layer on purpose: a masked or missing binary must break the BUILD, not the pod.
RUN set -eux; \
    claude --version; \
    su -l developer -c 'claude --version'; \
    case "$(command -v claude)" in \
        /home/developer/*) echo "FATAL: claude resolves under /home/developer; the PVC would mask it" >&2; exit 1 ;; \
    esac

COPY --chmod=0755 entrypoint.sh /usr/local/bin/entrypoint.sh

USER developer
WORKDIR /home/developer
ENV HOME=/home/developer

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
