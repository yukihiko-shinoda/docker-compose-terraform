#!/usr/bin/env sh
# Mints a short-lived session from the host's terraform_state AWS profile (a
# role with read/write access to Terraform state) and writes it as Docker
# secret source files under ~/.aws-terraform-secrets/ --
# deliberately outside /workspace, since compose.yml's .:/workspace:cached mount
# would otherwise expose a repo-relative secrets directory as plain files inside
# the container too, defeating the point.
# Unlike aws-agent-session.sh's ai_agent session, compose.yml mounts these at the
# default /run/secrets/* inside the container on purpose: Claude Code's own
# sandbox keeps /run/secrets denied, so only the user's own terminal can read
# this write-capable session (via aws-terraform-credentials.sh), never Claude
# Code. Never as environment variables either, so they never show up in
# `docker inspect` output. Used both as a manual pre-step before
# `docker compose up` and as VS Code Dev Containers' initializeCommand; the
# long-lived key never enters the container either way.
set -eu
SECRETS_DIR="${HOME}/.aws-terraform-secrets"
mkdir -p "$SECRETS_DIR"
chmod 700 "$SECRETS_DIR"
CREDS=$(aws configure export-credentials --profile terraform_state --format env-no-export)
printf '%s\n' "$CREDS" | sed -n 's/^AWS_ACCESS_KEY_ID=//p' > "$SECRETS_DIR/aws_access_key_id"
printf '%s\n' "$CREDS" | sed -n 's/^AWS_SECRET_ACCESS_KEY=//p' > "$SECRETS_DIR/aws_secret_access_key"
printf '%s\n' "$CREDS" | sed -n 's/^AWS_SESSION_TOKEN=//p' > "$SECRETS_DIR/aws_session_token"
chmod 600 "$SECRETS_DIR/aws_access_key_id" "$SECRETS_DIR/aws_secret_access_key" "$SECRETS_DIR/aws_session_token"
