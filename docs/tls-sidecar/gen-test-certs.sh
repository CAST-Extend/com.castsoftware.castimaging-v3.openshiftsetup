#!/bin/bash
# TLS sidecars (docs/tls-sidecar.md) - TEST certificates only.
# Generates a test CA and one certificate per component, then (APPLY=1) creates the Secret read by the certs-init init
# container of values-tls-sidecar.yaml:
#   tls-sidecar-certs: ca.crt + <component>.crt / <component>.key for each component
# In production, the certificates come from your PKI (e.g. Vault) and certs-init is replaced (see values-tls-sidecar.yaml).
#
# Usage:
#   ./gen-test-certs.sh                                          # generate only (in ./certs-test)
#   APPLY=1 KUBECTL="oc" NAMESPACE=castimaging-v3 ./gen-test-certs.sh  # generate + create/update the Secret
#
# Variables: NAMESPACE (castimaging-v3), FRONTEND_HOST (FrontEndHost hostname, e.g. imaging.example.com),
#            EXTEND_HOST (ExtendProxy.exthostname, empty if ExtendProxy is not deployed), NODES (number of analysis node
#            names in the certificate, 4: same value as tlsSidecar.analysisNodes), OUT (certs-test), KUBECTL (kubectl)
# Requires: openssl, bash (Git Bash on Windows).
set -euo pipefail
export MSYS_NO_PATHCONV=1   # Git Bash: do not convert "/CN=..." into a Windows path

NAMESPACE=${NAMESPACE:-castimaging-v3}
FRONTEND_HOST=${FRONTEND_HOST:?set FRONTEND_HOST to the hostname of FrontEndHost}
EXTEND_HOST=${EXTEND_HOST:-}
NODES=${NODES:-4}
OUT=${OUT:-$(dirname "$0")/certs-test}
KUBECTL=${KUBECTL:-kubectl}
mkdir -p "$OUT"

# Test CA. keyUsage + critical basicConstraints are required by strict X.509 checkers (Python >= 3.13...).
if [ ! -f "$OUT/ca.key" ]; then
  openssl genrsa -out "$OUT/ca.key" 2048 2>/dev/null
  openssl req -x509 -new -key "$OUT/ca.key" -sha256 -days 3650 -out "$OUT/ca.crt" -subj "/O=CAST Imaging test/CN=CAST Imaging test CA" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" -addext "subjectKeyIdentifier=hash"
fi

# gen_cert <component> <service name>...: certificate of a component, valid for each service name (short, namespace
# and FQDN forms) + localhost. EXTRA_SAN: additional raw SAN entries (e.g. "DNS:host.example.com").
gen_cert() {
  local comp=$1; shift
  local d="$OUT/$comp"; mkdir -p "$d"
  local san="DNS:localhost,IP:127.0.0.1"
  for n in "$@"; do
    san="$san,DNS:$n,DNS:$n.$NAMESPACE,DNS:$n.$NAMESPACE.svc,DNS:$n.$NAMESPACE.svc.cluster.local"
  done
  [ -n "${EXTRA_SAN:-}" ] && san="$san,$EXTRA_SAN"
  openssl req -newkey rsa:2048 -nodes -sha256 -keyout "$d/tls.key" -out "$d/tls.csr" -subj "/O=CAST Imaging test/CN=$comp" 2>/dev/null
  printf "subjectAltName=%s\nextendedKeyUsage=serverAuth,clientAuth\nbasicConstraints=CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\n" "$san" > "$d/ext.cnf"
  openssl x509 -req -in "$d/tls.csr" -CA "$OUT/ca.crt" -CAkey "$OUT/ca.key" -CAcreateserial -days 365 -sha256 \
    -extfile "$d/ext.cnf" -out "$d/tls.crt" 2>/dev/null
  rm -f "$d/tls.csr" "$d/ext.cnf"
  echo "== $comp"
}

# The gateway and ExtendProxy certificates are also presented to the browsers (passthrough Routes)
EXTRA_SAN="DNS:$FRONTEND_HOST" gen_cert console-gateway-service console-gateway-service
for c in console-control-panel console-authentication-service console-service console-sso-service console-dashboards \
         viewer-server viewer-api viewer-etl viewer-aimanager viewer-neo4j mcp-server mcp-server-gatekeeper keycloak-init; do
  gen_cert $c $c
done
if [ -n "$EXTEND_HOST" ]; then EXTRA_SAN="DNS:$EXTEND_HOST" gen_cert extendproxy extendproxy; else gen_cert extendproxy extendproxy; fi
nodes="console-analysis-node"
for i in $(seq 0 $((NODES - 1))); do nodes="$nodes console-analysis-node-core-$i console-analysis-node-core-$i-tls"; done
gen_cert console-analysis-node $nodes

if [ "${APPLY:-0}" = "1" ]; then
  args=(--from-file=ca.crt="$OUT/ca.crt")
  for d in "$OUT"/*/; do
    c=$(basename "$d")
    args+=(--from-file="$c.crt=$d/tls.crt" --from-file="$c.key=$d/tls.key")
  done
  $KUBECTL -n "$NAMESPACE" create secret generic tls-sidecar-certs "${args[@]}" --dry-run=client -o yaml | $KUBECTL -n "$NAMESPACE" apply -f -
  echo "Import $OUT/ca.crt as a trusted CA in the browsers (test CA)."
fi
