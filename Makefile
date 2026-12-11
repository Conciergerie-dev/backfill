# Cibles lancées par la CI de Jarvis (`jarvis-ci backfill test|check|build`), qui pose CI_CPUS
# (cœurs prêtés à la commande), le Postgres des Marks (PGHOST) et MIX_TEST_PARTITION.
#   make test [T="apps/backfill_core/test/… apps/backfill_app/test/…"]
#       chaque chemin part à son application ; sans chemin, les deux suites entières ;
#       les autres mots (--failed, --only tag…) vont à chaque application lancée
#   make check   mix backfill.check (depuis origin/main) puis les deux suites
#   make build   compilation
CI_CPUS ?= 2
APPS := backfill_core backfill_app
export BACKFILL_TEST_SCHEDULERS := $(CI_CPUS)
export ELIXIR_ERL_OPTIONS := +S $(CI_CPUS):$(CI_CPUS)
# Clé du coffre des tests, fixe : la base de test de la CI est jetable (une par emplacement).
# Un CREDENTIALS_KEY déjà posé (.env.dev sourcé) l'emporte.
CREDENTIALS_KEY ?= amFydmlzLWNpLWNsZS1kZS10ZXN0LTAxMjM0NTY3ODk=
export CREDENTIALS_KEY

.PHONY: test check build

# TMPDIR résolu : le stockage local refuse une racine sous /var/folders (lien symbolique).
test:
	@set -e; tmp=$$(cd "$${TMPDIR:-/tmp}" && pwd -P); paths=""; opts=""; ran=0; \
	for w in $(T); do case "$$w" in apps/*) paths="$$paths $$w";; *) opts="$$opts $$w";; esac; done; \
	for app in $(APPS); do \
	  mine=""; \
	  if [ -n "$$paths" ]; then \
	    for p in $$paths; do case "$$p" in apps/$$app/*) mine="$$mine $${p#apps/$$app/}";; esac; done; \
	    [ -n "$$mine" ] || continue; \
	  fi; \
	  ran=1; echo "==> $$app"; \
	  (cd apps/$$app && TMPDIR="$$tmp" mix test $$mine $$opts); \
	done; \
	if [ "$$ran" = 0 ]; then echo "aucun chemin sous apps/backfill_core/ ni apps/backfill_app/"; exit 2; fi

check:
	mix backfill.check --base "$$(git merge-base origin/main HEAD 2>/dev/null || echo HEAD)"
	$(MAKE) test T=

build:
	mix compile
