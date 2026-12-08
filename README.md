# certclm-install

One-command installer for the [CertCLM](https://certclm.com) certificate lifecycle
control plane. CertCLM is commercial software distributed as a private container
image; this repository hosts only the installer, so customers can fetch it
anonymously:

```bash
curl -fsSL https://raw.githubusercontent.com/dongsuo/certclm-install/main/install.sh | bash
```

## What it does

1. Checks prerequisites (Linux x86_64/arm64, Docker + compose plugin — offers
   to install Docker when missing).
2. Prompts for the **deploy token** from your delivery email (username + token).
3. Logs in to the container registry (token passed via stdin — never appears
   in process lists or shell history).
4. Generates `CERTCLM_MASTER_KEY` and the initial admin password, writes
   `/opt/certclm/docker-compose.yml` and `/opt/certclm/.env` (mode 0600).
5. Pulls the image, starts the container, waits for the health check.
6. Prints the console URL and initial admin password.

If a `license.sig` file is present in the directory you run the installer from,
it is mounted into the container automatically. Without one the server starts
a 30-day trial.

## Upgrading

Re-run the same command. Existing secrets in `.env` are reused — never
regenerated — and the new image is pulled and started.

## Configuration variables

| Variable | Default | Meaning |
|---|---|---|
| `CERTCLM_DEPLOY_TOKEN_USER` | — (prompted) | registry deploy-token username |
| `CERTCLM_DEPLOY_TOKEN` | — (prompted) | registry deploy-token value |
| `CERTCLM_IMAGE` | `registry.gitlab.com/xxf/certclm/certclm:latest` | pinned image reference from your delivery |
| `CERTCLM_DIR` | `/opt/certclm` | install directory |
| `CERTCLM_PORT` | `8090` | host port for the console |
| `CERTCLM_LICENSE` | `./license.sig` if present | path to the signed license file |
| `CERTCLM_ADMIN_PASSWORD` | generated once | initial admin password |
| `CERTCLM_MASTER_KEY` | generated once | 64-hex secret encrypting stored credentials |
| `CERTCLM_INSTALL_DOCKER` | — | set to `1` to auto-install Docker without asking |
| `CERTCLM_NONINTERACTIVE` | — | set to `1` to fail instead of prompting |

Non-interactive example — note the variables belong on the `bash` side of the
pipe; a prefix before `curl` would apply to curl only:

```bash
curl -fsSL https://raw.githubusercontent.com/dongsuo/certclm-install/main/install.sh | \
  CERTCLM_DEPLOY_TOKEN_USER=customer-acme \
  CERTCLM_DEPLOY_TOKEN=gldt-xxxx \
  CERTCLM_IMAGE=registry.gitlab.com/xxf/certclm/certclm:v0.2.0 \
  CERTCLM_NONINTERACTIVE=1 \
  bash
```

## License renewal

Overwrite `/opt/certclm/license.sig` **in place** — the server hot-reloads it:

```bash
cat license.sig.new | sudo tee /opt/certclm/license.sig > /dev/null
```

Do **not** `mv` a file over it: Docker single-file bind mounts keep pointing at
the old inode and the container would keep seeing the previous license.

## Security notes

- `/opt/certclm/.env` (mode 0600) holds `CERTCLM_MASTER_KEY`, which encrypts
  stored credentials at rest. Back it up — losing it makes stored secrets
  unrecoverable.
- The registry token never appears in process arguments or shell history
  (`docker login --password-stdin`).
- The script requires root or sudo; it writes nothing outside `CERTCLM_DIR`
  except Docker's own state.
