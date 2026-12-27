#!/bin/sh
# Repair macOS DNS state for GitHub access, then verify the KX remote.
# Usage: tools/fix_github_dns_macos.sh [network-service]
set -eu

NETWORK_SERVICE="${1:-Wi-Fi}"
DNS_PRIMARY="${DNS_PRIMARY:-223.5.5.5}"
DNS_SECONDARY="${DNS_SECONDARY:-119.29.29.29}"
REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

if [ "$(id -u)" -ne 0 ]; then
    exec sudo "$0" "$@"
fi

networksetup -setdnsservers "$NETWORK_SERVICE" "$DNS_PRIMARY" "$DNS_SECONDARY"
dscacheutil -flushcache
killall -HUP mDNSResponder 2>/dev/null || true

echo "DNS servers configured for $NETWORK_SERVICE"
echo "Resolver result for github.com"
dscacheutil -q host -a name github.com

echo "GitHub remote check"
git -C "$REPO_ROOT" ls-remote origin HEAD
