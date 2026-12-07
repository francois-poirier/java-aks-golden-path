#!/usr/bin/env bash
# Hace que Terraform (Go) confíe en la CA autofirmada de Floci-AZ.
#
#   ./infra/floci/trust-ca.sh           -> bundle local, SIN sudo (recomendado)
#   ./infra/floci/trust-ca.sh --system  -> lo instala en el trust store de Fedora
#
# Con la opción sin sudo, exporta antes de usar terraform:
#   export SSL_CERT_FILE="$PWD/.floci/ca-bundle.pem"
set -euo pipefail

FLOCI_URL="${FLOCI_URL:-http://localhost:4577}"
OUT_DIR="$(cd "$(dirname "$0")/../.." && pwd)/.floci"
mkdir -p "$OUT_DIR"

# --retry: justo tras "compose up" el emulador aún no escucha.
curl -sSf --retry 30 --retry-delay 2 --retry-all-errors "$FLOCI_URL/_floci/tls-cert" -o "$OUT_DIR/floci-az.crt"
echo "CA descargada en $OUT_DIR/floci-az.crt"

if [[ "${1:-}" == "--system" ]]; then
  sudo cp "$OUT_DIR/floci-az.crt" /etc/pki/ca-trust/source/anchors/floci-az.crt
  sudo update-ca-trust
  echo "CA instalada en el trust store del sistema (Fedora)."
else
  cat /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem "$OUT_DIR/floci-az.crt" > "$OUT_DIR/ca-bundle.pem"
  echo "Bundle creado. Ejecuta:"
  echo "  export SSL_CERT_FILE=\"$OUT_DIR/ca-bundle.pem\""
fi
