# CA6 — Solução Alternativa de Observabilidade (Telegraf + InfluxDB 2.x)

Este diretório implementa uma solução alternativa de *Observability as Code* baseada em **Telegraf 1.32** e **InfluxDB 2.7** (executada via Docker Compose em `CA6/alternative/`), substituindo integralmente a stack da Parte 2 (**Prometheus + Alertmanager + Grafana**) sem repetir nenhuma dessas ferramentas e monitorizando os mesmos endpoints das 4 VMs Vagrant (`192.168.56.41` a `.44`) e da aplicação Bookstore.

## 1. Resumo da Implementação

| Componente / Critério | Estado | Observação |
|---|---|---|
| **VMs Vagrant (Parte 2)** | Ativas (`running`) | `db` (.41), `app` (.42), `proxy` (.43) e `monitor` (.44) em execução no VirtualBox. |
| **Firewall VM `db` (`:9100`)** | Autorizada (`.1`) | Regra `ufw` adicionada para permitir *scrape* a partir de `192.168.56.1` na porta `9100`. |
| **Contentores Docker** | Healthy / Up | `ca6-alt-influxdb` (`healthy`) e `ca6-alt-telegraf` (`Up`) operacionais. |
| **Provisionamento IaC** | Aplicado via template | Buckets, Flux task, variáveis, 4 *checks*, 2 *notification rules* e dashboard criados. |

---

## 2. Arquitetura, Estrutura de Ficheiros e Equivalências

```text
+-------------------------------------------------------------------+
|               VMs Vagrant da Parte 2 (VirtualBox)                 |
|  db (.41:9100) | app (.42:9100, :8080) | proxy (.43:9100, :80)    |
|                          | monitor (.44:9100)                     |
+--------------------------+----------------------------------------+
                           | Scrape HTTP via rede host-only (192.168.56.1)
                           v
+-------------------------------------------------------------------+
|               Docker Compose no Host (CA6/alternative/)           |
|                                                                   |
|  +------------------------+      HTTP Write     +--------------+  |
|  | Telegraf (telegraf.conf)| -----------------> | InfluxDB 2.x |  |
|  | - inputs.prometheus    |                     | (:8086)      |  |
|  | - inputs.http_response |                     | - TSDB       |  |
|  +------------------------+                     | - Flux Tasks |  |
|                                                 | - Checks     |  |
|                                                 | - Dashboards |  |
|                                                 +--------------+  |
+-------------------------------------------------------------------+
```

### Estrutura de Ficheiros (`CA6/alternative/`)

```text
CA6/alternative/
├── docker-compose.yml                              # Orquestração InfluxDB 2.7 + Telegraf 1.32
├── env.example                                     # Modelo de variáveis de ambiente (copiar para .env)
├── telegraf/
│   └── telegraf.conf                               # Scraping das 4 VMs (:9100, :8080/actuator/prometheus, :80/books)
├── influxdb/
│   ├── init-observability.sh                       # Script de inicialização automática no primeiro arranque
│   └── templates/
│       └── observability-template.yml              # Template IaC: bucket, task, variáveis, checks, regras e dashboard
├── images/                                         # Capturas de ecrã de validação (01 a 07 + falha)
└── README.md                                       # Este tutorial, comparação e reflexão
```

### Mapeamento de Componentes face à Parte 2

| Função de Observabilidade | Parte 2 (Base) | Solução Alternativa (`CA6/alternative/`) |
|---|---|---|
| **Recolha / Scraping** | Prometheus (`scrape_configs`) | **Telegraf** (`[[inputs.prometheus]]` + `[[inputs.http_response]]`) em [`telegraf/telegraf.conf`](telegraf/telegraf.conf) |
| **Armazenamento (TSDB)** | Prometheus TSDB local | **InfluxDB 2.x** (buckets `observability` e `observability_downsampled`) |
| **Pré-computação (Recording Rules)** | `recording_rules.yml` (PromQL) | **InfluxDB Flux Task** (`downsample_observability_1m`) |
| **Deteção de Anomalias (Alerting)** | `alerting_rules.yml` + **Alertmanager** | **InfluxDB Threshold & Deadman Checks** + **Notification Rules** (`CRIT` `1m` vs `WARN` `5m`) |
| **Visualização e Drill-Down** | **Grafana** (JSON + variáveis) | **InfluxDB Dashboards UI** + variáveis Flux (`tier` → `target_host`) em [`observability-template.yml`](influxdb/templates/observability-template.yml) |

---

## 3. Tutorial Passo a Passo: Arranque, Firewall e Correções

### Pré-requisitos
1. As 4 VMs de `CA6/part2/` em execução (`vagrant up` em `CA6/part2/`).
2. **Docker** (Docker Desktop / Docker Engine com `docker compose`) instalado no anfitrião.

### Passo 1: Verificar VMs e Autorizar Scrape na Firewall `ufw` da VM `db`

Na Parte 2, a regra de firewall em `CA6/part2/provision/db.sh` restringe a porta `9100` apenas ao IP da VM `monitor` (`192.168.56.44`). Como o contentor Telegraf corre no anfitrião e acede à rede privada VirtualBox através do gateway `192.168.56.1`, é necessário autorizar esse IP na `db` (sem alterar os ficheiros de `CA6/part2/`):

```powershell
cd CA6\part2
vagrant status
vagrant ssh db -c "sudo ufw allow from 192.168.56.1 to any port 9100 proto tcp"
```

![Estado das VMs Vagrant](images/01-vagrant-status.png)

**Figura 1 - Estado das 4 máquinas virtuais Vagrant (`vagrant status`)**

Verificação do estado *running* das VMs `db`, `app`, `proxy` e `monitor` no VirtualBox antes do arranque da stack alternativa, após autorização da porta `9100` na VM `db` para o gateway `192.168.56.1`.

### Problemas Encontrados e Correções no Template IaC

Durante os primeiros testes de arranque do `influxdb:2.7`, o script `init-observability.sh` falhou na aplicação do template `observability-template.yml` por dois motivos específicos do schema do InfluxDB 2.x:

- **`NotificationEndpointHTTP`:** o campo `type` num `NotificationEndpointHTTP` define o método de autenticação (`basic`, `bearer` ou `none`) e não o protocolo HTTP; a substituição de `type: http` por `type: none` resolveu a validação do endpoint local.
- **`CheckThreshold` `check-high-memory`:** o motor de *checks* do InfluxDB 2.x exige que a consulta Flux devolva um único campo (`_field`) e estrutura compatível; a substituição da junção com `join()` por uma consulta de campo único (`node_memory_MemAvailable_bytes` com `aggregateWindow` e `map` para `mem_used_pct`) permitiu criar o *check* sem erro de múltiplos campos.

### Passo 2: Configurar Variáveis e Arrancar a Stack Alternativa

As credenciais e o token não ficam *hardcoded* em `docker-compose.yml`, sendo lidos a partir de um ficheiro local `.env` (ignorado pelo Git). Para reproduzir o ambiente:

```powershell
cd ..\alternative
copy env.example .env
```

Preencher o ficheiro `.env` com os valores de acesso do laboratório (ou manter os seguintes valores para reprodução imediata):

- `INFLUX_USER=admin`
- `INFLUX_PASSWORD=adminpassword`
- `INFLUX_ORG=ca6`
- `INFLUX_BUCKET=observability`
- `INFLUX_TOKEN=ca6-alternative-super-secret-token`

De seguida, arrancar os contentores:

```powershell
docker compose up -d
docker ps
```

No primeiro arranque, o contentor `ca6-alt-influxdb` inicializa a organização `ca6`, o bucket `observability` (retenção de 7 dias) e executa [`init-observability.sh`](influxdb/init-observability.sh), aplicando [`observability-template.yml`](influxdb/templates/observability-template.yml) via `influx apply --force yes`.

---

## 4. Evidências de Execução e Interface InfluxDB 2.x

Após a correção do template e a criação limpa dos volumes, ambos os contentores ficaram operacionais, permitindo validar a recolha nos buckets, o dashboard provisionado e as políticas de alerta.

![Arranque dos contentores](images/02-docker-compose-up.png)

**Figura 2 - Arranque e estado dos contentores (`docker compose up -d` e `docker ps`)**

Contentor `ca6-alt-influxdb` em estado *healthy* (porta `8086`) e `ca6-alt-telegraf` ativo (*Up*), comprovando a inicialização limpa da stack sem erros.

Para confirmar os logs de recolha do Telegraf a partir do terminal:

```powershell
docker compose logs --tail=30 telegraf
```

De seguida, aceder a **<http://localhost:8086>** no browser e autenticar com `admin` / `adminpassword`.

![InfluxDB Data Explorer](images/03-influxdb-data-explorer.png)

**Figura 3 - Data Explorer do InfluxDB 2.x com buckets e medições recolhidas**

Listagem dos buckets `observability`, `observability_downsampled`, `_monitoring` e `_tasks`, com as medições `http_response` e `prometheus` disponíveis para consulta.

![InfluxDB Checks](images/04-influxdb-checks.png)

**Figura 4 - Alertas (Checks): os 4 checks provisionados automaticamente via código**

Visualização de *Bookstore Service Availability*, *High CPU Utilization*, *High Memory Utilization* e *Target Deadman Check* ativos e com execuções registadas.

![InfluxDB Notification Rules](images/05-influxdb-notification-rules.png)

**Figura 5 - Alertas (Notification Rules): políticas de notificação configuradas**

Regras *Critical Alerts Policy (Fast)* (`every: 1m`) e *Warning Alerts Policy (Batched)* (`every: 5m`) ativas e associadas ao endpoint local.

![Dashboard InfluxDB](images/06-influxdb-dashboard.png)

**Figura 6 - Dashboard provisionado: CA6 Bookstore - Telegraf & InfluxDB 2.x**

Vista do dashboard com variáveis de *drill-down* (`target_host=app`, `tier=application`), cartões de estado (HTTP `200`, catálogo com 2 livros) e evolução da utilização de memória.

### Passo 3: Testar Tráfego HTTP e Simulação de Falha

Para validar o comportamento dinâmico do dashboard e do *check* `Bookstore Service Availability`:

```bash
# Gerar tráfego HTTP para observar o aumento em "Bookstore HTTP Request Rate (req/s)"
for i in $(seq 1 60); do
  curl -s http://192.168.56.43/books > /dev/null
  sleep 0.2
done
```

```powershell
# Simular falha na Bookstore e validar o check CRIT no InfluxDB UI (Alerts -> Alert History)
cd ..\part2
vagrant ssh app -c "sudo systemctl stop bookstore"
# Aguardar ~30-60s e observar "Bookstore Service Availability" a passar de OK para CRIT
vagrant ssh app -c "sudo systemctl start bookstore"
# Aguardar ~30-60s e observar o regresso ao estado OK
```

![InfluxDB Alert History](images/08-influxdb-alert-history.png)
**Figura X - Histórico de estados de alertas (Alerts → Alert History) no InfluxDB UI a evidenciar a transição completa do check `Bookstore Service Availability`: estado inicial `ok` (23:08:00), disparo de alerta crítico `crit` após a paragem do serviço `bookstore` (23:08:30) e retorno automático a `ok` após a sua reposição (23:09:30).**

---

## 5. Consumo de Recursos e Comparação face à Parte 2

A medição instantânea via `docker stats --no-stream` confirma um consumo moderado e previsível dos dois contentores no anfitrião, sem sobrecarregar as VMs Vagrant existentes.

![Docker stats](images/07-docker-stats.png)

**Figura 7 - Consumo de CPU e memória dos contentores (`docker stats --no-stream`)**

`ca6-alt-telegraf` a utilizar `321.6 MiB` (`2.03%` de `15.47 GiB`) e `0.07%` de CPU; `ca6-alt-influxdb` a utilizar `162.8 MiB` (`1.03%` de `15.47 GiB`) e `0.32%` de CPU.

### Resumo Comparativo Lado a Lado

| Critério | Parte 2 (Prometheus + Alertmanager + Grafana) | Alternativa (Telegraf + InfluxDB 2.x) |
|---|---|---|
| **Modelo de recolha** | *Pull* nativo ao endpoint `/metrics` / `/actuator/prometheus` | *Scrape* periódico pelo Telegraf + *push* para InfluxDB 2.x (`inputs.prometheus` + `http_response`) |
| **Linguagem de query** | **PromQL** (concisa, orientada a séries temporais e taxas) | **Flux** (funcional/pipeline, mais verbosa para joins e derivados) |
| **Pré-computação** | *Recording rules* (`recording_rules.yml`) | *Flux Tasks* agendadas (`downsample_observability_1m`) |
| **Alerting & Inibição** | Regras Prometheus + Alertmanager (`group_by`, `group_wait`, `inhibit_rules`) | *Checks* + *Notification Rules* nativos (sem `inhibit_rules` entre *checks* distintos) |
| **Dashboards & Drill-down** | Grafana (JSON + 4 variáveis: `env → tier → job → instance`) | InfluxDB UI (Template YAML + 2 variáveis: `tier → target_host`) |
| **Provisionamento IaC** | 3 formatos (YAML Prometheus, YAML Alertmanager, JSON Grafana) | 2 ficheiros principais (`telegraf.conf` em TOML + `observability-template.yml` em YAML) |
| **Pegada de recursos** | Serviços dedicados na VM `monitor` (2 GB RAM) | ~`484.4 MiB` RAM total / `< 0.4%` CPU nos 2 contentores do anfitrião (`docker stats`) |
| **Caso de uso ideal** | Microsserviços com `/metrics`, histogramas de latência e *routing* complexo | Consolidação numa única plataforma, retenção/*downsampling* ou pipelines *push* heterogéneos |

### 5.1. Monitorização (Recolha e Métricas): Telegraf vs. Prometheus

- **Modelo de recolha:** o Prometheus funciona por *pull* direto aos alvos e armazena cada série pelo nome da métrica e respetivas *labels*; nesta alternativa, o Telegraf faz *scrape* periódico aos mesmos endpoints (`/metrics` e `/actuator/prometheus`) e envia os dados por *push* para o InfluxDB 2.x (`metric_version = 2`), acrescentando sondas HTTP nativas (`[[inputs.http_response]]`) em substituição da métrica `up`.
- **Pré-computação:** em vez de *recording rules* em PromQL (`recording_rules.yml`), o InfluxDB utiliza uma *Flux Task* agendada (`downsample_observability_1m`) que agrega dados para o bucket `observability_downsampled`.
- **Pegada de recursos:** os dois contentores consumiram em conjunto ~`484.4 MiB` de RAM e `< 0.4%` de CPU no anfitrião, mantendo a carga fora das VMs de aplicação e base de dados.

### 5.2. Alertas: InfluxDB Checks & Notification Rules vs. Prometheus Rules & Alertmanager

- **Separação de responsabilidades:** na Parte 2, o Prometheus avalia regras (`alerting_rules.yml`) e delega o agrupamento, encaminhamento e inibição ao Alertmanager (`alertmanager.yml`). No InfluxDB 2.x, tudo vive na mesma plataforma através de *Checks* (`CheckThreshold`, `CheckDeadman`) e *Notification Rules*.
- **Políticas por severidade:** foi possível replicar a diferenciação temporal entre severidades (`Critical Alerts Policy (Fast)` a cada `1m` e `Warning Alerts Policy (Batched)` a cada `5m`), mas sem suporte nativo a agrupamento dinâmico por *labels* (`group_by`) nem a regras de inibição entre *checks* distintos (`inhibit_rules`).

### 5.3. Dashboards: InfluxDB UI vs. Grafana

- **Provisionamento como código:** o Grafana separa *datasource* (`prometheus.yml`), *provider* (`dashboards.yml`) e definição visual (JSON); o InfluxDB 2.x unifica tudo num único template YAML (`observability-template.yml`) aplicado via `influx apply`.
- **Experiência de consulta e drill-down:** ambos suportam variáveis encadeadas (`tier` → `target_host` no InfluxDB vs. `env` → `tier` → `job` → `instance` no Grafana). Contudo, o Grafana oferece mais tipos de painéis, controlo visual de limiares e maior maturidade na exploração de métricas Prometheus.

### 5.4. Requisitos Não Cobertos e Limitações Justificadas

1. **Inibição entre alertas distintos (`inhibit_rules`):** o motor de *Checks* do InfluxDB 2.x não permite que um *check* (ex.: `Target Deadman Check`) suprima outro *check* separado (ex.: `High CPU Utilization`), embora um único `CheckThreshold` com múltiplos níveis (`WARN` e `CRIT`) transite de estado sem duplicar registos.
2. **Percentil p95 de latência HTTP a partir de histogramas Prometheus:** embora o Telegraf ingira os buckets `_bucket{le=...}`, o cálculo equivalente a `histogram_quantile(0.95, ...)` em Flux exige manipulação complexa de buckets; por isso, o dashboard alternativo foca-se na taxa de pedidos HTTP, códigos de estado e métricas de negócio.
3. **Cálculo percentual em `check-high-memory`:** pela restrição *single-field* do `CheckThreshold` no InfluxDB 2.x (que impede `join()` entre `MemAvailable` e `MemTotal`), o *check* estima a percentagem usada sobre `1 GiB` de referência, enquanto o gráfico do dashboard apresenta o cálculo exato por host via `join()`.
4. **Entrega externa e regra `ufw` na `db`:** tal como na Parte 2, o endpoint HTTP de notificação (`endpoint-local-sink`) serve apenas para validação local (sem SMTP/Slack), e correr o Telegraf no anfitrião exige autorizar `192.168.56.1` na `ufw` da VM `db`.

---

## 6. Reflexão sobre as Diferenças

Na prática, a implementação da alternativa evidenciou diferenças claras entre os dois ecossistemas:

- **PromQL vs. Flux (exemplo prático):** calcular a percentagem de utilização de CPU por host em PromQL resume-se a uma única expressão, enquanto em Flux exige um *pipeline* explícito com janela temporal, derivada, agrupamento e transformação:

  ```promql
  # Parte 2 (PromQL — recording_rules.yml)
  100 * (1 - avg by (job, instance, tier, env, role) (rate(node_cpu_seconds_total{mode="idle"}[5m])))
  ```

  ```flux
  // Alternativa (Flux — observability-template.yml)
  from(bucket: "observability")
    |> range(start: -5m)
    |> filter(fn: (r) => r._measurement == "prometheus" and r._field == "node_cpu_seconds_total" and r.mode == "idle")
    |> rate(unit: 1s)
    |> group(columns: ["target_host"])
    |> mean()
    |> map(fn: (r) => ({ r with _value: (1.0 - r._value) * 100.0, _field: "cpu_busy" }))
  ```

  A mesma diferença ficou visível na memória: em PromQL basta dividir duas séries (`node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes`), ao passo que no `CheckThreshold` do InfluxDB 2.x o `join()` entre os dois campos foi rejeitado (`expected a single field`).

- **Rigidez do schema de *Checks* no InfluxDB 2.x:** os dois erros encontrados no primeiro `influx apply` (`type: none` obrigatório no `NotificationEndpointHTTP` e rejeição do `join()` no `CheckThreshold`) mostraram que o motor de alertas do InfluxDB 2.x é mais restritivo quando trabalha sobre métricas importadas de outros formatos (como Prometheus).

- **Simplicidade operacional vs. especialização:** o **Telegraf + InfluxDB 2.x** ganha em consolidação (apenas 2 componentes para recolha, TSDB, tasks, alertas e dashboards, e um único formato YAML para provisionamento IaC). Já a stack **Prometheus + Alertmanager + Grafana** é superior na expressividade das consultas, na gestão de alertas e na riqueza visual dos dashboards.

### Quando Escolher Cada Solução

- **Escolher Prometheus + Alertmanager + Grafana** quando a arquitetura é orientada a *microservices* com endpoints `/metrics` (*pull*), exige cálculo de percentis sobre histogramas (`histogram_quantile`), regras de alerta complexas com agrupamento/inibição (`inhibit_rules`) e dashboards avançados.
- **Escolher Telegraf + InfluxDB 2.x** quando se pretende consolidar armazenamento, alertas e visualização numa única ferramenta com menor número de serviços, quando existem fontes heterogéneas (*push*, IoT, SNMP, logs/métricas) ou quando o foco é retenção temporal com *downsampling* automático em buckets.
