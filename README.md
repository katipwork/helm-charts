# katipwork Helm charts

Charts are OCI artifacts in GitHub's container registry, beside the images they run. There is no index to add: name the chart and its version.

```sh
helm show values oci://ghcr.io/katipwork/charts/auth-engine --version 0.1.1
helm install auth-engine oci://ghcr.io/katipwork/charts/auth-engine --version 0.1.1 -f values.yaml
```

| Chart | What it runs |
|---|---|
| [`auth-engine`](charts/auth-engine) | auth-engine: a multi-tenant authentication service and OAuth2/OpenID Connect provider. Needs PostgreSQL 16 or newer, which it does not run. |

A chart is published to `oci://ghcr.io/katipwork/charts/<chart>` when a new `version` in its `Chart.yaml` reaches `main`, after every chart has passed `helm lint`, its unit tests ([helm-unittest](https://github.com/helm-unittest/helm-unittest), in `tests/`) and a check of what it renders against the Kubernetes schemas ([kubeconform](https://github.com/yannh/kubeconform)). A published version is never replaced.

## auth-engine

The image `ghcr.io/katipwork/auth-engine` is private: give the chart an `imagePullSecrets` entry that can pull from `ghcr.io`. A release of auth-engine sets the chart's `appVersion` to the image it made and moves the chart's patch version on; the chart's own version is not the image's.

It runs `auth-engine migrate` in a Job before the pods change: an Argo CD `PreSync` hook, and a Helm `pre-install,pre-upgrade` hook. A migration that fails stops the sync and leaves the running pods as they are. It makes up no secret: name a Secret you keep (with SOPS, Sealed Secrets, External Secrets, ...) holding `DATABASE_URL`, `MASTER_KEYS`, `INSTANCE_CREDENTIAL` and, if you set the system SMTP Sender, `SYSTEM_SMTP_PASSWORD`. Two values have no default, and the chart refuses to render without them: `config.publicURL` and `config.trustedProxies` (the networks your ingress controller's pods or load balancer connect from).

Argo CD reads an OCI chart from a repository it has been told is OCI (no credentials are needed for a public chart):

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: katipwork-charts
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: repository
stringData:
  type: helm
  enableOCI: "true"
  url: ghcr.io/katipwork/charts
```

and an Application that keeps its values in the same GitOps repository:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: auth-engine
  namespace: argocd
spec:
  project: default
  sources:
    - repoURL: ghcr.io/katipwork/charts   # no oci:// here
      chart: auth-engine
      targetRevision: 0.1.3
      helm:
        valueFiles:
          - $values/auth-engine/values.yaml
    - repoURL: https://github.com/example/gitops.git
      targetRevision: HEAD
      ref: values
  destination:
    server: https://kubernetes.default.svc
    namespace: auth
  syncPolicy:
    automated: {prune: true, selfHeal: true}
    # Try a failed sync again with the newest commit, not the one that failed.
    retry: {limit: 5, refresh: true}
```

```yaml
# auth-engine/values.yaml
imagePullSecrets: [{name: ghcr-pull}]
secret:
  existingSecret: auth-engine
config:
  publicURL: https://auth.example.com
  trustedProxies: ["10.42.0.0/16"]
ingress:
  enabled: true
  className: traefik
  hosts: [{host: auth.example.com, paths: [{path: /, pathType: Prefix}]}]
  tls: [{secretName: auth-example-com-tls, hosts: [auth.example.com]}]
```

**The internet need not reach the Admin and the Management API.** `publicListener.enabled: true` opens a second listener that answers `404` for both, with a Service of its own, `<release>-auth-engine-public` (`auth-engine-public` for a release named `auth-engine`). That Service is the one for the internet: the chart's Ingress then leads to it, and `config.publicURL` has to be an address that arrives there. It is off by default. Read [The public listener](charts/auth-engine/README.md#the-public-listener-publiclistener) before turning it on for an install that runs already.

**Tenants can be declared in the values** (`tenants.file`, or a ConfigMap of your own), and the chart then runs `auth-engine apply` in a Job after `migrate` and before the pods change. See [Declaring Tenants](charts/auth-engine/README.md), which also says what an uninstall leaves behind, and which changes Argo CD syncs by itself: with automated sync, a change of `tenants.file` starts a sync and restarts no pod, while a change of the content of your own ConfigMap or of a Secret the file reads from needs a sync by hand. Keys and OAuth2 Clients are made through the API, not declared.

Everything else is in [`charts/auth-engine/values.yaml`](charts/auth-engine/values.yaml). **Upgrades roll with no downtime**, because each migration of auth-engine leaves the previous release working; a release that cannot says "needs Recreate" in its notes, and that upgrade is made with `strategy.type: Recreate`. **An upgrade that has migrated cannot be rolled back**: the previous release refuses the newer schema, and a bad release is fixed by the next one. A change of the Secret does not restart the pods: restart them yourself.
