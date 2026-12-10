#!/usr/bin/env bash
# Runs on bigboy as root (via 'kdbx-sync setup' / 'enroll'). Safe to re-run.
# Creates an SFTP-only user that can see nothing but the password database,
# then authorises one public key for it.
set -euo pipefail

PUB="${1:?public key required}"
SUBNET="${KDBX_SUBNET:-192.168.1.0/24}"
CONF=/etc/ssh/sshd_config.d/50-kdbxsync.conf
KEYS=/etc/ssh/kdbxsync_authorized_keys

key_re='^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp[0-9]+) [A-Za-z0-9+/=]+( [A-Za-z0-9@._-]+)?$'
[[ "$PUB" =~ $key_re ]] || { echo "not a single public key line" >&2; exit 1; }
[ "$(id -u)" = 0 ] || { echo "run with sudo" >&2; exit 1; }

id kdbxsync >/dev/null 2>&1 ||
    useradd --system --user-group --no-create-home --home-dir /srv/kdbx \
        --shell /usr/sbin/nologin kdbxsync
usermod -p '*' kdbxsync # no password, but not "locked"
install -d -o root -g root -m 755 /srv/kdbx
install -d -o kdbxsync -g kdbxsync -m 700 /srv/kdbx/data

touch "$KEYS"
chmod 644 "$KEYS"
blob="$(cut -d' ' -f2 <<<"$PUB")"
grep -qF "$blob" "$KEYS" || echo "restrict,from=\"$SUBNET\" $PUB" >> "$KEYS"

cat > "$CONF" <<CONF_END
Match User kdbxsync
    AuthorizedKeysFile $KEYS
    AuthenticationMethods publickey
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    ChrootDirectory /srv/kdbx
    ForceCommand internal-sftp -u 077 -d /data
    AllowTcpForwarding no
    AllowAgentForwarding no
    X11Forwarding no
    PermitTTY no
    PermitTunnel no
CONF_END

if ! sshd -t; then
    rm -f "$CONF"
    echo "sshd rejected the config; removed $CONF" >&2
    exit 1
fi
systemctl reload ssh
echo "bigboy: key authorised for kdbxsync"
