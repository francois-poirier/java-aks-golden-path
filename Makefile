# Golden Path PoC: one command to start, verify and tear down the whole local stack.
#   make up     -> cluster + Azure emulator + Terraform + observability + app + smoke test
#   make down   -> removes everything `make up` created
#   make help   -> every target
# Each step is idempotent: `make up` can be re-run after a failure.

SHELL := bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help

PROFILE ?= golden-path
CPUS    ?= 6
MEMORY  ?= 8g

# Sample services: <release>:<namespace>:<secrets>. The producer comes first.
# Each one gets only the Secrets it uses (see infra/terraform/create-k8s-secrets.sh).
SERVICES := orders-service:orders:sql,eventhubs \
            shipping-service:shipping:eventhubs,checkpoints

COMPOSE     := docker compose -f infra/floci/compose.yaml
TF          := terraform -chdir=infra/terraform
# Terraform needs the Floci-AZ CA (see infra/floci/trust-ca.sh).
CA_BUNDLE   := $(CURDIR)/.floci/ca-bundle.pem
TOOLS       := docker minikube kubectl helm terraform curl

.PHONY: help up down tools cluster azure observability app smoke test slo-drill

help: ## Show this help
	@grep -hE '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  make %-14s %s\n", $$1, $$2}'

up: tools cluster azure observability app smoke ## Start everything and run the smoke test
	@echo
	@echo "Golden path is up. Grafana: kubectl -n observability port-forward svc/grafana 3000:80  (admin/admin)"

tools: ## Check that the required tools are installed
	@missing=0; for t in $(TOOLS); do \
	  command -v $$t >/dev/null || { echo "missing: $$t (see README, step 0)"; missing=1; }; \
	done; \
	docker compose version >/dev/null 2>&1 || { echo "missing: docker compose plugin"; missing=1; }; \
	exit $$missing

cluster: ## 1. Start the minikube cluster
	@# `minikube start` on a running cluster restarts every pod: skip it when already up.
	@if minikube status -p $(PROFILE) >/dev/null 2>&1; then \
	  echo "minikube profile $(PROFILE) already running"; \
	  kubectl config use-context $(PROFILE); \
	else \
	  minikube start -p $(PROFILE) --cpus $(CPUS) --memory $(MEMORY); \
	fi

azure: ## 2-3. Start Floci-AZ, trust its CA and create Azure SQL, Event Hubs and Blob
	$(COMPOSE) up -d
	./infra/floci/trust-ca.sh
	SSL_CERT_FILE=$(CA_BUNDLE) $(TF) init -input=false
	SSL_CERT_FILE=$(CA_BUNDLE) $(TF) apply -input=false -auto-approve

observability: ## 4. Install the observability stack and wait until it is ready
	./platform/observability/install.sh
	kubectl -n observability rollout status deploy --timeout=600s
	kubectl -n observability rollout status statefulset --timeout=600s
	kubectl -n observability wait --for=condition=Ready pod --all --timeout=600s

app: ## 5-6. Build the sample apps, create their Secrets and deploy them
	@# The image comes from each values file, so the tag lives in one place only.
	@for svc in $(SERVICES); do \
	  IFS=: read -r release ns secrets <<<"$$svc"; \
	  values=charts/java-service/examples/$$release-local.yaml; \
	  repo=$$(sed -n 's/^  repository: *\([^ #]*\).*/\1/p' $$values); \
	  tag=$$(sed -n 's/^  tag: *"\{0,1\}\([^" #]*\)"\{0,1\}.*/\1/p' $$values); \
	  echo "==> $$release ($$repo:$$tag) in namespace $$ns"; \
	  minikube -p $(PROFILE) image build -t $$repo:$$tag examples/$$release; \
	  ./infra/terraform/create-k8s-secrets.sh $$release $$ns $$secrets; \
	  helm upgrade --install $$release charts/java-service -n $$ns -f $$values; \
	done

smoke: ## 7. End-to-end check (both apps, Tempo, Prometheus, Loki)
	./scripts/smoke-test.sh

test: ## Static tests (what CI runs): chart, Terraform, SLO rules
	./scripts/test-chart.sh
	$(TF) test
	python3 platform/observability/slo/generate.py --check
	docker run --rm -v "$(CURDIR)/platform/observability/slo:/slo:Z" --entrypoint promtool \
	  prom/prometheus:v3.16.0 test rules /slo/rules.test.yaml

slo-drill: ## Cause a real incident (MODE=http or event) and check that it pages
	./scripts/slo-drill.sh $(or $(MODE),http)

down: ## Delete the cluster, the emulator and the Terraform state
	-minikube delete -p $(PROFILE)
	-$(COMPOSE) down
	docker ps -aq --filter name=floci-az- | xargs -r docker rm -f
	rm -f infra/terraform/terraform.tfstate*
