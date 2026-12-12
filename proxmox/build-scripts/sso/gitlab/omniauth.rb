### BEGIN Phase 23 C SSO — managed by proxmox/build-scripts/sso/3-configure-realm.sh (edit there, not here)
# Keycloak realm lab, client "gitlab". The secret lives in /etc/gitlab/oidc_client_secret (root 0600), never in this file.
# Local password login stays enabled: root is the break-glass account.
gitlab_rails['omniauth_enabled'] = true
gitlab_rails['omniauth_allow_single_sign_on'] = ['openid_connect']
gitlab_rails['omniauth_block_auto_created_users'] = false
gitlab_rails['omniauth_providers'] = [
  {
    name: "openid_connect",
    label: "Gotham Lab SSO",
    args: {
      name: "openid_connect",
      scope: ["openid", "profile", "email"],
      response_type: "code",
      issuer: "https://sso.gothamtechnologies.com/realms/lab",
      discovery: true,
      client_auth_method: "basic",
      uid_field: "preferred_username",
      pkce: true,
      client_options: {
        identifier: "gitlab",
        secret: File.read("/etc/gitlab/oidc_client_secret").strip,
        redirect_uri: "http://gitlab.gothamtechnologies.com/users/auth/openid_connect/callback"
      }
    }
  }
]
### END Phase 23 C SSO
