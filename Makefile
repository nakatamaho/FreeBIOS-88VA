# Entry point for conformance tests. The implementer cannot change this file.
#
#   make test TEST=T_KBD_012
#
# Each test is tests/<TEST>.sh. It builds what it needs from src/, writes only
# to build/, and exits 0 only when the result is correct.

.PHONY: test
test:
	@test -n "$(TEST)" || { echo "usage: make test TEST=<test ID>" >&2; exit 2; }
	@test -f "tests/$(TEST).sh" || { echo "no such test: $(TEST)" >&2; exit 2; }
	@mkdir -p build
	@sh "tests/$(TEST).sh"
