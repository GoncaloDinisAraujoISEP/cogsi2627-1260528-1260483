# CA6 - Solução Alternativa de Observabilidade (Telegraf + InfluxDB 2.x)

Tutorial Reproduzível, Dossier de Validação, Resolução de Problemas e Análise Comparativa

## 1. Estado da Validação e Resumo Executivo

> **Veredito Técnico: Validação Funcional Concluída**
>
> A stack alternativa baseada em **Telegraf 1.32 + InfluxDB 2.7** (executada via Docker Compose em `CA6/alternative/`) arrancou com sucesso, aplicou automaticamente o template de *Observability as Code* e recolheu telemetria das 4 VMs Vagrant (`192.168.56.41` a `.44`) e da aplicação Bookstore sem alterar o código da aplicação nem os ficheiros base da Parte 2.

Para atingir o nível máximo de avaliação no CA6 sem duplicar ferramentas da Parte 2 (Prometheus, Alertmanager e Grafana), foi adotada uma arquitetura composta por dois contentores no anfitrião (gateway `192.168.56.1`) que fazem *scrape* às métricas dos servidores e da Bookstore nas máquinas virtuais.

| Componente / Critério | Estado | Evidência / Observação |
|---|---|---|
| **VMs Vagrant (Parte 2)** | Ativas (`running`) | `db` (.41), `app` (.42), `proxy` (.43) e `monitor` (.44) em execução no VirtualBox. |
| **Firewall VM `db` (`:9100`)** | Autorizada (`.1`) | Regra `ufw` adicionada para permitir *scrape* de `192.168.56.1` na porta `9100`. |
| **Contentores Docker** | Healthy / Up | `ca6-alt-influxdb` (`healthy`) e `ca6-alt-telegraf` (`Up`) ativos e operacionais. |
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
├── telegraf/
│   └── telegraf.conf                               # Scraping das 4 VMs (:9100, :8080/actuator/prometheus, :80/books)
├── influxdb/
│   ├── init-observability.sh                       # Script de inicialização automática no primeiro arranque
│   └── templates/
│       └── observability-template.yml              # Template IaC: bucket, task, variáveis, checks, regras e dashboard
├── images/                                         # Capturas de ecrã de validação (01 a 07)
└── README.md                                       # Este tutorial e relatório comparativo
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

### Passo 2: Arrancar a Stack Alternativa (Telegraf + InfluxDB 2.x)

```powershell
cd ..\alternative
docker compose up -d
docker ps
```

No primeiro arranque, o contentor `ca6-alt-influxdb` executa automaticamente o setup inicial:
- **Organização:** `ca6`
- **Bucket principal:** `observability` (retenção de 7 dias)
- **Utilizador / Password:** `admin` / `adminpassword`
- **Token:** `ca6-alternative-super-secret-token`
- **Provisionamento IaC:** executa [`init-observability.sh`](influxdb/init-observability.sh), aplicando [`observability-template.yml`](influxdb/templates/observability-template.yml) via `influx apply --force yes`.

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

### Passo 3 (Opcional): Testar Tráfego HTTP e Simulação de Falha

Para validar o comportamento dinâmico do dashboard e do *check* `Bookstore Service Availability`:

```bash
# Gerar tráfego HTTP para observar o aumento em "Bookstore HTTP Request Rate (req/s)"
for i in $(seq 1 60); do
  curl -s http://192.168.56.43/books > /dev/null
  sleep 0.2
done
```

```powershell
# Simular falha na Bookstore e validar o check CRIT no InfluxDB UI
cd ..\part2
vagrant ssh app -c "sudo systemctl stop bookstore"
# Aguardar ~30-60s e observar "Bookstore Service Availability" em CRIT
vagrant ssh app -c "sudo systemctl start bookstore"
```

---

## 5. Consumo de Recursos, Comparação e Limitações

A medição instantânea via `docker stats --no-stream` confirma um consumo moderado e previsível dos dois contentores no anfitrião, sem sobrecarregar as VMs Vagrant existentes.

![Docker stats](images/07-docker-stats.png)

**Figura 7 - Consumo de CPU e memória dos contentores (`docker stats --no-stream`)**

`ca6-alt-telegraf` a utilizar `321.6 MiB` (`2.03%` de `15.47 GiB`) e `0.07%` de CPU; `ca6-alt-influxdb` a utilizar `162.8 MiB` (`1.03%` de `15.47 GiB`) e `0.32%` de CPU.

| Dimensão | Parte 2 (Prometheus + Alertmanager + Grafana) | Alternativa (Telegraf + InfluxDB 2.x) |
|---|---|---|
| **Recolha & TSDB** | Pull nativo do Prometheus com TSDB local. | Push do Telegraf (`inputs.prometheus` e `http_response`) para buckets InfluxDB 2.x. |
| **Regras & Alertas** | *Recording/alerting rules* em YAML + Alertmanager. | Flux *tasks* para *downsampling* + *Checks* e *Notification Rules* nativos no InfluxDB. |
| **Dashboards** | Grafana com dashboards JSON e variáveis. | Dashboards nativos do InfluxDB 2.x provisionados via template YAML e variáveis Flux. |
| **Recursos Observados** | Serviços dedicados na VM `monitor`. | InfluxDB: ~`162.8 MiB` RAM / `0.32%` CPU; Telegraf: ~`321.6 MiB` RAM / `0.07%` CPU (host). |
| **Limitações** | Requer 3 ferramentas distintas e mais formatos. | Sem `inhibit_rules` entre *checks* distintos; sintaxe Flux mais verbosa para joins/quantis. |

### Requisitos Não Cobertos e Limitações Justificadas

1. **Inibição entre alertas distintos (`inhibit_rules`)**: ao contrário do Alertmanager da Parte 2, o motor de *Checks* do InfluxDB 2.x não suporta regras de inibição cruzadas (ex.: suprimir alertas `High CPU` quando o `Target Deadman Check` dispara para o mesmo host), embora um único `CheckThreshold` com múltiplos níveis (`WARN` e `CRIT`) transite de estado sem duplicar registos.
2. **Percentil p95 de latência HTTP a partir de histogramas Prometheus**: os buckets cumulativos `_bucket{le=...}` expostos pelo Spring Boot Actuator são ingeridos pelo Telegraf (`metric_version = 2`), mas o cálculo equivalente a `histogram_quantile(0.95, ...)` em Flux exige manipulação avançada de buckets; por esse motivo o dashboard alternativo foca-se na taxa de pedidos HTTP, códigos de estado e métricas de negócio.
3. **Cálculo percentual em `check-high-memory`**: devido à restrição *single-field* do `CheckThreshold` no InfluxDB 2.x (que impede `join()` entre `MemAvailable` e `MemTotal`), o *check* estima a percentagem usada sobre `1 GiB` de referência a partir de `node_memory_MemAvailable_bytes`, enquanto o gráfico do dashboard apresenta o cálculo exato por host via `join()`.
4. **Entrega externa de notificações e regra `ufw` na `db`**: tal como na Parte 2, o endpoint HTTP de notificação (`endpoint-local-sink`) atua apenas como destino local de validação (sem SMTP/Slack externo), e a execução dos contentores no anfitrião requer a abertura explícita da porta `9100` para o gateway `192.168.56.1` na VM `db`.
