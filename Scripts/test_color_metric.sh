#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d "${TMPDIR:-/tmp}/PhosColorMetric.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
mkdir -p "$out/home/Library"
swiftc -Onone -whole-module-optimization -num-threads 3 -D PHOS_TESTING -D PHOS_COLOR_METRIC_TEST \
  -sdk "${RF_SDK:-$(xcrun --show-sdk-path)}" -target arm64-apple-macosx15.0 \
  @Scripts/render_sources.rsp Tools/ColorMatchDataWorker.swift Tools/ColorMetricTest.swift -o "$out/metric"
HOME="$out/home" CFFIXED_USER_HOME="$out/home" "$out/metric" "$out" "$@"
