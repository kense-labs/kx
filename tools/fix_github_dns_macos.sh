#!/bin/sh
# Diagnose and repair macOS DNS state for GitHub access, then verify the KX remote.
# Usage: tools/fix_github_dns_macos.sh [network-service]
# Set FORCE_DNS=1 to replace the selected service's DNS servers even when the
# system resolver already returns an address for github.com.
set -eu

NETWORK_SERVICE="${1:-Wi-Fi}"
DNS_PRIMARY="${DNS_PRIMARY:-223.5.5.5}"
DNS_SECONDARY="${DNS_SECONDARY:-119.29.29.29}"
REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

print_usage() {
    cat <<'EOF'
Usage: tools/fix_github_dns_macos.sh [network-service]

The script first checks the macOS resolver and the configured Git remote. It
changes DNS only when github.com does not resolve, unless FORCE_DNS=1 is set.
DNS_PRIMARY and DNS_SECONDARY can override the default resolvers.
EOF
}

if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
    print_usage
    exit 0
fi

resolver_has_github() {
    dscacheutil -q host -a name github.com 2>/dev/null | grep -q '^ip_address:'
}

verify_remote() {
    echo "GitHub remote check"
    git -C "$REPO_ROOT" ls-remote origin HEAD
}

if resolver_has_github && [ "${FORCE_DNS:-0}" != "1" ]; then
    echo "macOS resolver already returns github.com"
    verify_remote
    exit 0
fi

if [ "$(id -u)" -ne 0 ]; then
    exec sudo "$0" "$@"
fi

networksetup -setdnsservers "$NETWORK_SERVICE" "$DNS_PRIMARY" "$DNS_SECONDARY"
dscacheutil -flushcache
killall -HUP mDNSResponder 2>/dev/null || true

echo "DNS servers configured for $NETWORK_SERVICE"
echo "Resolver result for github.com"
dscacheutil -q host -a name github.com

verify_remote
