#!/usr/bin/env bash
# Instructions of one run of each benchmark, counted with cachegrind, as a
# Markdown table. Unlike times, the counts do not depend on the load of the
# machine: they compare two builds of the library within a fraction of a
# percent.
#
# Usage: ./instructions.sh <fixtures dir> <label>=<benchmark executable>...
#   One executable: one column of counts. Two: a third column, the change
#   from the first to the second.
#
# Each benchmark runs RUNS_LOW and RUNS_HIGH times (default 10 and 110) with
# `--runs`; the difference of the two counts, divided by the difference of the
# runs, leaves out the loading of the fixtures and the first runs.
# STRATEGIES (default gpa), DATASETS and OPERATIONS select the benchmarks.
set -euo pipefail

fixtures=$1
shift
low=${RUNS_LOW:-10}
high=${RUNS_HIGH:-110}
strategies=${STRATEGIES:-gpa}
datasets=${DATASETS:-small medium large nested envelope}
operations=${OPERATIONS:-encode encode_buffer decode}

labels=()
executables=()
for arg in "$@"; do
  labels+=("${arg%%=*}")
  executables+=("${arg#*=}")
done

count() { # executable runs dataset operation strategy
  valgrind --tool=cachegrind --cache-sim=no --cachegrind-out-file=/dev/null \
    "$1" "$fixtures" --runs "$2" --datasets "$3" --operations "$4" --strategies "$5" 2>&1 |
    sed -n 's/.*I *refs: *//p' | tr -d ','
}

header="| dataset | operation | memory |"
rule="|---|---|---|"
for label in "${labels[@]}"; do
  header+=" $label |"
  rule+="---:|"
done
if [ ${#executables[@]} -eq 2 ]; then
  header+=" change |"
  rule+="---:|"
fi
echo "Instructions per run (cachegrind, ${high} runs minus ${low} runs):"
echo
echo "$header"
echo "$rule"
for dataset in $datasets; do
  for operation in $operations; do
    for strategy in $strategies; do
      line="| $dataset | $operation | $strategy |"
      per=()
      for exe in "${executables[@]}"; do
        a=$(count "$exe" "$low" "$dataset" "$operation" "$strategy")
        b=$(count "$exe" "$high" "$dataset" "$operation" "$strategy")
        n=$(((b - a) / (high - low)))
        per+=("$n")
        line+=" $n |"
      done
      if [ ${#per[@]} -eq 2 ]; then
        line+=" $(awk -v a="${per[0]}" -v b="${per[1]}" 'BEGIN { printf "%+.1f %%", (b - a) * 100 / a }') |"
      fi
      echo "$line"
    done
  done
done
