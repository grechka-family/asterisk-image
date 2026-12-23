ARG DEBIAN_TAG=trixie-20261218-slim

# In every stage apt runs without HTTP pipelining: the Debian mirror answers
# some pipelined requests with "400 Bad Request", which fails the build.

FROM debian:${DEBIAN_TAG} AS sources

ARG ASTERISK_VERSION=22.12.0
ARG ASTERISK_SHA256=f8b2ba98aac6c4ff3376bc0a2868bea6ed577ca684efb7ec739ae6e8ce6e35e2
# Must be the version named in third-party/versions.mak of the Asterisk release.
ARG PJPROJECT_VERSION=2.17
ARG PJPROJECT_SHA256=04b2eb1f0f01aa0ad1945b167171843448a51aa6b7c3e806496d434f13a112b7
# Must be CORE_SOUNDS_VERSION from sounds/Makefile of the Asterisk release.
ARG SOUNDS_VERSION=1.6.1
ARG SOUNDS_EN_ALAW_SHA256=ff09b4c0512506bafc07a072a07bf08a316529469b63f0ebfd88f6f865faca60
ARG SOUNDS_EN_G722_SHA256=59891033e764d9dffc5ccdd78e845a1c8ea6bed0b434128bb0199c63ef591770
ARG SOUNDS_RU_ALAW_SHA256=9077f6a35da0bd9d761cd55f4dda551bcd7b84692ed682876006a128db582919
ARG SOUNDS_RU_G722_SHA256=fde2a071b811a081219138693d6813d122d91c2c3423936274b110b97645b61b
# Must be MOH_VERSION from sounds/Makefile of the Asterisk release.
ARG MOH_VERSION=2.03
ARG MOH_ALAW_SHA256=8b6d63486fd58fd535eaed394f9bd32ecdf6e650975aaa258941f423c8150b81
ARG MOH_G722_SHA256=05d206cebfb3433e1bd7fddcf8886cc043e1b21b42ba80a762302e5cf90377ad

RUN echo 'Acquire::http::Pipeline-Depth "0";' > /etc/apt/apt.conf.d/90no-pipeline \
  && apt-get update \
  && apt-get install -y --no-install-recommends bzip2 ca-certificates curl \
  && rm -rf /var/lib/apt/lists/*

# The Asterisk build system only checks pjproject against an MD5 and would
# download it by itself, so the tarball is fetched and pinned here instead.
RUN set -eu; \
  fetch() { \
    curl -fsSL --retry 3 -o "$2" "$1"; \
    echo "$3  $2" | sha256sum -c -; \
  }; \
  mkdir -p /src/asterisk /src/cache /src/sounds/en /src/sounds/ru /src/moh; \
  cd /src/cache; \
  fetch "https://downloads.asterisk.org/pub/telephony/asterisk/releases/asterisk-${ASTERISK_VERSION}.tar.gz" \
    /tmp/asterisk.tar.gz "${ASTERISK_SHA256}"; \
  tar -xzf /tmp/asterisk.tar.gz -C /src/asterisk --strip-components=1; \
  grep -qx "PJPROJECT_VERSION=${PJPROJECT_VERSION}" /src/asterisk/third-party/versions.mak; \
  grep -qx "CORE_SOUNDS_VERSION:=${SOUNDS_VERSION}" /src/asterisk/sounds/Makefile; \
  grep -qx "MOH_VERSION:=${MOH_VERSION}" /src/asterisk/sounds/Makefile; \
  fetch "https://raw.githubusercontent.com/asterisk/third-party/master/pjproject/${PJPROJECT_VERSION}/pjproject-${PJPROJECT_VERSION}.tar.bz2" \
    "pjproject-${PJPROJECT_VERSION}.tar.bz2" "${PJPROJECT_SHA256}"; \
  sounds() { \
    fetch "https://downloads.asterisk.org/pub/telephony/sounds/releases/$1.tar.gz" \
      /tmp/sounds.tar.gz "$2"; \
    tar -xzf /tmp/sounds.tar.gz -C "$3" --no-same-owner; \
  }; \
  sounds "asterisk-core-sounds-en-alaw-${SOUNDS_VERSION}" "${SOUNDS_EN_ALAW_SHA256}" /src/sounds/en; \
  sounds "asterisk-core-sounds-en-g722-${SOUNDS_VERSION}" "${SOUNDS_EN_G722_SHA256}" /src/sounds/en; \
  sounds "asterisk-core-sounds-ru-alaw-${SOUNDS_VERSION}" "${SOUNDS_RU_ALAW_SHA256}" /src/sounds/ru; \
  sounds "asterisk-core-sounds-ru-g722-${SOUNDS_VERSION}" "${SOUNDS_RU_G722_SHA256}" /src/sounds/ru; \
  sounds "asterisk-moh-opsound-alaw-${MOH_VERSION}" "${MOH_ALAW_SHA256}" /src/moh; \
  sounds "asterisk-moh-opsound-g722-${MOH_VERSION}" "${MOH_G722_SHA256}" /src/moh; \
  rm /tmp/*.tar.gz


FROM debian:${DEBIAN_TAG} AS build

ARG BUILD_JOBS=2

RUN echo 'Acquire::http::Pipeline-Depth "0";' > /etc/apt/apt.conf.d/90no-pipeline \
  && apt-get update \
  && apt-get install -y --no-install-recommends \
    build-essential bzip2 ca-certificates curl \
    libedit-dev libjansson-dev libsqlite3-dev libssl-dev libxml2-dev uuid-dev \
    patch pkg-config python3 \
  && rm -rf /var/lib/apt/lists/*

COPY --from=sources /src/asterisk /src/asterisk
COPY --from=sources /src/cache /src/cache
WORKDIR /src/asterisk

RUN ./configure \
    --prefix=/usr --sysconfdir=/etc --localstatedir=/var --libdir=/usr/lib \
    --with-pjproject-bundled --with-externals-cache=/src/cache

COPY modules.txt /src/modules.txt

# BUILD_NATIVE would compile for the CPU of the build node. OPTIONAL_API lets
# modules load without the optional modules they can cooperate with.
RUN set -eu; \
  make menuselect.makeopts; \
  set --; \
  for m in $(sed 's/#.*//' /src/modules.txt); do set -- "$@" --enable "$m"; done; \
  menuselect/menuselect --disable-all --enable OPTIONAL_API "$@" \
    --disable BUILD_NATIVE menuselect.makeopts; \
  ! grep -E '^MENUSELECT_CFLAGS=.*BUILD_NATIVE' menuselect.makeopts

# Read-only data is kept out of /var/lib/asterisk, so that a volume mounted
# there for the astdb does not hide the sounds and the XML documentation.
# res_pjsip needs that documentation to register its configuration options.
RUN set -eu; \
  make -j"${BUILD_JOBS}" ASTDATADIR=/usr/share/asterisk; \
  make install DESTDIR=/out ASTDATADIR=/usr/share/asterisk; \
  sed 's/#.*//' /src/modules.txt | grep . | sort > /tmp/wanted; \
  ls /out/usr/lib/asterisk/modules | sed 's/\.so$//' | sort > /tmp/built; \
  diff /tmp/wanted /tmp/built; \
  strip --strip-unneeded /out/usr/sbin/asterisk /out/usr/lib/libasterisk*.so* \
    /out/usr/lib/asterisk/modules/*.so


FROM debian:${DEBIAN_TAG}

RUN echo 'Acquire::http::Pipeline-Depth "0";' > /etc/apt/apt.conf.d/90no-pipeline \
  && apt-get update \
  && apt-get install -y --no-install-recommends \
    ca-certificates libedit2 libjansson4 libsqlite3-0 libssl3t64 libuuid1 libxml2 \
  && rm -rf /var/lib/apt/lists/* \
  && groupadd --gid 5060 asterisk \
  && useradd --uid 5060 --gid 5060 --no-create-home --home-dir /var/lib/asterisk \
    --shell /usr/sbin/nologin asterisk \
  && install -d -o asterisk -g asterisk -m 0750 \
    /var/lib/asterisk /var/log/asterisk /var/run/asterisk /var/spool/asterisk \
  && install -d /etc/asterisk

COPY --from=build /out/usr/sbin/asterisk /usr/sbin/asterisk
COPY --from=build /out/usr/lib/ /usr/lib/
COPY --from=build /out/usr/share/asterisk/documentation /usr/share/asterisk/documentation
COPY --from=build /src/asterisk/COPYING /src/asterisk/LICENSE /usr/share/doc/asterisk/
COPY --from=sources /src/sounds /usr/share/asterisk/sounds
COPY --from=sources /src/moh /usr/share/asterisk/moh

RUN ldconfig && ! ldd /usr/sbin/asterisk /usr/lib/asterisk/modules/*.so | grep 'not found'

# Numeric, so that Kubernetes can enforce runAsNonRoot.
USER 5060:5060
WORKDIR /var/lib/asterisk

# -f keeps the process in the foreground, -n leaves colour codes out of the log.
CMD ["/usr/sbin/asterisk", "-f", "-n", "-vvv"]
