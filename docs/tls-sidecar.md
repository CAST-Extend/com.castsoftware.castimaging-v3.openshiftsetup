# TLS between all the CAST Imaging services with sidecars (OpenShift)

This guide explains how to encrypt **all** the traffic between the CAST Imaging pods of the namespace, and from the
OpenShift router to the pods, with TLS sidecars, **without any change to the CAST Imaging images**. The chart provides
generic extension hooks (`ExtensionHooks`); the TLS setup itself is a values file:
[`tls-sidecar/values-tls-sidecar.yaml`](tls-sidecar/values-tls-sidecar.yaml).

## How it works

```
Browser
  │ HTTPS
  ▼
OpenShift router   (passthrough Route: no certificate on the Route)
  │ TLS, not decrypted
  ▼
┌─ console-gateway-service pod ──────────────────────────┐
│ tls-proxy :8443   TLS ends here (gateway certificate)  │
│   │ HTTP                                               │
│   ▼                                                    │
│ gateway  127.0.0.1:8090                                │
└────────────────────────────────────────────────────────┘

Call between two services (example: console-service -> console-control-panel):

┌─ console-service pod ────────────────────┐           ┌─ console-control-panel pod ──┐
│ application                              │           │                              │
│   │ http://console-control-panel:8098    │           │                              │
│   │ (hostAliases: name -> 127.0.0.1)     │           │                              │
│   ▼                                      │   :8443   │                              │
│ tls-proxy 127.0.0.1:8098                 │─── TLS ──►│ tls-proxy :8443              │
│   checks the control-panel certificate   │           │   │ HTTP                     │
│                                          │           │   ▼                          │
│                                          │           │ application 127.0.0.1:8098   │
└──────────────────────────────────────────┘           └──────────────────────────────┘
```

In each pod:
- **`certs-init`** (init container) puts the certificate of the component, its key and the CA in an in-memory volume.
  In the example it copies them from a Secret; replace it with your certificate provider (e.g. Vault).
- **`tls-proxy`** (Nginx, *native sidecar*: init container with `restartPolicy: Always`, so it is started before the
  other init containers of the chart, which wait for their dependencies through it):
  - **inbound**: TLS on port 8443 (8444/8445 for the pods exposing several ports), forwarded to the application on
    `127.0.0.1`;
  - **outbound**: `hostAliases` resolve the Service names (`console-control-panel`, `viewer-neo4j`...) to `127.0.0.1`,
    where the sidecar listens on the usual ports and forwards in TLS to `<service>:8443`, **checking the peer
    certificate** against the CA (`proxy_ssl_verify`, name = Service name).
- The applications keep their configuration (Service names, HTTP / bolt): no product change.
- Neo4j bolt and ActiveMQ (TCP) go through the Nginx `stream` module (TLS on 8444).
- Service discovery (Eureka): the services register with their Service name. `console-service` and the analysis
  nodes register by pod IP by default; the example sets `USE_IPADDRESS=false` with `HOST_CONSOLE` / `HOST_NODE` so
  that they register by name. Analysis node N is reached through a dedicated Service
  `console-analysis-node-core-N-tls` (created by the example).
- **Routes**: `passthrough`, the TLS session of the browser ends in the sidecar of console-gateway-service. The
  sidecar presents either its internal certificate, which must then also be valid for the public hostname, or a
  separate public certificate (`tlsSidecar.publicCertificate`, see [Certificates](#1-certificates)). ExtendProxy
  (optional):
  - on the `FrontEndHost` hostname (`ExtendProxy.exthostname` = `FrontEndHost` hostname): no ExtendProxy Route,
    `https://<FrontEndHost>/extendproxy/` is routed by the gateway sidecar to extendproxy, in TLS with certificate check
    (the prefix is removed, as the router does in edge mode);
  - on its own hostname: its own passthrough Route, the TLS session ends in the sidecar of extendproxy, which
    presents a certificate valid for that hostname (internal or public, as for console-gateway-service).
- **Applications listening on 127.0.0.1 only** (Console components, see [below](#applications-listening-on-127001)):
  no clear-text port on the pod IP; their probes go through the sidecar.
- **NetworkPolicies**: from the other pods of the namespace, only the TLS ports of the sidecars (and the embedded
  PostgreSQL) are reachable; from the other namespaces, only the OpenShift router, on 8443. They are required for the
  components that still listen on all interfaces (extendproxy, Viewer components). For the Console components, which
  listen on 127.0.0.1, they are defense in depth.
- The `keycloak-init` Job (run at each install / upgrade, calls the Keycloak admin API) also gets the sidecar.

### Components and ports

| Component | Service ports (clear text, inside the pod only) | TLS ports |
|---|---|---|
| console-gateway-service | 8090 | 8443 (also the passthrough Route) |
| console-control-panel | 8098, ActiveMQ 2381 | 8443, 8444 (ActiveMQ) |
| console-authentication-service | 8092 | 8443 |
| console-service | 8091 | 8443 |
| console-sso-service | 8096 (management 9000: probes) | 8443, 8444 (management, probes only) |
| console-dashboards | 8097 | 8443 |
| console-analysis-node (one Service per node) | 8089 | 8443 |
| viewer-server | 8083, 9000 | 8443, 8444 |
| viewer-api | 8070 | 8443 |
| viewer-etl | 9001 | 8443 |
| viewer-aimanager | 8082, 8286, 8030 | 8443, 8444, 8445 |
| viewer-neo4j | http 7474, bolt 7687, file server 8888 | 8443, 8444 (bolt), 8445 (file server) |
| mcp-server | 8285 | 8443 |
| mcp-server-gatekeeper | 8283 | 8443 |
| extendproxy | 8085 | 8443 (also the passthrough Route) |

PostgreSQL is not proxied: it uses its native SSL (see [PostgreSQL](#postgresql)).

The example only configures the components that are deployed (`Viewer.enable`, `McpServer.enable`,
`McpServerGatekeeper.enable`, `ExtendProxy.enable`): with `Viewer.enable: false`, the Viewer and MCP server
components are left out.

### Applications listening on 127.0.0.1

In the example, the applications of the Console components listen on 127.0.0.1 only: the only ports open on the pod
IP are the TLS ports of the sidecar. Settings (`componentExtras.<component>.extraEnv`):

| Component | Setting |
|---|---|
| console-gateway-service, console-control-panel, console-authentication-service, console-service, console-dashboards, console-analysis-node | `SERVER_ADDRESS=127.0.0.1` |
| console-control-panel (ActiveMQ broker) | `SPRING_ACTIVEMQ_BROKERURL=tcp://127.0.0.1:2381` |
| console-sso-service (Keycloak, HTTP and management interfaces) | `KC_HTTP_HOST=127.0.0.1` |
| mcp-server-gatekeeper | `MCP_SERVER_BIND_HOST=127.0.0.1` |

The probes of these components (`componentExtras.<component>.probes`) call the health endpoints through the sidecar,
in HTTPS on 8443 (the kubelet does not check the certificate). The Keycloak management interface (port 9000,
`/auth/health/*`) is reached on 8444 (`tlsSidecar.inboundOnly`: TLS port of the sidecar without Service name).

extendproxy and the Viewer components (viewer-server, viewer-api, viewer-etl, viewer-aimanager, viewer-neo4j,
mcp-server) keep listening on all interfaces: their listen address is not configurable. The NetworkPolicies make
their clear-text ports unreachable from the other pods.

## Chart settings used

All of them are ignored unless `ExtensionHooks.enable: true` (helm fails if they are set while it is `false`). With
`ExtensionHooks.enable: false` (default), the rendered manifests are identical to the previous chart version.

| Setting | Use |
|---|---|
| `ExtensionHooks.enable` | enables the settings below |
| `componentExtras.<component>` | per component: `extraInitContainers` (added **before** the init containers of the chart), `extraContainers`, `extraVolumes`, `extraVolumeMounts`, `extraEnv`, `extraServicePorts`, `hostAliases`, `serviceAccountName`, `probes` (replaces the startup / liveness / readiness probes of the main container; not for the Jobs). Rendered with `tpl`: `{{ .Component }}` is the component name, so one block can be shared with a YAML anchor. Components: the 15 Deployments / StatefulSets listed above, plus the Jobs `keycloak-init` and `custom-postgres-init` (external PostgreSQL). |
| `extraObjects` | additional manifests (string or object, rendered with `tpl`): Services, ConfigMaps, NetworkPolicies... |
| `Routes.termination` / `Routes.targetPort` / `Routes.destinationCACertificate` | main Route: `edge` (default), `passthrough` or `reencrypt`, and target port of the gateway Service (`https`) |
| `Routes.extendProxyTermination` / `Routes.extendProxyTargetPort` / `Routes.extendProxyDestinationCACertificate` | same for the ExtendProxy Route |

`passthrough` requires `ContextUrl.enable: false` (the router cannot route on a path): helm fails otherwise. With
`ExtendProxy.exthostname` equal to the `FrontEndHost` hostname and a passthrough main Route, the chart creates no
ExtendProxy Route: the pod of console-gateway-service serves `/extendproxy/` (the gateway sidecar of the example does
it). In passthrough, the timeout of long requests (bundle uploads to ExtendProxy) is the one of the main Route
(`NetworkTimeoutSeconds`).

## Setup

### 1. Certificates

One certificate per component, signed by a CA trusted by all the components:

| Component | Subject Alternative Names |
|---|---|
| every component | `<component>`, `<component>.<namespace>`, `<component>.<namespace>.svc`, `<component>.<namespace>.svc.cluster.local` |
| console-gateway-service | + the `FrontEndHost` hostname (presented to the browsers), unless `tlsSidecar.publicCertificate` is true |
| extendproxy | + `ExtendProxy.exthostname`, only when it differs from the `FrontEndHost` hostname (presented to the browsers), unless `tlsSidecar.publicCertificate` is true |
| console-analysis-node | + `console-analysis-node-core-<N>` and `console-analysis-node-core-<N>-tls` (+ namespace forms) for each node N |
| keycloak-init | client only: any name |

Extended key usage: `serverAuth` and `clientAuth`.

The **contract** with the `tls-proxy` sidecar: before it starts, the in-memory volume `certs` (mounted on `/certs`)
must contain `tls.crt` (certificate of the component, with the intermediate CAs if any), `tls.key` and `ca.crt` (CA
used to check the other components).

**Public certificate (optional)**: with `tlsSidecar.publicCertificate: true`, the sidecars receiving the browser
connections present `public.crt` / `public.key` (full chain) from the `certs` volume instead of `tls.crt`, for example a
certificate of a public or enterprise CA. The internal certificates then do not need the public hostnames. The choice
is made by the requested hostname (SNI): the calls between the components keep the internal certificate.

| ExtendProxy | Sidecars presenting the public certificate | Public certificate valid for |
|---|---|---|
| not deployed, or on the `FrontEndHost` hostname (`/extendproxy/`) | console-gateway-service (also for `/extendproxy/`) | the `FrontEndHost` hostname |
| on its own hostname (`ExtendProxy.exthostname`) | console-gateway-service and extendproxy | one certificate for both hostnames (e.g. wildcard or 2 SANs), or one certificate per component |

The example copies these files into these components only, from the Secret `tls-sidecar-public-<component>` if it
exists, else from the shared Secret `tls-sidecar-public` (both of type `kubernetes.io/tls`); `certs-init` fails if
neither exists:
```bash
# One certificate for both
oc -n <namespace> create secret tls tls-sidecar-public --cert=fullchain.pem --key=privkey.pem
# Or one certificate per component
oc -n <namespace> create secret tls tls-sidecar-public-console-gateway-service --cert=imaging-fullchain.pem --key=imaging.key
oc -n <namespace> create secret tls tls-sidecar-public-extendproxy --cert=extend-fullchain.pem --key=extend.key
```
With your PKI, your init container writes these two files instead, in each of these components (so one certificate
per component, or the same one).

- **With your PKI (e.g. Vault)**: replace the `certs-init` init container of the example by yours, writing these three
  files to the `certs` volume (`{{ .Component }}` gives the component name). Nginx reads the certificates at start:
  renewing them requires a restart of the pods (or an `nginx -s reload` in the sidecar).
- **For a test**: [`tls-sidecar/gen-test-certs.sh`](tls-sidecar/gen-test-certs.sh) generates a test CA and all the
  certificates, and creates the Secret `tls-sidecar-certs` read by `certs-init`:
  ```bash
  APPLY=1 KUBECTL=oc NAMESPACE=<namespace> FRONTEND_HOST=imaging.example.com EXTEND_HOST=extend.example.com \
    ./docs/tls-sidecar/gen-test-certs.sh
  ```
  Then import `docs/tls-sidecar/certs-test/ca.crt` as a trusted CA in the browsers.

#### Vault PKI (Kubernetes authentication)

A Vault init container authenticates with the ServiceAccount token of its pod (Vault Kubernetes auth method), asks the
Vault PKI for the certificate of the component, and writes the certificate, the key and the CA chain to the in-memory
`certs` volume. The files are never written to disk and are not passed through environment variables.

1. Create the ServiceAccount used by the Imaging pods, and bind it to a Vault role (Kubernetes auth method:
   `bound_service_account_names` / `bound_service_account_namespaces`) allowed to issue the certificates of the
   components (SAN list above):
   ```bash
   oc create serviceaccount imaging-vault -n <namespace>
   ```
2. Run the pods under this ServiceAccount:
   - `ServiceAccountName: imaging-vault`: all the pods of the chart, the Jobs included (`keycloak-init` needs a
     certificate too);
   - or, to give each component its own Vault role (a component can then only obtain its own certificate),
     `componentExtras.<component>.serviceAccountName`, which overrides `ServiceAccountName` for the pods of a
     component (Deployments and StatefulSets; the `keycloak-init` Job uses `ServiceAccountName`).

   The chart does not disable the mount of the ServiceAccount token (`/var/run/secrets/kubernetes.io/serviceaccount/token`),
   which is available in the init containers. A ServiceAccount without specific rights runs with the default SCC
   (`restricted-v2`), like the default ServiceAccount.
3. Replace `certs-init` with the Vault init container (same name and position: first of the extra init containers),
   using `{{ .Component }}` to request the certificate of the component, and writing `tls.crt` (certificate +
   intermediate CAs), `tls.key` and `ca.crt` to `/certs`.

### 2. Adapt the values file

In a copy of [`tls-sidecar/values-tls-sidecar.yaml`](tls-sidecar/values-tls-sidecar.yaml):
- `certs-init`: your certificate provider (see above), and `ServiceAccountName` for a Vault Kubernetes authentication;
- `tlsSidecar.publicCertificate`: `true` to present a separate certificate to the browsers (see
  [Certificates](#1-certificates));
- `tlsSidecar.analysisNodes` and the `127.0.1.x` `hostAliases`: at least `AnalysisNodeReplicaCount` (or the maximum
  number of nodes with `AnalysisNodeAutoscaling`), one entry per node;
- the image `registry.access.redhat.com/ubi9/nginx-124` (sidecar and `certs-init`): your mirror if needed;
- NetworkPolicies: merge them with your own policies if the namespace already has some (e.g. default deny). The
  router rule accepts the `policy-group.network.openshift.io/ingress` namespaces, and
  `policy-group.network.openshift.io/host-network` for routers published with `HostNetwork`.

#### Using your own Nginx image

The sidecar can run another Nginx image than `registry.access.redhat.com/ubi9/nginx-124` (tested), e.g. a hardened
image of your own. Only the binary is used: the command, the configuration (ConfigMap `tls-proxy-conf`, generated by
the values file) and the certificates come from the pod. Requirements:

| Area | Requirement |
|---|---|
| Binary | `nginx` in the `PATH` (the `command` of the container replaces the entrypoint of the image), Nginx 1.20 or later (option `-e`) |
| Modules | `http_ssl`, `http_proxy`, `map` (HTTP); `stream`, `stream_ssl`, `stream_proxy` (Neo4j bolt, ActiveMQ). The example loads the stream module dynamically from `/usr/lib64/nginx/modules/ngx_stream_module.so`: adjust this `load_module` line to the path of your image, or remove it if the module is built in (`nginx -V` lists the modules) |
| TLS | OpenSSL (or compatible) with TLS 1.2 and 1.3. Your hardening directives (`ssl_ciphers`, `ssl_ecdh_curve`...) can be added in the configuration of the values file |
| Security context | runs with any non-root UID (OpenShift `restricted-v2`: random UID, group 0), no capability, read-only root filesystem. The configuration only writes to `/tmp` (PID file, temporary files; `emptyDir` volume) and logs to stdout / stderr; it listens on ports above 1024 only |
| Startup | no initialization script needed: the image must not require its entrypoint to prepare files at start |
| Probes | the sidecar must listen on 8443 (TCP probes of the example) |
| Verification tools (optional) | `curl` and `bash` in the image, used by the checks of the [Verification](#verification) section; without them, run the checks from another pod |

Set the image in the copy of the values file (`tls-proxy`, and `certs-init` if you keep it: it only needs `sh` and
`cp`). Then deploy and run the checks of the [Verification](#verification) section.

### 3. Deploy

```bash
helm upgrade --install castimaging-v3 . -n <namespace> -f <your values> -f <your copy of values-tls-sidecar.yaml>
```

The certificates must be available before the pods start: Secrets `tls-sidecar-certs` (and `tls-sidecar-public` or
`tls-sidecar-public-<component>` with `tlsSidecar.publicCertificate: true`) with the `certs-init` of the example, or
your PKI.

On an existing release with `--reuse-values`, every field of `componentExtras` set by a previous release must be set
again (an absent field keeps its previous value): the example sets empty lists explicitly for this reason.

All the pods restart. The Routes change to `passthrough` (the `tls.certificate` / `tls.key` values are no longer used
by the Routes: the browsers get the certificate of the gateway sidecar, internal or public).

## Verification

We validated this setup on OpenShift (CRC, OVN-Kubernetes, `restricted-v2` SCC, `ReadOnlyRootFilesystem: true`)
with the Console, the Viewer, the MCP Server, the MCP Gatekeeper and ExtendProxy:

- functional tests through the browser: login, Console, application analysis (Console ↔ analysis node, ActiveMQ),
  import into the Viewer (viewer-etl ↔ Neo4j bolt), Viewer, AI assistant, MCP clients through the gateway
  (`/mcp`, `/mcp/gatekeeper`), ExtendProxy;
- every connection checked in the sidecar logs (each sidecar logs inbound and outbound requests and TCP sessions);
- established connections of each pod: only the TLS ports (8443/8444/8445) and PostgreSQL;
- Eureka registrations: all by Service name;
- NetworkPolicies, from a pod of the namespace:

  | Access | Result |
  |---|---|
  | application port through the pod IP or the Service (e.g. `http://console-control-panel:8098` without sidecar), Neo4j 7474 / bolt 7687 / file server 8888, ActiveMQ 2381 | blocked |
  | TLS port of a sidecar (certificate checked), local sidecar, PostgreSQL | allowed |

- full restart of the instance with the NetworkPolicies in place (probes, init containers, `keycloak-init` Job).

Commands you can use to check your deployment:

```bash
# Inbound / outbound traffic of a component (one line per request or TCP session)
oc logs deploy/console-control-panel -c tls-proxy --tail=20
# Clear text must be refused, TLS accepted (from the sidecar of a pod of the namespace)
oc exec deploy/viewer-api -c tls-proxy -- curl -s -o /dev/null -w '%{http_code}\n' --connect-timeout 4 \
  http://console-control-panel.<namespace>.svc.cluster.local:8098/actuator/health        # 000 (blocked)
oc exec deploy/viewer-api -c tls-proxy -- curl -s -o /dev/null -w '%{http_code}\n' --cacert /certs/ca.crt \
  https://console-control-panel.<namespace>.svc.cluster.local:8443/actuator/health       # 200
# Certificate presented to the browsers (public certificate with tlsSidecar.publicCertificate: true)
openssl s_client -connect <FrontEndHost hostname>:443 -servername <FrontEndHost hostname> </dev/null | grep -E '^(subject|issuer)='
```

## PostgreSQL

- **Embedded PostgreSQL**: `CastStorageService.ssl: true`. The server certificate is generated at start, and the
  server accepts only SSL connections from the other pods (`hostssl`).
- **External PostgreSQL (`CustomPostgres`)**: `CustomPostgres.ssl` enables SSL **with verification of the server
  certificate** (`sslmode` `verify-full`, or `verify-ca`) for all the components connecting to the server (new
  installations only). The CA chain of the server certificate (PEM: root and intermediate CAs) is mounted in
  `/etc/ssl/postgres` of these pods, and the connection settings point to it: `sslmode` / `sslrootcert` in the JDBC
  URLs (control-panel, Keycloak), `PGSSLMODE` / `PGSSLROOTCERT` for psql / pg_isready and the AI Manager (paths only,
  not the certificates), and an `sslconfig.ini` generated by the chart (`CASTCONNECTIONEXTRAPARAMETERS`) for the
  connections to the application schemas, the analysis engine, the dashboards and the ETL exporter.
  The CA chain comes from exactly one source:

  | Source | Use |
  |---|---|
  | `caVolume` | name of a pod volume already holding the chain, e.g. the in-memory `certs` volume filled by your Vault init container (below) |
  | `caSecret` | existing Secret (created by hand, or synchronized from Vault by an operator) |
  | `caCertificate` | PEM content in the values (the chart creates the Secret `postgres-ssl-ca`) |

  With your Vault init container (same mechanism as the certificates of the sidecars), the init container also writes
  the CA chain of the PostgreSQL server in the `certs` volume, e.g. `/certs/postgres-ca.crt`:
  ```yaml
  CustomPostgres:
    enable: true
    host: postgres.example.com      # lowercase, in the SAN of the server certificate (verify-full)
    port: 5432
    ssl:
      enable: true
      sslmode: verify-full
      caVolume: certs               # volume of componentExtras.<component>.extraVolumes
      caFile: postgres-ca.crt       # file name in the volume
  componentExtras:
    # Job initializing the server: no sidecar, only the Vault init container and the volume
    custom-postgres-init:
      extraInitContainers:
        - name: certs-init          # your Vault init container, writing /certs/postgres-ca.crt
          ...
      extraVolumes:
        - name: certs
          emptyDir: {medium: Memory, sizeLimit: 1Mi}
  ```
  The volume must exist in all the pods connecting to PostgreSQL: console-control-panel, console-service,
  console-analysis-node, console-dashboards, console-sso-service, viewer-etl, viewer-aimanager (all of them have the
  `certs` volume of the TLS sidecar example) and the Job `custom-postgres-init`. Its init container must write the
  chain before the init containers of the chart: the extra init containers are added first.
  The client certificates (mutual TLS) are not used.

## Known limitation

- **`CustomPostgres.ssl` on an existing installation**: control-panel stores the connection settings in the database
  at the first start (configuration of console-service and of the analysis nodes, SSL flag of the connections to the
  application schemas). Enabling it after the first start is not supported.
