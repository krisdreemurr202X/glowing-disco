#!/usr/bin/env bash

set -euo pipefail

die() { echo "error: $*" >&2; exit 1; }

[ "$EUID" -eq 0 ]  || die "must be run as root"
[ -n "${1:-}" ]    || die "usage: $0 <recovery.bin>"
[ -f "$1" ]        || die "file not found: $1"

IMAGE="$1"
MOUNTPOINT="$(mktemp -d)"
LOOP=""

cleanup() {
    mountpoint -q "$MOUNTPOINT" && umount "$MOUNTPOINT" 2>/dev/null || true
    [ -n "$LOOP" ] && losetup -d "$LOOP" 2>/dev/null || true
    rmdir "$MOUNTPOINT" 2>/dev/null || true
}
trap cleanup EXIT

LOOP="$(losetup -fP --show "$IMAGE")"
ROOTFS="${LOOP}p3"

[ -b "$ROOTFS" ] || die "ROOT-A partition not found at ${ROOTFS}"

INCOMPAT="$(python3 - "$ROOTFS" <<'EOF'
import struct, sys
with open(sys.argv[1], 'rb') as f:
    f.seek(1024)
    sb = f.read(1024)
print(f"0x{struct.unpack_from('<I', sb, 100)[0]:08x}")
EOF
)"

python3 - "$ROOTFS" <<'EOF'
import struct, sys
with open(sys.argv[1], 'r+b') as f:
    f.seek(1024)
    sb = bytearray(f.read(1024))
    incompat = struct.unpack_from('<I', sb, 100)[0]
    struct.pack_into('<I', sb, 100, incompat & 0x00ffffff)
    f.seek(1024)
    f.write(sb)
EOF

mount -o rw "$ROOTFS" "$MOUNTPOINT" || die "mount failed"

CONF="$MOUNTPOINT/etc/init/attestationd.conf"
[ -f "$CONF" ] || die "attestationd.conf not found"

cp "$CONF" "${CONF}.bak"

cat > "$CONF" <<'EOF'
description     "Chromium OS device attestation service."
author          "chromium-os-dev@chromium.org"
start on started tpm_managerd and started boot-services
stop on hwsec-stop-clients-signal
oom score -100
pre-start script
  exit 0
end script
expect fork
exec /bin/true
post-start script
  exit 0
end script
EOF

umount "$MOUNTPOINT"

python3 - "$ROOTFS" "$INCOMPAT" <<'EOF'
import struct, sys
with open(sys.argv[1], 'r+b') as f:
    f.seek(1024)
    sb = bytearray(f.read(1024))
    struct.pack_into('<I', sb, 100, int(sys.argv[2], 16))
    f.seek(1024)
    f.write(sb)
EOF

losetup -d "$LOOP"
LOOP=""

echo "done. flash with:"
echo "  sudo dd if=$IMAGE of=/dev/sdX bs=4M status=progress && sync"
