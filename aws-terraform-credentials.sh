#!/usr/bin/env sh
# AWS CLI/SDK credential_process source for the terraform_state
# profile, wired via AWS_CONFIG_FILE (/root/.aws-agent-config/config) baked into
# this image -- reads the short-lived Terraform state session
# from Docker secrets mounted at the default /run/secrets/* (aws-terraform-session.sh
# mints them on the host), never from an
# env var or a mounted credentials file.
# Mounted under /run/secrets on purpose, unlike aws-agent-credentials.sh: Claude
# Code's own sandbox keeps /run/secrets denied, so this write-capable session is
# usable from the user's own terminal only, never from Claude Code.
set -eu
printf '{"Version":1,"AccessKeyId":"%s","SecretAccessKey":"%s","SessionToken":"%s"}\n' \
  "$(cat /run/secrets/terraform_state_aws_access_key_id)" \
  "$(cat /run/secrets/terraform_state_aws_secret_access_key)" \
  "$(cat /run/secrets/terraform_state_aws_session_token)"
