#!/usr/bin/env bash
# Makes Terraform (Go) trust the Floci-AZ self-signed CA.
#
#   ./infra/floci/trust-ca.sh           -> local bundle, NO sudo (recommended)
#   ./infra/floci/trust-ca.sh --system  -> installs it in the Fedora trust store
#
# Without sudo, export this before using terraform:
#   export SSL_CERT_FILE="$PWD/.floci/ca-bundle.pem"
set -euo pipefail

FLOCI_URL="${FLOCI_URL:-http://localhost:4577}"
OUT_DIR="$(cd "$(dirname "$0")/../.." && pwd)/.floci"
mkdir -p "$OUT_DIR"

# --retry: right after "compose up" the emulator is not listening yet.
curl -sSf --retry 30 --retry-delay 2 --retry-all-errors "$FLOCI_URL/_floci/tls-cert" -o "$OUT_DIR/floci-az.crt"
echo "CA downloaded to $OUT_DIR/floci-az.crt"

if [[ "${1:-}" == "--system" ]]; then
  sudo cp "$OUT_DIR/floci-az.crt" /etc/pki/ca-trust/source/anchors/floci-az.crt
  sudo update-ca-trust
  echo "CA installed in the system trust store (Fedora)."
else
  cat /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem "$OUT_DIR/floci-az.crt" > "$OUT_DIR/ca-bundle.pem"
  echo "Bundle created. Run:"
  echo "  export SSL_CERT_FILE=\"$OUT_DIR/ca-bundle.pem\""
fi
