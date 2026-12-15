---
name: illumina-log-analysis
description: Troubleshooting MiSeq i100 / EdgeOS instrument logs for secondary analysis failures. Provides systematic procedures for analyzing exported log packs, identifying common failure patterns (Kubernetes volume name violations, DRAGEN hardware errors, GDS copy failures, disk-full EdgeOS health cascades), and running automated diagnostics.
allowed-tools:
  - Read
  - Write
  - Edit
  - Glob
  - Grep
  - Bash
  - Task
---

# Illumina EdgeOS Log Analysis Skill

## Overview
This skill provides systematic procedures for analyzing MiSeq i100 (and similar EdgeOS-based instruments) secondary analysis failures using exported log packs.

## Log Pack Structure

```
ExportLogs_SH{serial}_{timestamp}/
├── dragen.debug.{timestamp}UTC/
│   ├── runs/
│   │   └── ilmn-analysis-{date}-sar.{workflow-id}-ruo/
│   │       └── {AppName}_{version}_api-trigger/
│   │           ├── params.json          # KEY: Input parameters, CommonResources
│   │           ├── edgeos.nextflow.config  # KEY: K8s pod config with volumeClaims
│   │           └── *.log
│   ├── logs/
│   │   ├── all.logs              # Aggregated container logs (70MB+)
│   │   ├── messages              # System messages
│   │   └── dragen/
│   │       └── dragend_run_*.log # DRAGEN daemon logs
│   └── ...
├── edgeos.full.debug.{timestamp}UTC/
│   └── logs/
│       ├── edgeos/
│       │   ├── all.logs                              # KEY: Main EdgeOS container logs
│       │   ├── instrument-network-configuration/inc.log  # KEY: Network config service
│       │   ├── ucs/                                  # Upload/run service logs
│       │   ├── proxy.log                             # Traefik proxy logs
│       │   └── install.log                           # Installation/boot logs
│       ├── k3s-audit*.log                            # Kubernetes audit logs
│       └── dragen/                                   # DRAGEN logs
└── system-logs/
    ├── ifconfig.txt                          # Network interfaces
    ├── run/NetworkManager/resolv.conf        # DNS config at export time
    └── etc/                                  # Config files
```

## Critical Files to Examine First

| File | Purpose | Key Things to Check |
|------|---------|---------------------|
| `params.json` | Analysis inputs | `Illumina.CommonResources` PVC names, `Illumina.OutputFolder`, `WesRunId` |
| `edgeos.nextflow.config` | K8s pod template | `volumeClaim` names for RFC 1123 compliance (no dots!) |
| `all.logs` (edgeos.full) | Container logs | Search for "ERROR", "Failed", "Unprocessable Entity", "422", "JsonReaderException" |
| `dragend_run_*.log` | DRAGEN daemon | Hardware errors, license issues, FPGA errors |
| `instrument-network-configuration/inc.log` | Network config service | `IpConfigurationClient`, `JsonReaderException`, `Bad JSON escape sequence` |
| `system-logs/run/NetworkManager/resolv.conf` | DNS search domains | Null chars (`\044`), malformed domains from DHCP option 119 |

## Common Failure Patterns

### 1. Kubernetes Volume Name Violations (Most Common)
**Error:** `spec.volumes[X].name: Invalid value: "...": must not contain dots`
**Location:** `edgeos.nextflow.config` → `pod` → `volumeClaim` entries
**Root Cause:** Platform (WES) copies `CommonResources` PVC names directly without sanitization
**Fix:** Sanitize PVC names (replace `.` with `-`) in platform config generator OR use Nextflow workaround

### 2. DRAGEN Hardware/FPGA Errors
**Error:** `dragen_reset failed`, `FPGA not found`, `license`
**Location:** `dragend_run_*.log`, `all.logs` (grep for `dragen`)

### 3. GDS/GSS Communication Failures
**Error:** `NullReferenceException`, `gds://` path errors, copy job failures
**Location:** `all.logs` (grep for `GdsCopyJob`, `EdgeOsGdsCopyJobUpdateLogic`)

### 4. Nextflow Pod Creation Failures
**Error:** `Pod "nf-main-..." is invalid`, `422 Unprocessable Entity`
**Location:** `all.logs` (grep for `kubernetes` or `422`)

### 5. Network Settings Page Failure (Instrument UI)
**Error:** "There was a problem with instrument network settings. Try closing and reloading this page..."
**Root Cause:** Malformed `/etc/resolv.conf` with null character (`\044` = `$`) in search domains from DHCP option 119
**Location:** `edgeos.full.debug.../logs/edgeos/instrument-network-configuration/inc.log` → `IpConfigurationClient.GetIpConfigurationAsync` → `JsonReaderException: Bad JSON escape sequence: \0`
**Log Evidence:** `system-logs/run/NetworkManager/resolv.conf` shows `search pathnet.pathology.wisc.edu\044wisc.edu`
**Fix:** Clean `resolv.conf` + prevent overwrite:
```bash
# Fix the bad character
sudo sed -i 's/\\044/ /g' /etc/resolv.conf
# Restart EdgeOS UI service
sudo systemctl restart edgeos-sharc
```
**Note:** EdgeOS uses `rc-manager=unmanaged` so NetworkManager doesn't overwrite `resolv.conf` - manual fix persists.

### 6. Disk Full → RabbitMQ Alarm → "System Integration Error" on Initialize (WO-01259799 / SH00414)
**UI Error:** "An unexpected error has occurred with system integration" during instrument Initialize
**Root Cause:** Storage volume (typically the one hosting `/usr/local/illumina/runs`, confirmed 100% Used on `/usr/local/illumina`) fills up. Failure cascade:
1. DRAGEN crashes writing run output: `No space left on device err=28` / `Wrote X bytes instead of expected Y ... Check disk space` in `dragen/dragen.log`
2. RabbitMQ raises **Free disk space alarm** → `edgeos-rabbitmq-0` readiness probe fails continuously
3. `edgeos-wes-work` startup probe fails: `ConnectionRefusedError: [Errno 111]` (RabbitMQ unreachable)
4. Control software `CheckEdgeOsHealth` step reports **"EdgeOS is not healthy. Number of unhealthy pods is N"** (can be 60+ pods: rabbitmq, wes-api, wes-work, gds, gss, edgeos-health, edgeosui, dragen-admission-controller, ...) in `logs/miseq-i100-series-control-software/log.log`
5. `EdgeOsNotHealthyException: Timed out waiting for EdgeOS health response` → FATAL "An unexpected system integration error has occurred" in `error.log`

**Key Log Locations:**
- `dragen/dragen.log` — `No space left on device`, `Check disk space`
- `logs/edgeos/all.logs` — `Free disk space alarm on node rabbit@edgeos-rabbitmq-0`, `Readiness probe failed: RabbitMQ`
- `logs/miseq-i100-series-control-software/log.log` — `EdgeOS is not healthy. Number of unhealthy pods`, `CheckEdgeOsHealth`
- `logs/miseq-i100-series-control-software/error.log` — `Timed out waiting for EdgeOS health response`, `system integration error`

**Fix (on instrument):**
```bash
df -h                                        # confirm 100% filesystem
du -sh /usr/local/illumina/runs/* | sort -rh | head   # find space hogs (accumulated run data is usual culprit)
# delete/archive completed run folders + rotate old logs until space freed
kubectl delete pod edgeos-rabbitmq-0 -n default       # clear RabbitMQ disk alarm
kubectl get pods -n default                  # wait for all Running/Ready
# then retry Initialize in control software UI
```
**Prevention:** offload run data to network storage (GDS/network share) and set up regular cleanup of old runs.

**Residual case (WO-01259799, Dec 10):** after disk cleanup, init still failed with the same "system integration error" but unhealthy pods dropped 63 → 1 — only `edgeos-dragen-admission-controller` (kube-system) remained unhealthy despite its containers running fine. Boot-time TPM anomalies were present (`tpm-k8s-device-plugin` restart, `illumina.com/tpm` "no healthy devices" UnexpectedAdmissionError, DRAGEN "Dongle not discovered"). **Resolution:** full delete of all Kubernetes pods (`kubectl delete pods --all -n default` + kube-system) — pod recreated healthy and Initialize succeeded. If a single pod stays unhealthy: `kubectl describe pod` it, then `kubectl rollout restart deployment` or delete the pod.

## Quick Diagnostic Commands

```bash
# 1. Find the failed analysis run
find ExportLogs_SH* -name "params.json" -exec grep -l "Failed\|Error" {} \;

# 2. Extract workflow ID from params.json
grep "WesRunId" params.json

# 3. Check edgeos.nextflow.config for volumeClaim dots
grep "volumeClaim" edgeos.nextflow.config | grep "\."

# 4. Search all.logs for key errors
grep -i "error\|failed\|422\|unprocessable" all.logs | head -30

# 5. Check DRAGEN daemon
grep -i "error\|fail\|reset" dragen/dragend_run_*.log | head -20

# 6. Check Network Settings UI error
grep -i "JsonReaderException\|Bad JSON escape\|IpConfigurationClient" edgeos.full.debug*/logs/edgeos/instrument-network-configuration/inc.log

# 7. Check resolv.conf for bad chars
cat system-logs/run/NetworkManager/resolv.conf | od -c | grep -E '\\\\0|\\\\$'

# 8. Search edgeos all.logs for UI errors
grep -i "error\|failed\|422\|unprocessable" edgeos.full.debug*/logs/edgeos/all.logs | head -30

# 9. Check for disk-full cascade (Initialize "system integration error")
grep -i "no space left\|check disk space" dragen/dragen.log | head -5
grep -c "Free disk space alarm" logs/edgeos/all.logs
grep -i "Number of unhealthy pods\|Timed out waiting for EdgeOS health" logs/miseq-i100-series-control-software/log.log logs/miseq-i100-series-control-software/error.log | head -5
```

## Timestamp Correlation

| Log Source | Timezone | Conversion |
|------------|----------|------------|
| `params.json` timestamps | UTC | As-is |
| `edgeos.nextflow.config` | UTC | As-is |
| `all.logs` (container) | UTC | As-is |
| `messages` (system) | UTC | As-is |
| User-reported time | Usually Eastern | UTC-4/5 (EDT/EST) |

**Example:** User says "failed at 2026-10-14T11:29:07 Eastern" → Search logs for `15:29:07` UTC

## Volume Name Sanitization Pattern

PVC names from `CommonResources` that violate RFC 1123:
```
pillar-solid-tumor-v2-panel.dna-...      → pillar-solid-tumor-v2-panel-dna-...
oncoreveal-stv2-v2.0-systematic-...      → oncoreveal-stv2-v2-0-systematic-...
oncoreveal-multi-cancer-panel.rna-...    → oncoreveal-multi-cancer-panel-rna-...
dragenamplicon-1.1.7-vol                 → dragenamplicon-1-1-7-vol
```

**Platform fix location:** WES service → Nextflow config generator
**Workaround:** Add Nextflow process to sanitize `edgeos.nextflow.config` at runtime

## NetworkManager Configuration on EdgeOS

EdgeOS uses **unmanaged** `resolv.conf`:
```ini
# /etc/NetworkManager/conf.d/disable-resolve-conf.conf
[main]
dns=none
rc-manager=unmanaged
```

This means:
- NetworkManager **does not** update `/etc/resolv.conf`
- DHCP-provided search domains written once at first boot
- Manual fixes to `/etc/resolv.conf` **persist** across reboots
- `nmcli con modify` for `ipv4.dns-search` has **no effect** on `resolv.conf`

## Terminal Commands for On-Instrument Recovery

### Fix Network Settings Page Error
```bash
# 1. Check current resolv.conf
cat /etc/resolv.conf

# 2. Fix null character in search domains (\044 = $)
sudo sed -i 's/\\044/ /g' /etc/resolv.conf

# 3. Verify fix
cat /etc/resolv.conf
# Should show: search domain1 domain2 (space-separated)

# 4. Restart EdgeOS UI service
sudo systemctl restart edgeos-sharc
# Or find service: systemctl list-units | grep -i edgeos
```

### Fix Disk-Full "System Integration Error" (Initialize fails)
```bash
df -h                                              # confirm which filesystem is 100%
du -sh /usr/local/illumina/runs/* | sort -rh | head
# remove/archive completed run folders and old logs until space is freed
kubectl delete pod edgeos-rabbitmq-0 -n default    # clears RabbitMQ free-disk-space alarm
kubectl get pods -n default                        # wait until all pods Running/Ready
# if a single pod stays unhealthy (e.g. edgeos-dragen-admission-controller in kube-system):
kubectl describe pod -n kube-system <pod>          # check Ready condition / probe events
kubectl delete pod -n kube-system <pod>            # or full pod delete across namespaces
# retry Initialize in the instrument UI
```

### Restart Key Services
```bash
# EdgeOS main UI/API
systemctl restart edgeos-sharc

# All EdgeOS services
systemctl restart edgeos-*

# NetworkManager (if managing resolv.conf)
systemctl restart NetworkManager

# Kubernetes (k3s)
systemctl restart k3s
```

### Check Service Status
```bash
systemctl list-units | grep -E 'edgeos|k3s|network|dragen'
systemctl status edgeos-sharc
journalctl -u edgeos-sharc -f
```

## Diagnostic Script

Run the included diagnostic script:
```bash
/home/nvinckier/.claude/skills/illumina-log-analysis/diagnose.sh /path/to/ExportLogs_...
```

This will:
- List all analysis runs with WesRunIds
- Check all edgeos.nextflow.config for RFC 1123 violations
- Search all.logs for common error patterns
- Report Kubernetes, DRAGEN, GDS, and Nextflow errors
- Detect disk-full cascades (DRAGEN "No space left", RabbitMQ disk alarms, EdgeOS health timeouts)