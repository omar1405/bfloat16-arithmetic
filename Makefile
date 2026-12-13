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
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_add -GLATENCY=5 $(RTL)
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_mul_widen -GLATENCY=3 $(RTL)
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_mul_widen -GLATENCY=6 $(RTL)
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_mul $(RTL)
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_convert $(RTL)
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_fma -GLATENCY=3 $(RTL)
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_fma -GLATENCY=8 $(RTL)
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_fma -GFRAC_W=23 $(RTL)
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_compare $(RTL)
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_classify $(RTL)
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_to_int -GFRAC_W=23 -GINT_W=32 $(RTL)
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_to_int -GINT_W=8 -GTOWARD_ZERO=1 $(RTL)
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_from_int $(RTL)
	$(VERILATOR) --lint-only -Wall --language 1364-2005 --top-module fp_from_int -GFRAC_W=23 -GINT_W=64 $(RTL)

synth:
	$(PY) scripts/synth.py

ppa-report:
	$(PY) scripts/ppa_report.py
