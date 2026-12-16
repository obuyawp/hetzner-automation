pipeline {
    agent {
        docker { 
            image 'hashicorp/terraform:latest' 
            args "-u root --entrypoint=''"
        }
    }

    triggers {
        githubPush()
    }

    parameters {
        booleanParam(name: 'RUN_POST_PROVISION', defaultValue: true, description: 'Run post-provision scripts on created servers over SSH')
        booleanParam(name: 'FORCE_POST_PROVISION', defaultValue: false, description: 'Run post-provision and inventory publish even when Terraform reports no changes (use to re-run on an existing server). Runs on ALL servers in state.')
        string(name: 'POST_PROVISION_TARGETS', defaultValue: '', description: 'Optional comma-separated public IPs to limit post-provision to (e.g. 5.222.123.77). Empty = all servers in state.')
        booleanParam(name: 'RUN_ZABBIX', defaultValue: true, description: 'Configure Zabbix agent settings')
        booleanParam(name: 'RUN_NETBIRD', defaultValue: true, description: 'Enroll server in NetBird')
        booleanParam(name: 'RUN_WAZUH', defaultValue: true, description: 'Install and configure Wazuh agent')
        booleanParam(name: 'RUN_TENABLE', defaultValue: true, description: 'Install and configure Tenable agent')
        booleanParam(name: 'RUN_POSTGRES', defaultValue: false, description: 'Install PostgreSQL and create the app database/user (needs Jenkins credential POSTGRES_APP_PASSWORD)')
        string(name: 'POSTGRES_DB', defaultValue: 'oneacrefind-db', description: 'Database name to create when RUN_POSTGRES is on')
        string(name: 'POSTGRES_USER', defaultValue: 'oneacrefind-user', description: 'Database user to create when RUN_POSTGRES is on')
        string(name: 'POSTGRES_ALLOWED_CIDR', defaultValue: '', description: 'Optional CIDR allowed to connect remotely (e.g. 100.115.0.0/16 for NetBird). Empty = local only.')
        booleanParam(name: 'RUN_HARDENING', defaultValue: false, description: 'Run CIS hardening script')
        booleanParam(name: 'FAIL_ON_INVENTORY_PUBLISH_ERROR', defaultValue: false, description: 'Fail pipeline when Google Sheet publish fails')
    }

    environment {
        TF_TOKEN_app_terraform_io = credentials('hcp-terraform-token')
        TF_VAR_hcloud_token       = credentials('hcloud_token')
        GOOGLE_SHEET_WEBHOOK_URL  = 'https://script.google.com/macros/s/AKfycbyEBEyAv5ep7pjVVQgnS5FiKOwN3jzsGjwRsIcZuMKiWIjgSUKDeIYVYiFv090D33Q/exec'
        SLACK_CHANNEL             = 'C0ACD830SBC'
    }

    stages {
        stage('Terraform Plan') {
            steps {
                withCredentials([
                    usernamePassword(credentialsId: 'server_admin_login', usernameVariable: 'SERVER_ADMIN_USERNAME', passwordVariable: 'SERVER_ADMIN_PASSWORD')
                ]) {
                    script {
                        sh '''
                            if ! command -v openssl >/dev/null 2>&1; then
                              if command -v apk >/dev/null 2>&1; then
                                apk add --no-cache openssl
                              elif command -v apt-get >/dev/null 2>&1; then
                                apt-get update && apt-get install -y openssl
                              else
                                echo "Cannot install openssl in this build container."
                                exit 1
                              fi
                            fi

                            set +x   # keep password hash and username out of the build log
                            if command -v sha256sum >/dev/null 2>&1; then
                              SERVER_ADMIN_PASSWORD_SALT="$(printf '%s' "${SERVER_ADMIN_USERNAME}" | sha256sum | awk '{print substr($1,1,16)}')"
                            else
                              SERVER_ADMIN_PASSWORD_SALT="$(printf '%s' "${SERVER_ADMIN_USERNAME}" | openssl dgst -sha256 | awk '{print substr($NF,1,16)}')"
                            fi
                            SERVER_ADMIN_PASSWORD_HASH="$(openssl passwd -6 -salt "${SERVER_ADMIN_PASSWORD_SALT}" "${SERVER_ADMIN_PASSWORD}")"
                            cat > dynamic_admin.auto.tfvars.json <<EOF
{
  "enable_ssh_key": false,
  "admin_user": {
    "enabled": true,
    "username": "${SERVER_ADMIN_USERNAME}",
    "password_hash": "${SERVER_ADMIN_PASSWORD_HASH}"
  }
}
EOF
                            set -x
                            terraform init
                            terraform plan -no-color | tee plan_output.txt
                        '''
                        env.TF_SUMMARY = sh(script: "grep 'Plan:' plan_output.txt || echo 'No changes detected'", returnStdout: true).trim()
                        env.TF_CHANGES = sh(script: '''
                            grep -E "^  # " plan_output.txt | sed 's/^  # //' | head -15 || true
                        ''', returnStdout: true).trim()
                        env.TF_COST = sh(script: """
                            if ! command -v jq >/dev/null 2>&1; then
                              apk add --no-cache jq >/dev/null 2>&1 || true
                            fi
                            if ! command -v bc >/dev/null 2>&1; then
                              apk add --no-cache bc >/dev/null 2>&1 || true
                            fi

                            PROFILES=\$(awk -F'"' '/profile.*=/{print \$2}' terraform.tfvars 2>/dev/null || true)
                            if [ -z "\$PROFILES" ]; then
                              echo "No servers defined"
                              exit 0
                            fi
                            TOTAL=0
                            for P in \$PROFILES; do
                              COST=\$(jq -r --arg p "\$P" '.server_profiles[\$p].monthly_eur // 0' server_profiles.auto.tfvars.json 2>/dev/null)
                              VCPU=\$(jq -r --arg p "\$P" '.server_profiles[\$p].vcpu // ""' server_profiles.auto.tfvars.json 2>/dev/null)
                              RAM=\$(jq -r --arg p "\$P" '.server_profiles[\$p].ram_gb // ""' server_profiles.auto.tfvars.json 2>/dev/null)
                              DISK=\$(jq -r --arg p "\$P" '.server_profiles[\$p].disk_gb // ""' server_profiles.auto.tfvars.json 2>/dev/null)
                              if [ -n "\$COST" ] && [ "\$COST" != "0" ] && [ "\$COST" != "null" ]; then
                                echo "\$P: €\${COST}/mo (\${VCPU}vCPU, \${RAM}GB RAM, \${DISK}GB disk)"
                                TOTAL=\$(echo "\$TOTAL + \$COST" | bc 2>/dev/null || echo "\$TOTAL")
                              fi
                            done
                            echo "―――――――――――――――"
                            echo "Total: €\${TOTAL}/mo"
                        """, returnStdout: true).trim()
                    }
                }
            }
        }

        stage('Slack Approval') {
            when {
                not { equals expected: 'No changes detected', actual: env.TF_SUMMARY }
            }
            steps {
                slackSend(
                    channel: env.SLACK_CHANNEL,
                    color: 'warning',
                    message: "⏳ *Hetzner Infrastructure Change Pending Approval*\n*Build:* #${env.BUILD_NUMBER}\n*Branch:* ${env.GIT_BRANCH}\n*Plan:* ${env.TF_SUMMARY}\n\n*Resources:*\n${env.TF_CHANGES}\n\n*💰 Cost Estimate:*\n${env.TF_COST}\n\n👉 <${env.BUILD_URL}input|Approve or Reject>"
                )
                script {
                    try {
                        timeout(time: 30, unit: 'MINUTES') {
                            input message: "Terraform will apply: ${env.TF_SUMMARY}", ok: 'Approve'
                        }
                    } catch (err) {
                        slackSend(
                            channel: env.SLACK_CHANNEL,
                            color: 'danger',
                            message: "🚫 *Hetzner Deployment Rejected*\n*Build:* #${env.BUILD_NUMBER}\n*Plan was:* ${env.TF_SUMMARY}\n*Rejected by:* ${err.getCauses()[0]?.getUser()?.toString() ?: 'timeout/unknown'}"
                        )
                        currentBuild.result = 'ABORTED'
                        error("Deployment rejected")
                    }
                }
            }
        }

        stage('Terraform Apply') {
            when {
                not { equals expected: 'No changes detected', actual: env.TF_SUMMARY }
            }
            steps {
                withCredentials([
                    usernamePassword(credentialsId: 'server_admin_login', usernameVariable: 'SERVER_ADMIN_USERNAME', passwordVariable: 'SERVER_ADMIN_PASSWORD')
                ]) {
                    sh '''
                        if ! command -v openssl >/dev/null 2>&1; then
                          if command -v apk >/dev/null 2>&1; then
                            apk add --no-cache openssl
                          elif command -v apt-get >/dev/null 2>&1; then
                            apt-get update && apt-get install -y openssl
                          else
                            echo "Cannot install openssl in this build container."
                            exit 1
                          fi
                        fi

                        set +x   # keep password hash and username out of the build log
                        if command -v sha256sum >/dev/null 2>&1; then
                          SERVER_ADMIN_PASSWORD_SALT="$(printf '%s' "${SERVER_ADMIN_USERNAME}" | sha256sum | awk '{print substr($1,1,16)}')"
                        else
                          SERVER_ADMIN_PASSWORD_SALT="$(printf '%s' "${SERVER_ADMIN_USERNAME}" | openssl dgst -sha256 | awk '{print substr($NF,1,16)}')"
                        fi
                        SERVER_ADMIN_PASSWORD_HASH="$(openssl passwd -6 -salt "${SERVER_ADMIN_PASSWORD_SALT}" "${SERVER_ADMIN_PASSWORD}")"
                        cat > dynamic_admin.auto.tfvars.json <<EOF
{
  "enable_ssh_key": false,
  "admin_user": {
    "enabled": true,
    "username": "${SERVER_ADMIN_USERNAME}",
    "password_hash": "${SERVER_ADMIN_PASSWORD_HASH}"
  }
}
EOF
                        set -x
                        terraform apply -auto-approve
                    '''
                }
            }
        }

        stage('Post-Provision Configure Servers') {
            when {
                allOf {
                    expression { return params.RUN_POST_PROVISION }
                    anyOf {
                        expression { return params.FORCE_POST_PROVISION }
                        not { equals expected: 'No changes detected', actual: env.TF_SUMMARY }
                    }
                }
            }
            steps {
                script {
                    def sshCreds = [
                        usernamePassword(credentialsId: 'server_admin_login', usernameVariable: 'SSH_USER', passwordVariable: 'SSH_PASSWORD'),
                        string(credentialsId: 'NETBIRD_SETUP_KEY', variable: 'NETBIRD_SETUP_KEY'),
                        string(credentialsId: 'TENABLE_KEY', variable: 'TENABLE_KEY')
                    ]
                    if (params.RUN_POSTGRES) {
                        sshCreds << string(credentialsId: 'POSTGRES_APP_PASSWORD', variable: 'POSTGRES_APP_PASSWORD')
                    }
                    withCredentials(sshCreds) {
                    sh '''
                        terraform output -raw server_public_ips_csv > server_ips.txt || true
                        SERVER_IPS="$(cat server_ips.txt)"
                        if [ -z "$SERVER_IPS" ]; then
                          echo "No server IPs found from Terraform output. Skipping post-provision."
                          exit 0
                        fi

                        if ! command -v ssh >/dev/null 2>&1 || ! command -v scp >/dev/null 2>&1 || ! command -v sshpass >/dev/null 2>&1; then
                          if command -v apk >/dev/null 2>&1; then
                            apk add --no-cache openssh-client sshpass
                          elif command -v apt-get >/dev/null 2>&1; then
                            apt-get update && apt-get install -y openssh-client sshpass
                          else
                            echo "Cannot install ssh/scp/sshpass client tools in this build container."
                            exit 1
                          fi
                        fi

                        OLD_IFS="$IFS"
                        IFS=','
                        for HOST in $SERVER_IPS; do
                          HOST="$(echo "$HOST" | xargs)"
                          if [ -z "$HOST" ]; then
                            continue
                          fi

                          if [ -n "${POST_PROVISION_TARGETS:-}" ]; then
                            case ",$(echo "$POST_PROVISION_TARGETS" | tr -d ' ')," in
                              *",$HOST,"*) ;;
                              *) echo "Skipping $HOST (not in POST_PROVISION_TARGETS)."; continue ;;
                            esac
                          fi

                          echo "Waiting for SSH on $HOST ..."
                          ATTEMPT=1
                          SSH_ERR_FILE="$(mktemp)"
                          until sshpass -p "$SSH_PASSWORD" ssh -o PreferredAuthentications=password -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=8 "$SSH_USER@$HOST" "echo SSH_READY" >/dev/null 2>"$SSH_ERR_FILE"; do
                            if [ "$ATTEMPT" -eq 1 ]; then
                              echo "First SSH error for $HOST:"
                              sed -n '1,5p' "$SSH_ERR_FILE" || true
                            fi
                            if [ "$ATTEMPT" -ge 30 ]; then
                              echo "SSH not reachable on $HOST after multiple attempts."
                              echo "Last SSH error for $HOST:"
                              cat "$SSH_ERR_FILE" || true
                              rm -f "$SSH_ERR_FILE"
                              exit 1
                            fi
                            ATTEMPT=$((ATTEMPT + 1))
                            sleep 10
                          done
                          rm -f "$SSH_ERR_FILE"

                          sshpass -p "$SSH_PASSWORD" ssh -o PreferredAuthentications=password -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "$SSH_USER@$HOST" "rm -rf /tmp/hetzner-ops && mkdir -p /tmp/hetzner-ops"
                          sshpass -p "$SSH_PASSWORD" scp -o PreferredAuthentications=password -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null scripts/ops/*.sh "$SSH_USER@$HOST:/tmp/hetzner-ops/"

                          sshpass -p "$SSH_PASSWORD" ssh -o PreferredAuthentications=password -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "$SSH_USER@$HOST" "
                            sudo mkdir -p /opt/hetzner-ops
                            sudo cp /tmp/hetzner-ops/*.sh /opt/hetzner-ops/
                            sudo chmod +x /opt/hetzner-ops/*.sh
                            sudo RUN_CREATE_USER=false \
                              RUN_ZABBIX=${RUN_ZABBIX} \
                              RUN_NETBIRD=${RUN_NETBIRD} \
                              RUN_WAZUH=${RUN_WAZUH} \
                              RUN_TENABLE=${RUN_TENABLE} \
                              RUN_HARDENING=${RUN_HARDENING} \
                              RUN_POSTGRES=${RUN_POSTGRES} \
                              POSTGRES_DB='${POSTGRES_DB}' \
                              POSTGRES_USER='${POSTGRES_USER}' \
                              POSTGRES_ALLOWED_CIDR='${POSTGRES_ALLOWED_CIDR}' \
                              POSTGRES_APP_PASSWORD='${POSTGRES_APP_PASSWORD:-}' \
                              NETBIRD_SETUP_KEY='${NETBIRD_SETUP_KEY}' \
                              TENABLE_KEY='${TENABLE_KEY}' \
                              /opt/hetzner-ops/run_post_provision.sh
                          "
                        done
                        IFS="$OLD_IFS"
                    '''
                    }
                }
            }
        }

        stage('Publish Inventory to Google Sheet') {
            when {
                anyOf {
                    expression { return params.FORCE_POST_PROVISION }
                    not { equals expected: 'No changes detected', actual: env.TF_SUMMARY }
                }
            }
            steps {
                withCredentials([
                    string(credentialsId: 'GOOGLE_SHEET_SECRET', variable: 'GOOGLE_SHEET_SECRET')
                ]) {
                    sh '''
                        if [ -z "${GOOGLE_SHEET_WEBHOOK_URL:-}" ]; then
                          echo "GOOGLE_SHEET_WEBHOOK_URL is not set. Skipping inventory publish."
                          exit 0
                        fi

                        if [ -z "${GOOGLE_SHEET_SECRET:-}" ]; then
                          echo "GOOGLE_SHEET_SECRET credential is empty or missing." >&2
                          if [ "${FAIL_ON_INVENTORY_PUBLISH_ERROR:-false}" = "true" ]; then
                            exit 1
                          fi
                          echo "Continuing because FAIL_ON_INVENTORY_PUBLISH_ERROR=false."
                          exit 0
                        fi

                        if ! command -v curl >/dev/null 2>&1; then
                          if command -v apk >/dev/null 2>&1; then
                            apk add --no-cache curl
                          elif command -v apt-get >/dev/null 2>&1; then
                            apt-get update && apt-get install -y curl
                          else
                            echo "Cannot install curl in this build container."
                            exit 1
                          fi
                        fi

                        terraform output -json inventory_servers > inventory_servers.json || echo '[]' > inventory_servers.json
                        SERVERS_JSON=$(cat inventory_servers.json)
                        cat > inventory_payload.json <<EOF
{"secret":"${GOOGLE_SHEET_SECRET}","servers": ${SERVERS_JSON}}
EOF

                        HTTP_CODE="$(curl -sS -L --max-redirs 5 -o webhook_response.txt -w "%{http_code}" "$GOOGLE_SHEET_WEBHOOK_URL" \
                          -H "Content-Type: application/json" \
                          --data @inventory_payload.json || true)"

                        if [[ "$HTTP_CODE" =~ ^2[0-9][0-9]$ ]] && grep -Eq '"ok"[[:space:]]*:[[:space:]]*true' webhook_response.txt; then
                          echo "Inventory published successfully (HTTP $HTTP_CODE)."
                        else
                          echo "Inventory publish failed (HTTP $HTTP_CODE)." >&2
                          sed -n '1,40p' webhook_response.txt || true
                          if [ "${FAIL_ON_INVENTORY_PUBLISH_ERROR:-false}" = "true" ]; then
                            exit 1
                          fi
                          echo "Continuing because FAIL_ON_INVENTORY_PUBLISH_ERROR=false."
                        fi
                    '''
                }
            }
        }
    }

    post {
        always {
            sh 'rm -rf .terraform*'
            sh 'rm -f plan_output.txt inventory_servers.json inventory_payload.json server_ips.txt dynamic_admin.auto.tfvars.json webhook_response.txt'
            cleanWs()
        }
        success {
            slackSend(channel: env.SLACK_CHANNEL, color: 'good',
                message: "✅ *Hetzner Deployment Successful*\n*Build:* #${env.BUILD_NUMBER}\n*Status:* ${env.TF_SUMMARY}\n*Link:* ${env.BUILD_URL}")
        }
        failure {
            slackSend(channel: env.SLACK_CHANNEL, color: 'danger',
                message: "❌ *Hetzner Deployment Failed*\n*Build:* #${env.BUILD_NUMBER}\n*Error:* Check logs: ${env.BUILD_URL}")
        }
    }
}
