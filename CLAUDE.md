# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

This is `docker-compose-terraform`: a VS Code devcontainer environment for developing any Terraform project. User Terraform projects are cloned directly into this repository's root; they are separate git repositories, not part of this repo. All commands below run inside the devcontainer (service `tenv`).

## Commands

```bash
# Format + validate + TFLint (if the project has .tflint.hcl) a Terraform project
fmt-test <project directory name>

# Plan all environments of a project defined in tfp.yml, in parallel (pytest-xdist under the hood)
tfp <project name defined in tfp.yml>

# Control the number of parallel workers (default: min(environment count, CPU count))
tfp <project name defined in tfp.yml> -n <number of workers>
```

Planning is delegated entirely to the external [tfp](https://github.com/yukihiko-shinoda/tfp) CLI (`tfpcli` on PyPI,
installed unpinned via `uv tool install tfpcli` in the Dockerfile) — this repo has no Python project, tests, or
report script of its own. `plan_logs/*.log` and `report.md` are its output artifacts, both git-ignored. Configure
`tfp.yml` (copy from `tfp.yml.dist`) per project: `directory`, `command_select_environment`, `command_plan`, and an
`environments` dict — all three string fields are Jinja templates rendered per environment.

## Architecture

- **Devcontainer**: `compose.yml` builds the `tenv` service from `Dockerfile`; required build args
  (`DOCKER_BASE_IMAGE`, `TENV_VERSION`, `TFLINT_VERSION`, `TRIVY_VERSION`, `GUARD_VERSION`) come from `.env`, which
  is read-denied for Claude Code — edit versions only when told the values.
- **Toolchain baked into the image**: `tenv` (`TENV_AUTO_INSTALL=true` auto-installs the Terraform version from
  each project's `.terraform-version`), TFLint, Trivy (via mise), cfn-guard, the `tfp` CLI, the AWS CLI v2, the
  Google Cloud CLI (`gcloud`), the Google Workspace CLI (`gws`), and `fmt-test.sh` as `/usr/local/bin/fmt-test`.
- `VAULT_ADDR` is set to a dummy value so `terraform validate` works on projects with a Vault provider.
- **AWS credentials**: `~/.aws` is never mounted into the container. `aws-agent-session.sh` runs on the host —
  manually, or automatically via `initializeCommand` in `.devcontainer/devcontainer.json` on container
  create/rebuild — to assume a read-only `ai_agent` IAM role and mint a short-lived session into
  `~/.aws-agent-secrets/` on the host. `compose.yml` passes those three files in as Docker secrets, mounted
  read-only at `/opt/claude-agent-secrets/*`; the image's baked-in `credential_process` script
  (`aws-agent-credentials.sh`, wired via `AWS_CONFIG_FILE=/root/.aws-agent-config/config`) reads them from there,
  so the long-lived host AWS key never enters the container.
- **AWS credentials for Terraform state (user-only)**: a second AWS chain, parallel to the `ai_agent` one above but
  deliberately unreachable from Claude Code. `aws-terraform-session.sh` (host-side, also via `initializeCommand`)
  assumes a write-capable IAM role for Terraform state and writes its session into `~/.aws-terraform-secrets/` on the
  host. `compose.yml` passes those three files in as the `terraform_state_aws_*` Docker secrets **without** a
  `target`, so they land at the default `/run/secrets/*` — which Claude Code's sandbox denies — instead of
  `/opt/claude-agent-secrets/*`. The image's `aws-terraform-credentials.sh` (baked in as
  `/usr/local/bin/aws-terraform-credentials`) backs a dedicated profile in the same `AWS_CONFIG_FILE`, which a
  Terraform project's `backend "s3"` can name as its `profile`. Consequently `terraform init`/`plan`/`apply` for a
  project using that profile work only from the user's own terminal, never from Claude Code.
- **GCP/Google Drive credentials**: a separate chain from the AWS one above, for Claude Code to update specific
  Google Docs via the `gws` CLI, called directly from Bash exactly as its own `--help`/`gws schema` document it
  (`gws docs documents batchUpdate --params '{"documentId": "..."}' --json '{"requests": [...]}'`, etc.), not
  through an MCP server. This is update-only, not create-or-update: the `claude-code` service account has zero Drive storage quota, so
  it cannot create new files at all, even inside a folder shared with it as Editor — confirmed directly: a
  `drive.files.create` call with `parents` set to the shared folder returns `storageQuotaExceeded`. New documents
  must be created by the human user inside the shared folder; Claude Code only reads/edits documents that already
  exist there.
  The credential of the `claude-code@<project>.iam.gserviceaccount.com` service account is a
  **static JSON key** minted outside Terraform by `gcp-agent-key.sh` (repo root, same host-side/`initializeCommand`
  execution model as `aws-agent-session.sh`) into `~/.gcp-agent-secrets/claude-code-key.json` on the host, idempotent
  since the key has no expiration (it only mints once, unlike the AWS session's every-run re-mint). The real GCP
  project ID (and, only if it differs from the `claude-code` default, the service account name) are not hardcoded
  in `gcp-agent-key.sh` itself — they come from `GCP_PROJECT_ID`/`GCP_SERVICE_ACCOUNT_NAME` in `.env`, which
  `gcp-agent-key.sh` sources relative to its own path, keeping account-identifying values out of version control the
  same way `google-wif-cred-config.json` is kept out below. `compose.yml`
  passes that file in as the `gcp_claude_code_key` Docker secret, mounted read-only at
  `/opt/claude-agent-secrets/claude-code-key.json` next to the AWS secrets. `gws-agent.sh` activates that key with
  `gcloud auth activate-service-account`, mints a short-lived GCP OAuth access token scoped to `drive`+`documents`
  via `gcloud auth print-access-token`, and `exec`s into the real `gws` binary with that token; it likewise avoids
  hardcoding the project ID for `GOOGLE_WORKSPACE_PROJECT_ID`, extracting it instead from the `project_id` field
  already present in the mounted key file. Unusually, this
  wrapper is baked in AT `/usr/local/bin/gws` itself (the real downloaded binary is renamed to `gws-real` in the
  Dockerfile), rather than under a separate name like `gws-agent` — so Claude Code always calls the bare, documented
  `gws` interface directly, with credential injection invisible underneath, instead of having to know about a
  bespoke wrapper command. `gws` itself has no *documented* way to accept a service-account key (its published
  inputs are all interactive-OAuth-flow-shaped: `GOOGLE_WORKSPACE_CLI_TOKEN` for a pre-obtained token,
  `GOOGLE_WORKSPACE_CLI_CREDENTIALS_FILE` for an OAuth client_secret.json, or `gws auth login`'s browser consent
  flow) — though its binary does contain internal ADC/service-account support (`GOOGLE_APPLICATION_CREDENTIALS`
  appears in `strings gws-real`, undocumented in `--help`), pointing it at the static key does make it attempt a
  real token request, but that request fails with a DNS resolution error specific to this devcontainer's sandboxed
  network (gws's HTTP client doesn't appear to honor the ambient `http_proxy`/`https_proxy` env vars this sandbox
  requires, unlike `gcloud` and `curl`, which reach the same endpoint fine here). So `gcloud` stays in the chain as
  the token minter. The narrower
  `drive.file` scope was tried first and rejected: it only grants visibility into files the app itself created or
  that were opened through a Picker consent flow, so a folder shared with this service account through Drive's
  normal sharing dialog was invisible under it (`drive.files.get` returned `404` even with a correct sharing ACL,
  confirmed by the same call succeeding once the scope was widened). The full `drive` scope is safe here
  specifically because this service account is dedicated and
  otherwise empty (zero storage quota, no files of its own), unlike the "sees everything" problem
  that ruled out Anthropic's own Google Drive connector in the first place: it only ever exposes what has been
  explicitly shared with this one identity. This service account has no Domain-Wide Delegation, so its Drive access is scoped by sharing specific folders with its email address as
  Editor — a manual, one-time step per folder, not something Terraform or this Dockerfile can automate. An earlier design chained through AWS Workload Identity Federation impersonation instead of a static
  key, to avoid an unexpiring secret; that WIF plumbing is
  kept as a fallback but is no longer wired into `Dockerfile` or the `gws` wrapper script (`gws-agent.sh`). The
  credential-config JSON that fallback needs (`google-wif-cred-config.json`) is gitignored rather than committed —
  it names this GCP project's number and the `claude-code` service account's email, even though the file holds no
  credential itself — so reviving this fallback means
  regenerating that file locally first (with `gcloud iam workload-identity-pools create-cred-config`). It was
  dropped after an attempt to extend the WIF token's lifetime to 12 hours hit a
  hard wall: that requires the GCP org policy constraint `constraints/iam.allowServiceAccountCredentialLifetimeExtension`,
  and creating a new org policy of that kind turned out to be unavailable for this GCP
  project, independent of permissions. The trade-off this static key accepts
  instead: an unexpiring secret, versus one that self-expires with the AWS session.
- Claude Code's own Bash sandbox needs `cap_add: SYS_ADMIN` and `security_opt: seccomp:unconfined` in
  `compose.yml` for bubblewrap to build its namespaces inside the (unprivileged) container.
- `~/.claude` and `~/.claude.json` are mounted from the host; `~/.aws` is denied entirely by Claude Code's sandbox
  settings, for read and write alike.
