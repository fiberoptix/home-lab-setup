# Config baked in (not bind-mounted): on .195 the repo is a CIFS share mounted `nofail` with no ordering against
# docker.service, and a house resolver must come back after a reboot even when the NAS is down.
FROM coredns/coredns:1.15.0
COPY config/ /etc/coredns/
