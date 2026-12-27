ARG BUILD_FROM
FROM $BUILD_FROM
RUN apk add --no-cache bash curl jq unzip tar nmap nmap-scripts iproute2 iw ethtool iputils
COPY run.sh /run.sh
RUN chmod a+x /run.sh
CMD ["/run.sh"]
