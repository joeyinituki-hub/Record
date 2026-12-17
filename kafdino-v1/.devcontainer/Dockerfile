FROM node:20-bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive

# Switch apt to TUNA mirror (deb.debian.org is unreliable from CN)
RUN for f in /etc/apt/sources.list /etc/apt/sources.list.d/debian.sources; do \
        if [ -f "$f" ]; then \
            sed -i 's|deb.debian.org|mirrors.tuna.tsinghua.edu.cn|g; s|security.debian.org|mirrors.tuna.tsinghua.edu.cn|g' "$f"; \
        fi; \
    done

RUN apt-get update && apt-get install -y --no-install-recommends \
        -o Acquire::Retries=5 \
        ca-certificates \
        git curl build-essential gdb vim \
        gcc-multilib nasm qemu-system-x86 \
        python3 python3-pip \
        file tree jq ripgrep librsvg2-bin \
        fontconfig libfontconfig1 \
        libx11-6 libxcursor1 libxinerama1 libxrandr2 libxi6 \
        libgl1 libegl1 libasound2 \
        texlive-xetex texlive-lang-chinese \
        texlive-latex-extra texlive-fonts-recommended texlive-fonts-extra \
        latexmk \
        fonts-noto-cjk \
    && rm -rf /var/lib/apt/lists/*

# npm mirror
RUN npm config --global set registry https://registry.npmmirror.com && \
    npm install -g @anthropic-ai/claude-code

# Godot 4 CLI / headless runtime
ARG GODOT_VERSION=4.6.2
ARG GODOT_STATUS=stable
ARG GODOT_BIN=Godot_v${GODOT_VERSION}-${GODOT_STATUS}_linux.x86_64
ARG GODOT_ZIP=${GODOT_BIN}.zip

RUN mkdir -p /opt/godot && \
    curl -L --retry 5 --retry-delay 2 --retry-all-errors \
      "https://github.com/godotengine/godot-builds/releases/download/${GODOT_VERSION}-${GODOT_STATUS}/${GODOT_ZIP}" \
      -o /tmp/godot.zip && \
    python3 -m zipfile -e /tmp/godot.zip /opt/godot && \
    chmod +x /opt/godot/${GODOT_BIN} && \
    ln -sf /opt/godot/${GODOT_BIN} /usr/local/bin/godot4 && \
    rm -f /tmp/godot.zip && \
    godot4 --version

# Playwright (chromium only) for OpenAI skill family
ENV PLAYWRIGHT_BROWSERS_PATH=/opt/ms-playwright

RUN npm install -g playwright && \
    apt-get update && \
    npx playwright install-deps chromium && \
    rm -rf /var/lib/apt/lists/* && \
    npx playwright install chromium && \
    chmod -R a+rX /opt/ms-playwright

# User and mount target directories.
# Pre-create writable tool dirs and read-only bind mount targets.
RUN useradd -m -s /bin/bash coder && \
    mkdir -p /home/coder/workspace /home/coder/.claude /home/coder/.codex \
             /sandbox-master /codex-master && \
    touch /sandbox-master/settings.json /codex-master/config.toml && \
    chown -R coder:coder /home/coder

USER coder
WORKDIR /home/coder/workspace
