#!/usr/bin/env python3
"""Generates the SLO recording and alerting rules for every java-service.

    python3 platform/observability/slo/generate.py          # rewrite the generated files
    python3 platform/observability/slo/generate.py --check  # fail if they are out of date (CI)

The SLOs below apply to every service deployed with the chart, with no work from
its team. Method: multi-window, multi-burn-rate alerts from the Google SRE
Workbook, chapter 5 "Alerting on SLOs" (https://sre.google/workbook/alerting-on-slos/).

Outputs (both generated, do not edit by hand):
  rules.yaml                   plain Prometheus rule file (promtool tests use it)
  ../prometheus-slo-values.yaml  the same rules as Helm values for the Prometheus chart
"""
import json
import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent
RULES = HERE / "rules.yaml"
VALUES = HERE.parent / "prometheus-slo-values.yaml"

# SLO compliance window: the budget is (1 - objective) of the events in 30 days.
WINDOW_DAYS = 30

HTTP = 'http_route!~"/actuator.*"'  # health probes are not user traffic
CONSUMER = 'span_kind="SPAN_KIND_CONSUMER"'
JOB_TO_SERVICE = '"service", "$1", "job", "[^/]+/(.+)"'  # job is "<team>/<service>"

# name -> objective, description, total events, bad events (PromQL over [W]).
# Latency thresholds must be histogram bucket boundaries: 0.5 s exists in the OTel
# agent's HTTP buckets, 0.512 s in Tempo's span-metric buckets (powers of two).
SLOS = {
    "http-availability": {
        "objective": 0.995,
        "description": "99.5% of HTTP requests are not answered with a 5xx",
        "total": f"label_replace(rate(http_server_request_duration_seconds_count{{{HTTP}}}[W]), {JOB_TO_SERVICE})",
        "bad": f'label_replace(rate(http_server_request_duration_seconds_count{{{HTTP}, http_response_status_code=~"5.."}}[W]), {JOB_TO_SERVICE})',
    },
    "http-latency": {
        "objective": 0.99,
        "description": "99% of HTTP requests are served in 500 ms or less",
        "total": f"label_replace(rate(http_server_request_duration_seconds_count{{{HTTP}}}[W]), {JOB_TO_SERVICE})",
        "good": f'label_replace(rate(http_server_request_duration_seconds_bucket{{{HTTP}, le="0.5"}}[W]), {JOB_TO_SERVICE})',
    },
    "events-availability": {
        "objective": 0.995,
        "description": "99.5% of Event Hubs events are processed without error",
        "total": f"rate(traces_spanmetrics_calls_total{{{CONSUMER}}}[W])",
        "bad": f'rate(traces_spanmetrics_calls_total{{{CONSUMER}, status_code="STATUS_CODE_ERROR"}}[W])',
    },
    "events-latency": {
        "objective": 0.99,
        "description": "99% of Event Hubs events are processed in 512 ms or less",
        "total": f"rate(traces_spanmetrics_latency_count{{{CONSUMER}}}[W])",
        "good": f'rate(traces_spanmetrics_latency_bucket{{{CONSUMER}, le="0.512"}}[W])',
    },
}

# Workbook table 5-8 for a 30-day window: (long window, short window, burn rate).
# Burn rate 1 spends the budget exactly in 30 days; 14.4 spends 2% of it in 1 hour.
PAGE = [("1h", "5m", 14.4), ("6h", "30m", 6)]
TICKET = [("1d", "2h", 3), ("3d", "6h", 1)]
WINDOWS = ["5m", "30m", "1h", "2h", "6h", "1d", "3d"]

# Low traffic: with a handful of requests one failure is a huge ratio. Page only when
# the long window saw at least this many events (Workbook: "low-traffic services").
MIN_EVENTS_TO_PAGE = 100
SECONDS = {"1h": 3600, "6h": 6 * 3600}

RUNBOOK = "https://github.com/francois-poirier/java-aks-golden-path/blob/main/docs/runbooks/slo-burn.md"


def by_service(expr):
    return f"sum by (service) ({expr})"


def recording_rules():
    rules = []
    for name, slo in SLOS.items():
        rules.append({"record": "slo:objective:ratio", "expr": f"vector({slo['objective']})",
                      "labels": {"slo": name}})
    for w in WINDOWS:
        for name, slo in SLOS.items():
            total = by_service(slo["total"].replace("[W]", f"[{w}]"))
            if "bad" in slo:
                bad = by_service(slo["bad"].replace("[W]", f"[{w}]"))
                # No bad series at all means zero errors, not "unknown".
                ratio = f"({bad} or ({total} * 0)) / {total}"
            else:
                good = by_service(slo["good"].replace("[W]", f"[{w}]"))
                ratio = f"1 - ({good} / {total})"
            rules.append({"record": f"slo:sli_error:ratio_rate{w}", "expr": ratio, "labels": {"slo": name}})
            rules.append({"record": f"slo:sli_events:rate{w}", "expr": total, "labels": {"slo": name}})
    return rules


def burn(long, short, rate):
    threshold = f"on (slo) group_left () ({rate} * (1 - slo:objective:ratio))"
    return (f"(slo:sli_error:ratio_rate{long} > {threshold})\n"
            f"and\n(slo:sli_error:ratio_rate{short} > {threshold})")


def alerting_rules():
    page = "\nor\n".join(
        f"(\n{burn(l, s, r)}\nand\n(slo:sli_events:rate{l} * {SECONDS[l]} >= {MIN_EVENTS_TO_PAGE})\n)"
        for l, s, r in PAGE)
    ticket = "\nor\n".join(f"(\n{burn(l, s, r)}\n)" for l, s, r in TICKET)
    common = {
        "description": "{{ $labels.service }} is spending the error budget of its {{ $labels.slo }} SLO faster "
                       "than the 30-day objective allows. Open the dashboard, then follow the runbook.",
        "runbook_url": RUNBOOK,
        "dashboard": "/d/java-service-red?var-service={{ $labels.service }}",
    }
    return [
        {"alert": "SLOErrorBudgetBurnFast", "expr": page,
         "labels": {"severity": "page"},
         "annotations": {"summary": "{{ $labels.service }}: {{ $labels.slo }} budget burning fast, act now",
                         **common}},
        {"alert": "SLOErrorBudgetBurnSlow", "expr": ticket,
         "labels": {"severity": "ticket"},
         "annotations": {"summary": "{{ $labels.service }}: {{ $labels.slo }} budget burning, fix this week",
                         **common}},
    ]


def to_yaml(value, indent=0):
    """Minimal YAML writer (no PyYAML on CI runners): block strings for PromQL."""
    pad = "  " * indent
    if isinstance(value, dict):
        out = []
        for k, v in value.items():
            if isinstance(v, (dict, list)):
                out.append(f"{pad}{k}:\n{to_yaml(v, indent + 1)}")
            elif isinstance(v, str) and "\n" in v:
                body = "\n".join(f"{pad}  {line}" for line in v.splitlines())
                out.append(f"{pad}{k}: |-\n{body}")
            else:
                out.append(f"{pad}{k}: {json.dumps(v)}")
        return "\n".join(out)
    if isinstance(value, list):
        out = []
        for item in value:
            text = to_yaml(item, indent + 1)
            out.append(f"{pad}- {text.lstrip()}")
        return "\n".join(out)
    return f"{pad}{json.dumps(value)}"


def main():
    groups = {"groups": [
        {"name": "slo-recording", "interval": "30s", "rules": recording_rules()},
        {"name": "slo-alerts", "rules": alerting_rules()},
    ]}
    header = "# GENERATED by platform/observability/slo/generate.py - do not edit by hand.\n"
    rules = header + to_yaml(groups) + "\n"
    values = (header + "# Prometheus chart values: loads the SLO rules (see rules.yaml).\n"
              "serverFiles:\n  rules:\n" + to_yaml(groups, 2) + "\n")
    outputs = {RULES: rules, VALUES: values}
    if "--check" in sys.argv:
        stale = [str(p) for p, text in outputs.items() if not p.exists() or p.read_text() != text]
        if stale:
            sys.exit("out of date, run platform/observability/slo/generate.py: " + ", ".join(stale))
        print("SLO rules up to date")
        return
    for path, text in outputs.items():
        path.write_text(text)
        print("written", path)


if __name__ == "__main__":
    main()
