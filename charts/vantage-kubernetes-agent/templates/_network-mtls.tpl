{{/*
The two workloads and the Secret template share the chart's render context.
Initialize once so both identities use one CA and one rollout checksum.
*/}}
{{- define "vantage-kubernetes-agent.networkMTLS" -}}
{{- $cfg := .Values.agent.networkCost.mtls | default dict -}}
{{- if and .Values.agent.networkCost.enabled $cfg.enabled (not .networkMTLS) -}}
  {{- $tls := dict -}}
  {{- if $cfg.existingSecrets -}}
    {{- $agent := required "mtls.existingSecrets.agent is required" $cfg.existingSecrets.agent -}}
    {{- $collector := required "mtls.existingSecrets.collector is required" $cfg.existingSecrets.collector -}}
    {{- if eq $agent $collector -}}
      {{- fail "network mTLS requires separate agent and collector Secrets" -}}
    {{- end -}}
    {{- $_ := set $tls "names" $cfg.existingSecrets -}}
  {{- else -}}
    {{- $base := include "vantage-kubernetes-agent.fullname" . -}}
    {{- $names := dict "agent" (printf "%s-network-agent-tls" $base) "collector" (printf "%s-network-collector-tls" $base) -}}
    {{- $_ := set $tls "names" $names -}}
    {{- $data := dict -}}
    {{- $now := now | unixEpoch -}}
    {{- $validDays := 365 -}}
    {{- $renewAfter := mul (sub $validDays 60) 86400 -}}
    {{- $issued := "" -}}
    {{- if .Release.IsUpgrade -}}
      {{- range $role, $name := $names -}}
        {{- $secret := lookup "v1" "Secret" $.Release.Namespace $name -}}
        {{- if $secret -}}
          {{- $annotations := $secret.metadata.annotations | default dict -}}
          {{- if or (ne (get $annotations "meta.helm.sh/release-name") $.Release.Name) (ne (get $annotations "meta.helm.sh/release-namespace") $.Release.Namespace) -}}
            {{- fail (printf "refusing to reuse network TLS Secret %s owned outside this release" $name) -}}
          {{- end -}}
          {{- $created := get $annotations "vantage.sh/network-tls-issued" -}}
          {{- $keys := pick ($secret.data | default dict) "ca.crt" "tls.crt" "tls.key" -}}
          {{- $intact := eq (get $annotations "vantage.sh/network-tls-digest") (toJson $keys | sha256sum) -}}
          {{- if and $intact (lt (sub $now $created) $renewAfter) -}}
            {{- $issued = $created -}}
            {{- $_ := set $data $role $keys -}}
          {{- end -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
    {{- /* Never mix a renewed identity with one signed by the old CA. */ -}}
    {{- if or (ne (len $data) 2) (ne (index $data.agent "ca.crt") (index $data.collector "ca.crt")) -}}
      {{- $ca := genCA (printf "%s-network-ca" $base) $validDays -}}
      {{- $issued = $now -}}
      {{- range $role, $_ := $names -}}
        {{- $dns := printf "%s.vantage.internal" $role -}}
        {{- $leaf := genSignedCert $role nil (list $dns) $validDays $ca -}}
        {{- $_ := set $data $role (dict "ca.crt" ($ca.Cert | b64enc) "tls.crt" ($leaf.Cert | b64enc) "tls.key" ($leaf.Key | b64enc)) -}}
      {{- end -}}
    {{- end -}}
    {{- $_ := set $tls "data" $data -}}
    {{- $_ := set $tls "issued" $issued -}}
    {{- $_ := set $tls "checksum" (index $data.agent "ca.crt" | sha256sum) -}}
  {{- end -}}
  {{- $_ := set . "networkMTLS" $tls -}}
{{- end -}}
{{- end -}}
