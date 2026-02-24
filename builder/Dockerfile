FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive
ENV NVM_DIR=/root/.nvm

RUN apt-get update && apt-get install -y \
    curl git wget ca-certificates \
    python3 make g++ \
    && rm -rf /var/lib/apt/lists/*

# Install NVM
RUN curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.39.7/install.sh | bash

# Pre-install common Node LTS versions
RUN bash -c "source $NVM_DIR/nvm.sh && \
    nvm install 16 && \
    nvm install 18 && \
    nvm install 20 && \
    nvm alias default 20"

# Make nvm available in non-login shells
RUN echo 'export NVM_DIR="/root/.nvm"'            >> /root/.bashrc && \
    echo '[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"' >> /root/.bashrc

COPY build.sh /build.sh
RUN chmod +x /build.sh

RUN mkdir -p /workspace /output

ENTRYPOINT ["/bin/bash", "-c", "source /root/.nvm/nvm.sh && /build.sh"]