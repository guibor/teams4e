EMACS ?= emacs
PYTHON ?= python3

.PHONY: test test-elisp test-python compile clean

test: test-elisp test-python

test-elisp:
	$(EMACS) -Q --batch -L . -L tests \
		-l tests/teams4e-tests.el -l tests/teams4e-companion-tests.el \
		-l tests/teams4e-compose-tests.el -l tests/teams4e-availability-tests.el \
		-l tests/teams4e-navigation-tests.el -l tests/teams4e-calendar-tests.el \
		-l tests/teams4e-calendar-plan-tests.el \
		-l tests/teams4e-calendar-weekline-tests.el \
		-l tests/teams4e-outbox-tests.el -l tests/teams4e-compose-keys-tests.el \
		-l tests/teams4e-reliability-tests.el -l tests/teams4e-view-analysis-tests.el \
		-f ert-run-tests-batch-and-exit

test-python:
	$(PYTHON) -m unittest discover -s tests -p 'test_*.py' -v

compile:
	$(EMACS) -Q --batch -L . -f batch-byte-compile \
		teams4e-config.el teams4e-ui.el teams4e-advanced.el teams4e-people.el teams4e-compose.el teams4e-reply-agent.el \
		teams4e-meetings.el teams4e-reschedule.el teams4e-calendar.el teams4e-calendar-create.el teams4e-calendar-ui.el teams4e-calendar-plan.el \
		teams4e-calendar-weekline.el teams4e-calendar-compact.el \
		teams4e-outbox.el teams4e-evil.el teams4e-companion.el teams4e.el

clean:
	find . -name '*.elc' -delete
	find . -name '*.pyc' -delete
	find . -type d -name '__pycache__' -empty -delete
