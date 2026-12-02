#!/usr/bin/env bash
# Install Open WebUI Tether (https://github.com/open-webui/tether), the
# desktop companion for Open WebUI, from its latest GitHub release AppImage.
#
# The AppImage is unpacked at build time instead of shipped as-is, so it needs
# no FUSE (the base has libfuse3 only, AppImages want libfuse2), starts without
# the per-launch extraction, and its Electron auto-updater stays inert: the
# image is the update channel, same as everything else here.
#
# Open Terminal is deliberately NOT installed here. Tether manages its own:
# on first run ("Install and connect") it downloads a standalone CPython into
# ~/.config/Tether and pip-installs the open-terminal version it is built
# against, so a system copy would be ignored and could drift out of step.
set -euo pipefail

REPO="open-webui/tether"
ASSET="tether_x86_64.AppImage"
DEST="/usr/lib/tether"

# Same trick as install-root-bins.sh: read the tag from the releases/latest
# redirect so the build log records exactly what went in.
tag="$(curl -fsSI "https://github.com/${REPO}/releases/latest" \
       | tr -d '\r' | sed -n 's|^[Ll]ocation:.*/releases/tag/||p' | tail -1)"
[ -n "$tag" ] || { echo "Could not resolve latest release of ${REPO}" >&2; exit 1; }

base="https://github.com/${REPO}/releases/download/${tag}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"

echo "==> tether ${tag} (${ASSET})"
curl -fsSL "${base}/${ASSET}" -o "$ASSET"

# electron-builder publishes latest-linux.yml with a base64 sha512 per asset.
curl -fsSL "${base}/latest-linux.yml" -o latest-linux.yml
expected="$(awk -v a="$ASSET" '
    $0 ~ "url: " a "$" { hit = 1; next }
    hit && /sha512:/   { print $2; exit }' latest-linux.yml)"
actual="$(openssl dgst -sha512 -binary "$ASSET" | base64 -w0)"
if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
    echo "    ERROR: checksum mismatch for ${ASSET}" >&2
    echo "      expected ${expected:-<none in latest-linux.yml>}" >&2
    echo "      actual   ${actual}" >&2
    exit 1
fi
echo "    checksum verified (sha512)"

# The AppImage runtime can unpack itself without FUSE.
chmod +x "$ASSET"
"./${ASSET}" --appimage-extract >/dev/null
app="${tmp}/squashfs-root"

rm -rf "$DEST"
mkdir -p "$DEST"
cp -a "$app"/. "$DEST"/
# AppImage-only plumbing that has no use once unpacked.
rm -f "$DEST"/AppRun "$DEST"/.DirIcon "$DEST"/tether.png "$DEST"/tether.desktop
rm -rf "$DEST"/usr/share/icons
# squashfs-root comes out world-writable in places; normalise it.
chmod -R u=rwX,go=rX "$DEST"
chmod 755 "$DEST"/tether "$DEST"/chrome_crashpad_handler

# With chrome-sandbox setuid root, Electron's sandbox works and the
# --no-sandbox the AppImage launcher passes is not needed.
chown root:root "$DEST"/chrome-sandbox
chmod 4755 "$DEST"/chrome-sandbox

ln -sfn "${DEST}/tether" /usr/bin/tether

# Icons into the system hicolor theme, keeping the AppImage's sizes.
for icon in "$app"/usr/share/icons/hicolor/*/apps/tether.png; do
    size="$(basename "$(dirname "$(dirname "$icon")")")"
    install -Dm644 "$icon" "/usr/share/icons/hicolor/${size}/apps/tether.png"
done

sed -e 's|^Exec=.*|Exec=/usr/bin/tether %U|' \
    -e 's|^Icon=.*|Icon=tether|' \
    -e '/^X-AppImage-/d' \
    "$app/tether.desktop" > /usr/share/applications/tether.desktop
chmod 644 /usr/share/applications/tether.desktop

echo "==> Tether ${tag} installed to ${DEST}"
