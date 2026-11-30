ui            = true
disable_mlock = true

storage "raft" {
  path    = "/vault/data"
  node_id = "gaia"
}

# Clients: vault.bgalhardo.internal:443 → Service → here.
listener "tcp" {
  address       = "0.0.0.0:8200"
  tls_cert_file = "/tls/tls.crt"
  tls_key_file  = "/tls/tls.key"
}

# Pod-local plaintext, for the unseal sidecar only.
listener "tcp" {
  address         = "127.0.0.1:8210"
  cluster_address = "127.0.0.1:8211"
  tls_disable     = true
}

api_addr     = "https://vault.bgalhardo.internal"
cluster_addr = "https://127.0.0.1:8201"
