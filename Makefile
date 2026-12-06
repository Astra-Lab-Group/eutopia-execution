# The automation entry point. CI calls `make check`; so does a contributor.
#
# Nothing here installs anything. The toolchain arrives from `guix shell -D -f guix.scm`,
# which is the same set on a contributor's machine and inside the CI executor image.

SHELL := /bin/bash

.PHONY: check pairing contracts site clean

# Everything a change must satisfy before it can land.
check: pairing contracts

# Every bilingual pair was edited together.
pairing:
	python3 scripts/verify-pairing.py

# Every component the architecture names for this repository has a contract document.
#
# The list is read from the documents rather than restated here: a component without a
# section is a component without a contract, and that is what this target reports.
contracts:
	python3 scripts/verify-contracts.py

# The site builds in strict mode, so a link that resolves nowhere fails here.
site:
	mkdocs build --clean --strict

clean:
	rm -rf site
