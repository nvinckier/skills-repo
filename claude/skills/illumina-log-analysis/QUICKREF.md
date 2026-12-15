# Illumina EdgeOS Log Analysis - Quick Reference

## 🎯 First 3 Commands to Run

```bash
# 1. Find failed runs
find . -name "params.json" -exec grep -l "WesRunId" {} \;

# 2. Check volumeClaim RFC 1123 violations (THE most common issue)
grep "volumeClaim" */edgeos.nextflow.config | grep "\."

# 3. Search for Kubernetes admission errors
grep -i "422\|unprocessable" */logs/all.logs
```

## 📁 Key Files (Priority Order)

| Priority | File | What It Tells You |
|----------|------|-------------------|
| 1 | `params.json` | Input config, CommonResources PVCs, WesRunId |
| 2 | `edgeos.nextflow.config` | K8s pod template, volumeClaim names |
| 3 | `dragen.debug.*/logs/all.logs` | Container logs, errors, stack traces |
| 4 | `dragen.debug.*/logs/dragen/dragend_run_*.log` | DRAGEN daemon, HW/FPGA issues |
| 5 | `dragen.debug.*/logs/messages` | System-level events |

## 🔴 Top 5 Failure Patterns

| Pattern | Error Signature | Where to Look | Fix Location |
|---------|-----------------|---------------|--------------|
| **Volume name dots** | `must not contain dots` | `edgeos.nextflow.config` | WES config generator |
| **DRAGEN HW fail** | `dragen_reset failed`, `FPGA` | `dragend_run_*.log` | HW/instrument |
| **GDS copy fail** | `NullReferenceException`, `EdgeOsGdsCopyJobUpdateLogic` | `all.logs` | GSS/GDS service |
| **Pod admission** | `422 Unprocessable Entity`, `Pod.*invalid` | `all.logs` | WES → K8s |
| **Nextflow executor** | `executor.*fail`, `nf-main.*fail` | `all.logs` | WES/Nextflow config |

## 🕐 Timestamp Mapping

| Source | Timezone | Example |
|--------|----------|---------|
| User report | Eastern (EDT/EST) | `2026-10-14T11:29:07` |
| Logs (all) | UTC | `2026-10-14T15:29:07` |
| **Conversion** | **EDT = UTC-4** | **+4 hours** |

## 🔍 Grep Cheatsheet

```bash
# Volume/PVC issues
grep -i "volumeclaim\|persistentvolume\|pvc.*dot\|rfc.*1123" all.logs

# Kubernetes admission
grep -i "unprocessable\|422\|admission.*webhook\|pod.*invalid" all.logs

# DRAGEN specific
grep -i "dragen.*error\|dragen.*fail\|exit.code\|segfault\|sigsegv" all.logs

# GDS/GSS
grep -i "gds://\|gdscopy\|copy.*job\|EdgeOsGds" all.logs

# Nextflow
grep -i "nf-main\|nextflow.*error\|executor.*fail\|work.*fail" all.logs

# Null reference (C# services)
grep -i "NullReferenceException\|Object reference not set" all.logs
```

## 🛠 Common Fixes

| Issue | Workaround (Nextflow) | Root Fix (Platform) |
|-------|----------------------|---------------------|
| Volume dots | Add `SANITIZE_EDGEOS_CONFIG` process | Sanitize in WES config generator |
| DRAGEN license | Check `/etc/edico/license` | Provisioning/service |
| GDS copy null | Retry / check GDS health | Fix `EdgeOsGdsCopyJobUpdateLogic` |
| OOM kills | Increase `memory` in config | Right-size resources |

## 📋 Escalation Checklist

When filing Illumina support ticket, attach:
- [ ] `params.json` (scrub PII)
- [ ] `edgeos.nextflow.config`
- [ ] Error excerpts from `all.logs` (±50 lines)
- [ ] `dragend_run_*.log` (if DRAGEN-related)
- [ ] Instrument serial, SW version, flow cell ID
- [ ] WesRunId from `params.json`

## 🔗 Related Commands

```bash
# Run full diagnostic
~/.claude/skills/illumina-log-analysis/diagnose.sh /path/to/ExportLogs_*

# Sanitize volume names in config (test)
python3 -c "
import re
with open('edgeos.nextflow.config') as f: c=f.read()
c=re.sub(r'(\[volumeClaim:\s*\\')([^\\']+)(\\')', lambda m: m.group(1)+m.group(2).replace('.','-')+m.group(3), c)
print(c)
"
```