# Parameters come from the environment (`FILTER=Reverb make test`), never from make's command line,
# and every recipe validates them before use. Recipes read them as shell variables ($$NAME), so a
# value is never pasted into the recipe text by make.

.DEFAULT_GOAL := help
.PHONY: help test build installer commit push

PROTECTED_BRANCHES := main master

help:
	@echo 'make help                                    list these targets'
	@echo '[FILTER=Suite|Suite] make test               run the tests, optionally only matching suites'
	@echo '[CONFIG=debug|release] make build            build build/MuzicBox.app (default release)'
	@echo '[VERSION=X.Y.Z] make installer               build build/MuzicBox-<version>.pkg'
	@echo 'MSG="type(scope): subject" [FILES="a b"] [TRAILER="Co-Authored-By: Name <mail>"] make commit'
	@echo '                                             commit tracked changes plus FILES on a feature branch'
	@echo 'make push                                    push the current feature branch to origin'

test:
	@if [ -z "$$FILTER" ]; then exec scripts/test.sh; fi; \
	printf '%s' "$$FILTER" | grep -Eq '^[A-Za-z0-9_.|]{1,200}$$' || \
	  { echo 'FILTER may only contain letters, digits, _ . and |' >&2; exit 2; }; \
	exec scripts/test.sh --filter "$$FILTER"

build:
	@config="$${CONFIG:-release}"; \
	case "$$config" in debug|release) ;; *) echo 'CONFIG must be debug or release' >&2; exit 2;; esac; \
	exec scripts/build-app.sh "$$config"

installer:
	@if [ -n "$$VERSION" ]; then \
	  printf '%s' "$$VERSION" | grep -Eq '^[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}$$' || \
	    { echo 'VERSION must be MAJOR.MINOR.PATCH' >&2; exit 2; }; \
	  MUZICBOX_VERSION="$$VERSION" MUZICBOX_BUILD=1 exec scripts/make-installer.sh; \
	fi; \
	exec scripts/make-installer.sh

commit:
	@branch=$$(git symbolic-ref --quiet --short HEAD) || { echo 'detached HEAD: switch to a branch first' >&2; exit 2; }; \
	case " $(PROTECTED_BRANCHES) " in *" $$branch "*) echo "refusing to commit on $$branch" >&2; exit 2;; esac; \
	[ -n "$$MSG" ] || { echo 'MSG="type(scope): subject" is required' >&2; exit 2; }; \
	[ "$$(printf '%s' "$$MSG" | wc -l | tr -d ' ')" = 0 ] || { echo 'MSG must be one line' >&2; exit 2; }; \
	printf '%s' "$$MSG" | grep -Eq '^(feat|fix|perf|refactor|docs|chore|ci|test|style|build)(\([a-z0-9-]+\))?!?: [^ ].{0,99}$$' || \
	  { echo 'MSG must be a Conventional Commits subject, e.g. "fix(ui): close the panel"' >&2; exit 2; }; \
	if [ -n "$$TRAILER" ]; then \
	  printf '%s' "$$TRAILER" | grep -Eq '^Co-Authored-By: [^<>]{1,80} <[^<>@ ]+@[^<> ]+>$$' || \
	    { echo 'TRAILER must be "Co-Authored-By: Name <mail>"' >&2; exit 2; }; \
	fi; \
	if [ -n "$$FILES" ]; then \
	  case "$$FILES" in *[*?[]*) echo 'FILES may not contain wildcards' >&2; exit 2;; esac; \
	  for f in $$FILES; do \
	    case "$$f" in /*|-*|*..*|.git|.git/*) echo "refusing path: $$f" >&2; exit 2;; esac; \
	    [ -e "$$f" ] || { echo "no such file: $$f" >&2; exit 2; }; \
	  done; \
	  git add -- $$FILES || exit 1; \
	fi; \
	if git diff --quiet && git diff --cached --quiet; then echo 'nothing to commit' >&2; exit 1; fi; \
	if [ -n "$$TRAILER" ]; then git commit -a -m "$$MSG" -m "$$TRAILER"; else git commit -a -m "$$MSG"; fi

push:
	@branch=$$(git symbolic-ref --quiet --short HEAD) || { echo 'detached HEAD: switch to a branch first' >&2; exit 2; }; \
	case " $(PROTECTED_BRANCHES) " in *" $$branch "*) echo "refusing to push $$branch" >&2; exit 2;; esac; \
	exec git push -u origin "HEAD:refs/heads/$$branch"
