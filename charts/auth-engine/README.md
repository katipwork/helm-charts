# auth-engine

What the chart runs, its required values and an Argo CD example are in the [repository's README](https://github.com/katipwork/helm-charts#auth-engine); every value is in [`values.yaml`](values.yaml). This page is about declaring Tenants in a file.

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
- **`configuration`** holds the fields of the API's `PATCH .../configuration`, under the same names and rules. A field you leave out is set to what a new Tenant has. A key with no value (`smtp:`) is refused.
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
