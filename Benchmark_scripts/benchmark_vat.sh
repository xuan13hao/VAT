#!/bin/bash
# VAT 1.0.0: build the program and run one example of every module on the bundled test data.
#
#   usage: examples/run_all.sh [threads]            (default: 4 threads)
#
#   Steps: 1. cmake + make (build/VAT, build/vat_unit_tests) -- skipped when there is no source tree;
#             a prebuilt binary in bin/ (bin/VAT or bin/VAT-<ver>-linux-<arch>) is used instead
#          2. unit tests                       (skip with VAT_SKIP_UNIT=1)
#          3. indexes of the test reference and the test protein database
#          4. every module: nucl short/long (10 modes each), paired-end, wga, nucl homology,
#             protein, blastx, alignment archive + view
#   Output:  examples/out/<name>.<format>, one log per command in examples/out/logs,
#            examples/out/summary.tsv (command, status, records, expected records, seconds)
#   Exit status: 0 if every command succeeded and wrote output, 1 otherwise.
#   A record count that differs from examples/expected_counts.tsv is reported as DIFF (not a failure).
#   Other switches: VAT_SKIP_BUILD=1 (skip cmake+make, use a prebuilt binary), VAT_BIN=/path/to/VAT
#   (use a specific binary), VAT_RECORD=1 (rewrite the expected counts).
#   Directories (for read-only source trees and containers): VAT_BUILD_DIR (default build/), VAT_OUT_DIR (default
#   examples/out), VAT_TEST_DATA (default data/test_case), VAT_EXAMPLE_DATA (default data/examples_data), and VAT_TMPDIR:
#   directory for VAT's temporary files, passed as -t (default /dev/shm; the examples need up to 1.2 GB there,
#   more than a Docker container has by default).
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
P=${1:-4}
BUILD=${VAT_BUILD_DIR:-$ROOT/build}
# Resolve the VAT program later: explicit VAT_BIN, else a freshly built build/VAT,
# else a prebuilt binary shipped in bin/ (bin/VAT or bin/VAT-<ver>-linux-<arch>).
VAT=${VAT_BIN:-}
# Build only when a source tree is present; release tarballs ship a prebuilt binary and no sources.
HAVE_SOURCE=0; [ -f "$ROOT/CMakeLists.txt" ] && HAVE_SOURCE=1
prebuilt_vat() { if [ -x "$ROOT/bin/VAT" ]; then echo "$ROOT/bin/VAT"; else ls -1 "$ROOT"/bin/VAT-*linux* 2>/dev/null | sort -V | tail -n1; fi; }
OUT=${VAT_OUT_DIR:-$ROOT/examples/out}
EXPECTED=$ROOT/examples/expected_counts.tsv
T=${VAT_TEST_DATA:-$ROOT/data/test_case}
D=${VAT_EXAMPLE_DATA:-$ROOT/data/examples_data}
TMPOPT=()
if [ -n "${VAT_TMPDIR:-}" ]; then mkdir -p "$VAT_TMPDIR"; TMPOPT=(-t "$VAT_TMPDIR"); fi

rm -rf "$OUT"; mkdir -p "$OUT/logs" "$OUT/db"
SUMMARY=$OUT/summary.tsv
echo -e "name\tstatus\trecords\texpected\tseconds\tcommand" > "$SUMMARY"
nfail=0; ndiff=0; nrun=0

# ---------------------------------------------------------------- 1. build (source tree only)
if [ -z "$VAT" ] && [ "${VAT_SKIP_BUILD:-0}" != 1 ] && [ "$HAVE_SOURCE" = 1 ]; then
	echo "== build (cmake + make, $P jobs)"
	mkdir -p "$BUILD"
	( cd "$BUILD" && cmake "$ROOT" > "$OUT/logs/cmake.log" 2>&1 && make -j"$P" VAT vat_unit_tests > "$OUT/logs/make.log" 2>&1 ) \
		|| { echo "build FAILED, see $OUT/logs/cmake.log and make.log"; exit 1; }
	VAT=$BUILD/VAT
fi
# Fall back to a prebuilt binary (prebuilt-only release, no source tree, or VAT_SKIP_BUILD=1).
[ -z "$VAT" ] && [ -x "$BUILD/VAT" ] && VAT=$BUILD/VAT
[ -z "$VAT" ] && VAT=$(prebuilt_vat)
[ -n "$VAT" ] && [ -x "$VAT" ] || { echo "no VAT binary: build from source (cmake+make), place one at bin/VAT, or set VAT_BIN=/path/to/VAT"; exit 1; }
echo "== VAT binary: $VAT"

# ---------------------------------------------------------------- 2. unit tests
if [ "${VAT_SKIP_UNIT:-0}" != 1 ] && [ -x "$BUILD/vat_unit_tests" ]; then
	echo "== unit tests"
	mkdir -p "$OUT/unit"
	if "$BUILD/vat_unit_tests" "$OUT/unit" > "$OUT/logs/unit_tests.log" 2>&1; then
		echo "   $(tail -1 "$OUT/logs/unit_tests.log")"
	else
		echo "   unit tests FAILED, see $OUT/logs/unit_tests.log"; nfail=$((nfail + 1))
	fi
	rm -rf "$OUT/unit"
fi

# ---------------------------------------------------------------- helpers
# records of an output file: alignments (SAM records, MAF blocks, pairwise blocks, tab / PAF lines)
records() {
	case "$1" in
		*.sam) grep -vc '^@' "$1" ;;
		*.maf) grep -c '^a' "$1" ;;
		*.pairwise) grep -c '^ Score =' "$1" ;;
		*.vatf|*.vatd|*.vatr) echo - ;;
		*) wc -l < "$1" ;;
	esac
}
# run <name> <output file> <VAT arguments...>
run() {
	local name=$1 out=$2; shift 2
	local t0 t1 st n exp
	t0=$(date +%s.%N)
	"$VAT" "$@" "${TMPOPT[@]}" > "$OUT/logs/$name.log" 2>&1; st=$?
	t1=$(date +%s.%N)
	if [ $st -ne 0 ] || [ ! -s "$out" ]; then status=FAIL; n=0; nfail=$((nfail + 1)); else status=OK; n=$(records "$out"); fi
	exp=$(awk -F'\t' -v k="$name" '$1 == k {print $2}' "$EXPECTED" 2>/dev/null)
	if [ "${VAT_RECORD:-0}" = 1 ]; then echo -e "$name\t$n" >> "$EXPECTED.new"; exp=$n; fi
	if [ $status = OK ] && [ -n "$exp" ] && [ "$exp" != "$n" ]; then status=DIFF; ndiff=$((ndiff + 1)); fi
	nrun=$((nrun + 1))
	printf "   %-22s %-5s %8s records  %6.1f s\n" "$name" "$status" "$n" "$(echo "$t1 - $t0" | bc)"
	echo -e "$name\t$status\t$n\t${exp:--}\t$(echo "$t1 - $t0" | bc)\tVAT $*" | sed "s|$ROOT/||g" >> "$SUMMARY"
}
[ "${VAT_RECORD:-0}" = 1 ] && rm -f "$EXPECTED.new"

REF=$OUT/db/chr19          # nucleotide reference; index: chr19.vatf
PROT=$OUT/db/pfam          # protein database; index: pfam.vatf
READS=$T/DNA/test_reads.fq
LONG=$T/DNA/2x_long_read.fq.gz
PRO=$T/Protein/pro_test.fa

# ---------------------------------------------------------------- 3. indexes
echo "== indexes"
run index_nucl "$REF.vatf"  makevatdb --in "$T/genome/chr19_GL949746v1_alt.fa" --dbtype nucl -d "$REF" -p "$P"
run index_prot "$PROT.vatf" makevatdb --in "$T/genome/Pfam_subset.fa" --dbtype prot -d "$PROT" -p "$P"

# ---------------------------------------------------------------- 4. modules
echo "== nucleotide read mapping, short reads"
for m in WGS ChIPseq ATACseq RNAseq CircRNA MG 16S CLASH HiC HiFi; do
	run short_$m "$OUT/short_$m.sam" nucl short $m -d "$REF" -q "$READS" -o "$OUT/short_$m.sam" -f sam -p "$P"
done
echo "== paired-end reads (-1 / -2)"
run paired_WGS    "$OUT/paired_WGS.sam"    nucl short WGS    -d "$REF" -1 "$D/paired_R1.fq" -2 "$D/paired_R2.fq" -o "$OUT/paired_WGS.sam" -f sam -p "$P"
run paired_RNAseq "$OUT/paired_RNAseq.sam" nucl short RNAseq -d "$REF" -1 "$D/paired_R1.fq" -2 "$D/paired_R2.fq" -o "$OUT/paired_RNAseq.sam" -f sam -p "$P"

echo "== nucleotide read mapping, long reads"
for m in WGS ChIPseq ATACseq RNAseq CircRNA MG 16S CLASH HiC HiFi; do
	run long_$m "$OUT/long_$m.sam" nucl long $m -d "$REF" -q "$LONG" -o "$OUT/long_$m.sam" -f sam -p "$P"
done
run long_WGS_paf "$OUT/long_WGS.paf" nucl long WGS -d "$REF" -q "$LONG" -o "$OUT/long_WGS.paf" -f paf -p "$P"

echo "== whole-genome alignment and nucleotide homology search"
run wga           "$OUT/wga.maf"           nucl wga null      -d "$REF" -q "$LONG"  -o "$OUT/wga.maf" -f maf -p "$P"
run nucl_homology "$OUT/nucl_homology.tab" nucl homology null -d "$REF" -q "$READS" -o "$OUT/nucl_homology.tab" -f tab -p "$P"

echo "== protein and translated (blastx) search"
run protein_fast      "$OUT/protein_fast.tab"      protein homology fast      -d "$PROT" -q "$PRO"   -o "$OUT/protein_fast.tab" -f tab -p "$P"
run protein_sensitive "$OUT/protein_sensitive.tab" protein homology sensitive -d "$PROT" -q "$PRO"   -o "$OUT/protein_sensitive.tab" -f tab -p "$P"
run protein_pairwise  "$OUT/protein_fast.pairwise" protein homology fast      -d "$PROT" -q "$PRO"   -o "$OUT/protein_fast.pairwise" -f pairwise -p "$P" -k 5 -e 1e-5
run blastx_fast       "$OUT/blastx_fast.tab"       blastx homology fast       -d "$PROT" -q "$READS" -o "$OUT/blastx_fast.tab" -f tab -p "$P"
run blastx_sensitive  "$OUT/blastx_sensitive.tab"  blastx homology sensitive  -d "$PROT" -q "$READS" -o "$OUT/blastx_sensitive.tab" -f tab -p "$P"

echo "== alignment archive (--vaa) and view"
# view reads the index again, under the name that was given to -d at search time
run archive  "$OUT/archive.vatr" nucl short WGS -d "$REF" -q "$READS" --vaa "$OUT/archive" -p "$P"
run view_sam "$OUT/view.sam" view --vaa "$OUT/archive.vatr" -o "$OUT/view.sam" -f sam
run view_paf "$OUT/view.paf" view --vaa "$OUT/archive.vatr" -o "$OUT/view.paf" -f paf
run view_maf "$OUT/view.maf" view --vaa "$OUT/archive.vatr" -o "$OUT/view.maf" -f maf


[ "${VAT_RECORD:-0}" = 1 ] && mv "$EXPECTED.new" "$EXPECTED"

echo
echo "$nrun commands run, $nfail failed, $ndiff with a record count different from the expected one"
echo "summary: $SUMMARY"
[ $nfail -eq 0 ] && { echo "ALL EXAMPLES RAN"; exit 0; }
exit 1
