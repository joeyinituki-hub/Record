ARG BASE_IMAGE=node:24-bookworm-slim@sha256:6f7b03f7c2c8e2e784dcf9295400527b9b1270fd37b7e9a7285cf83b6951452d
FROM ${BASE_IMAGE} AS kafdino-source-fingerprint

# Hash the exact, allowlisted runtime recipe inside the build.  The runtime
# test independently recreates this manifest from the checkout, so an old or
# unrelated image cannot authenticate itself with a label added at docker run.
COPY .dockerignore /kafdino-source/.dockerignore
COPY .devcontainer/Dockerfile .devcontainer/devcontainer.template.json /kafdino-source/.devcontainer/
COPY .devcontainer/scripts/claude-wrapper \
     .devcontainer/scripts/container-start.sh \
     .devcontainer/scripts/kafdino-install-vscode-extensions \
     .devcontainer/scripts/kafdino-network.py \
     .devcontainer/scripts/kafdino-notify \
     .devcontainer/scripts/kafdino-refresh-ca \
     .devcontainer/scripts/kafdino-selective-home-migrate \
     .devcontainer/scripts/kafdino-tls-doctor \
     .devcontainer/scripts/kafdino-watch-codex-input \
     .devcontainer/scripts/verify-container.sh \
     /kafdino-source/.devcontainer/scripts/
COPY attaches/codex-switch-0.1.2.vsix \
     attaches/still-current-theme-0.2.1.vsix \
     /kafdino-source/attaches/
COPY config/claude-settings.template.json \
     config/codex-config.template.toml \
     config/versions.env \
     /kafdino-source/config/
COPY config/npm-tools/package.json config/npm-tools/package-lock.json /kafdino-source/config/npm-tools/

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

RUN set -Eeuo pipefail; \
    cd /kafdino-source; \
    find . -type f -print0 \
      | LC_ALL=C sort -z \
      | while IFS= read -r -d '' source_path; do \
          printf '%s  %s\n' \
            "$(sha256sum "${source_path}" | awk '{print $1}')" \
            "${source_path#./}"; \
        done > /kafdino-source.manifest; \
    sha256sum /kafdino-source.manifest | awk '{print $1}' > /kafdino-source.sha256

FROM ${BASE_IMAGE}

ARG BASE_IMAGE
ARG KAFDINO_PROFILE=standard
ARG NPM_REGISTRY=https://registry.npmjs.org
ARG APT_MIRROR=official
ARG TARGETARCH
ARG XRAY_VERSION=26.3.27
ARG XRAY_LINUX_AMD64_SHA256=23cd9af937744d97776ee35ecad4972cf4b2109d1e0fe6be9930467608f7c8ae

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    PLAYWRIGHT_BROWSERS_PATH=/opt/ms-playwright

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

RUN --mount=type=cache,id=kafdino-v2-apt-lists-v1,target=/var/lib/apt/lists,sharing=locked \
    --mount=type=cache,id=kafdino-v2-apt-archives-v1,target=/var/cache/apt,sharing=locked \
    set -Eeuo pipefail; \
    apt_cache_version=v1; \
    echo "Using Kafdino APT cache layout ${apt_cache_version}."; \
    case "${KAFDINO_PROFILE}" in standard|extended) ;; *) echo "Unknown profile: ${KAFDINO_PROFILE}" >&2; exit 2 ;; esac; \
    case "${APT_MIRROR}" in \
      official) ;; \
      china) \
        find /etc/apt -type f \( -name '*.list' -o -name '*.sources' \) \
          -exec sed -i \
            -e 's|http://deb.debian.org|http://mirrors.tuna.tsinghua.edu.cn|g' \
            -e 's|https://deb.debian.org|http://mirrors.tuna.tsinghua.edu.cn|g' \
            -e 's|http://security.debian.org|http://mirrors.tuna.tsinghua.edu.cn|g' \
            -e 's|https://security.debian.org|http://mirrors.tuna.tsinghua.edu.cn|g' {} + ;; \
      *) echo "Unknown APT mirror: ${APT_MIRROR}" >&2; exit 2 ;; \
    esac; \
    rm -f /etc/apt/apt.conf.d/docker-clean; \
    apt_options=(-o Acquire::Retries=3 -o Acquire::http::Timeout=30 -o Acquire::https::Timeout=30); \
    use_china_fallback() { \
      [ "${APT_MIRROR}" = "china" ] || return 1; \
      if grep -Rqs 'mirrors.tuna.tsinghua.edu.cn' /etc/apt; then \
        echo "TUNA mirror failed; switching to the Aliyun mirror."; \
        find /etc/apt -type f \( -name '*.list' -o -name '*.sources' \) \
          -exec sed -i 's|mirrors.tuna.tsinghua.edu.cn|mirrors.aliyun.com|g' {} +; \
      elif grep -Rqs 'mirrors.aliyun.com' /etc/apt; then \
        echo "Aliyun mirror failed; switching to the official Debian mirrors."; \
        find /etc/apt -type f \( -name '*.list' -o -name '*.sources' \) \
          -exec sed -i \
            -e 's|http://mirrors.aliyun.com/debian-security|http://security.debian.org/debian-security|g' \
            -e 's|http://mirrors.aliyun.com/debian|http://deb.debian.org/debian|g' {} +; \
      else \
        return 1; \
      fi; \
      rm -rf /var/lib/apt/lists/*; \
    }; \
    apt_update() { \
      local attempt; \
      for attempt in 1 2 3; do \
        if apt-get update "${apt_options[@]}"; then return 0; fi; \
        use_china_fallback || true; \
        echo "apt-get update failed (attempt ${attempt}/3); retrying."; \
      done; \
      return 1; \
    }; \
    apt_install() { \
      local attempt; \
      for attempt in 1 2 3; do \
        if apt-get install -y --no-install-recommends "${apt_options[@]}" "$@"; then return 0; fi; \
        if use_china_fallback; then \
          apt_update; \
        else \
          apt-get update "${apt_options[@]}" || true; \
        fi; \
        echo "apt-get install failed (attempt ${attempt}/3); cached downloads will be reused."; \
      done; \
      return 1; \
    }; \
    prefetch_large_deb() { \
      local package="$1" uri_line uri filename expected partial chunk start end actual; \
      uri_line="$(apt-get --print-uris --yes --download-only --reinstall --no-install-recommends install "${package}" 2>&1 \
        | grep "/${package}_" | tail -n 1)"; \
      if [ -z "${uri_line}" ]; then \
        echo "Cannot resolve download URI for ${package}; falling back to apt-get direct download." >&2; \
        return 0; \
      fi; \
      uri="$(printf '%s\n' "${uri_line}" | cut -d"'" -f2)"; \
      filename="$(printf '%s\n' "${uri_line}" | awk '{print $2}')"; \
      expected="$(printf '%s\n' "${uri_line}" | awk '{print $3}')"; \
      [[ "${expected}" =~ ^[0-9]+$ ]] || { echo "Invalid size for ${package}: ${expected}" >&2; return 1; }; \
      partial="/var/cache/apt/archives/partial/${filename}"; \
      if [ -f "/var/cache/apt/archives/${filename}" ] \
        && [ "$(stat -c %s "/var/cache/apt/archives/${filename}")" = "${expected}" ]; then \
        return 0; \
      fi; \
      mkdir -p /var/cache/apt/archives/partial; \
      if [ -f "${partial}" ] && [ "$(stat -c %s "${partial}")" -gt "${expected}" ]; then rm -f "${partial}"; fi; \
      start=0; \
      [ ! -f "${partial}" ] || start="$(stat -c %s "${partial}")"; \
      while [ "${start}" -lt "${expected}" ]; do \
        end=$((start + 8388608 - 1)); \
        [ "${end}" -lt "${expected}" ] || end=$((expected - 1)); \
        chunk="${partial}.chunk"; \
        rm -f "${chunk}"; \
        echo "Downloading ${package} bytes ${start}-${end} of ${expected}."; \
        curl --fail --show-error --location \
          --retry 3 --retry-all-errors --connect-timeout 20 --max-time 120 \
          --range "${start}-${end}" --output "${chunk}" "${uri}" || { rm -f "${chunk}"; return 1; }; \
        actual="$(stat -c %s "${chunk}")"; \
        if [ "${actual}" = "${expected}" ] && [ "${start}" -eq 0 ]; then \
          mv "${chunk}" "${partial}"; \
        elif [ "${actual}" = "$((end - start + 1))" ]; then \
          cat "${chunk}" >> "${partial}"; \
          rm -f "${chunk}"; \
        else \
          echo "Unexpected range size for ${package}: ${actual}" >&2; \
          rm -f "${chunk}"; \
          return 1; \
        fi; \
        start="$(stat -c %s "${partial}")"; \
      done; \
      [ "${start}" = "${expected}" ] || return 1; \
      mv "${partial}" "/var/cache/apt/archives/${filename}"; \
    }; \
    apt_update; \
    apt_install \
      bash ca-certificates curl dnsutils file git gh gdb iproute2 iputils-ping \
      jq less make build-essential netcat-openbsd openssl procps python3 python3-pip \
      ripgrep tini tree unzip vim; \
    if [ "${KAFDINO_PROFILE}" = "extended" ]; then \
      for prefetch_attempt in 1 2 3; do \
        if prefetch_large_deb texlive-fonts-extra; then break; fi; \
        [ "${prefetch_attempt}" -lt 3 ] || { echo "Large package prefetch failed." >&2; exit 1; }; \
        if use_china_fallback; then apt_update; fi; \
        echo "Large package prefetch failed (attempt ${prefetch_attempt}/3); cached ranges will be reused."; \
      done; \
      apt_install \
        gcc-multilib nasm qemu-system-x86 \
        texlive-xetex texlive-lang-chinese texlive-latex-extra \
        texlive-fonts-recommended texlive-fonts-extra latexmk fonts-noto-cjk \
        librsvg2-bin fontconfig libfontconfig1 \
        libx11-6 libxcursor1 libxinerama1 libxrandr2 libxi6 \
        libgl1 libegl1 libasound2 libreoffice; \
    fi

RUN set -Eeuo pipefail; \
    case "${TARGETARCH:-amd64}" in \
      amd64) xray_archive="Xray-linux-64.zip" ;; \
      *) echo "Unsupported Xray target architecture: ${TARGETARCH}" >&2; exit 2 ;; \
    esac; \
    curl --fail --show-error --location \
      --retry 3 --retry-all-errors --connect-timeout 20 --max-time 180 \
      "https://github.com/XTLS/Xray-core/releases/download/v${XRAY_VERSION}/${xray_archive}" \
      --output /tmp/xray.zip; \
    printf '%s  %s\n' "${XRAY_LINUX_AMD64_SHA256}" /tmp/xray.zip | sha256sum --check --strict -; \
    unzip -j /tmp/xray.zip xray -d /usr/local/bin; \
    chmod 0755 /usr/local/bin/xray; \
    rm -f /tmp/xray.zip

ENV PLAYWRIGHT_DOWNLOAD_CONNECTION_TIMEOUT=120000

COPY config/npm-tools/package.json config/npm-tools/package-lock.json /opt/kafdino/npm-tools/

RUN npm ci \
      --prefix /opt/kafdino/npm-tools \
      --omit=dev \
      --ignore-scripts \
      --registry="${NPM_REGISTRY}" \
    && ln -s /opt/kafdino/npm-tools/node_modules/.bin/claude /usr/local/bin/claude-real \
    && ln -s /opt/kafdino/npm-tools/node_modules/.bin/codex /usr/local/bin/codex \
    && ln -s /opt/kafdino/npm-tools/node_modules/.bin/playwright /usr/local/bin/playwright \
    && for dependency_attempt in 1 2 3; do \
         if playwright install-deps chromium; then break; fi; \
         [ "${dependency_attempt}" -lt 3 ] || exit 1; \
         if grep -Rqs 'mirrors.tuna.tsinghua.edu.cn' /etc/apt; then \
           echo "Playwright dependency download failed; switching to the Aliyun mirror."; \
           find /etc/apt -type f \( -name '*.list' -o -name '*.sources' \) \
             -exec sed -i 's|mirrors.tuna.tsinghua.edu.cn|mirrors.aliyun.com|g' {} +; \
         elif grep -Rqs 'mirrors.aliyun.com' /etc/apt; then \
           echo "Playwright dependency download failed; switching to the official Debian mirrors."; \
           find /etc/apt -type f \( -name '*.list' -o -name '*.sources' \) \
             -exec sed -i \
               -e 's|http://mirrors.aliyun.com/debian-security|http://security.debian.org/debian-security|g' \
               -e 's|http://mirrors.aliyun.com/debian|http://deb.debian.org/debian|g' {} +; \
         fi; \
         rm -rf /var/lib/apt/lists/*; \
       done \
    && playwright install chromium \
    && chmod -R a+rX /opt/ms-playwright /opt/kafdino/npm-tools \
    && npm cache clean --force \
    && rm -rf /var/lib/apt/lists/*

# npm 生命周期脚本保持关闭；只显式执行 lockfile 固定版本的 Claude 官方安装入口。
RUN node /opt/kafdino/npm-tools/node_modules/@anthropic-ai/claude-code/install.cjs

COPY .devcontainer/scripts/claude-wrapper /usr/local/bin/claude
COPY .devcontainer/scripts/container-start.sh /usr/local/bin/kafdino-container-start
COPY .devcontainer/scripts/kafdino-notify /usr/local/bin/kafdino-notify
COPY .devcontainer/scripts/kafdino-watch-codex-input /usr/local/bin/kafdino-watch-codex-input
COPY .devcontainer/scripts/kafdino-refresh-ca /usr/local/bin/kafdino-refresh-ca
COPY .devcontainer/scripts/kafdino-tls-doctor /usr/local/bin/kafdino-tls-doctor
COPY .devcontainer/scripts/kafdino-install-vscode-extensions /usr/local/bin/kafdino-install-vscode-extensions
COPY .devcontainer/scripts/kafdino-selective-home-migrate /usr/local/bin/kafdino-selective-home-migrate
COPY .devcontainer/scripts/kafdino-network.py /usr/local/bin/kafdino-network
COPY .devcontainer/scripts/verify-container.sh /usr/local/bin/kafdino-verify
COPY attaches/codex-switch-0.1.2.vsix /opt/kafdino/vscode-extensions/codex-switch-0.1.2.vsix
COPY attaches/still-current-theme-0.2.1.vsix /opt/kafdino/vscode-extensions/still-current-theme-0.2.1.vsix
COPY --from=kafdino-source-fingerprint /kafdino-source.manifest /opt/kafdino/image-source.manifest
COPY --from=kafdino-source-fingerprint /kafdino-source.sha256 /opt/kafdino/image-source.sha256

RUN case "${NPM_REGISTRY}" in \
      https://registry.npmjs.org|https://registry.npmmirror.com) ;; \
      *) echo "Unsupported npm registry: ${NPM_REGISTRY}" >&2; exit 2 ;; \
    esac \
    && sed -i 's/\r$//' /usr/local/bin/claude /usr/local/bin/kafdino-* \
    && chmod 0755 /usr/local/bin/claude /usr/local/bin/kafdino-* \
    && useradd --uid 1001 --create-home --shell /bin/bash coder \
    && mkdir -p /workspace /opt/kafdino-config /opt/kafdino-runtime/secrets \
       /opt/kafdino-runtime/state \
    && chmod 0644 /opt/kafdino/vscode-extensions/*.vsix \
       /opt/kafdino/image-source.manifest /opt/kafdino/image-source.sha256 \
    && printf 'BASE_IMAGE=%s\nKAFDINO_PROFILE=%s\nAPT_MIRROR=%s\nNPM_REGISTRY=%s\nXRAY_VERSION=%s\nXRAY_LINUX_AMD64_SHA256=%s\n' \
       "${BASE_IMAGE}" "${KAFDINO_PROFILE}" "${APT_MIRROR}" "${NPM_REGISTRY}" \
       "${XRAY_VERSION}" "${XRAY_LINUX_AMD64_SHA256}" \
       > /opt/kafdino/image-build.env \
    && chmod 0644 /opt/kafdino/image-build.env \
    && chown -R coder:coder /home/coder /workspace

USER coder
WORKDIR /workspace
