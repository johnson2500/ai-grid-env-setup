#!/usr/bin/env bash
# OSAC single-login federation (Task: OSAC-6437 Phase 1; OSAC-8173): the hub's OAuth federates to
# the Keycloak realm osac, and the federated group's members are provider admins. Run
# bootstrap/37-hub-federation.sh first. The SSAR check impersonates the user, so it passes before
# anyone has signed in; the token chain itself (silent login through the OSAC UI proxy) is
# verified against a live deployment with the OSAC-8173 verification kit, not here.
#
# Stock shape: RHBK operator Keycloak in $KEYCLOAK_NS with Route maas-keycloak (override with
# KEYCLOAK_ROUTE). Labs that run a plain Deployment Keycloak (e.g. sno-01 F2-lab) or a different
# route name must set KEYCLOAK_ROUTE / KEYCLOAK_NS to match, or the same-host issuer assert below
# will fail even when federation is otherwise correct.
#
# Production mode (OSAC-8563): with OSAC_ISSUER set (the OSAC realm the hub federates to, on the
# OSAC management cluster's Keycloak), the same-host assert and the stand-in realm checks are
# dropped — the issuer must instead equal OSAC_ISSUER and the realm must answer discovery (over
# OSAC_CA_FILE when the OSAC Keycloak's certificate is not in system trust). The realm user/group
# checks are lab-only: production users live in the OSAC realm, not the hub's Keycloak.
source "$(dirname "$0")/lib.sh"
ns=$KEYCLOAK_NS idp=osac realm=osac user=provider-admin group=ai-grid-provider-admins
fsecret=${OSAC_FEDERATION_SECRET:-osac-federation}
kc_route=${KEYCLOAK_ROUTE:-maas-keycloak}
info=ai-grid-hub-info
issuer=$(kc $HOST get configmap $info -n ai-grid-policies -o jsonpath='{.data.osacIssuer}')
export issuer   # bash -c subshells see only exported names (verify/03's pattern)
uat "federation info recorded" "run bootstrap/37-hub-federation.sh first" bash -c "[[ -n $issuer ]]"
if [[ -z ${OSAC_ISSUER:-} ]]; then
  uat "realm import done" "keycloakrealmimport/$realm not Done: Argo CD app keycloak out of sync, or Secret ai-grid-hub-federation missing (bootstrap/37-hub-federation.sh)" \
    bash -c "[[ \$(kc $HOST get keycloakrealmimport/$realm -n $ns -o jsonpath='{.status.conditions[?(@.type==\"Done\")].status}') == True ]]"
fi
uat "IdP name present on the hub" "IdP $idp not in oauth cluster (bootstrap/37-hub-federation.sh)" \
  bash -c "kc $HOST get oauth cluster -o json | jq -e '.spec.identityProviders[] | select(.name == \"$idp\" and .type == \"OpenID\")' >/dev/null"
# Same-Keycloak-host precondition for silent SSO (OSAC-8173): the hub OAuth IdP issuer must equal
# the recorded osacIssuer AND (lab mode) that issuer must be this hub's Keycloak route +
# /realms/$realm. If they diverge, the browser's OSAC session cookies will not apply and
# single-login degrades to a login form. Production mode replaces the same-host assert: the
# issuer must equal OSAC_ISSUER, whatever host the OSAC realm lives on.
uat "IdP issuer matches recorded osacIssuer" "IdP $idp openID.issuer != ConfigMap $info osacIssuer ($issuer): rerun bootstrap/37-hub-federation.sh" \
  bash -c "kc $HOST get oauth cluster -o json | jq -e --arg i \"\$issuer\" '.spec.identityProviders[] | select(.name == \"$idp\") | .openID.issuer == \$i' >/dev/null"
if [[ -n ${OSAC_ISSUER:-} ]]; then
  uat "IdP issuer is OSAC_ISSUER" "IdP $idp openID.issuer != OSAC_ISSUER ($OSAC_ISSUER): rerun OSAC_ISSUER=$OSAC_ISSUER make federation" \
    bash -c "kc $HOST get oauth cluster -o json | jq -e --arg i \"\$OSAC_ISSUER\" '.spec.identityProviders[] | select(.name == \"$idp\") | .openID.issuer == \$i' >/dev/null"
  uat "OSAC realm discovery answers" "realm at $OSAC_ISSUER is not serving (or its CA is not in system trust / OSAC_CA_FILE): check the OSAC management cluster's Keycloak" \
    bash -c "curl -fsS \${OSAC_CA_FILE:+--cacert \"\$OSAC_CA_FILE\"} \"\$OSAC_ISSUER/.well-known/openid-configuration\" | jq -e --arg i \"\$OSAC_ISSUER\" '.issuer == \$i' >/dev/null"
else
  uat "osacIssuer is this hub's Keycloak realm" "osacIssuer ($issuer) is not https://<route $kc_route in $ns>/realms/$realm: same-host SSO precondition fails (set KEYCLOAK_ROUTE if the lab route is not maas-keycloak)" \
    bash -c "[[ \$issuer == https://\$(kc $HOST get route $kc_route -n $ns -o jsonpath='{.spec.host}')/realms/$realm ]]"
  uat "realm discovery answers" "realm $realm is not serving: check the Keycloak deployment" \
    bash -c "curl -fsS \"\$issuer/.well-known/openid-configuration\" | jq -e --arg i \"\$issuer\" '.issuer == \$i' >/dev/null"
fi
uat "authentication operator available" "clusteroperator authentication not Available after the OAuth patch" \
  bash -c "[[ \$(kc $HOST get clusteroperator authentication -o jsonpath='{.status.conditions[?(@.type==\"Available\")].status}') == True ]]"
uat "IdP client secret on the hub" "Secret $fsecret missing in openshift-config (bootstrap/37-hub-federation.sh; in production mode, the OSAC-side handoff)" \
  bash -c "kc $HOST get secret $fsecret -n openshift-config -o json | jq -e '.data.clientSecret' >/dev/null"
uat "provider-admin role exists" "ClusterRole ai-grid-provider-admin missing: the provider console isn't deployed (make console)" \
  bash -c "kc $HOST get clusterrole ai-grid-provider-admin >/dev/null"
uat "federated group bound" "ClusterRoleBinding ai-grid-osac-provider-admin missing (bootstrap/37-hub-federation.sh)" \
  bash -c "kc $HOST get clusterrolebinding ai-grid-osac-provider-admin >/dev/null"
# The binding subjects the Group the IdP's groups claim syncs at login (OSAC-8563), so membership
# in the realm group — not a per-user subject — is what grants provider admin.
uat "binding subjects the provider-admin group" "ClusterRoleBinding ai-grid-osac-provider-admin does not subject Group $group (bootstrap/37-hub-federation.sh)" \
  bash -c "kc $HOST get clusterrolebinding ai-grid-osac-provider-admin -o json | jq -e --arg g '$group' '.subjects[]? | select(.kind == \"Group\" and .name == \$g)' >/dev/null"
if [[ -z ${OSAC_ISSUER:-} ]]; then
  uat "federated user is a provider admin" "oc auth can-i post /ai-grid/provider-console --as=$user says no: $user must be a member of realm group $group (the binding's subject)" \
    bash -c "[[ \$(kc $HOST auth can-i post /ai-grid/provider-console --as=$user) == yes ]]"
  # The group and membership check queries the realm itself (not just the OpenShift Group the
  # login would sync): a missing realm group would otherwise pass until someone signs in. Admin
  # login follows bootstrap/37's pattern — password piped, not argv.
  kh=$(kc $HOST get route $kc_route -n $ns -o jsonpath='{.spec.host}')
  au=$(kc $HOST get secret maas-keycloak-initial-admin -n $ns -o jsonpath='{.data.username}' | base64 -d)
  ap=$(kc $HOST get secret maas-keycloak-initial-admin -n $ns -o jsonpath='{.data.password}' | base64 -d)
  vtok=$(printf %s "$ap" | curl -fsS -d grant_type=password -d client_id=admin-cli --data-urlencode "username=$au" \
    --data-urlencode password@- "https://$kh/realms/master/protocol/openid-connect/token" | jq -r .access_token); unset ap
  export vtok
  uat "test user exists in the realm" "user $user missing in realm $realm (bootstrap/37-hub-federation.sh); the password is in Secret ai-grid-test-users" \
    bash -c "[[ -n \$vtok && \$vtok != null ]] && curl -fsS -H @<(printf 'Authorization: Bearer %s\n' \"\$vtok\") \"https://$kh/admin/realms/$realm/users?username=$user&exact=true\" | jq -e --arg u '$user' '.[0].username == \$u' >/dev/null"
  uat "realm group exists" "group $group missing in realm $realm (bootstrap/37-hub-federation.sh)" \
    bash -c "[[ -n \$vtok && \$vtok != null ]] && curl -fsS -H @<(printf 'Authorization: Bearer %s\n' \"\$vtok\") \"https://$kh/admin/realms/$realm/groups?search=$group\" | jq -e --arg g '$group' '.[] | select(.name == \$g)' >/dev/null"
  uat "test user is in the realm group" "user $user is not a member of $group in realm $realm (bootstrap/37-hub-federation.sh), so their login syncs no group and the binding grants nothing" \
    bash -c "[[ -n \$vtok && \$vtok != null ]] && uid=\$(curl -fsS -H @<(printf 'Authorization: Bearer %s\n' \"\$vtok\") \"https://$kh/admin/realms/$realm/users?username=$user&exact=true\" | jq -r '.[0].id') \
      && curl -fsS -H @<(printf 'Authorization: Bearer %s\n' \"\$vtok\") \"https://$kh/admin/realms/$realm/users/\$uid/groups\" | jq -e --arg g '$group' 'any(.[]; .name == \$g)' >/dev/null"
  unset vtok au
fi
if kc $HOST get oauthclient ai-grid-proxy >/dev/null 2>&1; then
  uat "proxy OAuthClient has redirects" "OAuthClient ai-grid-proxy has no redirectURIs: OSAC_PROXY_REDIRECTS was empty when bootstrap/37-hub-federation.sh ran" \
    bash -c "kc $HOST get oauthclient ai-grid-proxy -o json | jq -e '.redirectURIs | length > 0' >/dev/null"
  uat "proxy OAuthClient secret kept" "Secret ai-grid-proxy-oauth missing in $ns (bootstrap/37-hub-federation.sh)" \
    bash -c "kc $HOST get secret ai-grid-proxy-oauth -n $ns -o json | jq -e '.data.clientSecret' >/dev/null"
  # What make grids-config reads: with GRID_ID set, the OAuthClient's redirect URIs must name it
  # (https://<osac-ui-host>/api/grids/<GRID_ID>/callback), or the OSAC UI's silent login will fail
  # on the callback the proxy registered.
  if [[ -n ${GRID_ID:-} ]]; then
    uat "OAuthClient callback names GRID_ID" "no redirectURI of ai-grid-proxy contains /api/grids/$GRID_ID/callback: rerun OSAC_PROXY_REDIRECTS=... make federation with this GRID_ID" \
      bash -c "kc $HOST get oauthclient ai-grid-proxy -o json | jq -e --arg g \"$GRID_ID\" 'any(.redirectURIs[]; contains(\"/api/grids/\" + \$g + \"/callback\"))' >/dev/null"
  fi
fi
summary
