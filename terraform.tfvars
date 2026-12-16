environment = "dev"

servers = {
  networks_general_prod = {
    name       = "Networks-general-prod"
    profile    = "cpx12"
    location   = "hel1"
    private_ip = "10.0.1.1"
    volume_gb  = 0
    labels = {
      team         = "networks"
      requested_by = "zach"
    }
  }

  oneacrefind_db_prod = {
    name      = "oneacrefind-db-prod"
    profile   = "cpx22" # 2 vCPU, 4 GB, 80 GB, EUR 16.49/mo
    location  = "hel1"
    volume_gb = 0
    labels = {
      app  = "oneacrefind"
      role = "database"
    }
  }
}
