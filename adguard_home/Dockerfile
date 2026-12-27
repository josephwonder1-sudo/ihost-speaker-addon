ARG BUILD_FROM
FROM $BUILD_FROM
ARG BUILD_ARCH
RUN apk add --no-cache bash curl jq ca-certificates tzdata \
 && case "$BUILD_ARCH" in armv7) A=armv7;; aarch64) A=arm64;; amd64) A=amd64;; *) A=armv7;; esac \
 && curl -fsSL "https://github.com/AdguardTeam/AdGuardHome/releases/latest/download/AdGuardHome_linux_${A}.tar.gz" | tar xz -C /opt \
 && /opt/AdGuardHome/AdGuardHome --version
COPY run.sh /run.sh
RUN chmod a+x /run.sh
CMD ["/run.sh"]
