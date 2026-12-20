# Documentation
This repository contains the helm chart to deploy CAST Imaging on an OpenShift cluster.
General concepts about CAST Imaging install can be found here: https://doc.castsoftware.com/imaging/install/global/kubernetes/

## Helm Chart Release Notes

### 3.6.10 (vs 3.6.9)

#### New Features
- **MCP Gatekeeper (`McpServerGatekeeper.enable`, default `false`)**: optional deployment of the CAST Gatekeeper MCP Server (`castimaging/gatekeeper-mcp-server`, `McpServerGatekeeperImage`), which exposes the CAST Dashboard compliance data (ISO-5055 compliance, violations, technical debt, quality trends) to AI agents through MCP.
- **`AnalysisNodeApplicationConfig` setting** (default `{}`): overrides of the analysis-node configuration (`/home/carl/data_aip_node_v3/application.yml`). `application.yml` and `application-default.yml` are regenerated at each container start, so changes made in the pod were lost. Properties set here use the same tree as `application.yml` (e.g. `chunked.upload.stale-activity-timeout-seconds`). They are passed to the node through `SPRING_APPLICATION_JSON` and take precedence over both files and over the configuration served by console-control-panel. Changing a value restarts the analysis nodes on the next `helm upgrade`.
  ⚠️ **Restriction**: properties already set by the chart through the analysis-node environment cannot be overridden here, as `SPRING_APPLICATION_JSON` would silently take precedence over them. `helm install` / `helm upgrade` fails if one of them is set, whatever the key spelling (nested, dotted, camelCase, kebab-case or snake_case):
  - `jobs.threadPoolSize`: use `MaxParallelAnalysisPerNode` instead (also used by the analysis-node autoscaler to compute the capacity of a node).
  - `backup.aipcore.upgrade.enabled`: use `ConsoleEnableBackup` instead.
  - `spring.datasource.hikari.maximum-pool-size`, `spring.datasource.hikari.minimum-idle`: set by the chart, cannot be changed.
  - `database.server.maximumPoolSize`, `database.server.minimumIdle`: derived from the Hikari settings above, cannot be changed.

  Other properties of the same sections are allowed.
  A property must also not be set both here and as an environment variable in the `ANALYSISNODE` section (e.g. `measure.task.timeout` and `MEASURE_TASK_TIMEOUT`): the value set here would silently win over the variable. `helm install` / `helm upgrade` fails in that case. Variable names are matched the way Spring binds them (lowercase, `_` → `.`, dashes ignored), and a variable setting an element or sub-property of a configured property (e.g. `FOO_BAR_0_` vs `foo.bar`) is also rejected.
  Example, to set `application.maintenance.cron` (Spring cron expression: second, minute, hour, day of month, month, day of week; here every Wednesday at 23:00):
  ```yaml
  AnalysisNodeApplicationConfig:
    application:
      maintenance:
        cron: "0 0 23 * * WED"
  ```
- **Custom Dashboards configuration files (`DashboardsCustomConfig.enable`, default `false`)**: the Dashboards tile configuration files (Management, Engineering and Security Dashboards) can be customized in `files/dashboards-config/` and are mounted in `console-dashboards` when enabled. See [files/dashboards-config/README.md](files/dashboards-config/README.md).
- **Read-only root filesystem support (opt-in, disabled by default)**: `ReadOnlyRootFilesystem: true` sets `readOnlyRootFilesystem: true` on all the containers and init containers (pods and Jobs), for clusters where a security policy requires it. The directories written by the applications are replaced by `emptyDir` volumes, as with `RestrictedSecurityMode` in the Kubernetes chart: `/tmp` and `/var/run` for all the components, plus `/opt/keycloak` (console-sso-service), `/home/carl` (console-analysis-node), `/opt/imaging/web` and `/var/tmp` (viewer-server), `/var` (viewer-neo4j), `/opt/imaging/agents/.langgraph_api` (viewer-aimanager, state of the AI agents service). The paths are the same as in the Kubernetes chart. When the image content is needed, an `init-folders` init container copies it to the `emptyDir` first. A component can be excluded with `componentSecurityContext.<component>.container.readOnlyRootFilesystem: false`. Changing this value restarts the pods.
- **Configurable work volumes (`WorkVolumes`)**: the large writable directories, `/home/carl` (`carl-dir`) and `/tmp` (`tmp`) of console-analysis-node, `/tmp` (`tmp`) of console-control-panel (with `ReadOnlyRootFilesystem`), and `/opt/imaging/imaging-etl` (`imaging-etl-dir`) of viewer-etl, are `emptyDir` volumes by default (`WorkVolumes.type: emptyDir`), counted in the ephemeral-storage quota. With `WorkVolumes.type: ephemeral`, they are generic ephemeral volumes instead: PVCs of `WorkVolumes.size` (default `10Gi`) on `WorkVolumes.storageClassName` (default `DiskClassName`), created and deleted with the pod. `WorkVolumes.volumes.<component>.<volume>` overrides `type`, `size` and `storageClassName` for a single volume. For example, to put only `/home/carl` on a block StorageClass:
  ```yaml
  WorkVolumes:
    type: emptyDir
    volumes:
      console-analysis-node:
        carl-dir:
          type: ephemeral
          size: 20Gi
          storageClassName: ibmc-vpc-block-10iops-tier
  ```
  Unknown components or volumes are rejected.
- **Extension hooks (`ExtensionHooks.enable`, default `false`)**: generic settings to add customer-specific objects without modifying the chart. With `ExtensionHooks.enable: false` the rendered manifests are unchanged, and helm fails if one of the settings below is set.
  - `componentExtras.<component>`: `extraInitContainers` (added before the init containers of the chart), `extraContainers`, `extraVolumes`, `extraVolumeMounts`, `extraEnv`, `extraServicePorts`, `hostAliases`, `serviceAccountName`, `probes` (replaces the startup / liveness / readiness probes of the main container, e.g. through a TLS sidecar when the application listens on 127.0.0.1 only; Deployments / StatefulSets only), for each Deployment / StatefulSet and for the `keycloak-init` and `custom-postgres-init` Jobs (rendered with `tpl`, `{{ .Component }}` = component name).
  - `extraObjects`: additional manifests (Services, ConfigMaps, NetworkPolicies...).
  - `Routes.termination` (`edge` by default, `passthrough`, `reencrypt`), `Routes.targetPort`, `Routes.destinationCACertificate`, and the same for the ExtendProxy Route (`Routes.extendProxyTermination`, `Routes.extendProxyTargetPort`, `Routes.extendProxyDestinationCACertificate`). In passthrough, ExtendProxy can stay on the `FrontEndHost` hostname: no ExtendProxy Route is then created, and the pod of console-gateway-service serves `/extendproxy/` (TLS sidecar example).

  Use case: TLS between all the services of the namespace with Nginx sidecars, see [docs/tls-sidecar.md](docs/tls-sidecar.md) and the example [docs/tls-sidecar/values-tls-sidecar.yaml](docs/tls-sidecar/values-tls-sidecar.yaml).
- **SSL with server certificate verification to the external PostgreSQL server (`CustomPostgres.ssl`, disabled by default)**: `sslmode` `verify-full` (or `verify-ca`) for all the components connecting to the server, new installations only. The CA chain is mounted in `/etc/ssl/postgres` of the pods, from an existing Secret (`caSecret`), from the values (`caCertificate`), or from a pod volume already holding it (`caVolume`, e.g. in-memory volume filled by a Vault init container added with `componentExtras`). The chart sets the SSL parameters of the JDBC URLs (control-panel `DB_URL`, Keycloak `KC_DB_URL`), `PGSSLMODE` / `PGSSLROOTCERT` (psql, pg_isready, AI Manager) and generates `sslconfig.ini` (`CASTCONNECTIONEXTRAPARAMETERS`: application schemas, analysis engine, dashboards, ETL exporter). See [docs/tls-sidecar.md](docs/tls-sidecar.md#postgresql).
  Example with an existing Secret:
  ```yaml
  CustomPostgres:
    ssl:
      enable: true
      sslmode: verify-full
      caSecret: postgres-ca     # Secret with the key ca.crt
  ```
  Example with a Vault init container writing the chain to an in-memory volume (`ExtensionHooks.enable: true`; the init container and the volume must be added to every component connecting to PostgreSQL: console-control-panel, console-service, console-analysis-node, console-dashboards, console-sso-service, viewer-etl, viewer-aimanager, and the Job `custom-postgres-init`):
  ```yaml
  CustomPostgres:
    ssl:
      enable: true
      sslmode: verify-full
      caVolume: certs           # pod volume holding the chain
      caFile: postgres-ca.crt   # file name in the volume
  componentExtras:
    console-control-panel: &vaultCerts   # same block for the other components (YAML anchor)
      extraInitContainers:
        - name: vault-certs     # your Vault init container (Kubernetes auth with the pod ServiceAccount),
          ...                   #   writing /certs/postgres-ca.crt
          volumeMounts:
            - {name: certs, mountPath: /certs}
      extraVolumes:
        - name: certs
          emptyDir: {medium: Memory, sizeLimit: 1Mi}
    console-service: *vaultCerts
    # ... console-analysis-node, console-dashboards, console-sso-service, viewer-etl, viewer-aimanager
    custom-postgres-init: *vaultCerts
  ```
- **`priorityClassName` option**: `priorityClassName` (empty by default) sets `spec.priorityClassName` on all the pods (Deployments, StatefulSets, Jobs). `componentPriorityClassName.<component>` overrides it for the pods of a component (same component names as `componentMetadata`). The PriorityClass must already exist in the cluster. Unknown components are rejected.
  ```yaml
  priorityClassName: castimaging-normal
  componentPriorityClassName:
    console-postgres: castimaging-high
  ```
- **`BalancedAffinity` settings** (only used when `EnforceBalancedAffinity: true`, same as the Kubernetes chart): `BalancedAffinity.EnforceAnalysisNodeIsolation`, `BalancedAffinity.EnforceNeo4jIsolation` and `BalancedAffinity.EnforcePostgresIsolation` (all `false` by default) run respectively each analysis node, viewer-neo4j and the embedded postgres on a dedicated cluster node (no other castimaging pod of the namespace on it). Each one requires additional cluster nodes (see the examples in `values.yaml`).
- **`AnalysisNodeTerminationGracePeriodSeconds` setting** (default `60`): termination grace period of the analysis-node pods.
- **`Neo4jTerminationGracePeriodSeconds` setting** (default `300`, previously the Kubernetes default of 30 seconds): time given to `viewer-neo4j` to checkpoint its stores when it stops (scale down, upgrade, in-cluster backup). A large store can take minutes; a Neo4j killed before the end recovers from its transaction logs at the next start, which takes longer.
- **Extend Local Server on the main hostname (same as the Kubernetes chart)**: when `ExtendProxy.exthostname` is the same as the `FrontEndHost` hostname (and `Routes.enable: true`), `extendproxy-route` now uses the `/extendproxy` path on the main host (`haproxy.router.openshift.io/rewrite-target: /`), next to `castimaging-route`. Extend Local Server is then reached on `https://<FrontEndHost hostname>/extendproxy`, and its `public_url` ends with `/extendproxy`. No additional hostname, DNS entry or certificate is needed. With a different `exthostname`, nothing changes (dedicated host, path `/`). Imaging itself still reaches Extend Local Server on the internal URL `http://extendproxy:8085` (Console > System settings > CAST Extend).
- **In-cluster backup / restore scripts replace `ImagingBackup` / `ImagingRestore`** (folder [`in-cluster-backup`](in-cluster-backup/README.md): `InClusterBackup`, `InClusterRestore`, `InClusterBackupReport`, `InClusterBackupCleanup`, each in `.sh` and `.bat`): cold backup of an instance before an upgrade, and rollback if the upgrade fails. Same scripts as in the Kubernetes chart; OpenShift is detected automatically (`securitycontextconstraints` API) and the backup Jobs then let the `restricted-v2` SCC assign their UID and fsGroup, so the restored files get the owner the workloads expect. Main advantages:
  - **The data stays in the cluster**: one Job per component (postgres, Neo4j, shared directory, optionally the CAST directories) writes directly to a dedicated backup volume, in parallel. Nothing goes through the client machine, so large instances are backed up and restored much faster.
  - **Complete and verified**: every postgres and Neo4j database is backed up (roles and the Neo4j `system` database included), whatever their names (`DB_USER`, `DB_DATABASE`, `KEYCLOAK_DB` included). Every file has a SHA-256 checksum, checked after the backup and during the restore. The restore refuses to run when the images of the instance differ from the ones of the backup.
  - **Robust**: a run interrupted on the client side is finished with `--resume`, the Jobs keep running in the cluster meanwhile. A lost connection to the cluster is retried until it comes back (`oc login` again in another terminal if the session expired). A complete backup is only replaced with `--overwrite`.
  - **Easy to run**: only `kubectl` is needed (logged in with `oc login`), with bash or Windows PowerShell 5.1, with admin rights on the instance namespace only. `InClusterBackupReport` describes and checks the backup; `InClusterBackupCleanup` removes it once the upgrade is validated.

  `ImagingBackup`, `ImagingRestore` (`.sh`, `.bat`), `ImagingBackupRestore.md` and the "Imaging Backup-Restore Procedures" document are removed: a backup taken with `ImagingBackup` cannot be restored with this chart version, keep the 3.6.9 chart package to restore it. Instances managed by ArgoCD: disable the automated sync of the Application before running the scripts. See [in-cluster-backup/README.md](in-cluster-backup/README.md) for the usage, the options and the limitations.

- **Configurable database and schema names**: new `DB_DATABASE` (Imaging database, default `postgres`), `KEYCLOAK_DB` (Keycloak database, default `keycloak`) and `KEYCLOAK_SCHEMA` (Keycloak schema, default `public`) settings, with the same names as in the docker-compose installation. They apply to the embedded and to the external postgres: the init Job creates the databases and the schema when they do not exist, and they are passed to console-control-panel, console-authentication-service (`DB_DATABASE`), console-sso-service (`KC_DB_URL`, `KC_DB_SCHEMA`) and to the init containers. The defaults keep the previous behavior. Typical use: an external server where the `postgres` database belongs to the provider and cannot be used (e.g. IBM Cloud Databases), with Imaging and Keycloak in one database, as with the docker-compose installation:
  ```yaml
  DB_DATABASE: imaging
  KEYCLOAK_DB: imaging
  KEYCLOAK_SCHEMA: keycloak
  ```
  Names must be lowercase PostgreSQL identifiers (helm fails otherwise).
  ⚠️ Changing these values after the initial deployment is not supported (no data migration). The in-cluster backup / restore scripts support any names.
- **`CustomPostgres.admindb` setting** (default `postgres`): existing database `custom-postgres-init-job` connects to with `CustomPostgres.adminlogin`. Set it when the `postgres` database does not exist or is not accessible to the admin user (e.g. `ibmclouddb` on IBM Cloud Databases for PostgreSQL). Previously, the Job always connected to `postgres`, so it could never create it. The admin user needs the `CREATEROLE` and `CREATEDB` privileges.
- **Configurable database user**: new `DB_USER` setting (default `operator`), as in the docker-compose installation. It is the Postgres user used by all the components: console-control-panel (`DB_USERNAME`), console-authentication-service (`DB_USER`), console-sso-service (`KC_DB_USERNAME`) and the init containers / Jobs, which create it when it does not exist. Its password is still `OperatorDbPassword` (`operator-db-password` / `operator-db-password-crypted2` Secret keys). The default keeps the previous behavior. Same naming rules as `DB_DATABASE`; changing it after the initial deployment is not supported. The in-cluster backup / restore scripts support any user.
  With an external server, the user and its database can be created beforehand by a DBA (`CREATE USER <DB_USER> ...; CREATE DATABASE <DB_DATABASE> OWNER <DB_USER>;`): `custom-postgres-init-job` can then run with `CustomPostgres.adminlogin` set to the `DB_USER` value, and no privileged account is needed at deployment time. In that case, `PostgresDbPassword` must contain the `DB_USER` password (same value as `OperatorDbPassword`).
- **`synchronous_commit = off` for the external database user**: `custom-postgres-init-job` now runs `ALTER ROLE <DB_USER> SET synchronous_commit = off;` (same setting as the embedded PostgreSQL instance, where it is set in `postgresql.conf`). It is also applied when the user already exists: the script change gives the Job a new name, so it runs again on the upgrade to 3.6.10. The setting only applies to new sessions: restart the CAST Imaging pods after the first upgrade to 3.6.10. If `CustomPostgres.adminlogin` is not allowed to alter `DB_USER`, the Job does not fail: it logs a warning, and a DBA must then run the statement manually. This can happen on PostgreSQL 16+ with a non-superuser admin account when `DB_USER` was created beforehand by another account; there is no issue when `adminlogin` is a superuser or `DB_USER` itself.
- **`keycloak` database user no longer created**: console-sso-service connects with `DB_USER` (it already used `operator`), as in the docker-compose installation. `postgres-init-job` (embedded postgres) and `custom-postgres-init-job` (`CustomPostgres`) therefore no longer create the `keycloak` user nor grant it privileges: the Keycloak database and schema are granted to `DB_USER`. The `keycloak-db-password` Secret key and the `KeycloakDbPassword` value have been removed (an `existingSecret` that still contains this key keeps working, the key is ignored). On an existing installation, the `keycloak` user is left as is: it is not used and can be dropped (`DROP ROLE keycloak;`, after `REASSIGN OWNED BY keycloak TO <DB_USER>; DROP OWNED BY keycloak;` in each database if it owns objects). The embedded postgres init script also no longer prints the database passwords in its logs.

#### Configuration Changes
- Images updated to `3.6.10`.
- ExtendProxy image updated to `2.4.1`.
- Gatekeeper MCP Server image (`McpServerGatekeeperImage`) updated to `3.0.4`. The deployment passes `HOST_AUTH_SERVICE` and `PORT_AUTH_SERVICE` (`console-authentication-service`, `8092`), used by the Gatekeeper MCP Server from version 3.0.4.
- Default resources increased: `ConsoleServiceResources` (requests `0.5` CPU / `2G`, limits `1` CPU / `4G`) and `ControlPanelResources` (memory limit `6G`).
- `HOST_AUTH_SERVICE` / `PORT_AUTH_SERVICE` environment variables removed from the analysis-node (no longer used).

#### Fixes
- **`CustomPostgres` aligned with the Kubernetes chart**: `custom-postgres-init-job` now connects with `CustomPostgres.adminlogin` (it always used `postgres` before, so the init failed on servers where the admin user has another name, e.g. managed PostgreSQL services). The admin user needs the `CREATEROLE` and `CREATEDB` privileges. It connects to the `CustomPostgres.admindb` database (see above). The Job also grants the Keycloak schema (`public` by default) to the `DB_USER` user (required on PostgreSQL 15+), and uses `InitContainerResources`. Helm now fails with an explicit message when `CastStorageService.enable` and `CustomPostgres.enable` are both `true`, or when `CustomPostgres.enable` is `true` and `CustomPostgres.adminlogin` is empty.
  ⚠️ **Migration note**: with `CustomPostgres.enable: true`, also set `CastStorageService.enable: false` (it defaults to `true`).
- **`EnforceBalancedAffinity: true` now works as in the Kubernetes chart**: the `podAffinityGroupViewer` value was missing, so the console pods' "avoid the viewer pods" preference was rendered as `null` and ignored, and the "group the console pods / group the viewer pods" preferences were not set. With `EnforceBalancedAffinity: true` (the default), the console pods (console services, postgres, dashboards, extendproxy, mcp-server-gatekeeper and the keycloak init Job) now prefer to run together and away from the viewer pods, and the viewer pods (viewer services, mcp-server) together and away from the console pods. These are preferences, not requirements: pods still start when the cluster cannot honor them. The affinity of these pods changes, so they restart on the upgrade.

### 3.6.9 (vs 3.6.8)

#### New Features
- **MCP Server 3.1 (`imaging-mcp-server` 3.1.0)**: the `mcp-server` pod now runs the MCP Aggregator Gateway with the Structural, Semantic search and Text2Cypher MCP servers behind it (see https://doc.castsoftware.com/imaging/mcp-server/imaging/3.1/docker/). Requires CAST Imaging ≥ 3.6.8. `McpServer.enable` still defaults to `false` (and is ignored when `Viewer.enable: false`).
- **Analysis-node autoscaling (opt-in, disabled by default)**: `AnalysisNodeAutoscaling.enabled: true` adds analysis nodes when queued jobs exceed the free capacity of the running nodes, and removes idle ones afterwards. A node running an analysis is never removed. Requires CAST Imaging 3.6.9 and the OpenKruise operator. Enabling it restarts the analysis nodes once. The autoscaler pod runs under the `restricted-v2` SCC (no fixed UID). On a single-node cluster (Single Node OpenShift, OpenShift Local / CRC), set `AnalysisNodeAutoscaling.allowNodeRead: false`. See [Analysis-node autoscaling](docs/analysis-node-autoscaling.md), section "On OpenShift", for requirements, settings and troubleshooting.
- **`ServiceAccountName` option** (empty by default): name of an existing ServiceAccount to run all Imaging pods and Jobs with. For example, it can carry its own `imagePullSecrets`, or be granted a specific SCC.
- **Custom labels & annotations**: labels and annotations can now be added to every resource deployed by the chart (Deployments, StatefulSets, Jobs and their pods, PVCs, Services, ConfigMaps, Secrets, Routes, ServiceAccount, Roles/RoleBindings, StorageClass), e.g. for network micro-segmentation, monitoring or inventory tools. New `values.yaml` settings, merged in this order (the last one wins for a given key):
  - standard labels generated by the chart on all resources when `standardLabels: true` (`false` by default): `app.kubernetes.io/name` (component name, e.g. `console-postgres`), `app.kubernetes.io/instance`, `app.kubernetes.io/version`, `app.kubernetes.io/managed-by`, `app.kubernetes.io/part-of: castimaging` and `helm.sh/chart`. They are not added to the Service / workload selectors;
  - `commonLabels` / `commonAnnotations`: all the resources;
  - `resourceMetadata.<type>.labels` / `.annotations`: all the resources of a type (`deployment`, `statefulSet`, `job`, `pvc`, `service`, `configMap`, `secret`, `route`, `serviceAccount`, `rbac`, `storageClass`). `deployment` / `statefulSet` / `job` values also apply to their pods;
  - `componentMetadata.<component>.labels` / `.annotations`: all the resources of a component (e.g. `console-postgres`, `viewer-neo4j`; the list is in `values.yaml`).

  ```yaml
  commonLabels:
    appcode: APxxxxx
  resourceMetadata:
    deployment:
      annotations:
        oneagent.dynatrace.com/inject: "true"
  componentMetadata:
    console-postgres:
      annotations:
        oneagent.dynatrace.com/inject: "false"
  ```
  Keys managed by the chart (`app`, `imaging.service`, `haproxy.router.openshift.io/*`, `helm.sh/*`...) cannot be set, and unknown types / components are rejected (helm fails with an explicit message).
  ⚠️ **Note**: the StatefulSets `volumeClaimTemplates` (`castdir` PVCs of console-analysis-node, `neo4jdata` PVC of viewer-neo4j) are immutable: they only receive the PVC labels/annotations when the StatefulSet is created (first install, or when custom metadata is configured for the first time on a new StatefulSet). On `helm upgrade`, their current labels/annotations are read from the cluster (Helm `lookup`) and kept unchanged; existing PVCs can be labelled manually (`oc label pvc ...` / `oc annotate pvc ...`). With **Argo CD**, which renders the chart without cluster access, add to the Application `ignoreDifferences` on `StatefulSet` `.spec.volumeClaimTemplates` with the `RespectIgnoreDifferences=true` sync option, otherwise the upgrade of an existing StatefulSet is rejected as soon as these values change.
  Changing these values restarts the pods and re-runs the init Jobs (their name includes a hash of the values).
- **Configurable security contexts**: the `securityContext` of all the pods (Deployments, StatefulSets, Jobs) and containers (including init containers) can now be set, e.g. to use for instance a fixed `runAsUser` or `fsGroup` when a policy engine (Gatekeeper, Kyverno...) rejects the IDs assigned by OpenShift from the namespace range (e.g. `fsGroup: 1001270000` outside `1-65535`). New `values.yaml` settings, merged in this order (the last one wins for a given key):
  - the security context already set by the chart (unchanged when nothing is configured);
  - `podSecurityContext` / `containerSecurityContext`: all the pods / all the containers;
  - `componentSecurityContext.<component>.pod` / `.container`: the pods / containers of a component (same component names as `componentMetadata`).

  Sub-keys (`seccompProfile`, `capabilities`...) are merged key by key, and a `null` value removes a key set by the chart (e.g. `runAsNonRoot: null`).
  ```yaml
  podSecurityContext:
    runAsUser: 1001
    fsGroup: 1001
  ```
  ⚠️ **Do not set `runAsGroup`**: when `runAsGroup` is not set, OpenShift runs the containers with the root group (GID 0) as primary group. Some images (like `console-postgres` or `console-analysis-node`) need it, because some of their directories can only be written by the root group. With `runAsGroup`, these containers lose GID 0 and fail. If `runAsGroup` is required, add `supplementalGroups: [0]`.
  ⚠️ **Note**: the SCC granted to the service account must allow these IDs. The default `restricted-v2` SCC only allows the namespace range: use e.g. `nonroot-v2` (or a custom SCC), or change the namespace annotations `openshift.io/sa.scc.uid-range` / `openshift.io/sa.scc.supplemental-groups`. The pod-level settings (`fsGroup`, `runAsGroup`, `supplementalGroups`) also apply to the containers injected by other operators (e.g. Dynatrace `oneagent` init container).

#### Configuration Changes
- **New default `GATEWAYSERVICE.SPRING_CLOUD_GATEWAY_SERVER_WEBFLUX_TRUSTEDPROXIES: ".*"`**: console-gateway-service 3.6.9 is built on Spring Cloud Gateway 5. It no longer forwards `X-Forwarded-*` headers to the backend services unless `trusted-proxies` is set. Without it, console-authentication-service never learns that the original request was `https://`, so it builds an `http://` OAuth2 login callback URL and the browser is sent back to `http://` after login. The value is a regex matched against the IP of the client calling console-gateway-service (with Routes, the OpenShift router). It can be restricted to the router pod network (e.g. `"10\..*"`).
  ⚠️ **Migration note**: if you use your own `values.yaml`, add this setting under `GATEWAYSERVICE`. The OpenShift router already sets `X-Forwarded-Proto` / `X-Forwarded-Host`. If a reverse proxy or load balancer sits in front of the router, it must forward the original `X-Forwarded-Proto` / `X-Forwarded-Host` headers.
- **Init Jobs renamed on each change**: `postgres-init-job`, `custom-postgres-init-job` and `keycloak-init-job` now get a short hash suffix (e.g. `keycloak-init-job-1a2b3c4d`). The hash changes with the chart version, the values or the Job's script. A Job's pod template is immutable, so `helm upgrade` now creates a new Job and removes the old one, instead of failing to patch it. They also retry up to 3 times (`backoffLimit: 3`, previously 0 or the default), as their scripts are idempotent.
- `imagePullSecrets` (when `UseImagePullSecrets: true`) is now also set on the console-postgres StatefulSet and on the init Jobs.

#### Fixes
- **Keycloak init Job more robust**: `init-keycloak.sh` now retries the admin token request (up to 60 times, every 5s), as Keycloak can answer while its database is still restarting. The realm admin role is now always (re)assigned to the `KCADMIN_USERNAME` user, even when the user already exists. This repairs a previous run that created the user but failed before assigning the role.
- **Analysis nodes and databases protected from cluster-autoscaler eviction**: the console-analysis-node, console-postgres and viewer-neo4j pods now carry the `cluster-autoscaler.kubernetes.io/safe-to-evict: "false"` (honored by the OpenShift cluster autoscaler) and `karpenter.sh/do-not-disrupt: "true"` annotations. A cluster autoscaler therefore never evicts them to remove an under-used worker.
- **Backup / restore scripts** (`ImagingBackup`, `ImagingRestore`, `.sh` and `.bat`): large files are transferred in chunks, each one size-checked and retried. A new `BACKUP_POSTGRES` setting skips the Postgres backup/restore (e.g. with `CustomPostgres`). Neo4j databases are discovered from the backup instead of being hardcoded. The analysis-node autoscaler and OpenKruise StatefulSet are supported. See [ImagingBackupRestore.md](ImagingBackupRestore.md).
- `Util-ScaleDownAll` / `Util-ScaleUpAll` take the namespace as first argument (default `castimaging-v3`), and handle the analysis-node autoscaler.

### 3.6.8 (vs 3.6.7)

#### New Features
- **Configurable network timeouts**: two new `values.yaml` settings control how long a request may take on the OpenShift Route before the router aborts it with a Gateway Timeout (504). They are applied through the `haproxy.router.openshift.io/timeout` annotation when `Routes.enable=true`:
  - `NetworkTimeoutSeconds: 300`: `castimaging-route` (main application, to `console-gateway-service`). Increase this if you see timeouts on long-running calls.
  - `ExtendProxy.timeoutSeconds: 3600`: `extendproxy-route` (bundle uploads can be large/slow, hence the much higher default).

  Previously no timeout annotation was set, so the OpenShift router default (30s) applied.
- **Persistent log volumes for console services**: logs of console-control-panel, console-gateway-service, console-authentication-service, console-service, console-sso-service and console-dashboards are now written to dedicated PersistentVolumeClaims (`pvc-controlpanel-logs`, `pvc-gatewayservice-logs`, `pvc-authenticationservice-logs`, `pvc-consoleservice-logs`, `pvc-ssoservice-logs`, `pvc-dashboards-logs`, created with `helm.sh/resource-policy: keep`), so they survive pod restarts. Their sizes are configurable via the new `size_controlpanel_logs`, `size_gatewayservice_logs`, `size_authenticationservice_logs`, `size_consoleservice_logs`, `size_ssoservice_logs` and `size_dashboards_logs` values (default `2Gi` each). Keycloak (sso-service) is configured to log both to the console and to a daily-rotated file (`sso.log`, max 10M per file).
  Volume write permissions rely on the `fsGroup` assigned by the OpenShift SCC (`restricted-v2`), so no fixed `fsGroup` is set in the chart.
- **`Viewer.enable` option** (default `true`): set it to `false` to skip the deployment of the Viewer components and their related resources: viewer-neo4j, viewer-server, viewer-etl, viewer-api, viewer-aimanager and mcp-server (Services, Deployments/StatefulSet, the `servernginxconf` ConfigMap and the `pvc-imagingviewer-v3-*` PersistentVolumeClaims). When `Viewer.enable: false`, `McpServer.enable` is ignored and the mcp-server is not deployed.
  ⚠️ **Note**: on an existing deployment, switching to `Viewer.enable: false` does not delete the Viewer PersistentVolumeClaims (they are created with `helm.sh/resource-policy: keep`).

#### Security
- **`guest` database user removed**: the embedded Postgres init script no longer creates the `guest` user, and the `guest-db-password` key has been removed from the `imaging-pwd-sec` Secret (`GuestDbPassword` value no longer used). Console services now connect explicitly with the `operator` user (`DB_USER` / `DB_USERNAME`, `DB_DATABASE=postgres`); console-authentication-service additionally receives `DB_ENCRYPTED_PASSWORD` from the `operator-db-password-crypted2` Secret key.
  ⚠️ **Migration note**: `GuestDbPassword` can be removed from your custom `values.yaml`, and the `guest-db-password` key is no longer required in an `existingSecret`. On existing deployments, the `guest` user already present in Postgres is not dropped by the upgrade (it can be removed manually with `DROP USER guest;` if not used elsewhere).

#### Configuration Changes
- **Deployment strategy set to `Recreate`** on console-authentication-service, console-service, console-control-panel, console-gateway-service, console-sso-service, mcp-server, viewer-aimanager, viewer-api, viewer-etl and viewer-server (previously the default `RollingUpdate`).
- Image updates: all CAST Imaging application images 3.6.8.

### 3.6.7 (vs 3.6.6)

#### New Features
- **Proxy exclusions auto-update job**: a new `proxy-exclusions-update-script` ConfigMap and a suspended `proxy-exclusions-cronjob` CronJob are shipped with the chart. It can be triggered manually (`oc create job proxy-exclusions-cronjob-<id> --from=cronjob/proxy-exclusions-cronjob -n <namespace>`) to refresh `control_panel.settings.non_proxy_hosts` from the subnets of currently registered services, when `proxy_settings_mode` is `MANUAL_PROXY`.
- New `AIMANAGER.SUMMARY_LOG_LEVEL: info` default environment variable.

#### Security
- **`UseCustomTrustStore` removed**: self-signed or otherwise unverifiable certificate on an internal service is no longer a blocking issue. The `UseCustomTrustStore` option and the `auth.caCertificate` value have been removed from `values.yaml`, along with the `authcacrt` ConfigMap and the associated init container/volume mounts in `console-authentication-service`.
  ⚠️ **Migration note**: if your existing `values.yaml` sets `UseCustomTrustStore` / `auth.caCertificate`, you can remove them: they are no longer used by the chart.

#### Fixes
- **`license-extend-update-script.sql` fixed**: `extend_url` is now only auto-populated when currently empty, so a manually-configured Extend URL is no longer overwritten on every `helm upgrade`. Updating `extend_apikey` no longer depends on `ExtendProxy.enable`.

### 3.6.6 (vs 3.6.5)

#### New Features
- **Health probes** added on viewer-api, viewer-etl, viewer-server and viewer-aimanager (startup/liveness/readiness) for better detection of pods stuck at startup.
- **Generic per-service environment variable injection**: new sections in `values.yaml` (`NEO4J`, `ETL`, `SERVER`, `API`, `AIMANAGER`, `MCPSERVER`, `CONTROLPANEL`, `ANALYSISNODE`, `AUTHENTICATIONSERVICE`, `CONSOLESERVICE`, `DASHBOARDS`, `GATEWAYSERVICE`, `SSOSERVICE`, `EXTENDPROXY`) allowing custom environment variables to be added to each container without touching the templates.

#### Security
- The operator's encrypted password (`DB_ENCRYPTED_PASSWORD`) is no longer injected in plain text into the console-control-panel deployment: it is now stored in the Kubernetes Secret and referenced via `secretKeyRef`.
- ⚠️ **Migration note**: if you use an external `existingSecret`, it must now also contain the `operator-db-password-crypted2` key (base64-encoded value of the `CRYPTED2:...` string), in addition to the previously required keys.

#### Configuration Changes
- Neo4j memory parameters (`NEO4J_server_memory_heap_initial__size`, `NEO4J_server_memory_heap_max__size`, `NEO4J_dbms_memory_transaction_total_max`) have moved from the root of `values.yaml` into the `NEO4J:` section — update your custom values files accordingly.
- `IMAGING_DOMAIN_SYNCHRO_ENABLED` removed as a dedicated variable; it is now set via the `CONTROLPANEL:` env section instead (default unchanged).
- ⚠️ **Audit-trail volume no longer used**: the dedicated `pvc-controlpanel-audit-trails` PersistentVolumeClaim is no longer created or mounted by console-control-panel. Audit trail data is now stored in the existing shared volume (mounted at `/opt/cast/shared`) instead of its own volume (audit-trail full path remains unchanged: /opt/cast/shared/common-data/audit-trail).
  For customers upgrading from a previous version: the old PVC is **not deleted** by the upgrade (it was created with `helm.sh/resource-policy: keep`) — it simply becomes unmounted/orphaned, and its data (including the `audit-trail` folder) remains intact on the underlying disk. If you want to recover the audit trail history it contained, mount it temporarily with a pod and copy the data out, e.g.:
  ```yaml
  apiVersion: v1
  kind: Pod
  metadata:
    name: audit-trail-recovery
    namespace: <namespace>
  spec:
    restartPolicy: Never
    containers:
      - name: init-util
        image: castimaging/init-util:1.2.11
        command: ["sleep", "3600"]
        resources:
          requests:
            cpu: 50m
            memory: 64Mi
          limits:
            cpu: 200m
            memory: 128Mi
        volumeMounts:
          - name: audit-trails
            mountPath: /opt/cast/shared/common-data
    volumes:
      - name: audit-trails
        persistentVolumeClaim:
          claimName: pvc-controlpanel-audit-trails
  ```
  ```
  oc apply -f audit-trail-recovery.yaml -n <namespace>
  oc cp <namespace>/audit-trail-recovery:/opt/cast/shared/common-data/audit-trail ./audit-trail-backup
  oc delete pod audit-trail-recovery -n <namespace>
  ```

#### Fixes
- Fixed NodePort/LoadBalancer activation conditions on the gateway service and extendproxy.

#### Known Issues
- Only applies to Kubernetes deployments: the application export/import feature is not yet functional in this version (it will fail). It will be fully functional in the next release.

