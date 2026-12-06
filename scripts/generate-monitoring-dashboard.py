#!/usr/bin/env python3
"""Deterministic Grafana dashboard; aggregate app-only metrics, never identities."""
import argparse
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TARGET = ROOT / "deploy/production/monitoring/grafana/dashboards/oleniy-overview.json"
DATASOURCE = {"type": "prometheus", "uid": "oleniy-prometheus"}


def dashboard():
    panels = []

    def panel(title, expression, kind="timeseries", unit="short", legend="{{service}}", width=12):
        index = len(panels)
        if index < 4:
            position = {"x": (index % 4) * 6, "y": 0, "w": 6, "h": 4}
        else:
            position = {"x": ((index - 4) % 2) * 12, "y": 4 + ((index - 4) // 2) * 8, "w": width, "h": 8}
        panels.append({
            "id": index + 1, "title": title, "type": kind,
            "datasource": DATASOURCE, "gridPos": position,
            "targets": [{"refId": "A", "expr": expression, "legendFormat": legend,
                         "datasource": DATASOURCE}],
            "fieldConfig": {"defaults": {"unit": unit, "thresholds": {
                "mode": "absolute", "steps": [{"color": "green", "value": None}]}}, "overrides": []},
            "options": {"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
                        "legend": {"displayMode": "list", "placement": "bottom"}},
        })

    for service, title in [("api", "API / метрики"), ("worker", "Кодирование"),
                           ("importer", "Импорт")]:
        panel(title, f'max(up{{job="oleniy",service="{service}"}})', kind="stat")
    panel("БД приложения", 'max(oleniy_database_up{service="api"})', kind="stat")
    for item in panels:
        item["fieldConfig"]["defaults"]["mappings"] = [{
            "type": "value", "options": {"0": {"text": "Недоступно", "color": "red"},
                                        "1": {"text": "Работает", "color": "green"}}}]
        item["fieldConfig"]["defaults"]["noValue"] = "Нет данных"
    panel("Запросы в секунду (без healthcheck)",
          'sum by (status_class) (rate(oleniy_http_requests_total{job="oleniy",route!~".*health.*"}[5m]))',
          unit="reqps", legend="{{status_class}}")
    panel("API p95, без стриминга, загрузок и healthcheck",
          'histogram_quantile(0.95, sum by (le) (rate(oleniy_http_request_duration_seconds_bucket{job="oleniy",route!~".*stream.*|.*health.*|POST /api/upload/.*"}[5m])))',
          unit="s", legend="p95")
    panel("Память RSS процессов приложения", 'process_resident_memory_bytes{job="oleniy"}', unit="bytes")
    panel("CPU процессов приложения",
          '100 * rate(process_cpu_seconds_total{job="oleniy"}[5m])', unit="percent")
    panel("Соединения пула PostgreSQL (только Oleniy)",
          'oleniy_db_connections{service="api"}', legend="{{state}}")
    panel("Состояния импортов (агрегировано)",
          'oleniy_import_jobs{service="api"}', legend="{{status}}")
    panel("Goroutines", 'go_goroutines{job="oleniy"}')
    panel("Выполнения worker за 5 минут",
          'sum by (operation, result) (increase(oleniy_worker_operations_total[5m]))',
          legend="{{operation}} / {{result}}")
    panel("Активные правила тревог", 'sum(ALERTS{alertstate="firing"}) or vector(0)',
          kind="stat", legend="Firing")
    panels[-1]["description"] = (
        "Правила вычисляются Prometheus. Внешний получатель уведомлений пока не подключён. "
        "Бот и его БД не используются мониторингом."
    )
    panels[-1]["fieldConfig"]["defaults"]["thresholds"]["steps"].append({"color": "red", "value": 1})
    panel("Память самого Prometheus",
          'process_resident_memory_bytes{job="prometheus"}', unit="bytes")
    return {
        "uid": "oleniy-overview", "title": "Oleniy · обзор сервиса", "schemaVersion": 41,
        "version": 1, "editable": True, "timezone": "browser",
        "tags": ["oleniy", "production"], "refresh": "30s",
        "time": {"from": "now-1h", "to": "now"}, "templating": {"list": []},
        "annotations": {"list": []}, "panels": panels,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    content = json.dumps(dashboard(), ensure_ascii=False, indent=2) + "\n"
    if args.check:
        if not TARGET.is_file() or TARGET.read_text(encoding="utf-8") != content:
            parser.exit(1, "Monitoring dashboard is missing/stale; regenerate it.\n")
    else:
        TARGET.parent.mkdir(parents=True, exist_ok=True)
        TARGET.write_text(content, encoding="utf-8")
