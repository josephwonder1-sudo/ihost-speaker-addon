ARG BUILD_FROM
FROM $BUILD_FROM
RUN printf "https://dl-cdn.alpinelinux.org/alpine/edge/main\nhttps://dl-cdn.alpinelinux.org/alpine/edge/community\nhttps://dl-cdn.alpinelinux.org/alpine/edge/testing\n" > /etc/apk/repositories \
 && apk upgrade --no-cache --available \
 && apk add --no-cache bash curl jq mosquitto-clients pulseaudio-utils coreutils iproute2 baresip \
 && (ls /usr/lib/baresip/modules > /baresip-modules.txt 2>&1 || true)
COPY run.sh /run.sh
RUN chmod a+x /run.sh
CMD ["/run.sh"]
