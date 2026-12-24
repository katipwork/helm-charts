# auth-engine

What the chart runs, its required values and an Argo CD example are in the [repository's README](https://github.com/katipwork/helm-charts#auth-engine); every value is in [`values.yaml`](values.yaml). This page is about declaring Tenants in a file.

## Declaring Tenants: `tenants.*`

`auth-engine apply` reads a file that declares Tenants and makes the database match it. Given such a file, the chart runs it in a Job, `<release>-auth-engine-apply`, after the Job of `migrate` and before the pods change: an Argo CD `PreSync` hook of wave `1`, and a Helm `pre-install,pre-upgrade` hook of weight `1`. **An `apply` that fails stops the sync**, and the pods that were running stay as they are. It changes all of what the file declares or nothing; `kubectl logs job/<release>-auth-engine-apply` says why it failed.

(`<release>-auth-engine` stands for the chart's full name here, which is the release's name alone when that holds `auth-engine`.)

**It needs an auth-engine that has `apply`: a version newer than 0.1.1.** While the chart's `appVersion` is not newer, set `image.tag`.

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
        keys:
          - name: backend
            kind: secret
            kubernetes_secret: {name: shop-auth-engine, key: AUTH_ENGINE_SECRET_KEY}
```

`apply` issues the key and writes it into the Secret `shop-auth-engine` of the release's namespace. The application reads it as it reads any other Secret, here as the variable `AUTH_ENGINE_SECRET_KEY`:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: shop
  namespace: auth
spec:
  selector:
    matchLabels: {app: shop}
  template:
    metadata:
      labels: {app: shop}
    spec:
      containers:
        - name: shop
          image: registry.example.com/shop:1
          envFrom:
            - secretRef:
                name: shop-auth-engine
```

`apply` writes into the release's namespace and no other. For an application elsewhere, copy the Secret with what you use for that (External Secrets, reflector, ...).

## What the file says

- **`handle`** names the Tenant for good: 1 to 63 lower-case letters, digits and hyphens, beginning with a letter and not ending with a hyphen. `name` may change.
- **`configuration`** holds the fields of the API's `PATCH .../configuration`, under the same names and rules. A field you leave out is set to what a new Tenant has. A key with no value (`smtp:`) is refused.
- **Beside `configuration`, a Tenant may have** `sign_in_providers` (a map from the provider's name to the fields of the API's `PUT .../sign-in-providers/{name}`), `message_templates` (kind, then language, then `subject`, `text` and, if you want one, `html`), `traits_schema` (`schema` and `user_managed`) and `limits` (`sms_daily_cap` and `rate_limits`). **What you leave out is taken away**: a Sign-in Provider is removed, a Message Template goes back to the built-in words, a Tenant without `traits_schema` has no Traits Schema, and a limit goes back to its default.
- **A secret is never written in the file**: each field that holds one takes `{env: NAME}`. A variable that is not set or is empty refuses the file.
- **One file declares every managed Tenant**, so give two releases that share a database one file between them or none. A Tenant left out is unlocked and nothing of it is deleted. The API refuses to change the configuration of a Tenant that is in the file.
- **Emptying `tenants.file` unlocks nobody**: it only stops the Job. To unlock every Tenant, run `file: {tenants: []}` first.
- **A declared key** is issued when the Secret does not hold it: a deleted Secret or a revoked key gets a new key, and whatever still holds the old one fails until it reads the new one.
- **`oauth2_clients`** declares OAuth2 Clients, each with a `name` (how the file knows it), a `client_name` (what people see, free to change) and the fields of the API's `POST /v1/admin/oauth2/clients`. `apply` writes the `client_id` and the `client_secret` into a Secret, under the entries you name:

  ```yaml
  oauth2_clients:
    - name: web
      client_name: Shop
      redirect_uris: [https://shop.example/callback]
      kubernetes_secret:
        name: shop-web-oauth2
        client_id_key: OAUTH2_CLIENT_ID
        client_secret_key: OAUTH2_CLIENT_SECRET
  ```

  A public Client (`token_endpoint_auth_method: none`) has no secret and no `client_secret_key`. Where the Secret does not hold the live `client_secret`, `apply` makes a new one and the old one stops working at once; the `client_id` stays. The API refuses to change or delete a Client that is in the file. One taken out of the file keeps working.
- **The Secrets are `apply`'s own**, labelled `app.kubernetes.io/managed-by: auth-engine-apply`. A Secret of a declared name without that label refuses the whole file.
- **Admission webhooks**: before it commits, `apply` sends each write of a Secret as a server-side dry run. Kubernetes refuses a dry run that matches an admission webhook whose `sideEffects` is not `None` or `NoneOnDryRun`, and `apply` then refuses the file.

Helm reads your values before the file is made from them, so **quote strings that YAML 1.1 reads as something else**: an unquoted `yes`, `no`, `on` or `off` becomes `true` or `false`, as a key too (quote `"no":`, Norwegian, under `message_templates`), and a number with a leading zero is read as octal. Numbers are numbers to Helm: `1.0` arrives as `1`, and an integer beyond 2^53 is rounded. **A key written twice is not refused**: `apply` refuses it, but Helm keeps the last one without a word, so `apply` never sees the first. A file in `existingConfigMap` reaches `apply` as you wrote it.

## On Argo CD, what starts a sync

Everything that carries the file to the Job is a hook, and Argo CD leaves hooks out of an application's sync status. So the chart puts a checksum of `tenants.file` on the Deployment, as the annotation `checksum/tenants-file`:

- **A change of `tenants.file`** makes the application `OutOfSync`, and automated sync runs `apply`. The pods are not restarted: the annotation is the Deployment's own, not its pods'.
- **A change of the content of `existingConfigMap` or of a Secret in `tenants.envFrom` still needs a sync by hand** (`argocd app sync auth-engine`, or the Sync button): the chart does not see what they hold. Otherwise it waits for the next sync that something else causes.
- **An `apply` that fails leaves the application `OutOfSync`**, since the sync does not reach the Deployment.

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

The pods of the two Jobs carry names of their own, `app.kubernetes.io/name: auth-engine-migrate` and `auth-engine-apply`, so that the Service and the PodDisruptionBudget do not count them. **A NetworkPolicy that selects `app.kubernetes.io/name: auth-engine` has to let both reach PostgreSQL** too, or the migration and `apply` fail. For declared keys and OAuth2 Clients, the `apply` pod has to reach the Kubernetes API server as well.

## What is left behind

Hooks are not removed by `helm uninstall`, by an Argo CD prune or by emptying `tenants.file`. These stay until you delete them, all named `<release>-auth-engine-apply`:

- the Job,
- the ConfigMap with the file (not made with `existingConfigMap`),
- the ServiceAccount, its Role and its RoleBinding. **The Role lets that ServiceAccount read, create and patch every Secret of the namespace**, the chart's own among them.

```sh
kubectl -n auth delete job,configmap,serviceaccount,role,rolebinding auth-engine-apply
```

(for a release named `auth-engine`). **The Secrets `apply` wrote outlive an uninstall too**, and so do the keys and OAuth2 Clients in them:

```sh
kubectl -n auth get secrets -l app.kubernetes.io/managed-by=auth-engine-apply
```
