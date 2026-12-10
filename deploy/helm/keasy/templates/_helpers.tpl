{{/*
Keycloak's realm as the browser reaches it: the issuer every token names.
*/}}
{{- define "keasy.issuerUrl" -}}
{{- printf "%s/realms/%s" (trimSuffix "/" .Values.keycloak.url) .Values.keycloak.realm -}}
{{- end -}}

{{/*
Keycloak's realm inside the cluster: keys, token redemption, logout.
*/}}
{{- define "keasy.internalRealmUrl" -}}
{{- printf "%s/realms/%s" (trimSuffix "/" (.Values.keycloak.internalUrl | default .Values.keycloak.url)) .Values.keycloak.realm -}}
{{- end -}}

{{/*
Name of an organization's server — its workload and Service.
Usage: {{ include "keasy.serverName" (dict "rootContext" $ "alias" "acme") }}
*/}}
{{- define "keasy.serverName" -}}
{{- printf "%s-server-%s" (include "orleap-common.lib.chart.fullname" .rootContext) .alias -}}
{{- end -}}

{{/*
The address the web forwards an organization's /api/v1 to: the web puts the
organization it read from the host in place of `{tenant}`, which lands on that
organization's Service.
*/}}
{{- define "keasy.apiUrl" -}}
{{- printf "http://%s:8080" (include "keasy.serverName" (dict "rootContext" . "alias" "{tenant}")) -}}
{{- end -}}

{{/*
Name of an organization's storage service — its workload and Service. The
organization's server reaches it there (KEASY_STORAGE_URL).
*/}}
{{- define "keasy.storageName" -}}
{{- printf "%s-storage-%s" (include "orleap-common.lib.chart.fullname" .rootContext) .alias -}}
{{- end -}}

{{/*
An organization's storage settings: the chart's `storage` defaults with the
organization's own over them.
Usage: {{ include "keasy.storage" (dict "rootContext" $ "org" $orgValues) | fromYaml }}
*/}}
{{- define "keasy.storage" -}}
{{- toYaml (mustMergeOverwrite (deepCopy (.rootContext.Values.storage | default dict)) (deepCopy ((.org | default dict).storage | default dict))) -}}
{{- end -}}

{{/*
The Secret the edge reads its client and cookie secrets from.
*/}}
{{- define "keasy.authProxy.secretName" -}}
{{- .Values.authProxy.existingSecret | default (printf "%s-auth-proxy" (include "orleap-common.lib.chart.fullname" .)) -}}
{{- end -}}

{{/*
Pod checksums. orleap-common hashes every configMap and secret of the release
into one annotation, so a change to one organization would restart every
server (each restart of a server is downtime: one replica, Recreate). Each
workload hashes only what it reads instead.
*/}}
{{- define "keasy.checksum.web" -}}
{{- toJson (dict "domain" .Values.domain "keycloak" .Values.keycloak "oidc" .Values.oidc) | sha256sum -}}
{{- end -}}

{{- define "keasy.checksum.authProxy" -}}
{{- toJson (dict "authProxy" .Values.authProxy "keycloak" .Values.keycloak "oidc" .Values.oidc) | sha256sum -}}
{{- end -}}

{{/*
Adds every organization's server to the orleap-common collections, so the
library renders it like any object declared in values:

  workloads.server-<alias>           Deployment, 1 replica, Recreate (SQLite has one writer)
  services.server-<alias>            <fullname>-server-<alias>:8080, what KEASY_API_URL points at
  persistence.server-<alias>-data    the database volume, at /var/lib/keasy
  configMaps.server-<alias>-bootstrap the connections it makes sure exist, when there are any
  configMaps.server-<alias>-branding the branding, when there is one
  persistence.server-<alias>-tmp     /tmp on a read-only root filesystem

and the service that vends every credential its server hands out (kanzo-ui's
services/storage; the server holds no key of the organization's):

  workloads.storage-<alias>          Deployment, stateless
  services.storage-<alias>           <fullname>-storage-<alias>:8090, what KEASY_STORAGE_URL points at
  serviceAccounts.storage-<alias>    the identity the cloud grants a role on the storage
  networkPolicies.storage-<alias>    only that organization's server may call it
  persistence.storage-<alias>-tmp    /tmp on a read-only root filesystem

Must run after orleap-common.loader.init and before loader.generate.
*/}}
{{- define "keasy.organizations" -}}
{{- $root := . -}}
{{- $v := .Values -}}
{{- range $alias, $orgValues := ($v.organizations | default dict) -}}
  {{- $org := mustMergeOverwrite (deepCopy ($v.server | default dict)) (deepCopy ($orgValues | default dict)) -}}
  {{- $id := printf "server-%s" $alias -}}

  {{- /* Database volume. */ -}}
  {{- $p := $org.persistence | default dict -}}
  {{- $data := dict "type" "pvc" "size" ($p.size | default "1Gi") "accessModes" ($p.accessModes | default (list "ReadWriteOnce")) "retain" (ne (toString $p.retain) "false")
        "advancedMounts" (dict $id (dict "server" (list (dict "path" "/var/lib/keasy")))) -}}
  {{- with $p.storageClass -}}{{- $_ := set $data "storageClass" . -}}{{- end -}}
  {{- with $p.existingClaim -}}{{- $_ := set $data "existingClaim" . -}}{{- end -}}
  {{- $_ := set $v.persistence (printf "%s-data" $id) $data -}}

  {{- $_ := set $v.persistence (printf "%s-tmp" $id) (dict "type" "emptyDir" "advancedMounts" (dict $id (dict "server" (list (dict "path" "/tmp"))))) -}}

  {{- /* Environment. */ -}}
  {{- $env := dict
        "KEASY_ORG_ALIAS" $alias
        "KEASY_WORKSPACE_NAME" ($org.workspaceName | default "Workspace")
        "KEASY_OIDC_ISSUER_URL" (include "keasy.issuerUrl" $root)
        "KEASY_OIDC_CLIENT_ID" $v.oidc.clientId
        "KEASY_DATA_DIR" "/var/lib/keasy"
        "KEASY_STORAGE_URL" (printf "http://%s:8090" (include "keasy.storageName" (dict "rootContext" $root "alias" $alias)))
        "RUST_LOG" ($org.logLevel | default "info") -}}
  {{- with $v.keycloak.internalUrl -}}
    {{- $_ := set $env "KEASY_OIDC_INTERNAL_BASE_URL" (trimSuffix "/" .) -}}
  {{- end -}}
  {{- /* Bootstrap: the connections ensured at every start. */ -}}
  {{- if $org.bootstrap -}}
    {{- $cm := printf "%s-bootstrap" $id -}}
    {{- $_ := set $v.configMaps $cm (dict "templated" false "data" (dict "bootstrap.json" (toPrettyJson $org.bootstrap))) -}}
    {{- $_ := set $v.persistence $cm (dict "type" "configMap" "identifier" $cm
          "advancedMounts" (dict $id (dict "server" (list (dict "path" "/etc/keasy/bootstrap.json" "subPath" "bootstrap.json" "readOnly" true))))) -}}
    {{- $_ := set $env "KEASY_BOOTSTRAP_FILE" "/etc/keasy/bootstrap.json" -}}
  {{- end -}}
  {{- $st := include "keasy.storage" (dict "rootContext" $root "org" $orgValues) | fromYaml -}}

  {{- /* Branding. */ -}}
  {{- if $org.branding -}}
    {{- $cm := printf "%s-branding" $id -}}
    {{- $_ := set $v.configMaps $cm (dict "templated" false "data" (dict "branding.yml" (toYaml (dict "branding" $org.branding)))) -}}
    {{- $_ := set $v.persistence $cm (dict "type" "configMap" "identifier" $cm
          "advancedMounts" (dict $id (dict "server" (list (dict "path" "/etc/keasy/branding.yml" "subPath" "branding.yml" "readOnly" true))))) -}}
    {{- $_ := set $env "KEASY_BRANDING_FILE" "/etc/keasy/branding.yml" -}}
  {{- end -}}
  {{- $env = mustMergeOverwrite $env (deepCopy ($org.env | default dict)) -}}

  {{- /* Workload. */ -}}
  {{- $pod := mustMergeOverwrite
        (dict "securityContext" (dict "runAsUser" 999 "runAsGroup" 999 "fsGroup" 999 "fsGroupChangePolicy" "OnRootMismatch"))
        (deepCopy ($org.pod | default dict)) -}}
  {{- $annotations := mustMergeOverwrite (dict "checksum/config" (toJson (dict "keycloak" $v.keycloak "oidc" $v.oidc "org" $org) | sha256sum)) ($pod.annotations | default dict) -}}
  {{- $_ := set $pod "annotations" $annotations -}}
  {{- $container := dict
        "image" ($org.image | default dict)
        "ports" (dict "http" (dict "containerPort" 8080))
        "env" $env
        "livenessProbe" (dict "httpGet" (dict "path" "/healthz/live" "port" "http") "periodSeconds" 20)
        "readinessProbe" (dict "httpGet" (dict "path" "/healthz/ready" "port" "http") "periodSeconds" 10 "timeoutSeconds" 5)
        "startupProbe" (dict "httpGet" (dict "path" "/healthz/live" "port" "http") "periodSeconds" 5 "failureThreshold" 12) -}}
  {{- if $org.resources -}}
    {{- $_ := set $container "resources" $org.resources -}}
  {{- else if $org.resourcesPreset -}}
    {{- $_ := set $container "resourcesPreset" $org.resourcesPreset -}}
  {{- end -}}
  {{- $_ := set $v.workloads $id (dict
        "type" "deployment"
        "replicas" 1
        "strategy" "Recreate"
        "pod" $pod
        "containers" (dict "server" $container)) -}}

  {{- $_ := set $v.services $id (dict "workload" $id "ports" (dict "http" (dict "port" 8080 "targetPort" "http"))) -}}

  {{- /* Storage service. */ -}}
  {{- $st := include "keasy.storage" (dict "rootContext" $root "org" $orgValues) | fromYaml -}}
  {{- with $st -}}
    {{- $sid := printf "storage-%s" $alias -}}
    {{- $senv := dict
          "AUTH_ISSUER" (include "keasy.issuerUrl" $root)
          "AUTH_CLIENT_ID" $v.oidc.clientId
          "AUTH_ORGANIZATION" $alias
          "STORAGE_LOCATIONS" (toJson $st.locations) -}}
    {{- /* The realm's keys through the cluster when Keycloak has an address there. */ -}}
    {{- with $v.keycloak.internalUrl -}}
      {{- $_ := set $senv "AUTH_JWKS" (printf "%s/protocol/openid-connect/certs" (include "keasy.internalRealmUrl" $root)) -}}
    {{- end -}}
    {{- $senv = mustMergeOverwrite $senv (deepCopy ($st.env | default dict)) -}}

    {{- $spod := mustMergeOverwrite
          (dict "securityContext" (dict "runAsUser" 1000 "runAsGroup" 1000 "fsGroup" 1000))
          (deepCopy ($st.pod | default dict)) -}}
    {{- $sannotations := mustMergeOverwrite (dict "checksum/config" (toJson (dict "keycloak" $v.keycloak "oidc" $v.oidc "alias" $alias "storage" $st) | sha256sum)) ($spod.annotations | default dict) -}}
    {{- $_ := set $spod "annotations" $sannotations -}}
    {{- $scontainer := dict
          "image" ($st.image | default dict)
          "ports" (dict "http" (dict "containerPort" 8090))
          "env" $senv
          "livenessProbe" (dict "httpGet" (dict "path" "/health" "port" "http") "periodSeconds" 20)
          "readinessProbe" (dict "httpGet" (dict "path" "/health" "port" "http") "periodSeconds" 10)
          "startupProbe" (dict "httpGet" (dict "path" "/health" "port" "http") "periodSeconds" 5 "failureThreshold" 12) -}}
    {{- if $st.resources -}}
      {{- $_ := set $scontainer "resources" $st.resources -}}
    {{- else if $st.resourcesPreset -}}
      {{- $_ := set $scontainer "resourcesPreset" $st.resourcesPreset -}}
    {{- end -}}

    {{- $sa := $st.serviceAccount | default dict -}}
    {{- $_ := set $v.serviceAccounts $sid (dict "annotations" ($sa.annotations | default dict) "automountServiceAccountToken" (eq (toString $sa.automountToken) "true")) -}}
    {{- $_ := set $v.workloads $sid (dict
          "type" "deployment"
          "replicas" ($st.replicas | default 1)
          "serviceAccount" (dict "identifier" $sid)
          "pod" $spod
          "containers" (dict "storage" $scontainer)) -}}
    {{- $_ := set $v.services $sid (dict "workload" $sid "ports" (dict "http" (dict "port" 8090 "targetPort" "http"))) -}}
    {{- $_ := set $v.persistence (printf "%s-tmp" $sid) (dict "type" "emptyDir" "advancedMounts" (dict $sid (dict "storage" (list (dict "path" "/tmp"))))) -}}

    {{- /* What compose.yaml does with its `kanzo-storage` network: only the server of this organization reaches it. */ -}}
    {{- if ne (toString ($st.networkPolicy | default dict).enabled) "false" -}}
      {{- $_ := set $v.networkPolicies $sid (dict
            "workload" $sid
            "ingress" (list (dict
              "from" (list (dict "podSelector" (dict "matchLabels" (include "orleap-common.lib.labels.selector" (dict "rootContext" $root "component" $id) | fromYaml))))
              "ports" (list (dict "port" 8090 "protocol" "TCP"))))) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end -}}

{{/*
Gives `ingresses.main` a host per organization, `<alias>.<domain>`, routed to
the edge (or to the web without one), unless the values name the hosts.
*/}}
{{- define "keasy.ingress" -}}
{{- $v := .Values -}}
{{- $ing := get ($v.ingresses | default dict) "main" -}}
{{- if and $ing (include "orleap-common.lib.isEnabled" (dict "object" $ing "context" .)) (not $ing.hosts) -}}
  {{- $target := ternary "auth-proxy" "web" (eq (toString $v.authProxy.enabled) "true") -}}
  {{- $hosts := list -}}
  {{- range $alias := keys ($v.organizations | default dict) | sortAlpha -}}
    {{- $hosts = append $hosts (dict "host" (printf "%s.%s" $alias $v.domain)
          "paths" (list (dict "path" "/" "pathType" "Prefix" "service" (dict "identifier" $target "port" "http")))) -}}
  {{- end -}}
  {{- $_ := set $ing "hosts" $hosts -}}
{{- end -}}
{{- end -}}
