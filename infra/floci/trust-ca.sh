#!/usr/bin/env bash
# Makes Terraform (Go) trust the Floci-AZ self-signed CA.
#
#   ./infra/floci/trust-ca.sh           -> local bundle, NO sudo (recommended)
#   ./infra/floci/trust-ca.sh --system  -> installs it in the OS trust store
#                                          (Fedora/RHEL, Debian/Ubuntu, Alpine, openSUSE, macOS)
#
# Without sudo, export this before using terraform:
#   export SSL_CERT_FILE="$PWD/.floci/ca-bundle.pem"
set -euo pipefail

FLOCI_URL="${FLOCI_URL:-http://localhost:4577}"
OUT_DIR="$(cd "$(dirname "$0")/../.." && pwd)/.floci"
CRT="$OUT_DIR/floci-az.crt"
mkdir -p "$OUT_DIR"

# --retry: right after "compose up" the emulator is not listening yet.
curl -sSf --retry 30 --retry-delay 2 --retry-all-errors "$FLOCI_URL/_floci/tls-cert" -o "$CRT"
echo "CA downloaded to $CRT"

if [[ "${1:-}" == "--system" ]]; then
  if [[ "$(uname -s)" == "Darwin" ]]; then
    sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain "$CRT"
  elif command -v update-ca-trust >/dev/null; then        # Fedora, RHEL
    sudo cp "$CRT" /etc/pki/ca-trust/source/anchors/floci-az.crt
    sudo update-ca-trust
  elif command -v update-ca-certificates >/dev/null; then  # Debian, Ubuntu, Alpine, openSUSE
    anchors=/usr/local/share/ca-certificates
    [[ -d /etc/pki/trust/anchors ]] && anchors=/etc/pki/trust/anchors
    sudo cp "$CRT" "$anchors/floci-az.crt"
    sudo update-ca-certificates
  else
    echo "Unknown OS trust store: run without --system and export SSL_CERT_FILE." >&2
    exit 1
  fi
  echo "CA installed in the system trust store."
  exit 0
fi

# Start from the OS bundle so the public CAs (e.g. the Terraform registry) still work.
bundle=""
for f in /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem \
         /etc/ssl/certs/ca-certificates.crt \
         /etc/ssl/ca-bundle.pem \
         /etc/ssl/cert.pem; do
  if [[ -r "$f" ]]; then bundle=$f; break; fi
done
if [[ -z "$bundle" ]]; then
  echo "No system CA bundle found: set SSL_CERT_FILE to a bundle that also contains $CRT." >&2
  exit 1
fi

cat "$bundle" "$CRT" > "$OUT_DIR/ca-bundle.pem"
echo "Bundle created from $bundle. Run:"
echo "  export SSL_CERT_FILE=\"$OUT_DIR/ca-bundle.pem\""
