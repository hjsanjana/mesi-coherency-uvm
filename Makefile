# -----------------------------------------------------------------------------
# 4-core MESI cache-coherent subsystem + UVM environment
#
#   make sim                          build the testbench (Verilator 5.x)
#   make run TEST=mesi_upgrade_race_test SEED=3
#   make regress                      every test x N seeds, merged coverage
#   make bugs                         mutation testing (injected protocol bugs)
#   make lint
# -----------------------------------------------------------------------------
SHELL     := /bin/bash
ROOT      := $(abspath .)
BUILD     ?= $(ROOT)/build
RTL_DIR   ?= $(ROOT)/rtl
VERILATOR ?= verilator
JOBS      ?= $(shell nproc)
UVM_HOME  ?= $(ROOT)/third_party/uvm
TEST      ?= mesi_random_test
SEED      ?= 1
SEEDS     ?= 4

RTL_SRCS = $(RTL_DIR)/mesi_pkg.sv $(RTL_DIR)/mesi_cache.sv $(RTL_DIR)/mesi_bus.sv $(RTL_DIR)/mesi_top.sv
DV_SRCS  := dv/tb/mesi_ifs.sv dv/sva/mesi_sva.sv dv/tb/tb_top.sv
SIM      := $(BUILD)/obj/Vtb_top

VFLAGS := --binary --timing -j $(JOBS) --top-module tb_top -Mdir $(BUILD)/obj \
          --assert --coverage-user -O2 --timescale 1ns/1ps \
          -Wno-fatal -Wno-lint -Wno-style -Wno-SYMRSVDWORD -Wno-CONSTRAINTIGN \
          +define+UVM_NO_DPI +define+UVM_REPORT_DISABLE_FILE_LINE \
          +incdir+$(UVM_HOME)/src +incdir+$(ROOT)/dv/env +incdir+$(ROOT)/dv/tests

.PHONY: all sim run regress lint bugs uvm clean
all: sim

uvm:
	@./scripts/fetch_uvm.sh $(UVM_HOME)

sim: $(SIM)

$(SIM): $(RTL_SRCS) $(DV_SRCS) $(wildcard dv/env/*.svh dv/tests/*.svh) | uvm
	@mkdir -p $(BUILD)
	$(VERILATOR) $(VFLAGS) $(UVM_HOME)/src/uvm_pkg.sv $(RTL_SRCS) $(DV_SRCS) -o Vtb_top \
	  > $(BUILD)/build.log 2>&1 || (tail -40 $(BUILD)/build.log; exit 1)
	@echo "built $(SIM)"

run: sim
	@mkdir -p $(BUILD)/runs
	$(SIM) +UVM_TESTNAME=$(TEST) +verilator+seed+$(SEED) \
	  +verilator+coverage+file+$(BUILD)/runs/$(TEST)_$(SEED).dat | tee $(BUILD)/runs/$(TEST)_$(SEED).log
	@grep -q "TEST PASSED" $(BUILD)/runs/$(TEST)_$(SEED).log

regress: sim
	@./scripts/regress.sh $(SIM) $(BUILD)/regress $(SEEDS)

lint:
	$(VERILATOR) --lint-only -Wall -Wno-DECLFILENAME -DSYNTHESIS $(RTL_SRCS) --top-module mesi_top

bugs:
	python3 scripts/mutation_test.py

clean:
	rm -rf $(BUILD)
