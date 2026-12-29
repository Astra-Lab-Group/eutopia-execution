# The automation entry point. CI calls `make check`; so does a contributor.
#
# Nothing here installs anything. The toolchain arrives from `guix shell -D -f guix.scm`,
# which is the same set on a contributor's machine and inside the CI executor image.

SHELL := bash

.PHONY: check docs contract pairing contracts invariants integration site clean test

# Everything a change must satisfy before it can land. `contract` runs the assertions
# written from the contracts, which fail while a component is unimplemented: that is the
# suite doing its job, not a broken build.
check: docs test

# The documents and their pairing. Green whenever the documents are consistent, which is
# independent of whether any component is implemented.
docs: pairing contracts
test: contract

# The contracts, as executable assertions. Every assertion names the document clause it
# came from, so a failure points at a disagreement rather than at a test.
contract: invariants integration

pairing:
	python3 scripts/verify-pairing.py

contracts:
	python3 scripts/verify-contracts.py

invariants:
	@if [ ! -d src/eutopia ]; then \
	  echo "no implementation at src/eutopia"; \
	  echo "the contract suite cannot run"; \
	  exit 1; \
	fi
	guile -L src -L ../eutopia/src -L ../eutopia-cordis/src test/invariants.scm

# The components acting together: a decision that prevents a start, a constraint that reaches
# the process, and nothing left running.
integration:
	guile -L src -L ../eutopia/src -L ../eutopia-cordis/src test/integration.scm

# The site builds in strict mode, so a link that resolves nowhere fails here.
site:
	mkdocs build --clean --strict

clean:
	rm -rf site
