#!/bin/bash
# 실행 중인 SessionPet의 순간 CPU와 메모리를 N초 동안 잰다.
# 사용법: ./measure-cpu.sh [초(기본 30)]
DUR="${1:-30}"
PID=$(pgrep -x SessionPet | head -1)
if [ -z "$PID" ]; then
  echo "SessionPet이 실행 중이 아닙니다"
  exit 1
fi
TOTAL=0
N=0
END=$((SECONDS + DUR))
while [ $SECONDS -lt $END ]; do
  CPU=$(top -l 2 -s 1 -pid "$PID" -stats cpu | tail -1 | tr -d ' ')
  RSS=$(ps -o rss= -p "$PID" | tr -d ' ')
  echo "cpu=${CPU}% rss=$((RSS / 1024))MB"
  TOTAL=$(echo "$TOTAL + $CPU" | bc)
  N=$((N + 1))
done
echo "평균 cpu=$(echo "scale=2; $TOTAL / $N" | bc)% (표본 ${N}개)"
