FROM registry.fedoraproject.org/fedora:45

RUN dnf -y --setopt=install_weak_deps=False upgrade && \
    dnf -y --setopt=install_weak_deps=False install \
      bash-completion bind-utils diffutils file findutils glibc-langpack-en hostname iproute \
      iputils less lsof man-db nmap-ncat procps-ng rsync tar tini tree unzip wget which xz zip \
      age bat cmake fd-find fzf gcc gcc-c++ gh git git-lfs golang jq make neovim patch pkgconf \
      pipx pnpm postgresql python3 python3-devel python3-pip ripgrep rust cargo ShellCheck \
      sqlite tmux tree-sitter-cli uv yq \
      nodejs nodejs-npm \
      docker-cli docker-buildx docker-compose helm k9s kubernetes1.36-client kustomize \
      chezmoi openssh-clients openssh-server && \
    curl -fsSL https://pkgs.superlogical.com/rex/install.sh | sh && \
    rpm --import https://downloads.1password.com/linux/keys/1password.asc && \
    printf '%s\n' '[1password]' name=1Password enabled=1 gpgcheck=1 repo_gpgcheck=1 \
      'baseurl=https://downloads.1password.com/linux/rpm/stable/$basearch' \
      gpgkey=https://downloads.1password.com/linux/keys/1password.asc \
      > /etc/yum.repos.d/1password.repo && \
    dnf -y install 1password-cli && \
    dnf clean all

RUN npm install -g --prefix /usr/local \
      @anthropic-ai/claude-code @earendil-works/pi-coding-agent bun && \
    npm cache clean --force && \
    curl -fsSL https://antigravity.google/cli/install.sh | bash -s -- --dir /usr/local/bin

# GitHub's host keys, fetched over HTTPS.
RUN curl -fsSL https://api.github.com/meta | jq -er '.ssh_keys[] | "github.com " + .' \
      > /etc/ssh/ssh_known_hosts

RUN useradd --uid 1000 --create-home --shell /bin/bash dev && \
    usermod --password '*' dev && \
    install -d -o dev -g dev /home/linuxbrew /home/linuxbrew/.linuxbrew

COPY Brewfile /etc/rex-dev/Brewfile
USER dev
RUN git clone --depth 1 https://github.com/Homebrew/brew /home/linuxbrew/.linuxbrew/Homebrew && \
    mkdir -p /home/linuxbrew/.linuxbrew/bin && \
    ln -s ../Homebrew/bin/brew /home/linuxbrew/.linuxbrew/bin/brew && \
    export HOMEBREW_NO_ANALYTICS=1 && \
    /home/linuxbrew/.linuxbrew/bin/brew bundle install --file=/etc/rex-dev/Brewfile && \
    /home/linuxbrew/.linuxbrew/bin/brew cleanup --prune=all -s && \
    rm -rf /home/dev/.cache

USER root
COPY profile.sh /etc/profile.d/rex-dev.sh
COPY ssh_config /etc/ssh/ssh_config.d/10-rex-dev.conf
COPY sshd_config /etc/rex-dev/sshd_config
COPY entrypoint.sh /usr/local/bin/rex-dev-entrypoint
RUN chmod 0755 /usr/local/bin/rex-dev-entrypoint

USER dev
WORKDIR /home/dev
ENV LANG=en_US.UTF-8 DISABLE_AUTOUPDATER=1
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/rex-dev-entrypoint"]
