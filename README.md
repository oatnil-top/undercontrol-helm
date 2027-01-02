# UnDercontrol Helm Charts

Helm charts for deploying [UnDercontrol](https://udctl.com) on Kubernetes.

## Usage

### Add the Helm repository

```bash
helm repo add undercontrol https://oatnil-top.github.io/undercontrol-helm
helm repo update
```

### Install with default values (SQLite, ClusterIP)

```bash
helm install undercontrol undercontrol/undercontrol \
  --create-namespace --namespace undercontrol \
  --set backend.jwt.secret=change-me-to-a-random-string \
  --set backend.admin.email=admin@example.com \
  --set backend.admin.password=changeme \
  --set backend.licenseToken=<license token> \
  --set backend.licenseHostSecret=<license host secret>
kubectl -n undercontrol port-forward svc/undercontrol-frontend 3000:80
```

Then open http://localhost:3000 and log in with the admin account. A free Pro
trial license (token + host secret) is on https://udctl.com/self-hosting.
With a license set, `backend.admin.email` is required: a Pro/Max server does
not start without an admin account, so the chart refuses to render without it.

### Install with PostgreSQL

```bash
helm install undercontrol undercontrol/undercontrol \
  --set backend.jwt.secret=my-secret-key \
  --set backend.admin.email=admin@example.com \
  --set backend.admin.password=changeme \
  --set backend.licenseToken=<license token> \
  --set backend.licenseHostSecret=<license host secret> \
  --set backend.database.type=postgres \
  --set backend.database.postgres.host=my-postgres \
  --set backend.database.postgres.password=my-password
```

PostgreSQL needs a Pro or Max license.

With PostgreSQL you can run several backend replicas
(`--set backend.replicaCount=2`). Uploaded files are still on the volume, which
most clusters attach to one node only, so store them in S3 (`backend.s3.*`) as
well. Keep one replica if people connect Telegram: each replica would poll the
same bot. To carry live updates through Redis instead of between the replicas,
set `UD_EVENT_FANOUT=redis` and `UD_REDIS_URL` in `backend.extraEnv`.

### Connect Telegram or Slack

Bot tokens are stored encrypted, so the server needs a key before anyone can
connect a messenger. Generate it once and keep it:

```bash
openssl rand -hex 32     # save this value
helm upgrade undercontrol undercontrol/undercontrol --namespace undercontrol \
  --reuse-values --set backend.encryptionKey=<that value>
```

There is no default, and the chart does not generate one. Tokens stored with one
key cannot be read with another, so an upgrade that leaves the key out or changes
it is refused. (With `existingSecret`, or when you apply the output of
`helm template`, the chart cannot see the old key: keep `encryption-key` the same
yourself.) `backend.jwt.secret` must not change either: it encrypts the stored
storage and AI provider settings.

### Upgrade

```bash
helm repo update
helm upgrade undercontrol undercontrol/undercontrol --namespace undercontrol --reuse-values
```

The data volume is kept. `helm uninstall` deletes it.

### AI

Nothing to set here: add a provider in the app under AI Configuration. To ship a
shared key with the deployment instead, see `backend.extraEnv` in values.yaml.

### Install with NodePort access

```bash
helm install undercontrol undercontrol/undercontrol \
  --set backend.jwt.secret=my-secret-key \
  --set backend.service.type=NodePort \
  --set backend.service.nodePort=30880 \
  --set frontend.service.type=NodePort \
  --set frontend.service.nodePort=30800
```

## Configuration

See [values.yaml](charts/undercontrol/values.yaml) for the full list of configurable parameters.

| Parameter | Description | Default |
|-----------|-------------|---------|
| `backend.enabled` | Deploy backend | `true` |
| `backend.database.type` | `sqlite` or `postgres` | `sqlite` |
| `backend.jwt.secret` | JWT signing secret | `""` |
| `backend.licenseToken` | License token (`LICENSE_TOKEN`) | `""` |
| `backend.licenseHostSecret` | Host secret the token was issued for (`LICENSE_HOST_SECRET`) | `""` |
| `backend.admin.email` / `backend.admin.password` | Admin account created on first start | `""` |
| `backend.registrationEnabled` | Let others sign up | `false` |
| `backend.hostDomain` | Public URL: file links, `ud login` and share links (`HOST_DOMAIN`, `FRONTEND_URL`) | first ingress host, else `http://localhost:3000` |
| `backend.encryptionKey` | Encrypts messenger bot tokens (`UD_ENCRYPTION_KEY`). Set once, never change | `""` (messengers off) |
| `backend.replicaCount` | Backend replicas; above 1 needs PostgreSQL | `1` |
| `backend.extraEnv` | Any other server setting, see https://udctl.com/configuration | `[]` |
| `backend.s3.enabled` | Enable S3 storage | `false` |
| `backend.persistence.enabled` | Enable PVC for data. `false`: data is lost with the pod | `true` |
| `frontend.enabled` | Deploy frontend | `true` |
| `ingress.enabled` | Enable Ingress | `false` |

## Versioning

The chart version equals the UnDercontrol version it deploys, and the default
images are `docker.io/lintao0o0/undercontrol-backend` and
`docker.io/lintao0o0/undercontrol-vite-app` at that tag. The Release Charts
workflow runs hourly: when a newer release has both images on Docker Hub,
`scripts/follow-release.sh` bumps `Chart.yaml`, `scripts/install-test.sh` installs
the result in a throwaway cluster (upgrade from the last published chart, then a
fresh install), and only when that passes does the same job publish it. If it
fails, the run is red and that version is not published.
A change to the templates alone is published with the next UnDercontrol
release; to ship it sooner, run the workflow after the next release, or bump
`version` by hand.

## Development

```bash
# Lint
helm lint charts/undercontrol

# Install it for real, in a namespace of its own (needs local port 3000)
scripts/install-test.sh --context <kube context> --namespace ud-install-test

# Template render
helm template my-release charts/undercontrol

# Template with custom values
helm template my-release charts/undercontrol -f my-values.yaml
```
