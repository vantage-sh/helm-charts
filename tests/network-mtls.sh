#!/usr/bin/env bash
# Offline regression checks. Requires Helm, Mike Farah yq v4, jq and OpenSSL.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT

render() {
  helm template demo charts/vantage-kubernetes-agent --namespace test \
    --set agent.clusterID=test,agent.secret.name=token,agent.networkCost.enabled=true "$@" |
    yq -o=json -I=0 '.' - | jq -s '.' > "$work/render.json"
}

check_mount() {
  jq -e --arg kind "$1" --arg name "$2" '
    [.[] | select(.kind == $kind) | .spec.template.spec] |
    length == 1 and (.[0] |
      any(.volumes[]; .name == "network-tls" and .secret.secretName == $name) and
      (.containers[0] |
        any(.env[]; .name == "VANTAGE_NETWORK_TLS_DIR" and .value == "/etc/vantage-network-tls") and
        any(.volumeMounts[]; .name == "network-tls" and .mountPath == "/etc/vantage-network-tls" and .readOnly)))
  ' "$work/render.json" >/dev/null
}

check_disabled() {
  if grep -qE 'network-tls|VANTAGE_NETWORK_TLS_DIR|kubernetes.io/tls' "$work/render.json"; then
    echo "unexpected TLS settings with mTLS or collection disabled" >&2
    exit 1
  fi
}

enabled=agent.networkCost.mtls.enabled=true
render
check_disabled
render --set "$enabled,agent.networkCost.enabled=false"
check_disabled

render --set "$enabled"
base=demo-vantage-kubernetes-agent-network
check_mount StatefulSet "$base-agent-tls"
check_mount DaemonSet "$base-collector-tls"
jq -e '[.[] | select(.kind=="DaemonSet" or .kind=="StatefulSet") |
  .spec.template.metadata.annotations["checksum/network-tls"]] |
  length==2 and .[0]!=null and .[0]==.[1]' "$work/render.json" >/dev/null
jq -e '[.[] | select(.kind=="Secret")] | length==2 and all(.type=="kubernetes.io/tls" and (.data|keys)==["ca.crt","tls.crt","tls.key"])' "$work/render.json" >/dev/null
for role in agent collector; do
  for key in ca.crt tls.crt tls.key; do
    jq -r --arg name "$base-$role-tls" --arg key "$key" \
      '.[] | select(.metadata.name==$name) | .data[$key]' "$work/render.json" |
      openssl base64 -d -A > "$work/$role-$key"
  done
  openssl verify -CAfile "$work/$role-ca.crt" -purpose sslclient \
    -verify_hostname "$role.vantage.internal" "$work/$role-tls.crt"
  openssl x509 -in "$work/$role-tls.crt" -pubkey -noout > "$work/$role.pub"
  openssl pkey -in "$work/$role-tls.key" -pubout | cmp - "$work/$role.pub"
done
cmp "$work/agent-ca.crt" "$work/collector-ca.crt"
if cmp -s "$work/agent.pub" "$work/collector.pub"; then
  echo "agent and collector must have distinct keys" >&2
  exit 1
fi
openssl verify -CAfile "$work/agent-ca.crt" -purpose sslserver \
  -verify_hostname collector.vantage.internal "$work/collector-tls.crt"

existing=agent.networkCost.mtls.existingSecrets
render --set "$enabled,agent.networkCost.source=ebpf,agent.useDeployment=true,persistS3.bucket=test,$existing.agent=my-agent,$existing.collector=my-collector"
check_mount Deployment my-agent
check_mount DaemonSet my-collector
jq -e 'all(.kind!="Secret")' "$work/render.json" >/dev/null
for invalid in "$existing.agent=single" "$existing.agent=same,$existing.collector=same"; do
  if render --set "$enabled,$invalid" 2>/dev/null; then
    echo "unexpectedly accepted $invalid" >&2
    exit 1
  fi
done
