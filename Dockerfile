FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive \
    DOTNET_ROOT=/usr/share/dotnet \
    DOTNET_CLI_TELEMETRY_OPTOUT=1 \
    NVM_DIR=/home/dev/.nvm \
    RUSTUP_HOME=/usr/local/rustup \
    CARGO_HOME=/usr/local/cargo \
    PATH="/usr/local/cargo/bin:/usr/share/dotnet:/home/dev/.dotnet/tools:${PATH}"

RUN apt-get update && apt-get install -y --no-install-recommends \
    openssh-server \
    openssh-client \
    sudo \
    git \
    curl \
    wget \
    tar \
    unzip \
    procps \
    ca-certificates \
    gnupg \
    libicu74 \
    libatomic1 \
    build-essential \
    pkg-config \
    libssl-dev \
    python3 \
    python3-venv \
    python3-pip \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /run/sshd

# .NET SDK через официальный dotnet-install.sh (последний SDK канала, а не устаревший пакет из apt)
ARG DOTNET_CHANNEL=10.0
RUN curl -fsSL https://dot.net/v1/dotnet-install.sh -o /tmp/dotnet-install.sh \
    && bash /tmp/dotnet-install.sh --channel "${DOTNET_CHANNEL}" --install-dir /usr/share/dotnet \
    && rm -f /tmp/dotnet-install.sh \
    && ln -sf /usr/share/dotnet/dotnet /usr/local/bin/dotnet \
    && ln -sfn /usr/share/dotnet /usr/lib/dotnet \
    && dotnet --info | head -n 20

# uv / uvx в /usr/local/bin
RUN curl -LsSf https://astral.sh/uv/install.sh \
    | env UV_INSTALL_DIR=/usr/local/bin UV_NO_MODIFY_PATH=1 sh \
    && uv --version

# Rust (rustup + cargo) системно в /usr/local/rustup и /usr/local/cargo
RUN curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs \
    | sh -s -- -y --no-modify-path --profile default --default-toolchain stable \
    && rustup component add rust-analyzer \
    && rustc --version && cargo --version

# Переименовываем и юзера, и группу с UID/GID 1000 в dev
RUN if id -u 1000 >/dev/null 2>&1; then \
        OLD_USER=$(id -un 1000); \
        OLD_GROUP=$(id -gn 1000); \
        [ "$OLD_GROUP" != "dev" ] && groupmod -n dev "$OLD_GROUP"; \
        [ "$OLD_USER" != "dev" ] && usermod -l dev -g dev -d /home/dev -m "$OLD_USER"; \
    else \
        useradd -m -u 1000 -s /bin/bash dev; \
    fi \
    && echo "dev ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/dev \
    && mkdir -p /home/dev/.ssh /home/dev/.vscode-server /home/dev/.gemini /home/dev/.config/antigravity /home/dev/.nvm /home/dev/.nuget /workspace \
    && chown -R dev:dev /home/dev /workspace /usr/local/rustup /usr/local/cargo \
    && chmod 700 /home/dev/.ssh

# Ставим nvm, свежий Node LTS и pnpm в эталонную папку
ENV NVM_VERSION=v0.40.3
RUN mkdir -p /opt/nvm-seed \
    && NVM_DIR=/opt/nvm-seed bash -c "curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/${NVM_VERSION}/install.sh | bash \
       && . /opt/nvm-seed/nvm.sh \
       && nvm install --lts \
       && nvm alias default 'lts/*' \
       && npm install -g pnpm" \
    && chown -R dev:dev /opt/nvm-seed

# Прописываем nvm и dotnet в .bashrc для интерактивных терминалов
RUN REAL_DOTNET_ROOT="$(dirname "$(readlink -f "$(command -v dotnet)")")" && cat <<EOF >> /home/dev/.bashrc

export DOTNET_ROOT=${REAL_DOTNET_ROOT}
export DOTNET_CLI_TELEMETRY_OPTOUT=1
export RUSTUP_HOME=/usr/local/rustup
export CARGO_HOME=/usr/local/cargo
export PATH="/usr/local/cargo/bin:\$DOTNET_ROOT:\$HOME/.dotnet/tools:\$PATH"
export NVM_DIR="\$HOME/.nvm"
[ -s "\$NVM_DIR/nvm.sh" ] && \. "\$NVM_DIR/nvm.sh"
[ -s "\$NVM_DIR/bash_completion" ] && \. "\$NVM_DIR/bash_completion"
if [[ \$- == *i* ]] && [ "\$PWD" = "\$HOME" ] && [ -d /workspace ] && [ -z "\${VSCODE_IPC_HOOK_CLI:-}" ]; then
    cd /workspace
fi
EOF

# Сетевой стек отдельным слоем, чтобы не инвалидировать кэш .NET и nvm
ARG SMARTDNS_RELEASE=Release48.5
ARG SMARTDNS_VERSION=1.2026.11.20-0147
RUN apt-get update && apt-get install -y --no-install-recommends \
    ipset \
    redsocks \
    iptables \
    iproute2 \
    dnsutils \
    && rm -rf /var/lib/apt/lists/* \
    && ARCH="$(dpkg --print-architecture)" \
    && case "$ARCH" in \
        amd64) SMARTDNS_ARCH="x86_64"; SMARTDNS_SHA256="a47c6c3c4c03b4ee2c82343c655a8441126229129887c5efea69465730f679b8" ;; \
        arm64) SMARTDNS_ARCH="aarch64"; SMARTDNS_SHA256="a3ce82eaa82a96fc4c474a20ba38d4e38b0d56b86ab991260b4f38aca8a5dd8c" ;; \
        *) echo "Unsupported architecture: $ARCH" >&2; exit 1 ;; \
    esac \
    && curl -fsSL "https://github.com/pymumu/smartdns/releases/download/${SMARTDNS_RELEASE}/smartdns.${SMARTDNS_VERSION}.${SMARTDNS_ARCH}-debian-all.deb" -o /tmp/smartdns.deb \
    && echo "${SMARTDNS_SHA256}  /tmp/smartdns.deb" | sha256sum -c - \
    && dpkg -i /tmp/smartdns.deb \
    && rm -f /tmp/smartdns.deb \
    && (getent group smartdns >/dev/null 2>&1 || groupadd -r smartdns)

COPY authorized_keys /home/dev/.ssh/authorized_keys
COPY smartdns.conf /etc/smartdns/smartdns.conf
COPY redsocks.conf /etc/redsocks.conf
COPY entrypoint.sh /usr/local/bin/entrypoint.sh

RUN sed -i 's/\r$//' \
        /usr/local/bin/entrypoint.sh \
        /etc/smartdns/smartdns.conf \
        /etc/redsocks.conf \
    && chown dev:dev /home/dev/.ssh/authorized_keys /home/dev/.bashrc \
    && chmod 600 /home/dev/.ssh/authorized_keys \
    && chmod +x /usr/local/bin/entrypoint.sh

WORKDIR /workspace
EXPOSE 22

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
