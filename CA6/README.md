# CA6 - Observability

Relatório técnico e código de infraestrutura para o trabalho **CA6 (Observability with Prometheus and Grafana)** de **COGSI / MEI / ISEP**.

## Estrutura do Repositório

- [`bookstore/`](bookstore/) - Aplicação Spring Boot **Bookstore** instrumentada com Micrometer (`/actuator/prometheus`).
- [`part1/`](part1/) - **Parte 1**: Infraestrutura multi-VM (`db`, `app`, `proxy`, `monitor`) com Vagrant, Node Exporter e Prometheus (*Observability as Code*).
  - Relatório e tutorial da Parte 1: [`part1/README.md`](part1/README.md)
- [`part2/`](part2/) - **Parte 2**: Extensão da plataforma com *recording rules*, *alerting rules*, Alertmanager (routing, grouping e severidades), dashboards Grafana com variáveis encadeadas (*drill-down*) e análise de solução alternativa.
  - Relatório e tutorial da Parte 2: [`part2/README.md`](part2/README.md)
- [`alternative/`](alternative/) - **Solução Alternativa**: Stack **Telegraf + InfluxDB 2.x** via Docker Compose (*Observability as Code*) a monitorizar as 4 VMs da Parte 2 sem repetir Prometheus, Alertmanager ou Grafana.
  - Tutorial, evidências e comparação técnica: [`alternative/README.md`](alternative/README.md)

## Autoavaliação do Grupo

| Elemento | Número | Contribuição |
|---|---|---|
| Gonçalo Dinis Araújo | `1260528` | 50% |
| Pedro Barbosa | `1260483` | 50% |
