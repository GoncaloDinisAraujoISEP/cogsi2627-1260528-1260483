# CA6 - Part 1: Monitoring with Prometheus

This part deploys the Bookstore application in a multi-VM environment (database, application and reverse proxy in separate VMs, as in CA2 Part 2) and adds a dedicated Prometheus server that collects infrastructure metrics (Node Exporter) and application metrics (Spring Boot Actuator + Micrometer). Everything is created from the repository with `vagrant up`, and every monitoring configuration file is versioned.

## Architecture

| VM | IP | Services | Ports |
|---|---|---|---|
| `db` | 192.168.56.41 | H2 database (TCP server), Node Exporter | 9092, 9100 |
| `app` | 192.168.56.42 | Bookstore (Spring Boot), Node Exporter | 8080, 9100 |
| `proxy` | 192.168.56.43 | Nginx reverse proxy, Node Exporter | 80, 9100 |
| `monitor` | 192.168.56.44 | Prometheus, Node Exporter | 9090, 9100 |

```
browser ──► proxy:80 ──► app:8080 ──► db:9092
                            ▲            
monitor (Prometheus) ───────┤  scrapes app:8080/actuator/prometheus
                            └─ scrapes :9100 on db, app, proxy and monitor
```

Allowed communication:

| From | To | Port | Why |
|---|---|---|---|
| host | proxy | 80 | public entry point of the application |
| proxy | app | 8080 | reverse proxy |
| app | db | 9092 | JDBC connection to H2 (only the app is allowed by `ufw`) |
| monitor | all VMs | 9100 | Node Exporter |
| monitor | app | 8080 | `/actuator/prometheus` |
| host | monitor | 9090 | Prometheus web UI |

The proxy returns `403` for `/actuator/**`, so health and metrics endpoints are not exposed to users. Prometheus scrapes the app directly over the private network.

## Files

```
CA6/
├── .gitattributes                 # LF line endings for scripts, even on a Windows clone
├── bookstore/                     # copy of CA1/part2, instrumented with Micrometer
└── part1/
    ├── Vagrantfile
    ├── provision/
    │   ├── common.sh              # every VM: /etc/hosts names, Node Exporter
    │   ├── db.sh                  # H2 server + ufw
    │   ├── app.sh                 # builds the Bookstore from the repo, systemd service
    │   ├── proxy.sh               # Nginx
    │   └── monitor.sh             # Prometheus
    ├── config/nginx/bookstore.conf
    ├── images/                    # screenshots used in this README
    └── prometheus/prometheus.yml  # Prometheus configuration (as code)
```

The Bookstore was copied from `CA1/part2` to `CA6/bookstore`, so CA1 (built by the CA5 pipeline) is not changed.

## 1. Instrument the Bookstore

### Dependency and Actuator settings

The Prometheus registry is added to [`gradle/libs.versions.toml`](../bookstore/gradle/libs.versions.toml) and [`build.gradle`](../bookstore/build.gradle). Its version comes from the Spring Boot BOM:

```toml
micrometer-registry-prometheus = { module = "io.micrometer:micrometer-registry-prometheus" }
```

```groovy
runtimeOnly libs.micrometer.registry.prometheus
```

It is `runtimeOnly` because the code only uses the Micrometer API (`Counter`, `Timer`, `Gauge`), which already comes with the Actuator. The registry is what creates the `/actuator/prometheus` endpoint.

In [`application.properties`](../bookstore/src/main/resources/application.properties):

```properties
management.endpoints.web.exposure.include=health,info,prometheus
management.metrics.tags.application=bookstore
management.metrics.distribution.percentiles-histogram.http.server.requests=true
```

| Property | Purpose |
|---|---|
| `exposure.include` | exposes `/actuator/prometheus` (closed by default) |
| `tags.application` | adds `application="bookstore"` to every application metric |
| `percentiles-histogram` | publishes latency buckets for HTTP requests, used for percentiles in Part 2 |

### Application-specific metrics

[`BookController`](../bookstore/src/main/java/com/example/bookstore/controller/BookController.java) registers its own meters through the injected `MeterRegistry`:

```java
this.booksAdded = Counter.builder("bookstore.books.added")
        .description("Books created through the API")
        .register(registry);
this.lookupsFound = Counter.builder("bookstore.books.lookups")
        .tag("result", "found")
        .register(registry);
this.lookupsNotFound = Counter.builder("bookstore.books.lookups")
        .tag("result", "not_found")
        .register(registry);
this.listTimer = Timer.builder("bookstore.books.list")
        .description("Time to read the full book list from the database")
        .register(registry);
Gauge.builder("bookstore.catalog.size", repo, r -> r.count())
        .description("Books currently stored in the catalog")
        .register(registry);
```

| Micrometer meter | Prometheus metric | Type | Measures |
|---|---|---|---|
| `bookstore.books.added` | `bookstore_books_added_total` | Counter | books created (`POST /books`) |
| `bookstore.books.lookups` | `bookstore_books_lookups_total{result}` | Counter | lookups by id, `found` or `not_found` |
| `bookstore.books.list` | `bookstore_books_list_seconds_*` | Timer | time to read the book list from the database |
| `bookstore.catalog.size` | `bookstore_catalog_size` | Gauge | books currently in the database |

They complement the metrics that Spring Boot Actuator provides automatically (`http_server_requests_*`, `jvm_*`, `process_*`, `hikaricp_*`). An unknown id now returns `404` instead of `500`, and is counted as `not_found`.

The counter was first named `bookstore.books.created`, but it never appeared in Prometheus with that name: the Prometheus client used by Spring Boot 3.3 treats `_created` as a reserved suffix (OpenMetrics uses it for the counter creation timestamp) and strips it. It was renamed to `bookstore.books.added`.

## 2. Infrastructure with Vagrant

The [`Vagrantfile`](Vagrantfile) defines the four VMs from one table, pinned to `bento/ubuntu-24.04` version `202510.26.0`:

```ruby
VMS = {
  "db"      => { ip: "192.168.56.41", cpus: 1, memory: 1024 },
  "app"     => { ip: "192.168.56.42", cpus: 2, memory: 2048 },
  "proxy"   => { ip: "192.168.56.43", cpus: 1, memory: 512 },
  "monitor" => { ip: "192.168.56.44", cpus: 1, memory: 1536 },
}
```

Every VM runs `provision/common.sh` and then its own script. The order of the table matters: `db` starts before `app`. The app VM gets 2 CPUs and 2 GB because it compiles the project with Gradle. It is also the only VM that mounts `../bookstore`.

| Script | What it does |
|---|---|
| [`common.sh`](provision/common.sh) | adds the VM names to `/etc/hosts` (once) and installs `prometheus-node-exporter` on port 9100 |
| [`db.sh`](provision/db.sh) | downloads H2 2.2.224 (the version used by the app), runs it as a TCP server under a `systemd` unit and a dedicated user; `ufw` only allows 9092 from `app` and 9100 from `monitor` |
| [`app.sh`](provision/app.sh) | copies the source out of the synced folder, builds it with `./gradlew bootJar`, creates the `bookstore` service with `SPRING_DATASOURCE_URL=jdbc:h2:tcp://db:9092/bookstore` and an `ExecStartPre` that waits for the H2 port, then waits for `/actuator/health` to be `UP` |
| [`proxy.sh`](provision/proxy.sh) | installs Nginx with [`bookstore.conf`](config/nginx/bookstore.conf) (proxy to `app:8080`, `403` for `/actuator/`) |
| [`monitor.sh`](provision/monitor.sh) | installs Prometheus, copies [`prometheus.yml`](prometheus/prometheus.yml) from the repository, validates it with `promtool check config` and restarts the service |

Since the app is built inside the VM from the repository contents, the whole deployment is reproducible with:

```powershell
cd CA6\part1
vagrant up
```

To change the Prometheus configuration, the file is edited in the repository and applied with `vagrant provision monitor`.

**Application through the proxy.** `http://192.168.56.43/books` returns the book list, so the whole chain proxy → app → db works. The ids jump from 6 to 52 because H2 reserves blocks of ids and discards the rest of a block when the connection is restarted.

![http://192.168.56.43/books through the proxy](images/books-proxy.png)

**Actuator blocked at the proxy.** The same path through the proxy returns `403 Forbidden` from Nginx: metrics and health data are not exposed to users.

![http://192.168.56.43/actuator/prometheus blocked by the proxy](images/actuator-403.png)

**Metrics on the app VM.** Read directly on port 8080 (the path Prometheus uses), the endpoint lists the custom meters `bookstore_books_added_total`, `bookstore_books_list_seconds`, `bookstore_books_lookups_total{result=...}` and `bookstore_catalog_size` next to the ones Spring Boot adds on its own (`application_*`, `disk_*`, `executor_*`, `hikaricp_*`). Every series carries `application="bookstore"`, from `management.metrics.tags.application`.

![http://192.168.56.42:8080/actuator/prometheus with the bookstore_ metrics](images/app-metrics.png)

## 3. Prometheus configuration

[`prometheus/prometheus.yml`](prometheus/prometheus.yml):

```yaml
global:
  scrape_interval: 15s
  scrape_timeout: 10s
  evaluation_interval: 15s

scrape_configs:
  - job_name: prometheus
    static_configs:
      - targets: ['localhost:9090']
        labels: { tier: monitoring, env: dev, role: monitoring }

  - job_name: node
    static_configs:
      - targets: ['db:9100']
        labels: { tier: infrastructure, env: dev, role: database }
      - targets: ['app:9100']
        labels: { tier: infrastructure, env: dev, role: application }
      - targets: ['proxy:9100']
        labels: { tier: infrastructure, env: dev, role: proxy }
      - targets: ['monitor:9100']
        labels: { tier: infrastructure, env: dev, role: monitoring }

  - job_name: bookstore
    metrics_path: /actuator/prometheus
    scrape_interval: 10s
    static_configs:
      - targets: ['app:8080']
        labels: { tier: application, env: dev, role: application }
```

### Justifications

| Decision | Justification |
|---|---|
| **Dedicated `monitor` VM** | if the app or the database fail, Prometheus keeps running and can detect the failure; it also does not take CPU or memory from the services it measures |
| **Global `scrape_interval` of 15 s** | the Prometheus default, a balance between resolution and load; enough for host metrics, which change slowly |
| **10 s for `bookstore`** | HTTP traffic changes faster; more samples improve `rate()` results and a failure of the app is detected sooner |
| **`scrape_timeout` of 10 s** | lower than both intervals, so a slow target never overlaps the next scrape |
| **One job per exporter** | `prometheus`, `node` and `bookstore`: the `job` label tells where a metric comes from |
| **Host names instead of IPs** | the `instance` label is readable (`app:8080`, `db:9100`); names come from `/etc/hosts`, created by `common.sh` |

### Labels

| Label | Values | Purpose |
|---|---|---|
| `tier` | `application`, `infrastructure`, `monitoring` | the required separation between application and infrastructure services; `monitoring` keeps Prometheus itself apart |
| `env` | `dev` | prepares the environment variable of the Part 2 dashboards |
| `role` | `database`, `application`, `proxy`, `monitoring` | the function of each host, e.g. to see only the CPU of the database VM |

**Targets page.** The three jobs (`bookstore`, `node`, `prometheus`) are listed with 1/1, 4/4 and 1/1 targets UP. Each row shows the scraped endpoint, the time since the last scrape and the labels added in `prometheus.yml` (`tier`, `env`, `role`) next to the automatic `job` and `instance`.

![Status → Targets, 6/6 targets UP with tier, env and role](images/targets.png)

The Prometheus package from Ubuntu uses the classic web UI, where the targets page is reached through **Status → Targets**.

## 4. Exploring metrics with PromQL

Traffic was generated through the proxy so that request metrics have values:

```bash
while true; do
  curl -s http://192.168.56.43/books > /dev/null
  curl -s http://192.168.56.43/books/1 > /dev/null
  curl -s http://192.168.56.43/books/999 > /dev/null
  sleep 0.5
done
```

```bash
for i in $(seq 1 5); do
  curl -s -X POST -H "Content-Type: application/json" \
    -d "{\"title\":\"Book $i\",\"author\":\"CA6\",\"price\":10}" http://192.168.56.43/books > /dev/null
done
```

`rate()` and `increase()` only consider the samples inside their window (`[1m]`, `[5m]`), so the queries were run while the loop was running. Without recent traffic they return 0, and a division of two rates returns `NaN` (0/0).

| Category | PromQL | Result |
|---|---|---|
| Availability | `up` | 6 series, all `1` |
| Availability by tier | `sum by (tier) (up)` | application 1, infrastructure 4, monitoring 1 |
| CPU | `100 * (1 - avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[5m])))` | between 1.7% (proxy) and 4% (db) |
| Memory | `100 * (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)` | between 27% (monitor) and 43% (db) |
| JVM heap | `sum by (instance) (jvm_memory_used_bytes{area="heap"})` | about 43.6 MB |
| JVM GC | `rate(jvm_gc_pause_seconds_sum[5m])` | about 0.0002 s of GC per second (G1 young generation) |
| HTTP throughput | `sum by (uri) (rate(http_server_requests_seconds_count{job="bookstore"}[1m]))` | `/books/{id}` 3.2 req/s, `/books` 1.6 req/s, `/actuator/prometheus` 0.1 req/s |
| HTTP latency | `rate(http_server_requests_seconds_sum{uri="/books"}[1m]) / rate(http_server_requests_seconds_count{uri="/books"}[1m])` | GET about 16 ms; POST `NaN` (no POST in the last minute) |
| Books created | `increase(bookstore_books_added_total[15m])` | about 5 (the 5 POST requests) |
| Lookups | `sum by (result) (rate(bookstore_books_lookups_total[5m]))` | `found` and `not_found` about 0.55/s each |
| Catalog size | `bookstore_catalog_size` | 7 (2 initial books + 5 created) |

**`up`.** One series per target, all with value `1`. The labels show which job and tier each target belongs to.

![up](images/promql-up.png)

**`sum by (tier) (up)`.** The same data grouped by the `tier` label: 1 application target, 4 infrastructure targets and 1 monitoring target UP. This is the query that separates application from infrastructure services.

![sum by (tier) (up)](images/promql-up-tier.png)

**CPU usage per VM.** `rate()` of the idle CPU time over 5 minutes, turned into a busy percentage. All VMs are below 4%, as expected for a lab environment with light traffic.

![CPU usage per VM](images/promql-cpu.png)

**Memory usage per VM.** Between 27% (monitor) and 43% (db). The db VM has the highest share because it has only 1 GB and runs a JVM (the H2 server).

![memory usage per VM](images/promql-memory.png)

**JVM heap of the Bookstore.** About 43.6 MB of heap in use, summed over all heap pools. Only the app target appears, since it is the only JVM that exposes JVM metrics.

![JVM heap used](images/promql-heap.png)

**Garbage collection time.** About 0.0002 seconds of GC pause per second (0.02% of the time), all from G1 young-generation collections. GC is not a bottleneck.

![JVM GC pause rate](images/promql-gc.png)

**Requests per second by endpoint.** With the traffic loop running: `/books/{id}` about 3.2 req/s (two lookups per iteration), `/books` about 1.6 req/s and `/actuator/prometheus` 0.1 req/s, which is Prometheus scraping every 10 s. Spring groups all ids under the template `/books/{id}`, which keeps the number of series small.

![requests per second by uri](images/promql-throughput.png)

**Average latency of `/books`.** The GET series is about 0.016 s (16 ms). The POST series is `NaN` because there were no POST requests in the last minute (0 divided by 0).

![average latency of /books](images/promql-latency.png)

**Books created in the last 15 minutes.** About 5, matching the 5 POST requests. The value has decimals because `increase()` extrapolates to the whole window.

![increase of bookstore_books_added_total](images/promql-books-added.png)

**Lookups by result.** `found` and `not_found` are both about 0.55/s, because each loop iteration looks up an existing id (1) and a missing one (999). The value is lower than in the throughput query because the window is 5 minutes and includes time before the loop started.

![lookups by result](images/promql-lookups.png)

**Books in the catalog.** The gauge reads 7: the 2 books inserted at start-up plus the 5 created through the API.

![bookstore_catalog_size](images/promql-catalog.png)

## 5. Failure detection

The monitored component stopped was the Bookstore service on the app VM.

**Before the failure.** `bookstore (1/1 up)` and all other targets UP.

![bookstore 1/1 up](images/targets.png)

The failure was caused with:

```powershell
vagrant ssh app -c "sudo systemctl stop bookstore"
```

**During the failure.** After the next scrape (at most 10 s), Prometheus marks the target as DOWN: `bookstore (0/1 up)` in red, state DOWN and the error `dial tcp 192.168.56.42:8080: connect: connection refused`. The VM answers, but nothing listens on port 8080.

![bookstore 0/1 up, connection refused](images/failure-during-targets.png)

**`up{job="bookstore"}` during the failure.** The value is `0`. This is the series an alert for service unavailability will use in Part 2.

![up{job="bookstore"} = 0](images/failure-during-up.png)

The `app:9100` target (Node Exporter on the same VM) stayed UP during the failure: the host was healthy and only the application was down. This is the distinction that the `tier` label makes visible.

The service was started again with:

```powershell
vagrant ssh app -c "sudo systemctl start bookstore"
```

About 30 seconds later (Spring Boot start-up), the target is UP again. The books created before the failure are still listed after the restart, because the data lives in the H2 server on the db VM and not in the application.

**After recovery.** The PowerShell window shows the `stop` and `start` commands; the `bookstore` target is back to `1/1 up` with no error.

![bookstore 1/1 up, with the stop and start commands](images/failure-after-targets.png)

**`up{job="bookstore"}` after recovery.** Back to `1`.

![up{job="bookstore"} = 1](images/failure-after-up.png)

## 6. Problems found

| Problem | Cause | Fix |
|---|---|---|
| `bookstore_books_created_total` not found | `_created` is a reserved suffix and is stripped by the Prometheus client | counter renamed to `bookstore.books.added` |
| `rate()` queries returned 0 and latency `NaN` | the traffic had been generated before the query window | queries run while traffic is being generated |
| `/targets` returned `404` | the Ubuntu package ships the classic UI | page opened through **Status → Targets** |
| `vagrant provision app` failed with `timeout during server version negotiating` | the app VM did not answer SSH in time (host under load) | provisioning run again once the VM answered |

## 7. Tag

```bash
git tag ca6-part1
git push origin refs/tags/ca6-part1
```

## Self-assessment

| Member | No. | Contribution |
|---|---|---|
| Gonçalo Dinis Araújo | 1260528 | 50% |
| Pedro Barbosa | 1260483 | 50% |
