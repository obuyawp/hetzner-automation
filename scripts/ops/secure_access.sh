#!/usr/bin/env bash
set -euo pipefail

# Access baseline for new servers:
#   - SSH only reachable from NetBird (TCP wrappers: hosts.allow / hosts.deny)
#   - root login over SSH disabled
# Run this AFTER NetBird is enrolled, otherwise the server becomes unreachable.

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root (or with sudo)." >&2
  exit 1
fi

SSH_ALLOWED_NETWORKS="${SSH_ALLOWED_NETWORKS:-100.115.0.0/16}"
# Optional extra source IPs/CIDRs allowed to SSH (space separated), e.g. a jump host.
SSH_EXTRA_ALLOWED="${SSH_EXTRA_ALLOWED:-}"
NETBIRD_INTERFACE="${NETBIRD_INTERFACE:-wt0}"
SSHD_DROPIN="/etc/ssh/sshd_config.d/01-hardening.conf"
STAMP="$(date +%F)"

# 1. Safety checks: do not lock the server out.
if ! command -v netbird >/dev/null 2>&1; then
  echo "NetBird is not installed. Refusing to restrict SSH." >&2
  exit 1
fi
NB_IP="$(ip -4 -o addr show dev "${NETBIRD_INTERFACE}" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)"
if [[ -z "${NB_IP}" ]]; then
  echo "No IPv4 address on ${NETBIRD_INTERFACE}; NetBird is not connected. Refusing to restrict SSH." >&2
  exit 1
fi

# Need at least one non-root sudo user so we do not lose admin access.
SUDO_MEMBERS="$(getent group sudo | cut -d: -f4)"
HAS_ADMIN=false
IFS=',' read -ra SUDO_USERS <<< "${SUDO_MEMBERS}"
for u in "${SUDO_USERS[@]:-}"; do
  if [[ -n "${u}" && "${u}" != "root" ]]; then
    HAS_ADMIN=true
  fi
done
if [[ "${HAS_ADMIN}" != "true" ]]; then
  echo "No non-root user in the sudo group. Refusing to disable root login." >&2
  exit 1
fi

if ! ldd "$(command -v sshd)" | grep libwrap >/dev/null; then
  echo "sshd is not built with libwrap; hosts.allow/hosts.deny would have no effect." >&2
  exit 1
fi

# 2. Disable root login over SSH (drop-in is read before the cloud-init one).
install -d /etc/ssh/sshd_config.d
if ! grep -qs '^PermitRootLogin no$' "${SSHD_DROPIN}"; then
  echo "PermitRootLogin no" > "${SSHD_DROPIN}"
fi
sshd -t

# 3. Restrict SSH to NetBird with TCP wrappers. Allow first, then deny.
touch /etc/hosts.allow /etc/hosts.deny
cp -a /etc/hosts.allow "/etc/hosts.allow.bak-${STAMP}"
cp -a /etc/hosts.deny "/etc/hosts.deny.bak-${STAMP}"

ALLOW_LINE="sshd: ${SSH_ALLOWED_NETWORKS}${SSH_EXTRA_ALLOWED:+ ${SSH_EXTRA_ALLOWED}}"
grep -qxF "${ALLOW_LINE}" /etc/hosts.allow || echo "${ALLOW_LINE}" >> /etc/hosts.allow
grep -qxF "sshd: ALL" /etc/hosts.deny || echo "sshd: ALL" >> /etc/hosts.deny

systemctl reload ssh 2>/dev/null || systemctl reload sshd

echo "Access baseline applied: SSH allowed from ${SSH_ALLOWED_NETWORKS}${SSH_EXTRA_ALLOWED:+ ${SSH_EXTRA_ALLOWED}} only (NetBird IP ${NB_IP}); root SSH login disabled."
echo "Existing SSH sessions stay open. Undo: restore /etc/hosts.deny.bak-${STAMP} and remove ${SSHD_DROPIN}."
