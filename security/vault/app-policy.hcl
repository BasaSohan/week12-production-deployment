# vault/policies/ecommerce-app-policy.hcl
# Policy for ecommerce application services to read secrets

path "secret/data/ecommerce/production/*" {
  capabilities = ["read", "list"]
}

path "secret/data/ecommerce/production/database" {
  capabilities = ["read"]
}

path "secret/data/ecommerce/production/redis" {
  capabilities = ["read"]
}

path "secret/data/ecommerce/production/api-keys" {
  capabilities = ["read"]
}

path "secret/data/ecommerce/production/jwt" {
  capabilities = ["read"]
}

# Allow the app to renew its own token
path "auth/token/renew-self" {
  capabilities = ["update"]
}

path "auth/token/lookup-self" {
  capabilities = ["read"]
}
