FROM debian:bookworm-slim
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      baresip-core bash curl jq mosquitto-clients pulseaudio-utils iproute2 ca-certificates coreutils libasound2-plugins alsa-utils \
 && rm -rf /var/lib/apt/lists/* \
 && (ls /usr/lib/baresip/modules > /baresip-modules.txt 2>&1 || true)
COPY run.sh /run.sh
RUN chmod a+x /run.sh
CMD ["/run.sh"]
