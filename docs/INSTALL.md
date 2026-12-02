# Installation and upgrades

How to install the platform on a company's VM (journey A1 in [USER_JOURNEYS.md](USER_JOURNEYS.md)), connect it to the
company's GitHub organization, and upgrade it (A8). For a local development install, the README's "Getting started" is
enough (`deploy/install.sh`, local mode).

## 1. What gets installed

One Docker compose project (`plat`) on one VM: Postgres (one database per app), Caddy (the only entry point, HTTPS),
the control plane (API, MCP server, admin console), the shared Storage, Realtime and edge functions runtimes, a
connection pooler, Studio, and one GoTrue and one PostgREST container per app. Hosts, for a domain `<domain>`:

| Host | Serves |
|---|---|
| `api.<domain>` | MCP endpoint (`/mcp`) for Claude Code, CI deployment API (`/ci`) for GitHub Actions |
| `admin.<domain>` | Admin console (admins only) |
| `<domain>` | Studio (builders see their own apps) |
| `<app>.<domain>` | Each app: frontend, `/auth/v1`, `/rest/v1`, `/storage/v1`, `/realtime/v1`, `/functions/v1` |

Certificates are obtained by Caddy from Let's Encrypt **on demand**, the first time a host is visited, and only for
the hosts above that exist: Caddy asks the control plane before requesting a certificate (`ask` endpoint), so a random
name under the wildcard DNS record gets no certificate. No DNS API access is needed.

## 2. Prerequisites

**VM**

| | Minimum | Recommended (about 50 apps) |
|---|---|---|
| OS | Linux x86_64 or arm64 with Docker Engine 24+ and the compose plugin 2.20+ | |
| RAM | 8 GB | 16 GB |
| CPU | 4 vCPU | 8 vCPU |
| Disk | 40 GB free for Docker | 100 GB+ (databases, Storage files, backups on the VM) |

The installer also needs `git`, `curl` and `openssl`, and builds two images on the VM: Studio (Node.js 24 and pnpm on
the host; the Next.js build needs about 8 GB of RAM for two minutes, TECH_DEBT STU-9: on a smaller VM, build the image
elsewhere and `docker load` it as `plat/studio:dev`) and the patched Realtime image (downloads its sources from GitHub).

**Other services**

- A **DNS zone** where you can create a wildcard record and a record for the domain itself (section 3).
- An **SMTP relay** (company relay, Brevo, Scaleway TEM, SES...) for the apps' emails (sign-up confirmation, password
  reset, invitations) and the platform's own (welcome, backup failures, abandoned apps). Without SMTP, app sign-ups are
  confirmed without email and invitation links are returned to the builder (TECH_DEBT CP-16).
- An **S3-compatible bucket** for the backups (optional: without it, backups stay on the VM's `backups` volume, and you
  must copy them elsewhere).
- A **GitHub organization** (github.com, or GitHub Enterprise Server 3.5+ with Actions OIDC) holding the apps' repositories.
  The API must be reachable by the GitHub Actions runners: from the Internet for GitHub-hosted runners, or use
  self-hosted runners inside the company network.

The VM, the DNS record, the relay and the bucket are provisioned however the company likes: by hand, or with a
module under [`infra/`](../infra/README.md) (section 2b). Either way the installer takes their values from one env
file (section 5).

### 2b. Provisioning with OpenTofu (AWS module)

[`infra/aws/`](../infra/aws/README.md) creates everything of this section on AWS: the VM (Ubuntu 24.04 with Docker,
Elastic IP, 80/443 open, SSM Session Manager), the wildcard and apex records in Route 53, a private versioned S3 bucket with a
user limited to it, and Amazon SES as the relay (domain identity with DKIM, SMTP credentials); optionally, office
hours that stop the VM at night and on weekends to save cost (`office_hours`, the module's README). `tofu apply`, then
`infra/aws/remote-install.sh` runs section 5 on the VM through SSM, without a shell: the env file is handed to the VM
as an SSM parameter. The VM clones the company's platform repository (section 7) without credentials: the script
needs it public, or a deploy key placed on the VM first (the module's README). Otherwise, or for another provider,
`tofu output -raw env_file > infra.env` gives the same file for an install by hand. The SES
sandbox exit (one request to AWS) and the VM snapshots are not covered; see the module's README. For another cloud, write
`infra/<provider>/` with the same output, or the env file by hand ([`infra/README.md`](../infra/README.md)).

## 3. DNS

Use a dedicated domain or subdomain, for example `apps.example.com`, and create two records pointing to the VM's
public address, a wildcard and the domain itself:

```
*.apps.example.com.   300   IN   A   203.0.113.10
apps.example.com.     300   IN   A   203.0.113.10
```

The wildcard covers `api.`, `admin.` and every app; the second record serves Studio. If the zone has CAA records, allow
`letsencrypt.org`. The installer checks that `api.<domain>`, `admin.<domain>`, `<domain>` and a random name under the
domain resolve, and warns otherwise: a missing wildcard record breaks every app URL even when the platform hosts work.

## 4. Firewall

| Direction | Port | For |
|---|---|---|
| Inbound | 443/tcp | Everyone: browsers, Claude Code (MCP), GitHub Actions runners (deployments) |
| Inbound | 80/tcp | Redirect to HTTPS, and Let's Encrypt's HTTP challenge (must be reachable from the Internet with ACME) |
| Inbound | 22/tcp | Administration, from the company network only |
| Outbound | 443/tcp | Docker registries (images), GitHub (`token.actions.githubusercontent.com` for the OIDC keys, `raw.githubusercontent.com` for the Realtime build), npm registry (image builds, `npm:` imports of edge functions), Let's Encrypt, the S3 endpoint, the company IdP (SSO) |
| Outbound | SMTP port (587 or 465) | The SMTP relay |

Nothing else is published: Postgres and the Caddy admin API listen on the VM's loopback only (`127.0.0.1:54350` and
`127.0.0.1:2030`, TECH_DEBT RT-3). Behind a corporate proxy, see TECH_DEBT DEP-3 (`HTTPS_PROXY`,
`NODE_USE_ENV_PROXY=1`, the proxy's CA for the image builds and the edge runtime). Docker Hub's anonymous pull limit can
break the first install: log in (`docker login`) or configure a registry mirror (TECH_DEBT DEP-4).

## 5. Install

```bash
git clone <platform repository> /opt/platform && cd /opt/platform
deploy/install.sh --production --domain apps.example.com \
  --acme-email ops@example.com --admin-email alice.admin@example.com
```

Without the other options, the installer asks for the SMTP relay, the GitHub organization and the S3 bucket (empty
answers leave them unset; `--non-interactive` never asks). With a provisioned infrastructure (section 2b), give it the
env file; the GitHub organization and the emails are the only other values:

```bash
deploy/install.sh --production --env-file /root/infra.env \
  --acme-email ops@example.com --admin-email alice.admin@example.com \
  --github-org example --platform-repo platform --workflow-ref refs/heads/main
```

The file has `KEY=value` lines with the `deploy/.env` names (`PLATFORM_DOMAIN`, `SMTP_*`, `BACKUP_S3_*`, and if
you like `ACME_EMAIL`, `ADMIN_EMAIL`, `CI_ALLOWED_WORKFLOWS`); exporting the same variables works too. Precedence:
option, then environment, then the value already in `deploy/.env`, then the prompt. Everything can also be given as
options for an unattended install:

```bash
deploy/install.sh --production --non-interactive --domain apps.example.com \
  --acme-email ops@example.com --admin-email alice.admin@example.com \
  --smtp-host smtp.example.com --smtp-port 587 --smtp-user platform --smtp-password-file /root/smtp-password \
  --smtp-sender noreply@apps.example.com \
  --github-org example --platform-repo platform --workflow-ref refs/heads/main \
  --backup-s3-endpoint https://s3.eu-west-3.amazonaws.com --backup-s3-bucket example-platform-backups \
  --backup-s3-region eu-west-3 --backup-s3-access-key AKIA... --backup-s3-secret-file /root/s3-secret
```

| Option | Default | |
|---|---|---|
| `--domain` | required | apps on `<app>.<domain>`, `api.`, `admin.`, Studio on `<domain>` |
| `--acme-email` | none | Let's Encrypt account email (expiry notices) |
| `--acme-ca` | Let's Encrypt production | ACME directory, e.g. Let's Encrypt staging while testing |
| `--internal-tls` | off | Caddy's own CA instead of ACME: tests, or a private network whose clients trust that CA (`deploy/caddy-root.crt`) |
| `--admin-email` | required on the first run | the first admin account |
| `--smtp-*` | none | the platform SMTP (section 8) |
| `--github-org`, `--platform-repo`, `--workflow-ref` | none, `platform`, `refs/heads/main` | sets `CI_ALLOWED_WORKFLOWS` to `<org>/<repo>/.github/workflows/deploy.yml@<ref>` |
| `--ci-allowed-workflows` | none | the full value instead (comma-separated) |
| `--oidc-issuer` | `https://token.actions.githubusercontent.com` | GitHub Enterprise Server: `https://<host>/_services/token` |
| `--backup-s3-*` | none | the backups bucket (section 9) |
| `--skip-checks` | | skips the prerequisites check |

What it does:

1. checks the prerequisites (Docker and compose versions, RAM, disk, ports 80 and 443 free, DNS records) and asks
   before going on when something is missing;
2. generates the secrets (database passwords, `PLATFORM_MASTER_KEY`, tokens) into `deploy/.env` (mode 600), once;
3. writes the production settings into `deploy/.env`: `PLATFORM_MODE=production`, `PLATFORM_DOMAIN`,
   `PUBLIC_SCHEME=https`, `TLS_MODE=acme` (or `internal`), `DIRECT_DEPLOY=admins` (builders publish through CI only,
   admins directly as an audited exception), and none of the local test services or flags (no Mailpit, mock IdP or
   test S3 store, no `ALLOW_TEST_OIDC_JWKS`);
4. builds the Studio and Realtime images, starts the stack, initialises the cluster;
5. creates the first admin with a generated password and a PAT, saved in `deploy/.env.local` (mode 600);
6. checks `https://api.<domain>/health` through Caddy from the VM, which also obtains the first certificate.

Re-running `deploy/install.sh` (no option needed: the values are kept in `deploy/.env`) applies a change made in
`deploy/.env` or a code update; options given again replace the stored values. Settings can also be changed at runtime
with the CLI (`docker exec plat-control-plane node src/cli.ts set-setting <key> <value>`, see the control plane
README, "Settings"): a database setting overrides the environment.

## 6. First login

1. Read the admin's credentials: `cat deploy/.env.local` (`PLATFORM_ADMIN_EMAIL`, `PLATFORM_ADMIN_PASSWORD`,
   `PLATFORM_TOKEN`).
2. Sign in to `https://admin.<domain>`. On the Users screen, give yourself a new password, then delete
   `PLATFORM_ADMIN_PASSWORD` from `deploy/.env.local`. Keep the PAT for your own Claude Code (admin deployments) or
   revoke it on the Tokens screen.
3. Optionally configure the company SSO (SSO screen, OpenID Connect): builders then sign in to Studio with it.
4. Create the builders' accounts (Users), once Claude Code on the web is set up ([§7](#claude-code-on-the-web),
   step 4): the admin console refuses them before. They need no token: Claude Code signs them in through the browser,
   on the platform's login page (password or company SSO). With SMTP, each new account gets a welcome email with the
   steps of this platform's claude.ai setup. PATs (Tokens: the value is shown once) are for admins, scripts and tests.
5. The dashboard shows the platform version, the apps, the backups and the security linter's alerts.

## 7. GitHub organization

Deployments go through the company's GitHub Actions (ARCHITECTURE §5.1 and §6.2). In the organization:

1. **Create the company's platform repository**, a copy of this whole repository inside the organization (for
   example `example/platform`, internal or private). Builders install the Claude Code plugin from it, and app
   repositories call its reusable deploy workflow. Do not fork: a fork of a public repository cannot be made
   internal. Instead, create the repository empty on GitHub, then push your local clone of this repository to it,
   keeping the original as the `upstream` remote for upgrades:

   ```bash
   git remote rename origin upstream
   git remote add origin git@github.com:example/platform.git
   git push -u origin main
   ```

   Nothing needs to be changed in the copy, and it can be private or internal: builders do not install the plugin
   from it, the platform serves it (step 7). The reusable workflow (`.github/workflows/deploy.yml`) is `workflow_call` only, so it never runs on
   the repository itself, and it runs the `platform-deploy` action of its own repository at the running commit
   (`uses: $/plugin/deploy-cli`), whatever the organization is called. At every platform upgrade:
   `git pull upstream main && git push`.
2. **Add the company checks** to the workflow's `company-checks` job (dependency audit, secret scanning, SAST: the
   checks the company already runs). This is what every deployment goes through.
3. **Open the repository's Actions access** to the organization: Settings > Actions > General > Access, "Accessible
   from repositories in the organization", so that app repositories can call the reusable workflow.
4. **Allow the workflow on the platform**: `CI_ALLOWED_WORKFLOWS=<org>/platform/.github/workflows/deploy.yml@refs/heads/main`
   (installer option `--github-org`). Pin a branch or a tag the security team controls: the platform accepts a
   deployment only from that exact `job_workflow_ref`, which proves that the company checks ran.
5. **Set the organization variable** `PLATFORM_URL=https://api.<domain>` (Settings > Secrets and variables > Actions >
   Variables), for app repositories set up by an older `deploy` skill: the caller workflow it writes now names the
   platform's URL itself (`platform-url`). It is also the OIDC audience the platform expects.
6. **Branch protection** (optional): every push to an app's default branch deploys, and the `deploy` skill does not
   protect the branches it creates. To require pull requests and reviews before a deployment, use organization
   rulesets on the default branch of every repository; the skill then opens a PR instead of pushing.
7. **Builders** use either:
   - Claude Code on the web (below). Nothing to install. The usual choice for non-developers.
   - Claude Code on their computer. They need Node.js 22.18+ and the GitHub CLI logged in. They install the plugin
     with the command from their welcome email:
     `claude plugin install platform --marketplace https://api.<domain>/plugin/marketplace.json`. Nothing to
     configure. At first use, they sign in (`/mcp`, then Authenticate).

   Admins can skip the browser sign-in with a personal access token (PAT):
   - The installer saves the first admin's PAT in `deploy/.env.local` (`PLATFORM_TOKEN`).
   - Export it as `PLATFORM_TOKEN` before starting Claude Code.
   - Details: [plugin/README.md](../plugin/README.md).

### Claude Code on the web

Builders build, try and deploy apps from [claude.ai/code](https://claude.ai/code). They install nothing
(USER_JOURNEYS B1).

**Prerequisites**

- claude.ai seats that include Claude Code.
- The platform is reachable from the Internet. claude.ai calls it from `160.79.104.0/21`.
- Each builder has a GitHub account.
- Builders can create repositories in the GitHub organization. A session cannot: at an app's first deployment, the
  builder creates it from a prefilled link.
- The Claude GitHub App can push to these repositories. If the organization restricts GitHub Apps, an owner approves
  each request, or installs the app once.

**Team or Enterprise setup**

Done once, by the platform admin. Steps 2 and 3 need the Owner role in claude.ai. If the admin is not an Owner, an
Owner does them.

1. **On the platform host**: create the connector's OAuth client. On the AWS module's VM, open a session first
   ([infra/aws/README.md](../infra/aws/README.md#updating-the-platform), step 1).

   ```bash
   docker exec plat-control-plane node src/cli.ts claude-connector
   ```

   - It prints a client ID and a secret.
   - The secret is shown only once.
2. **In claude.ai**: add the connector. In Organization settings > Connectors, add a custom connector:
   - Name: `Platform`
   - URL: `https://api.<domain>/mcp`
   - Advanced settings (or "Use your own OAuth client"): the client ID and secret.
3. **In claude.ai**: create the environment. In Organization settings > Claude Code, create a shared cloud environment:
   - Name: `Platform`
   - Network access: Custom. Keep the default list. Add `api.<domain>` and `*.<domain>`.
   - Setup script: `curl -fsSL https://api.<domain>/plugin/cloud-setup.sh | bash`
   - No variable, no secret.
4. **On the platform host**: turn on the platform's links to Claude Code on the web.

   ```bash
   docker exec plat-control-plane node src/cli.ts set-setting claude_web_environment Platform
   ```

   - The value is the environment's name from step 3.
   - The welcome email then links to a first session, and `get_app` to a session on each deployed app.
   - These links open the session in that environment.
   - Without this setting, the platform shows no such link, and the admin console refuses to create app builders.
   - Local installs set it (`CLAUDE_WEB_ENVIRONMENT=Platform` in `deploy/.env`), so that the e2e suites can create
     builders.
5. **Each builder**, once: Customize > Connectors > Platform > Connect. Then sign in to the platform and accept.

**Pro or Max setup**

- The admin does step 4 only.
- Each builder opens the Connect Claude page, `https://<domain>/_platform/claude`. Their welcome email links to it.
- The page gives them their own connector client.
- It guides them through steps 2, 3 and 5 in their own account.

The platform tells the two setups apart by the organization's connector client (step 1). With it, the welcome email
and the Connect Claude page give the Team or Enterprise steps; without it, the Pro or Max ones (TECH_DEBT PLG-11).

**Good to know**

- The setup script installs the plugin, the Supabase CLI and `frpc`, the preview tunnel's client (ARCHITECTURE §3.10).
- It also writes `~/.claude/CLAUDE.md`: Claude talks to builders in plain language, and builds every app for the
  platform. The session still shows the commands and file changes Claude makes (TECH_DEBT PLG-12).
- claude.ai caches the setup for about a week. Edit the environment to apply a platform upgrade at once.
- Only the platform's connector clients can sign in through claude.ai. Their codes are useless without the secret.
- claude.ai stores the builders' refresh tokens (TECH_DEBT).
- To replace the secret, run `claude-connector --new-secret`. The old secret stops working.
- claude.ai cannot update a connector's secret. Remove the connector in claude.ai and add it again. Builders then
  connect again.

GitHub Enterprise Server: install with `--oidc-issuer https://<host>/_services/token`; the control plane must reach
that host. The `$/` action reference is not available there: in the copy, replace `uses: $/plugin/deploy-cli` with
`uses: <org>/platform/plugin/deploy-cli@<ref>`, the ref of step 4.

## 8. Email (SMTP)

The installer writes `SMTP_HOST`, `SMTP_PORT`, `SMTP_USER`, `SMTP_PASSWORD`, `SMTP_SENDER_EMAIL` into `deploy/.env`.
Every app's GoTrue sends through it (sender: the app's name and the platform's address; a builder can change the
address within the same domain), and the platform sends its own emails. Any relay that accepts every address of the
sender domain does (company relay, Brevo, Scaleway TEM, Amazon SES as set up by `infra/aws`...); set SPF, DKIM and
DMARC for it on that domain. To change it later: `deploy/install.sh --smtp-host ...`, or the `smtp_*` settings with the CLI
(each running app's GoTrue is then recreated, without downtime). Details: control plane README, "Email".

## 9. Backups, S3 and the master key

- Every app is backed up daily at `BACKUP_HOUR` (02:00 by default) in `BACKUP_TIMEZONE` (UTC by default): database
  dump, Storage files, live frontend and functions, and the app's keys and function secrets encrypted with
  `PLATFORM_MASTER_KEY`. Retention: 7 daily, 4 weekly, manual backups 30 days, final backups of deleted apps 90 days.
  Failures show on the dashboard and are emailed to the admins. Restores: admin console (app page, Backups) or CLI
  `restore-app` (control plane README, "Backups").
- **Use an S3 bucket** in another location than the VM (`--backup-s3-*`): give the platform a key limited to that
  bucket, and turn on the bucket's server-side encryption and versioning or object lock if available. Backups are not
  encrypted client-side (TECH_DEBT CP-19).
- **Keep a copy of `deploy/.env` outside the VM** (password manager, vault), and update it if you change it.
  `PLATFORM_MASTER_KEY` decrypts the apps' keys and secrets, in the platform database and in every backup: without it,
  a restored app gets new keys (its deployed frontend breaks) and loses its function secrets (TECH_DEBT CP-22). The
  other secrets of `deploy/.env` (database password...) are needed to restart the stack as it was.
- The platform's own database (accounts, apps, releases, settings) is dumped by `deploy/upgrade.sh` before each
  upgrade; for a daily copy, schedule `docker exec plat-db pg_dump -Fc -U supabase_admin platform` on the VM.

## 10. Hardening checklist

- [ ] Only ports 80 and 443 open to the Internet (22 from the company network); `ss -ltn` shows Postgres and the Caddy
      admin API on 127.0.0.1 only.
- [ ] `deploy/.env` and `deploy/.env.local` are mode 600, owned by root, and copied to a vault (section 9);
      `PLATFORM_ADMIN_PASSWORD` removed from `deploy/.env.local` after the first login.
- [ ] `docker exec plat-control-plane node src/cli.ts settings`: `directDeploy` is `admins`, `oidcJwks` is null,
      `ciAllowedWorkflows` pins a ref, the SMTP and backups are as expected.
- [ ] `deploy/.env` has no `ALLOW_TEST_OIDC_JWKS`, `SSO_TEST_*` or `COMPOSE_PROFILES` (the installer removes them).
- [ ] Backups go to S3 and a restore was tried once (Backups screen, on a test app).
- [ ] The admin accounts use the company SSO or strong passwords; the SSO screen's "password sign-in for admins only"
      is on once SSO works (break-glass).
- [ ] The VM's Docker socket is only reachable by root (the control plane mounts it, TECH_DEBT SEC-2).
- [ ] Unattended OS security updates, and Docker Engine updates, are scheduled.
- [ ] The dashboard is checked regularly (failed backups, apps in error, ERROR lints); the admins receive the
      platform's emails.
- [ ] Known limitations reviewed: TECH_DEBT SEC-1 (edge functions share the internal network), SEC-4, SEC-9 (no key
      rotation).

## 11. Upgrading (A8)

From the new version's checkout (`git pull` or `git checkout <tag>` in the platform directory; on a VM provisioned
by the AWS module, see [infra/aws/README.md](../infra/aws/README.md#updating-the-platform)):

```bash
deploy/upgrade.sh            # asks for confirmation; --yes for unattended runs
```

It takes a pre-upgrade backup of every app and dumps the platform's own databases, tags the current control plane,
Studio and Realtime images `rollback-<timestamp>`, builds or pulls the new images (Studio is rebuilt when
`apps/studio` changed, Realtime when its pinned version changed), restarts the changed services with `docker compose up`
(the control plane runs its idempotent schema migrations at start: `packages/sql/platform.sql` and the template's,
then `syncAll`), recycles each app's GoTrue and PostgREST one app at a time, re-applies Studio's policies on
`auth.users` and Storage's tenant migrations, runs `realtime-migrate --all` when Realtime changed, runs the security
linter on every app, and verifies the result (`verify`: shared services, each app's containers, GoTrue, PostgREST,
routes and Storage tenant). The log, the reports and the rollback instructions are written to
`deploy/upgrades/<timestamp>/` (`ROLLBACK.md`).

**Downtime.** An app's GoTrue or PostgREST container is replaced without downtime: the new container starts next to the
old one with the same network alias, the old one is stopped only once the new one answers its readiness check, and
Caddy connects to whichever answers (a container that never gets ready is removed, the old one keeps serving). The
control plane itself restarts in a few seconds (MCP, CI API, admin console and Studio sign-in unavailable meanwhile;
the apps keep serving). A new Postgres image restarts the database (every app down for its restart: the script refuses
it without `--allow-db-restart`; a major Postgres upgrade is not supported by the script). A new Caddy image restarts
Caddy (a few seconds for everyone); a new Realtime image reconnects the realtime clients.

Measured: no failed app request during an upgrade, about 2.5 s without the API (see
[Measured downtime](#measured-downtime)).

**Rollback.** Follow `deploy/upgrades/<timestamp>/ROLLBACK.md`: previous checkout, `docker tag` of the
`rollback-<timestamp>` images, `docker compose up -d --no-build`, `recycle-apps`; the platform database dump and the
apps' pre-upgrade backups are there if data must go back too.

The running version is recorded in the platform database at every start (`platform_versions`: the `VERSION` file
and the images of every platform container) and shown on the admin dashboard; `docker exec plat-control-plane node
src/cli.ts version` prints it.

### Measured downtime

On the development VM (Linux, Docker 29, 15 GB RAM), production mode with Caddy's internal CA and a fake domain in
`/etc/hosts`, two apps (`todo-app`, `notes-app`). A client per app and endpoint sent a request every 50 ms, over HTTPS
through Caddy, to `/auth/v1/health` (GoTrue), `/rest/v1/` (PostgREST) and `/` (static frontend); a request failed on
a 5xx, a network error or no answer within 3 s. Upgrade simulated by bumping `VERSION` (control plane image rebuilt
and restarted) with `--force-recycle` (each app's GoTrue and PostgREST recreated even though unchanged).

| Scenario | App requests | Failed | Longest outage per app | API (`api.<domain>`) |
|---|---|---|---|---|
| `upgrade.sh --yes --force-recycle`, 0.7.0 -> 0.7.1 (26 s in all, recycle 1.6 to 1.9 s per app) | ~27,000 | 0 | 0 ms | — |
| Same, second run, API also probed | ~10,800 | 1 (`notes-app` `/rest/v1/`, HTTP 502) | 66 ms | 26 failed, 2.4 s (control plane restart) |
| Rollback (previous control plane image, `up -d --no-build`, `recycle-apps`) | ~6,700 | 0 | 0 ms | 2 failed, 3.1 s |
| 5 x `recycle-apps --force` (10 replacements per app) after Caddy retries were added to the GoTrue and PostgREST upstreams | ~6,600 | 0 | 0 ms | — |

The one failed request of the second run hit an old PostgREST container on a pooled connection while it stopped;
Caddy now retries such requests on the new container (`load_balancing.retries` on the app upstreams), and no request
failed afterwards. Not measured: a real version change of GoTrue, PostgREST or Storage (their new migrations run at the
new container's start, before the switch), a Caddy or Postgres image change (both restart: a few seconds for every
app), and more than two apps (the recycle is sequential: about 2 s per app).

## 12. Switching a local install to production

`deploy/install.sh --production --domain ...` on an existing local install keeps its data and secrets, removes the
test services and flags and switches to HTTPS; `deploy/install.sh --local` switches back. A production platform should
still start from a fresh VM: local installs have test accounts (`--seed`) and `DIRECT_DEPLOY=everyone` releases in
their history.
