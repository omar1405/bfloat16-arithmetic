PY ?= python3
RTL := $(shell cat ppa/files.txt)
VERILATOR ?= verilator

.PHONY: test quick full lint synth ppa-report
test:
	$(PY) -m unittest discover -s tests
	$(PY) scripts/run_tests.py

quick:
	$(PY) -m unittest discover -s tests
	$(PY) scripts/run_tests.py --quick

full:
	$(PY) -m unittest discover -s tests
	$(PY) scripts/run_tests.py --full

lint:
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_add -GLATENCY=3 $(RTL)
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_mul_widen -GLATENCY=3 $(RTL)
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_mul $(RTL)
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_convert $(RTL)

synth:
	$(PY) scripts/synth.py

ppa-report:
	$(PY) scripts/ppa_report.py
