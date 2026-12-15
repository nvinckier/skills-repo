#!/bin/bash
# Illumina EdgeOS Log Pack Quick Diagnostic Script
# Usage: ./diagnose.sh /path/to/ExportLogs_SH01757_2026_10_14T15_42_50+00_00

set -euo pipefail

LOG_ROOT="${1:-.}"

echo "=========================================="
echo "Illumina EdgeOS Log Pack Diagnostic"
echo "=========================================="
echo "Log root: $LOG_ROOT"
echo ""

# Find all params.json files (one per analysis run)
echo "--- Analysis Runs Found ---"
find "$LOG_ROOT" -name "params.json" -type f | while read params; do
    run_dir=$(dirname "$params")
    app_name=$(basename "$run_dir")
    wes_run_id=$(grep -o '"WesRunId": "[^"]*"' "$params" | cut -d'"' -f4)
    echo "  $app_name (WesRunId: $wes_run_id)"
done
echo ""

# Check each edgeos.nextflow.config for volumeClaim issues
echo "--- Volume Claim RFC 1123 Violations ---"
find "$LOG_ROOT" -name "edgeos.nextflow.config" -type f | while read config; do
    run_dir=$(dirname "$config")
    app_name=$(basename "$run_dir")
    violations=$(grep "volumeClaim" "$config" | grep "\." || true)
    if [[ -n "$violations" ]]; then
        echo "  ❌ $app_name:"
        echo "$violations" | sed 's/^/      /'
    else
        echo "  ✅ $app_name: No dot violations"
    fi
done
echo ""

# Search for common errors in all.logs
echo "--- Common Error Patterns in all.logs ---"
find "$LOG_ROOT" -name "all.logs" -type f | head -1 | while read all_logs; do
    if [[ -f "$all_logs" ]]; then
        echo "Searching: $all_logs"
        echo ""
        echo "  Kubernetes 422/Unprocessable Entity:"
        grep -i "422\|unprocessable entity" "$all_logs" | head -5 | sed 's/^/    /'
        echo ""
        echo "  Pod Invalid/Admission Errors:"
        grep -i "pod.*invalid\|admission.*fail" "$all_logs" | head -5 | sed 's/^/    /'
        echo ""
        echo "  DRAGEN Errors:"
        grep -i "dragen.*error\|dragen.*fail\|dragen_reset.*fail" "$all_logs" | head -5 | sed 's/^/    /'
        echo ""
        echo "  GDS/Copy Job Errors:"
        grep -i "gdscopy\|copy.*job.*fail\|EdgeOsGdsCopy\|NullReferenceException" "$all_logs" | head -5 | sed 's/^/    /'
        echo ""
        echo "  Nextflow Pod Errors:"
        grep -i "nf-main.*fail\|pod.*fail\|executor.*fail" "$all_logs" | head -5 | sed 's/^/    /'
        echo ""
        echo "  RabbitMQ Free Disk Space Alarms:"
        grep -c "Free disk space alarm" "$all_logs" | sed 's/^/    count: /'
    fi
done

echo ""

# Check for disk-full cascade (Initialize "system integration error")
echo "--- Disk-Full Cascade Check ---"
find "$LOG_ROOT" -path "*/dragen/dragen.log" -type f | while read dragen_log; do
    hits=$(grep -ci "no space left\|check disk space" "$dragen_log" || true)
    if [[ "$hits" -gt 0 ]]; then
        echo "  ❌ $dragen_log: $hits disk-full error(s)"
        grep -i "no space left\|check disk space" "$dragen_log" | head -3 | sed 's/^/      /'
    fi
done
find "$LOG_ROOT" -path "*miseq-i100-series-control-software*" -name "*.log" -type f | while read ctrl_log; do
    hits=$(grep -ci "Number of unhealthy pods\|Timed out waiting for EdgeOS health\|system integration error" "$ctrl_log" || true)
    if [[ "$hits" -gt 0 ]]; then
        echo "  ❌ $ctrl_log: $hits EdgeOS health / system integration error(s)"
        grep -i "Number of unhealthy pods\|Timed out waiting for EdgeOS health\|system integration error" "$ctrl_log" | head -2 | cut -c1-300 | sed 's/^/      /'
    fi
done

echo "=========================================="
echo "Diagnostic Complete"
echo "=========================================="