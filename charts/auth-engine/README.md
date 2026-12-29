# auth-engine

What the chart runs, its required values and an Argo CD example are in the [repository's README](https://github.com/katipwork/helm-charts#auth-engine); every value is in [`values.yaml`](values.yaml). This page is about [the public listener](#the-public-listener-publiclistener), [a Tenant's own address](#a-tenants-own-address-public_url) and [declaring Tenants in a file](#declaring-tenants-tenants).

## The public listener: `publicListener.*`

The service's own listener serves the whole API, the Admin and the Management API included. `publicListener.enabled: true` opens a second one, for the internet: it serves the User API, the OAuth2 provider with its discovery document and JWKS, the callback of the Sign-in Providers, the forms of Browser Flows and `GET /v1/health`, and answers `404` for the Admin and the Management API. **It needs auth-engine 0.5.0 or newer**: an older `image.tag` ignores the setting and opens no such port.

| Value | Default | What it is |
|---|---|---|
| `publicListener.enabled` | `false` | Opens the listener (`AUTH_ENGINE_PUBLIC_LISTEN_ADDR`) on a container port named `public`. |
| `publicListener.port` | `8081` | That port. It may not be `8080` or `metrics.port` (`9090` while metrics are off). |
| `publicListener.service.type`, `.port`, `.annotations` | `ClusterIP`, `80`, `{}` | The listener's own Service, `<release>-auth-engine-public`, which has this port alone. |

(`<release>-auth-engine` stands for the chart's full name here, which is the release's name alone when that holds `auth-engine`. A long name is cut so that `-public` fits.)

**The Service for the internet is `<release>-auth-engine-public`**, and `config.publicURL` has to be an address that arrives there, as does [a Tenant's own `public_url`](#a-tenants-own-address-public_url). The chart's Ingress, every host and path of it, leads to it. Without an Ingress, lead your gateway to it, or make it `type: LoadBalancer`. The Service `<release>-auth-engine` goes on serving everything, so keep `service.type` one that stays inside the cluster. The probes and the metrics stay where they are.

Before you turn it on for an install that runs already:

- **With the chart's Ingress, a backend outside the cluster that used the Admin or the Management API through it gets `404` from then on**, and so do you at `config.publicURL`. Give such a backend another way in to `<release>-auth-engine` first. For a call by hand, forward a port:

  ```sh
  kubectl -n auth port-forward svc/auth-engine 8080:80
  curl -sS http://127.0.0.1:8080/v1/management/tenants -H "Authorization: Bearer $INSTANCE_CREDENTIAL"
  ```

- The pods that run already have no port `public`. The Ingress moves as the Deployment starts to roll, so requests through it can fail until the first new pod is Ready.
- A NetworkPolicy that lets your proxy reach the pods has to allow `publicListener.port` too.
- **Take `AUTH_ENGINE_PUBLIC_LISTEN_ADDR` out of `extraEnv`** if you set it there, or the container has it twice. Server-side apply, which Helm 4 uses for a new install, refuses such a Deployment. Where it is accepted, the entry of `extraEnv` can hide the chart's, and with another port the public Service then leads to nothing. One from `extraEnvFrom` is overridden by the chart's. With `publicListener.enabled` off, a variable set by hand opens the listener as before, but the chart adds no port or Service for it and its Ingress stays on the whole API.

## A Tenant's own address: `public_url`

A Tenant's OAuth2 issuer and the callback of its Sign-in Providers are built from `config.publicURL`. **From auth-engine 0.8.0** a Tenant may set an address of its own, `public_url`, in its configuration: through the API, or under `configuration` in [`tenants.file`](#declaring-tenants-tenants). One setting moves both. With `public_url: https://ops.example.com`:

- the callback is `https://ops.example.com/v1/social-sign-ins/callback`,
- the issuer is `https://ops.example.com/v1/tenants/<tenant id>`.

A Tenant without it uses `config.publicURL`. A Tenant with it can use Sign-in Providers and the OAuth2 provider also where `config.publicURL` is `""`.

`/v1/` of that host has to arrive at auth-engine. Either give the chart's Ingress a host with the path `/v1/`, covered by its TLS, or lead your own gateway to the Service of the public listener, where that is on. The chart does not add the host by itself. While the public listener is off, `/v1/` includes the Admin and the Management API.

These values show the end state. Do not apply them all in one step:

```yaml
config:
  publicURL: https://auth.example.com
ingress:
  enabled: true
  className: traefik
  hosts:
    - host: auth.example.com
      paths: [{path: /, pathType: Prefix}]
    - host: ops.example.com
      paths: [{path: /v1/, pathType: Prefix}]
  tls:
    - secretName: auth-example-com-tls
      hosts: [auth.example.com]
    - secretName: ops-example-com-tls
      hosts: [ops.example.com]
tenants:
  file:
    tenants:
      - handle: ops
        name: Ops
        configuration:
          public_url: https://ops.example.com
```

1. **Upgrade to 0.8.0 or newer, and wait until every pod runs it.** Do not add `public_url` to `tenants.file` in the commit that upgrades. `apply` runs before the pods change: pods of an older release do not know the setting and go on answering with `config.publicURL`, and an older `apply` refuses the unknown field.
2. **Lead the host to auth-engine**, and register its callback at each of the Tenant's Sign-in Providers.
3. **Then set `public_url`**, in a later commit. `apply` also runs before the Ingress changes, so a host added in the same commit does not arrive yet.
4. **Give each OAuth2 application of the Tenant the new issuer.**

A later change of `public_url`, or taking it away, moves the callback and the issuer again. Prepare it the same way: register the new callback first, and give each application the new issuer after.

## Declaring Tenants: `tenants.*`

`auth-engine apply` reads a file that declares Tenants and makes the database match it. Given such a file, the chart runs it in a Job, `<release>-auth-engine-apply`, after the Job of `migrate` and before the pods change: an Argo CD `PreSync` hook of wave `1`, and a Helm `pre-install,pre-upgrade` hook of weight `1`. **An `apply` that fails stops the sync**, and the pods that were running stay as they are. It changes all of what the file declares or nothing; `kubectl logs job/<release>-auth-engine-apply` says why it failed.

(`<release>-auth-engine` stands for the chart's full name here, which is the release's name alone when that holds `auth-engine`.)

**It needs auth-engine 0.2.0 or newer.** 0.2.0 also took keys and OAuth2 Clients in the file, which newer ones refuse and this chart gives it no right to write: see [Coming from chart 0.1.2](#coming-from-chart-012).

| Value | What it is |
|---|---|
| `tenants.file` | The file, as `auth-engine apply` reads it. The chart puts it into a ConfigMap under the key `tenants.yaml`, and never treats it as a template, so `{{code}}` stays `{{code}}`. |
| `tenants.existingConfigMap` | The name of a ConfigMap made outside the chart that holds the file under the key `tenants.yaml`. When set, `tenants.file` is ignored. |
| `tenants.envFrom` | `envFrom` entries for the variables the file names with `{env: NAME}`. They reach the Job alone, never the pods of the service. |
| `tenants.backoffLimit`, `tenants.activeDeadlineSeconds`, `tenants.resources`, `tenants.podAnnotations` | As the values of the same names under `migration`. |

The Job runs when `existingConfigMap` is set or `file` is not empty, whether or not `migration.enabled` is on. Besides `tenants.envFrom` it gets the database URL and the Master Keys from the chart's Secret, and `config.publicURL`; `extraEnv` and `extraEnvFrom` do not reach it.

## A complete example

A Secret with the password the file names, which you make as you make your other Secrets (SOPS, Sealed Secrets, External Secrets, ...):

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: auth-engine-tenants
  namespace: auth
stringData:
  SHOP_SMTP_PASSWORD: change-me
```

The chart's values:

```yaml
tenants:
  envFrom:
    - secretRef:
        name: auth-engine-tenants
  file:
    tenants:
      - handle: shop
        name: Shop
        configuration:
          verification_link_url: https://shop.example/verify
          smtp:
            host: smtp.example.com
            port: 587
            username: mailer
            password: {env: SHOP_SMTP_PASSWORD}
            from_address: no-reply@shop.example
            tls_mode: starttls
```

## Keys and OAuth2 Clients

The file holds configuration. Keys and OAuth2 Clients are made through auth-engine's API, once each, and their values are shown that once. Keep a Secret Key or a `client_secret` as you keep your other secrets: a Secret in your GitOps repository (encrypted with SOPS or Sealed Secrets), or one that External Secrets makes. Argo CD then shows it like any other resource, and puts it back with the same value when somebody deletes it.

With [the public listener](#the-public-listener-publiclistener) on, `https://auth.example.com` answers `404` to these: forward a port as above and call `http://127.0.0.1:8080` instead.

```sh
# The Tenant's id, by its handle.
curl -sS https://auth.example.com/v1/management/tenants \
  -H "Authorization: Bearer $INSTANCE_CREDENTIAL" | jq -r '.tenants[] | select(.handle == "shop") | .id'

curl -sS -X POST "https://auth.example.com/v1/management/tenants/$TENANT_ID/keys" \
  -H "Authorization: Bearer $INSTANCE_CREDENTIAL" -H 'Content-Type: application/json' \
  -d '{"kind":"secret","name":"backend"}'
```

## What the file says

- **`handle`** names the Tenant for good: 1 to 63 lower-case letters, digits and hyphens, beginning with a letter and not ending with a hyphen. `name` may change.
- **`configuration`** holds the fields of the API's `PATCH .../configuration`, under the same names and rules. A field you leave out is set to what a new Tenant has. A key with no value (`smtp:`) is refused. Before you add, change or remove `public_url`, read [A Tenant's own address](#a-tenants-own-address-public_url).
- **Beside `configuration`, a Tenant may have** `sign_in_providers` (a map from the provider's name to the fields of the API's `PUT .../sign-in-providers/{name}`), `message_templates` (kind, then language, then `subject`, `text` and, if you want one, `html`), `traits_schema` (`schema` and `user_managed`) and `limits` (`sms_daily_cap` and `rate_limits`). **What you leave out is taken away**: a Sign-in Provider is removed, a Message Template goes back to the built-in words, a Tenant without `traits_schema` has no Traits Schema, and a limit goes back to its default.
- **A secret is never written in the file**: each field that holds one takes `{env: NAME}`. A variable that is not set or is empty refuses the file.
- **One file declares every managed Tenant**, so give two releases that share a database one file between them or none. A Tenant left out is unlocked and nothing of it is deleted. The API refuses to change the configuration of a Tenant that is in the file.
- **Emptying `tenants.file` unlocks nobody**: it only stops the Job. To unlock every Tenant, run `file: {tenants: []}` first.

Helm reads your values before the file is made from them, so **quote strings that YAML 1.1 reads as something else**: an unquoted `yes`, `no`, `on` or `off` becomes `true` or `false`, as a key too (quote `"no":`, Norwegian, under `message_templates`), and a number with a leading zero is read as octal. Numbers are numbers to Helm: `1.0` arrives as `1`, and an integer beyond 2^53 is rounded. **A key written twice is not refused**: `apply` refuses it, but Helm keeps the last one without a word, so `apply` never sees the first. A file in `existingConfigMap` reaches `apply` as you wrote it.

## On Argo CD, what starts a sync

Everything that carries the file to the Job is a hook, and Argo CD leaves hooks out of an application's sync status. So the chart puts a checksum of `tenants.file` on the Deployment, as the annotation `checksum/tenants-file`:

- **A change of `tenants.file`** makes the application `OutOfSync`, and automated sync runs `apply`. The pods are not restarted: the annotation is the Deployment's own, not its pods'.
- **A change of the content of `existingConfigMap` or of a Secret in `tenants.envFrom` still needs a sync by hand** (`argocd app sync auth-engine`, or the Sync button): the chart does not see what they hold. Otherwise it waits for the next sync that something else causes.
- **An `apply` that fails leaves the application `OutOfSync`**, since the sync does not reach the Deployment.
- **After an `apply` that failed, Argo CD tries again with the commit that failed**, up to 5 times, and a commit that corrects the file waits until it gives up. Have it take the newest commit instead, in the Application:

  ```yaml
  syncPolicy:
    automated: {prune: true, selfHeal: true}
    retry: {limit: 5, refresh: true}
  ```

  Without it, end the running sync by hand: `argocd app terminate-op auth-engine`.

This was tried with Argo CD v3.6.7.

`helm upgrade` runs `apply` every time.

## What has to be there before the Job runs

The Job runs before the release's other resources change, so the ConfigMap of `existingConfigMap` and the Secrets of `tenants.envFrom` must exist, with their new content, by then. On Argo CD, a resource of the same application is applied after the Job has run. Make it elsewhere, or make it a `PreSync` hook of a wave before `1`. With Kustomize, under a name without the hash, since the chart cannot follow one:

```yaml
configMapGenerator:
  - name: auth-engine-tenants
    files: [tenants.yaml]
    options:
      disableNameSuffixHash: true
      annotations:
        argocd.argoproj.io/hook: PreSync
        argocd.argoproj.io/sync-wave: "-1"
```

A ConfigMap or Secret that is missing leaves the Job's pod waiting until `tenants.activeDeadlineSeconds` ends it.

The pods of the two Jobs carry names of their own, `app.kubernetes.io/name: auth-engine-migrate` and `auth-engine-apply`, so that the Service and the PodDisruptionBudget do not count them. **A NetworkPolicy that selects `app.kubernetes.io/name: auth-engine` has to let both reach PostgreSQL** too, or the migration and `apply` fail.

## What is left behind

Hooks are not removed by `helm uninstall`, by an Argo CD prune or by emptying `tenants.file`. These stay until you delete them, all named `<release>-auth-engine-apply`:

- the Job,
- the ConfigMap with the file (not made with `existingConfigMap`).

```sh
kubectl -n auth delete job,configmap auth-engine-apply
```

(for a release named `auth-engine`).

## Coming from chart 0.1.2

Chart 0.1.2, with auth-engine 0.2.0, could declare `keys` and `oauth2_clients` in the file, and `apply` wrote their values into Secrets.

1. **Take `keys` and `oauth2_clients` out of the file** in the commit that upgrades the chart. A file that has them is refused, and the running pods stay as they are. The keys and Clients go on working.
2. **After the upgrade, delete the right to Secrets that chart 0.1.2 gave the Job.** Its Role lets a ServiceAccount read, create and patch every Secret of the namespace, and no upgrade removes it, since it is a hook:

   ```sh
   kubectl -n auth delete rolebinding,role,serviceaccount auth-engine-apply
   ```

3. **The Secrets `apply` wrote stay as they are**, in no repository. Put their values where you keep your other secrets, or make new keys and revoke the old ones. This lists them:

   ```sh
   kubectl -n auth get secrets -l app.kubernetes.io/managed-by=auth-engine-apply
   ```
