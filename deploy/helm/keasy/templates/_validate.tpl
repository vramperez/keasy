{{/*
Values keasy cannot run without, refused at render time: a wrong one would
otherwise only show up as a server that will not start or a sign-in loop.
*/}}
{{- define "keasy.validate" -}}
{{- $v := .Values -}}
{{- if not $v.domain -}}
  {{- fail "keasy: `domain` is required: every organization is served at <alias>.<domain>" -}}
{{- end -}}
{{- if not $v.keycloak.url -}}
  {{- fail "keasy: `keycloak.url` is required: Keycloak's origin as the browser reaches it (its KC_HOSTNAME)" -}}
{{- end -}}
{{- if not $v.organizations -}}
  {{- fail "keasy: `organizations` is empty: each organization needs its own server (see values.yaml)" -}}
{{- end -}}

{{- if and (eq (toString $v.authProxy.enabled) "true") (not $v.authProxy.existingSecret) -}}
  {{- if not $v.authProxy.clientSecret -}}
    {{- fail "keasy: `authProxy.clientSecret` (or `authProxy.existingSecret`) is required: the client secret of keasy's client in Keycloak" -}}
  {{- end -}}
  {{- if not (has (len $v.authProxy.cookieSecret) (list 16 24 32)) -}}
    {{- fail "keasy: `authProxy.cookieSecret` must be 16, 24 or 32 characters long (`openssl rand -base64 32 | head -c 32`)" -}}
  {{- end -}}
{{- end -}}

{{- range $alias, $org := $v.organizations -}}
  {{- $org = $org | default dict -}}
  {{- if not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" $alias) -}}
    {{- fail (printf "keasy: organization %q: the alias must be a DNS label (lowercase letters, digits and '-'), it is a subdomain and part of a Service name" $alias) -}}
  {{- end -}}
  {{- $name := include "keasy.serverName" (dict "rootContext" $ "alias" $alias) -}}
  {{- if gt (len (printf "%s-data" $name)) 63 -}}
    {{- fail (printf "keasy: organization %q: %q is longer than 63 characters; shorten the release name or set fullnameOverride" $alias $name) -}}
  {{- end -}}
  {{- $st := include "keasy.storage" (dict "rootContext" $ "org" $org) | fromYaml -}}
  {{- if not $st.locations -}}
    {{- fail (printf "keasy: organization %q: `storage.locations` is required: the server holds no key of the organization's, every credential it hands out is vended by the storage service for one of these locations (see `storage` in values.yaml)" $alias) -}}
  {{- else -}}
    {{- if not ($st.image).tag -}}
      {{- fail (printf "keasy: organization %q: `storage.image.tag` cannot be empty: it is the release of kanzo-ui's storage service (ghcr.io/kanzo-tech/keasy-storage), not keasy's" $alias) -}}
    {{- end -}}
    {{- if gt (len (include "keasy.storageName" (dict "rootContext" $ "alias" $alias))) 63 -}}
      {{- fail (printf "keasy: organization %q: the name of its storage service is longer than 63 characters; shorten the release name or set fullnameOverride" $alias) -}}
    {{- end -}}
    {{- range $i, $loc := $st.locations -}}
      {{- if not (and (kindIs "map" $loc) $loc.kind $loc.url) -}}
        {{- fail (printf "keasy: organization %q: `storage.locations[%d]` needs a `kind` (s3, adls or gcs) and a `url`" $alias $i) -}}
      {{- end -}}
      {{- if and (eq $loc.kind "s3") (not (and $loc.region $loc.roleArn)) -}}
        {{- fail (printf "keasy: organization %q: `storage.locations[%d]` is an S3 location: it needs `region` and the `roleArn` the service assumes there" $alias $i) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end -}}
