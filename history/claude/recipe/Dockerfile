FROM node:20-bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive

# 国内镜像:Debian
RUN sed -i 's|deb.debian.org|mirrors.tuna.tsinghua.edu.cn|g' \
        /etc/apt/sources.list.d/debian.sources

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        git curl build-essential gdb vim \
        gcc-multilib nasm qemu-system-x86 \
        python3 python3-pip \
        file tree jq \
    && rm -rf /var/lib/apt/lists/*


# 国内镜像:npm
RUN npm config --global set registry https://registry.npmmirror.com && \
    npm install -g @anthropic-ai/claude-code

RUN useradd -m -s /bin/bash coder && \
    mkdir -p /home/coder/workspace /home/coder/.claude /sandbox-master && \
    touch /sandbox-master/settings.json && \
    chown -R coder:coder /home/coder

USER coder
WORKDIR /home/coder/workspace
