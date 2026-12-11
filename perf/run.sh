#!/bin/bash
# usage: perf/run.sh plain|probe <out-prefix>
set -eu
MODE=$1
OUT=$2
BIN=$PWD/bin/simplex-chat
T=/sys/kernel/tracing
[ -d $T/events ] || T=/sys/kernel/debug/tracing

if [ "$MODE" = probe ]; then
  echo mono | sudo tee $T/trace_clock > /dev/null
  echo 200000 | sudo tee $T/buffer_size_kb > /dev/null
  add_probe() {
    echo "$1" | sudo tee -a $T/uprobe_events > /dev/null || { echo "rejected: $1"; sudo cat $T/error_log; exit 1; }
  }
  add_probe "p:simplex/avx $BIN:0x468b0f0"
  add_probe "p:simplex/sse $BIN:0x468b280"
  add_probe "p:simplex/mo $BIN:0x468b400 len=%dx:u64 cnt=%cx:u64"
  echo 1 | sudo tee $T/events/simplex/enable > /dev/null
  sudo sh -c "cat $T/trace_pipe > $PWD/$OUT-trace.txt" &
  sleep 2
fi

echo "start $(python3 -c 'import time;print(time.monotonic_ns())')" > $OUT-phases.txt
rm -rf $OUT-a $OUT-b
mkdir -p $OUT-a $OUT-b
nohup $BIN -d $OUT-a/a -p 5225 --user-display-name alice -s "$SRV" > $OUT-a.out 2>&1 &
PA=$!
nohup $BIN -d $OUT-b/b -p 5226 --user-display-name bob -s "$SRV" > $OUT-b.out 2>&1 &
PB=$!
for i in $(seq 1 60); do (ss -ltn | grep -q ':5225 ' && ss -ltn | grep -q ':5226 ') && break; sleep 1; done
sleep 5
python3 perf/drive.py $OUT-phases.txt 600 $PA $PB
kill $PA $PB || true
sleep 3

if [ "$MODE" = probe ]; then
  echo 0 | sudo tee $T/events/simplex/enable > /dev/null
  sleep 2
  sudo pkill -f "cat $T/trace_pipe" || true
  echo "-:simplex/mo" | sudo tee -a $T/uprobe_events > /dev/null
  echo "-:simplex/avx" | sudo tee -a $T/uprobe_events > /dev/null
  echo "-:simplex/sse" | sudo tee -a $T/uprobe_events > /dev/null
  wc -l $OUT-trace.txt
  head -3 $OUT-trace.txt
fi
cat $OUT-phases.txt
