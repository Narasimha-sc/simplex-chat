#!/bin/bash
# usage: perf/run.sh plain|perf <out-prefix>
set -eu
MODE=$1
OUT=$2
BIN=$PWD/bin/simplex-chat

echo "start $(python3 -c 'import time;print(time.monotonic_ns())')" > $OUT-phases.txt
rm -rf $OUT-a $OUT-b
mkdir -p $OUT-a $OUT-b
nohup $BIN -d $OUT-a/a -p 5225 --user-display-name alice -s "$SRV" > $OUT-a.out 2>&1 &
PA=$!
nohup $BIN -d $OUT-b/b -p 5226 --user-display-name bob -s "$SRV" > $OUT-b.out 2>&1 &
PB=$!
if [ "$MODE" = perf ]; then
  sudo perf record -k CLOCK_MONOTONIC -F 4999 -e cpu-clock -p $PA,$PB -o $PWD/$OUT.data -- sleep 110 > $OUT-perf.log 2>&1 &
  PERF=$!
fi
for i in $(seq 1 60); do (ss -ltn | grep -q ':5225 ' && ss -ltn | grep -q ':5226 ') && break; sleep 1; done
sleep 5
python3 perf/drive.py $OUT-phases.txt 600 $PA $PB
if [ "$MODE" = perf ]; then
  wait $PERF || true
  cat $OUT-perf.log
  sudo perf script -i $PWD/$OUT.data -F pid,time,ip > $OUT-samples.txt
  wc -l $OUT-samples.txt
  head -3 $OUT-samples.txt
fi
kill $PA $PB || true
sleep 3
cat $OUT-phases.txt
