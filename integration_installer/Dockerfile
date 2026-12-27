ARG BUILD_FROM
FROM $BUILD_FROM
RUN apk add --no-cache bash curl jq unzip tar nmap nmap-scripts iproute2 iw ethtool iputils mosquitto-clients
COPY run.sh /run.sh
COPY router.sh /router.sh
RUN chmod a+x /run.sh /router.sh
CMD ["/run.sh"]
