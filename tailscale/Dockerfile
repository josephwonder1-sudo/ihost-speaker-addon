ARG BUILD_FROM
FROM $BUILD_FROM
RUN apk add --no-cache bash jq iptables ip6tables tailscale curl mosquitto-clients procps
COPY run.sh /run.sh
RUN chmod a+x /run.sh
CMD ["/run.sh"]
