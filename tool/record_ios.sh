#!/bin/bash
# Records the splash on a booted iOS simulator: install, launch, record N seconds, list stalls.
# tool/record_ios.sh <SIM_ID> <out.mov> [seconds]
set -e
SIM=$1; OUT=$2; SECS=${3:-7}
xcrun simctl terminate "$SIM" kg.mtravel.mtravelPlaneSplash 2>/dev/null || true
xcrun simctl install "$SIM" build/ios/iphonesimulator/Runner.app
xcrun simctl io "$SIM" recordVideo --codec=h264 --force "$OUT" 2>/dev/null &
REC=$!
sleep 1.5
xcrun simctl launch "$SIM" kg.mtravel.mtravelPlaneSplash >/dev/null
sleep "$SECS"
kill -INT $REC; wait $REC 2>/dev/null || true
echo "frames with no screen update for > 120 ms:"
ffprobe -v error -select_streams v -show_entries frame=pts_time -of csv=p=0 "$OUT" \
  | awk 'NR>1{d=$1-p; if (d>0.12) printf "  %.3f s gap at %.3f s\n", d, p} {p=$1}'
