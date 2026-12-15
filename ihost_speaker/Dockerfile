ARG BUILD_FROM
FROM $BUILD_FROM
RUN apk add --no-cache bash curl jq mosquitto-clients mpg123 pulseaudio-utils ffmpeg alsa-utils websocat util-linux-misc
COPY run.sh /run.sh
RUN chmod a+x /run.sh
CMD ["/run.sh"]
