#!/usr/bin/env bash
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root (or with sudo)." >&2
  exit 1
fi

: "${POSTGRES_APP_PASSWORD:?Set POSTGRES_APP_PASSWORD}"
POSTGRES_VERSION="${POSTGRES_VERSION:-16}"
POSTGRES_DB="${POSTGRES_DB:-oneacrefind-db}"
POSTGRES_USER="${POSTGRES_USER:-oneacrefind-user}"
# Addresses Postgres listens on. Default is local only.
POSTGRES_LISTEN_ADDRESSES="${POSTGRES_LISTEN_ADDRESSES:-localhost}"
# Optional CIDR allowed to connect remotely (e.g. NetBird range 100.115.0.0/16).
# When set, Postgres also listens on the NetBird interface (wt0) address.
POSTGRES_ALLOWED_CIDR="${POSTGRES_ALLOWED_CIDR:-}"
NETBIRD_INTERFACE="${NETBIRD_INTERFACE:-wt0}"

export DEBIAN_FRONTEND=noninteractive

install_postgres() {
  if dpkg -s "postgresql-${POSTGRES_VERSION}" >/dev/null 2>&1; then
    echo "postgresql-${POSTGRES_VERSION} already installed."
    return 0
  fi

  # Ubuntu 22.04 ships PostgreSQL 14; use the official PGDG repo for newer versions.
  apt-get update
  apt-get install -y ca-certificates curl gnupg
  install -d /usr/share/postgresql-common/pgdg
  curl -fsSL -o /usr/share/postgresql-common/pgdg/apt.postgresql.org.asc \
    https://www.postgresql.org/media/keys/ACCC4CF8.asc

  # shellcheck disable=SC1091
  . /etc/os-release
  echo "deb [signed-by=/usr/share/postgresql-common/pgdg/apt.postgresql.org.asc] https://apt.postgresql.org/pub/repos/apt ${VERSION_CODENAME}-pgdg main" \
    > /etc/apt/sources.list.d/pgdg.list

  apt-get update
  apt-get install -y "postgresql-${POSTGRES_VERSION}"
}

configure_postgres() {
  local conf_dir="/etc/postgresql/${POSTGRES_VERSION}/main"
  local listen="${POSTGRES_LISTEN_ADDRESSES}"

  if [[ -n "${POSTGRES_ALLOWED_CIDR}" ]]; then
    local nb_ip
    nb_ip="$(ip -4 -o addr show dev "${NETBIRD_INTERFACE}" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)"
    if [[ -z "${nb_ip}" ]]; then
      echo "POSTGRES_ALLOWED_CIDR is set but no IPv4 address found on ${NETBIRD_INTERFACE}. Enroll NetBird first." >&2
      exit 1
    fi
    case ",${listen}," in
      *",${nb_ip},"*) ;;
      *) listen="${listen},${nb_ip}" ;;
    esac
  fi

  cat > "${conf_dir}/conf.d/90-oneacrefind.conf" <<EOF
listen_addresses = '${listen}'
password_encryption = scram-sha-256
EOF

  if [[ -n "${POSTGRES_ALLOWED_CIDR}" ]]; then
    local hba_line="host    ${POSTGRES_DB}    ${POSTGRES_USER}    ${POSTGRES_ALLOWED_CIDR}    scram-sha-256"
    grep -qxF "${hba_line}" "${conf_dir}/pg_hba.conf" || echo "${hba_line}" >> "${conf_dir}/pg_hba.conf"
  fi

  systemctl enable postgresql
  systemctl restart postgresql
}

create_role_and_database() {
  # psql variables are quoted by format(%I / %L), so hyphens and special characters are safe.
  runuser -u postgres -- psql -v ON_ERROR_STOP=1 \
    -v app_user="${POSTGRES_USER}" \
    -v app_pass="${POSTGRES_APP_PASSWORD}" \
    -v app_db="${POSTGRES_DB}" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'app_user', :'app_pass')
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'app_user') \gexec
SELECT format('ALTER ROLE %I PASSWORD %L', :'app_user', :'app_pass') \gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'app_db', :'app_user')
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'app_db') \gexec
SQL
}

verify() {
  pg_isready -h localhost
  PGPASSWORD="${POSTGRES_APP_PASSWORD}" psql -h localhost -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -tAc "SELECT current_user, current_database();"
  ss -ltn | grep ':5432' || true
}

install_postgres
configure_postgres
create_role_and_database
verify

echo "PostgreSQL ${POSTGRES_VERSION} ready: database '${POSTGRES_DB}', user '${POSTGRES_USER}'."
