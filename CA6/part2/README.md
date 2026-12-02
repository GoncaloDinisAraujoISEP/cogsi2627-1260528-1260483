# CA6 — Parte 2: Observabilidade como Código (Prometheus, Alertmanager e Grafana)

Este guia documenta, em formato de tutorial passo a passo, a extensão da plataforma de monitorização da Parte 1 para uma solução completa de **Observabilidade como Código** (*Observability as Code*) com **regras de gravação e alerta no Prometheus**, **encaminhamento e agrupamento no Alertmanager** e **dashboards reutilizáveis no Grafana**, mantendo toda a infraestrutura reproduzível a partir do repositório com `vagrant up`.

---

## 1. Visão Geral e Arquitetura

A Parte 2 reutiliza a topologia multi-VM da Parte 1 (`db`, `app`, `proxy`, `monitor`) e acrescenta na VM `monitor` o **Alertmanager** (porta `9093`) e o **Grafana** (porta `3000`), além das regras de avaliação no **Prometheus** (porta `9090`).

```text
+-----------------------------------------------------------------------------------+
|                     Infraestrutura Multi-VM (Vagrant + VirtualBox)                |
|                                                                                   |
|  +-----------------------+    +-----------------------+    +-------------------+  |
|  | VM db (192.168.56.41) |    | VM app (192.168.56.42)|    | VM proxy (.43)    |  |
|  | - H2 Server (:9092)   |    | - Bookstore (:8080)   |    | - Nginx (:80)     |  |
|  | - Node Exp. (:9100)   |    | - Node Exp. (:9100)   |    | - Node Exp (:9100)|  |
|  +-----------+-----------+    +-----------+-----------+    +---------+---------+  |
|              |                            |                          |            |
|              +----------------------------+--------------------------+            |
|                                           | Scrape (10s / 15s)                    |
|                                           v                                       |
|  +-----------------------------------------------------------------------------+  |
|  |                       VM monitor (192.168.56.44)                            |  |
|  |                                                                             |  |
|  |   +-------------------------+   Dispara Alertas   +----------------------+  |  |
|  |   |   Prometheus (:9090)    | ------------------> | Alertmanager (:9093) |  |  |
|  |   |   - prometheus.yml      |                     | - alertmanager.yml   |  |  |
|  |   |   - recording_rules.yml |                     | - Routing & Grouping |  |  |
|  |   |   - alerting_rules.yml  |                     +----------------------+  |  |
|  |   +------------+------------+                                               |  |
|  |                | PromQL Datasource (uid: prometheus)                        |  |
|  |                v                                                            |  |
|  |   +-------------------------+                                               |  |
|  |   |     Grafana (:3000)     | --> Dashboard Top-Down & Variáveis Drill-Down |  |
|  |   +-------------------------+     (env -> tier -> job -> instance)          |  |
|  +-----------------------------------------------------------------------------+  |
+-----------------------------------------------------------------------------------+
```

### Topologia de Máquinas Virtuais e Serviços

| VM | IP Privado | Recursos | Papel (`tier` / `role`) | Serviços e Portas |
|---|---|---|---|---|
| `db` | `192.168.56.41` | 1 vCPU, 1024 MB | `infrastructure` / `database` | H2 TCP Server (`9092`), Node Exporter (`9100`) |
| `app` | `192.168.56.42` | 2 vCPU, 2048 MB | `infrastructure` & `application` / `application` | Bookstore Spring Boot + Actuator (`8080`), Node Exporter (`9100`) |
| `proxy` | `192.168.56.43` | 1 vCPU, 512 MB | `infrastructure` / `proxy` | Nginx Reverse Proxy (`80`, bloqueia `/actuator/` com `403`), Node Exporter (`9100`) |
| `monitor` | `192.168.56.44` | 1 vCPU, 2048 MB | `monitoring` / `monitoring` | Prometheus (`9090`), Alertmanager (`9093`), Grafana (`3000`), Node Exporter (`9100`) |

### Estrutura de Ficheiros (`CA6/part2/`)

```text
CA6/part2/
├── alertmanager/
│   └── alertmanager.yml                              # Routing, grouping, políticas por severidade e inibição
├── config/
│   └── nginx/
│       └── bookstore.conf                            # Reverse proxy Nginx (403 em /actuator/)
├── grafana/
│   └── provisioning/
│       ├── datasources/
│       │   └── prometheus.yml                        # Datasource Prometheus (uid: prometheus)
│       └── dashboards/
│           ├── dashboards.yml                        # Provider declarativo de dashboards
│           └── json/
│               └── bookstore-observability.json      # Dashboard operacional com drill-down
├── prometheus/
│   ├── prometheus.yml                                # Scrape configs, integração Alertmanager e rule_files
│   └── rules/
│       ├── recording_rules.yml                       # Métricas pré-computadas (agregação e taxa)
│       └── alerting_rules.yml                        # 9 regras de alerta (disponibilidade, recursos, Bookstore)
├── provision/
│   ├── common.sh                                     # /etc/hosts e Node Exporter em todas as VMs
│   ├── db.sh                                         # H2 TCP Server + firewall ufw
│   ├── app.sh                                        # Compilação e serviço systemd da Bookstore
│   ├── proxy.sh                                      # Instalação e configuração do Nginx
│   └── monitor.sh                                    # Prometheus, Alertmanager, Grafana e validações CLI
├── images/                                           # Evidências visuais (01 a 13)
├── Vagrantfile                                       # Definição das 4 VMs Ubuntu 24.04
└── README.md                                         # Este tutorial e relatório técnico
```

---

## 2. Configuração Passo a Passo (Observability as Code)

### 2.1. Integração do Prometheus com Regras e Alertmanager

Em [`prometheus/prometheus.yml`](prometheus/prometheus.yml), mantiveram-se os alvos da Parte 1 (`prometheus`, `node` e `bookstore`) e adicionaram-se três elementos:
1. O bloco `alerting.alertmanagers` a apontar para `localhost:9093`.
2. O bloco `rule_files` a carregar `/etc/prometheus/rules/*.yml`.
3. O job `alertmanager` para monitorizar também a disponibilidade do próprio Alertmanager (totalizando **7 targets**).

```yaml
global:
  scrape_interval: 15s
  scrape_timeout: 10s
  evaluation_interval: 15s   # intervalo de avaliação das recording e alerting rules

# Ligação ao Alertmanager na mesma VM monitor
alerting:
  alertmanagers:
    - static_configs:
        - targets: ['localhost:9093']

# Ficheiros de regras pré-computadas e de alerta
rule_files:
  - /etc/prometheus/rules/*.yml

scrape_configs:
  - job_name: prometheus
    static_configs:
      - targets: ['localhost:9090']
        labels: { tier: monitoring, env: dev, role: monitoring }

  - job_name: alertmanager
    static_configs:
      - targets: ['localhost:9093']
        labels: { tier: monitoring, env: dev, role: monitoring }
  # ... (jobs node e bookstore iguais à Parte 1)
```

---

### 2.2. Recording Rules (Pré-computação de Métricas)

As *recording rules* em [`prometheus/rules/recording_rules.yml`](prometheus/rules/recording_rules.yml) pré-calculam expressões PromQL frequentes e dispendiosas a cada `15s`, mantendo as labels `job`, `instance`, `tier`, `env` e `role` para que possam ser filtradas nos dashboards e reutilizadas nos alertas:

- **Regras baseadas em agregação (`infrastructure_aggregations`)**:
  - `tier:up:sum` — número de alvos `UP` agrupados por `tier` e `env`.
  - `instance:node_memory_utilization:ratio` — percentagem de RAM utilizada por instância.
  - `instance:jvm_heap_used_bytes:sum` — soma da memória *heap* da JVM utilizada pela Bookstore.
- **Regras baseadas em taxa (`rate_metrics`)**:
  - `instance:node_cpu_utilization:rate5m` — percentagem média de CPU ocupada nos últimos 5 minutos.
  - `job:http_server_requests:rate1m` — taxa total de pedidos HTTP à Bookstore (excluindo `/actuator/**`).
  - `job:http_server_errors_5xx:rate1m` — taxa de erros HTTP `5xx` na Bookstore.
  - `bookstore:books_lookups:rate5m` — taxa de pesquisas por ID (`found` vs `not_found`) da métrica personalizada `bookstore_books_lookups_total`.

```yaml
groups:
  - name: infrastructure_aggregations
    rules:
      - record: tier:up:sum
        expr: sum by (tier, env) (up)

      - record: instance:node_memory_utilization:ratio
        expr: 100 * (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)

      - record: instance:jvm_heap_used_bytes:sum
        expr: sum by (job, instance, tier, env, role) (jvm_memory_used_bytes{job="bookstore", area="heap"})

  - name: rate_metrics
    rules:
      - record: instance:node_cpu_utilization:rate5m
        expr: 100 * (1 - avg by (job, instance, tier, env, role) (rate(node_cpu_seconds_total{mode="idle"}[5m])))

      - record: job:http_server_requests:rate1m
        expr: sum by (job, instance, tier, env, role) (rate(http_server_requests_seconds_count{job="bookstore", uri!~"/actuator.*"}[1m]))

      - record: job:http_server_errors_5xx:rate1m
        expr: sum by (job, instance, tier, env, role) (rate(http_server_requests_seconds_count{job="bookstore", status=~"5.."}[1m]))

      - record: bookstore:books_lookups:rate5m
        expr: sum by (job, instance, tier, env, role, result) (rate(bookstore_books_lookups_total[5m]))
```

---

### 2.3. Alerting Rules (Deteção de Anomalias)

Em [`prometheus/rules/alerting_rules.yml`](prometheus/rules/alerting_rules.yml) foram definidas **9 regras de alerta** organizadas em 3 grupos, cobrindo indisponibilidade de serviço, utilização elevada de recursos e comportamento anormal da Bookstore. Todas incluem `severity` (`warning` ou `critical`), `annotations` (`summary` e `description`) e duração `for` para evitar falsos positivos em picos momentâneos:

| Grupo | Alerta | Condição | `for` | `severity` |
|---|---|---|---|---|
| `service_availability` | `ServiceDown` | `up == 0` | `30s` | `critical` |
| `service_availability` | `BookstoreTierDegraded` | `tier:up:sum{tier="application"} < 1` | `1m` | `warning` |
| `resource_utilization` | `HighCpuUtilization` | `instance:node_cpu_utilization:rate5m > 80` | `2m` | `warning` |
| `resource_utilization` | `CriticalCpuUtilization` | `instance:node_cpu_utilization:rate5m > 95` | `1m` | `critical` |
| `resource_utilization` | `HighMemoryUtilization` | `instance:node_memory_utilization:ratio > 80` | `2m` | `warning` |
| `resource_utilization` | `CriticalMemoryUtilization` | `instance:node_memory_utilization:ratio > 90` | `1m` | `critical` |
| `bookstore_application` | `BookstoreHigh5xxErrorRate` | `job:http_server_errors_5xx:rate1m > 0` | `1m` | `critical` |
| `bookstore_application` | `BookstoreHighNotFoundRate` | `bookstore:books_lookups:rate5m{result="not_found"} > 0.5` | `1m` | `warning` |
| `bookstore_application` | `BookstoreHighLatency` | `histogram_quantile(0.95, ...) > 0.5` | `2m` | `warning` |

Excerto representativo das regras (uma por categoria):

```yaml
  - name: service_availability
    rules:
      - alert: ServiceDown
        expr: up == 0
        for: 30s
        labels:
          severity: critical
        annotations:
          summary: "Target {{ $labels.instance }} ({{ $labels.job }}) is down"
          description: "Prometheus cannot scrape {{ $labels.instance }} (job={{ $labels.job }}, tier={{ $labels.tier }}, role={{ $labels.role }}) for more than 30 seconds."

  - name: resource_utilization
    rules:
      - alert: HighCpuUtilization
        expr: instance:node_cpu_utilization:rate5m > 80
        for: 2m
        labels:
          severity: warning
        annotations:
          summary: "High CPU utilization on {{ $labels.instance }}"
          description: "CPU usage on {{ $labels.instance }} (role={{ $labels.role }}) is {{ printf \"%.1f\" $value }}% (> 80%) for 2 minutes."

  - name: bookstore_application
    rules:
      - alert: BookstoreHighLatency
        expr: histogram_quantile(0.95, sum by (le, job, instance, tier, env, role) (rate(http_server_requests_seconds_bucket{job="bookstore", uri!~"/actuator.*"}[5m]))) > 0.5
        for: 2m
        labels:
          severity: warning
        annotations:
          summary: "High HTTP p95 latency in Bookstore ({{ $labels.instance }})"
          description: "95th percentile HTTP request latency in Bookstore is {{ printf \"%.3f\" $value }}s (> 0.5s)."
```

---

### 2.4. Alertmanager (Routing, Grouping e Políticas por Severidade)

O ficheiro [`alertmanager/alertmanager.yml`](alertmanager/alertmanager.yml) recebe os alertas do Prometheus e aplica políticas distintas consoante a label `severity`:

- **Agrupamento base (`route`)**: agrupa por `['alertname', 'job', 'severity']` com `group_wait: 30s`, `group_interval: 5m` e `repeat_interval: 4h`.
- **Rota `severity="critical"` (`critical-alerts`)**: agrupa por `['alertname', 'instance']` com reação rápida (`group_wait: 10s`, `group_interval: 1m`) e reenvio frequente (`repeat_interval: 30m`).
- **Rota `severity="warning"` (`warning-alerts`)**: agrupa por `['alertname', 'job']` com janela mais ampla (`group_wait: 1m`, `group_interval: 5m`) e menor frequência (`repeat_interval: 4h`).
- **Inibição (`inhibit_rules`)**: se um alerta `critical` estiver ativo para o mesmo `alertname` e `instance` (por exemplo, `CriticalCpuUtilization`), o alerta `warning` correspondente (`HighCpuUtilization`) é automaticamente suprimido para evitar ruído duplicado.

```yaml
global:
  resolve_timeout: 5m

route:
  receiver: 'default-receiver'
  group_by: ['alertname', 'job', 'severity']
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 4h

  routes:
    - matchers:
        - severity="critical"
      receiver: 'critical-alerts'
      group_by: ['alertname', 'instance']
      group_wait: 10s
      group_interval: 1m
      repeat_interval: 30m

    - matchers:
        - severity="warning"
      receiver: 'warning-alerts'
      group_by: ['alertname', 'job']
      group_wait: 1m
      group_interval: 5m
      repeat_interval: 4h

inhibit_rules:
  - source_matchers:
      - severity="critical"
    target_matchers:
      - severity="warning"
    equal: ['alertname', 'instance']

receivers:
  - name: 'default-receiver'
  - name: 'critical-alerts'
  - name: 'warning-alerts'
```

*(Nota: conforme indicado no enunciado, a entrega efetiva a canais externos como e-mail ou Slack é opcional, pelo que os receivers permanecem declarativos e inspecionáveis via API/UI do Alertmanager e `amtool`.)*

---

### 2.5. Provisionamento do Grafana como Código e Princípios de Design

A instalação e configuração do Grafana na VM `monitor` são totalmente automáticas através de [`provision/monitor.sh`](provision/monitor.sh):

1. **Datasource declarativo** ([`grafana/provisioning/datasources/prometheus.yml`](grafana/provisioning/datasources/prometheus.yml)) com `uid: prometheus` determinístico:

```yaml
apiVersion: 1

datasources:
  - name: Prometheus
    uid: prometheus
    type: prometheus
    access: proxy
    url: http://localhost:9090
    isDefault: true
    editable: false
```

2. **Provider de dashboards** ([`grafana/provisioning/dashboards/dashboards.yml`](grafana/provisioning/dashboards/dashboards.yml)) a ler automaticamente os ficheiros JSON em `/etc/grafana/provisioning/dashboards/json`:

```yaml
apiVersion: 1

providers:
  - name: 'CA6 Bookstore Observability'
    orgId: 1
    folder: 'CA6 Observability'
    type: file
    disableDeletion: false
    updateIntervalSeconds: 30
    allowUiUpdates: true
    options:
      path: /etc/grafana/provisioning/dashboards/json
```

3. **Validação automática no provisionamento** ([`provision/monitor.sh`](provision/monitor.sh)): antes de reiniciar os serviços, o script executa `promtool check rules /etc/prometheus/rules/*.yml`, `promtool check config /etc/prometheus/prometheus.yml` e `amtool check-config /etc/prometheus/alertmanager.yml`, falhando imediatamente se existir algum erro de sintaxe.

#### Justificação do Design do Dashboard ([`bookstore-observability.json`](grafana/provisioning/dashboards/json/bookstore-observability.json))

Seguindo os princípios de observabilidade (hierarquia *top-down* e *Golden Signals* / método RED):

| Nível (Row) | Painéis | Tipo de Visualização & Justificação | Métricas / Regras Utilizadas |
|---|---|---|---|
| **1. Service Availability Overview** | `UP Targets`, `Availability by Tier`, `Target Availability Over Time` | `stat` para resposta imediata ("quantos serviços estão em cima?") com limiar verde/vermelho; `timeseries` com `stepAfter` para identificar o instante exato de uma queda. | `up`, `tier:up:sum` |
| **2. Infrastructure Resources (CPU & Memory)** | `CPU Utilization (%)`, `Memory Utilization (%)` | `timeseries` em percentagem (`0–100%`) com linhas de limiar alinhadas com os alertas (`80%` laranja, `90%/95%` vermelho) para correlacionar saturação com incidentes. | `instance:node_cpu_utilization:rate5m`, `instance:node_memory_utilization:ratio` |
| **3. Bookstore HTTP Traffic, Latency & Errors** | `Request Throughput (req/s)`, `HTTP p95 Latency`, `HTTP 5xx Error Rate` | `timeseries` seguindo o método **RED** (*Rate*, *Errors*, *Duration*): taxa por `method`/`uri`, percentil 95 de latência (melhor que a média para detetar caudas lentas, limiar `0.5s`) e taxa de erros `5xx`. | `http_server_requests_seconds_count`, `job:http_server_requests:rate1m`, `http_server_requests_seconds_bucket`, `job:http_server_errors_5xx:rate1m` |
| **4. Bookstore Application & JVM Metrics** | `Book Catalog Size`, `Books Added (15m)`, `Book Lookups by Result`, `Bookstore JVM Heap Used` | `stat` para contadores pontuais de negócio (tamanho do catálogo e livros criados); `timeseries` para evolução de pesquisas (`found` vs `not_found`) e consumo de *heap* JVM (`bytes`). | `bookstore_catalog_size`, `bookstore_books_added_total`, `bookstore:books_lookups:rate5m`, `instance:jvm_heap_used_bytes:sum` |

#### Variáveis de Template Encadeadas (*Drill-Down*)

No topo do dashboard foram configuradas 4 variáveis encadeadas (`includeAll: true`, `multi: true`, `allValue: ".*"`), permitindo navegar do nível global para a camada, serviço e instância individual:

```text
Environment ($env)  --->  Group / Tier ($tier)  --->  Job / Service ($job)  --->  Instance ($instance)
```

- `$env`: `label_values(up, env)`
- `$tier`: `label_values(up{env=~"$env"}, tier)`
- `$job`: `label_values(up{env=~"$env", tier=~"$tier"}, job)`
- `$instance`: `label_values(up{env=~"$env", tier=~"$tier", job=~"$job"}, instance)`

---

## 3. Tutorial de Execução e Validação Passo a Passo

### Pré-requisitos
- **Vagrant** e **VirtualBox** instalados no sistema anfitrião.

### Passo 1: Levantar toda a Infraestrutura como Código

```powershell
cd CA6\part2
vagrant up
vagrant status
```

O Vagrant cria as 4 VMs (`db`, `app`, `proxy`, `monitor`) na rede `192.168.56.0/24` e executa os scripts de provisionamento, compilando a Bookstore na VM `app` e validando todas as configurações na VM `monitor`.

### Passo 2: Validar Targets, Regras e Alertas no Prometheus

Aceder a <http://192.168.56.44:9090> no browser:
1. Em **Status → Targets**, confirmar os **7 targets** (`alertmanager`, `bookstore`, `prometheus` e os 4 `node`) no estado **UP** com as labels `env="dev"`, `tier`, `role` e `job`.
2. Em **Alerts**, confirmar que as **9 regras** estão carregadas no estado **Inactive** (`0 active`).
3. Em **Status → Rules**, confirmar que os 5 grupos (`bookstore_application`, `resource_utilization`, `service_availability`, `infrastructure_aggregations` e `rate_metrics`) estão ativos e no estado **OK**.

![Prometheus Targets UP](images/01-prometheus-targets.png)

***Figura 1** — Prometheus Targets: todos os 7 alvos monitorizados ativos (UP) e etiquetados por `tier`/`role`.*

![Prometheus Alerts Normal](images/02-prometheus-alerts-normal.png)

***Figura 2** — Prometheus Alerts (Estado Normal): todas as 9 regras de alerta carregadas e inativas (verde).*

![Prometheus Rules Part 1](images/03-prometheus-rules-1.png)

***Figura 3** — Prometheus Rules (Aplicação e Recursos): grupos `bookstore_application` e `resource_utilization` em estado OK.*

![Prometheus Rules Part 2](images/04-prometheus-rules-2.png)

***Figura 4** — Prometheus Rules (Disponibilidade e Recording Rules): grupos `service_availability`, `infrastructure_aggregations` e `rate_metrics` em estado OK.*

### Passo 3: Validar o Alertmanager

Aceder a <http://192.168.56.44:9093> ou inspecionar via `amtool` dentro da VM `monitor`:

```powershell
vagrant ssh monitor -c "amtool --alertmanager.url=http://localhost:9093 config show"
vagrant ssh monitor -c "amtool --alertmanager.url=http://localhost:9093 alert"
```

![Alertmanager Status](images/05-alertmanager-status.png)

***Figura 5** — Interface web / estado do Alertmanager ativo na porta 9093 da VM `monitor`.*

### Passo 4: Validar o Dashboard Grafana e o Drill-Down

Aceder a <http://192.168.56.44:3000> (credenciais padrão `admin` / `admin`) e abrir **Dashboards → CA6 Observability → CA6 Bookstore Operational Monitoring**:

1. Na vista global (`All` em todas as variáveis), confirmar os 7 alvos `UP`, as 3 camadas em `Availability by Tier` e os painéis de CPU, memória e JVM.
2. Selecionar `Group / Tier = application` no topo para validar o *drill-down* isolando apenas o serviço `bookstore` (`app:8080`).

![Grafana Dashboard Normal](images/06-grafana-normal.png)

***Figura 6** — Grafana Dashboard (Vista Global Normal): 7 alvos UP distribuídos pelas 3 camadas, recursos estáveis e métricas da JVM saudáveis.*

![Grafana Drill-Down Application](images/07-grafana-drilldown.png)

***Figura 7** — Grafana Drill-Down (`Group / Tier = application`): filtragem dinâmica isolando exclusivamente o serviço `bookstore` (`app:8080`).*

### Passo 5: Gerar Tráfego HTTP e Validar Throughput e Latência

Para validar os painéis de tráfego e latência p95 sob carga real, enviar pedidos para o endpoint `/books` através do proxy Nginx (`192.168.56.43`):

```bash
for i in $(seq 1 100); do
  curl -s http://192.168.56.43/books > /dev/null
  sleep 0.2
done
```

![Grafana HTTP Traffic](images/08-grafana-traffic.png)

***Figura 8** — Grafana sob Tráfego HTTP: registo imediato do pico de *Request Throughput* (~4.5 req/s) e da latência HTTP p95 (~14 ms).*

---

## 4. Experiência Controlada de Falha (Ciclo Completo)

Para demonstrar o fluxo completo de observabilidade (**deteção → geração de alerta → processamento no Alertmanager → investigação no dashboard → recuperação**), executaram-se dois cenários controlados.

### Cenário 1: Indisponibilidade de Serviço (`ServiceDown` e `BookstoreTierDegraded`)

Parou-se o serviço `bookstore` na VM `app` e acompanhou-se a transição `Inactive → Pending → Firing → Resolved`:

```powershell
# 1. Provocar a falha parando o serviço da aplicação
vagrant ssh app -c "sudo systemctl stop bookstore"

# 2. Aguardar ~45 segundos e observar Pending -> Firing no Prometheus e Grafana

# 3. Restaurar o serviço e validar a recuperação automática
vagrant ssh app -c "sudo systemctl start bookstore"
```

![Prometheus Alerts Pending](images/09-prometheus-alerts-pending.png)

***Figura 9** — Fase *Pending*: Prometheus deteta a falha de scrape (`up == 0`) e coloca `ServiceDown` em estado *Pending* (amarelo) durante a janela `for: 30s`.*

![Prometheus Alerts Firing](images/10-prometheus-alerts-firing.png)

***Figura 10** — Fase *Firing*: após ultrapassar a duração `for`, `ServiceDown` (`critical`) e `BookstoreTierDegraded` (`warning`) disparam a vermelho.*

![Grafana ServiceDown](images/11-grafana-servicedown.png)

***Figura 11** — Investigação no Grafana (`ServiceDown`): redução imediata para 6 UP Targets, com o indicador da camada `application` a passar para `0` a vermelho.*

### Cenário 2: Sobrecarga de CPU e Recuperação Total

Em complemento, gerou-se carga sintética de CPU na VM `app` para observar a correlação múltipla de disponibilidade e saturação de CPU no dashboard antes da recuperação total:

```powershell
vagrant ssh app -c "timeout 180 bash -c 'yes > /dev/null & yes > /dev/null & wait'"
```

![Grafana Failure & CPU Spike](images/12-grafana-cpu-spike.png)

***Figura 12** — Correlação Múltipla no Grafana: queda de disponibilidade (`application: 0` a vermelho) acompanhada de pico de utilização de CPU na VM `app` (81.6%).*

![Prometheus Alerts Resolved](images/13-prometheus-alerts-resolved.png)

***Figura 13** — Fase *Resolved* (`Inactive 9`): após reiniciar o serviço `bookstore` e cessar a carga de CPU, todos os alertas regressam automaticamente ao estado normal (verde).*

---

## 5. Análise de Solução Alternativa de Observabilidade

Embora a stack **Prometheus + Alertmanager + Grafana** seja o padrão *open-source* de referência para monitorização baseada em métricas (*pull model*), foram avaliadas alternativas para o mesmo contexto aplicacional:

| Critério de Avaliação | Prometheus + Alertmanager + Grafana (Base) | Grafana LGTM Stack (Loki, Grafana, Tempo, Mimir) | Elastic Observability (ELK + APM) | Datadog (SaaS Comercial) |
|---|---|---|---|---|
| **Modelo de Recolha** | Pull (HTTP scraping `/actuator/prometheus`, `:9100`) | Push / Pull híbrido (Agents / OpenTelemetry) | Push via Beats / Elastic Agent | Push via Datadog Agent (SaaS) |
| **Pilares Cobertos** | Métricas + Alertas + Dashboards | Logs + Métricas + Traces + Perfis | Logs + Métricas + Traces + APM | Full-stack (Logs, Métricas, APM, RUM) |
| **Escalabilidade Long-Term** | TSDB local na VM `monitor` | Alta (armazenamento distribuído em Object Storage) | Alta (cluster Elasticsearch) | Ilimitada (gerida pelo fornecedor) |
| **Complexidade Operacional** | Baixa / Média (3 serviços leves) | Alta (múltiplos microsserviços) | Elevada (gestão de JVM e índices) | Muito Baixa (zero manutenção de infra) |
| **Custo de Licenciamento** | 100% Open-Source (Gratuito) | Open-Source (AGPLv3) / Cloud | Freemium / Licenças Enterprise | Custo elevado por host e volume |

### Justificação e Trade-offs

- **Adequação ao cenário**: para uma arquitetura multi-VM de pequena/média dimensão com recursos limitados, Prometheus + Alertmanager + Grafana oferece o melhor equilíbrio entre leveza, reprodutibilidade declarativa em YAML/JSON e custo zero de licenciamento.
- **Limitações e evolução**: a solução atual armazena métricas apenas na TSDB local da VM `monitor` e não recolhe logs estruturados nem *distributed tracing*. Numa evolução para produção, a adoção de um **OpenTelemetry Collector** a enviar dados para a **Grafana LGTM Stack** (Mimir, Loki e Tempo) permitiria retenção distribuída e correlação entre métricas, logs e traces, preservando integralmente as regras PromQL e os dashboards já criados.

---

## 6. Versionamento e Entrega no Git

```bash
# 1. Confirmar ficheiros na branch part2
git status
git add CA6/README.md CA6/part2/

# 2. Registar commit da Parte 2
git commit -m "docs(ca6-part2): add complete observability-as-code tutorial and evidence"

# 3. Integrar em main e criar a tag ca6-part2
git checkout main
git merge part2
git tag -f ca6-part2
git push origin main
git push origin refs/tags/ca6-part2 -f
```

---

## 7. Autoavaliação do Grupo

| Elemento | Número | Contribuição Principal | Autoavaliação (%) |
|---|---|---|---|
| Gonçalo Dinis Araújo | `1260528` | CA6 Parte 1 — Instrumentação Spring Boot/Actuator, Node Exporter e configuração base do Prometheus | 50% |
| Pedro Barbosa | `1260483` | CA6 Parte 2 — Recording/Alerting Rules, Alertmanager, Dashboards Grafana, Simulação de Falhas e Relatório | 50% |
