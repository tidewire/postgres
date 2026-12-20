# PostgreSQL version shipped by the Arch snapshot below (checked in the build)
ARG POSTGRES_VERSION=18.7
# Arch Linux pinned to a snapshot of the Arch Linux Archive
ARG ARCH_SNAPSHOT=2026/12/20

FROM archlinux:base AS build
ARG ARCH_SNAPSHOT
ARG POSTGRES_VERSION
RUN echo "Server=https://archive.archlinux.org/repos/${ARCH_SNAPSHOT}/\$repo/os/\$arch" > /etc/pacman.d/mirrorlist \
 && pacman-key --init \
 && pacman -Sy --noconfirm --needed archlinux-keyring \
 && pacman -Scc --noconfirm

# minimal rootfs: postgresql and what docker-entrypoint.sh calls (bash, coreutils,
# findutils, getent from glibc, awk, gzip/xz/zstd for compressed init files),
# installed without install scripts and without a pacman database in the image
RUN mkdir -p /rootfs /tmp/pacdb /tmp/paccache \
 && pacman --root /rootfs --dbpath /tmp/pacdb --cachedir /tmp/paccache \
        -Sy --noconfirm --noscriptlet \
        postgresql bash coreutils findutils sed grep gawk gzip xz zstd tzdata \
 && pacman --root /rootfs --dbpath /tmp/pacdb -Q postgresql | grep -q "^postgresql ${POSTGRES_VERSION}-" \
 # no JIT: llvm-libs (~150 MB) is only loaded through llvmjit.so, without it jit is off
 && pacman --root /rootfs --dbpath /tmp/pacdb -Rdd --noconfirm --noscriptlet llvm-libs \
 && rm -rf /rootfs/usr/lib/postgresql/llvmjit* /rootfs/usr/lib/postgresql/bitcode \
 # locales C.UTF-8 and en_US.UTF-8 (LANG) in /usr/lib/locale/locale-archive
 && chroot /rootfs localedef -i C -f UTF-8 C.UTF-8 \
 && chroot /rootfs localedef -i en_US -f UTF-8 en_US.UTF-8 \
 # listen on all addresses by default, as in the official image
 && sed -ri "s!^#?(listen_addresses)\s*=\s*\S+.*!\1 = '*'!" /rootfs/usr/share/postgresql/postgresql.conf.sample \
 && grep -qF "listen_addresses = '*'" /rootfs/usr/share/postgresql/postgresql.conf.sample \
 # strip: docs, translations, locale sources, headers, static libs, pacman/gpg/systemd leftovers
 && rm -rf /rootfs/usr/share/man /rootfs/usr/share/doc /rootfs/usr/share/info /rootfs/usr/share/locale \
        /rootfs/usr/share/i18n /rootfs/usr/share/gtk-doc \
        /rootfs/usr/share/bash-completion /rootfs/usr/share/zsh /rootfs/usr/share/fish /rootfs/usr/share/aclocal \
        /rootfs/usr/share/libalpm /rootfs/usr/share/pacman /rootfs/usr/share/makepkg \
        /rootfs/usr/include /rootfs/usr/lib/pkgconfig /rootfs/usr/lib/cmake /rootfs/usr/lib/python3* \
        /rootfs/usr/lib/postgresql/pgxs /rootfs/usr/lib/systemd /rootfs/usr/lib/sysusers.d \
        /rootfs/usr/lib/tmpfiles.d /rootfs/usr/lib/udev /rootfs/usr/lib/sysctl.d /rootfs/usr/lib/binfmt.d \
        /rootfs/etc/systemd /rootfs/etc/pacman.d /rootfs/etc/pacman.conf /rootfs/etc/makepkg.conf* \
        /rootfs/etc/gnupg /rootfs/etc/ld.so.cache \
        /rootfs/var/lib/pacman /rootfs/var/cache/* /rootfs/var/log/* /rootfs/var/tmp/* /rootfs/tmp/* \
 && find /rootfs/usr/lib -name '*.a' -type f -delete \
 # PL/Perl, PL/Python and PL/Tcl need perl, python and tcl (optional, not installed,
 # as in the official image), glibc's memusagestat needs libgd
 && rm -f /rootfs/usr/lib/postgresql/*plperl* /rootfs/usr/lib/postgresql/*plpython* /rootfs/usr/lib/postgresql/*pltcl* \
        /rootfs/usr/share/postgresql/extension/*plperl* /rootfs/usr/share/postgresql/extension/*plpython* \
        /rootfs/usr/share/postgresql/extension/*pltcl* /rootfs/usr/bin/memusagestat \
 && find /rootfs -xdev -type f -perm /6000 -exec chmod ug-s {} + \
 && chroot /rootfs ldconfig \
 # every binary and library still finds its shared libraries
 && chroot /rootfs sh -c 'for f in /usr/bin/* /usr/lib/*.so* /usr/lib/postgresql/*.so; do \
        ldd "$f" 2>/dev/null | grep -q "not found" && echo "missing libraries: $f"; done; true' > /tmp/missing \
 && cat /tmp/missing && test ! -s /tmp/missing \
 && chroot /rootfs postgres --version | grep -qF " ${POSTGRES_VERSION}" \
 # user and group postgres (10063), directories owned by it
 && printf 'root:x:0:0:root:/root:/usr/bin/false\npostgres:x:10063:10063:PostgreSQL:/var/lib/postgresql:/usr/bin/false\n' > /rootfs/etc/passwd \
 && printf 'root:x:0:\npostgres:x:10063:\n' > /rootfs/etc/group \
 && rm -f /rootfs/etc/shadow /rootfs/etc/gshadow /rootfs/etc/passwd- /rootfs/etc/group- \
 && install -d -m 1777 /rootfs/tmp \
 && install -d -m 0700 -o 10063 -g 10063 /rootfs/var/lib/postgresql \
 && install -d -m 3775 -o 10063 -g 10063 /rootfs/run/postgresql \
 && install -d -m 0755 /rootfs/docker-entrypoint-initdb.d

COPY docker-entrypoint.sh /rootfs/usr/local/bin/docker-entrypoint.sh
# schema and initial settings, executed on first start (empty data volume)
COPY init/ /rootfs/docker-entrypoint-initdb.d/
RUN chmod 0755 /rootfs/usr/local/bin/docker-entrypoint.sh \
 && chmod -R a+rX,go-w /rootfs/docker-entrypoint-initdb.d

FROM scratch
LABEL org.opencontainers.image.source="https://github.com/tidewire/postgres" \
      org.opencontainers.image.description="PostgreSQL 18 with the Kamailio provisioning schema" \
      org.opencontainers.image.licenses="MIT"
COPY --from=build /rootfs /

# same environment as the official image (docker-entrypoint.sh reads PG_MAJOR and PGDATA)
ENV PATH=/usr/local/bin:/usr/bin \
    LANG=en_US.utf8 \
    PG_MAJOR=18 \
    PGDATA=/var/lib/postgresql/18/docker
VOLUME /var/lib/postgresql
USER 10063:10063
ENTRYPOINT ["docker-entrypoint.sh"]
# fast shutdown (see the official image)
STOPSIGNAL SIGINT
EXPOSE 5432

HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --start-interval=2s --retries=3 \
    CMD ["sh", "-c", "pg_isready -q -U \"$POSTGRES_USER\" -d \"$POSTGRES_DB\""]
# no log line for every checkpoint (every 5 minutes)
CMD ["postgres", "-c", "log_checkpoints=off"]
