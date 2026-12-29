# Pipeline Benchmark Timing Methodology

**Purpose:** Measure per-step performance on a 500-file representative dataset to validate optimizations and project SampleSet scale impact.

## Benchmark Setup

**Test Dataset:** `E:\MediaPerfTest_src_20260519_042941`
- 500 files (2.2 GB)
- Representative mix: photos, videos, Live Photos, RAW files
- Includes corrupt files, duplicates, and various metadata states

**Workflow:**
1. Clean old `PerfRun_*` folders from E:\ to ensure fresh run
2. Copy template dataset to timestamped `PerfRun_src_YYYYMMDD_HHmmss`
3. Import MediaProcessing module
4. Run `Repair-MediaFiles -SourcePath $src -DestDir $dest -Perf`
5. Parse log file for per-step timings from `StepStart` events

**Script:** `temp/run-pipeline-benchmark.ps1`

```powershell
pwsh -NoProfile -File temp/run-pipeline-benchmark.ps1 -RunLabel 'my-optimization-test'
```

## Timing Extraction

### PERF Log Lines
The pipeline emits structured timing events:
```
[PERF] Repair-GalleryMedia/Copy-Back (batch 1/1, step 23/25): 00:00:12.629 (next-step)
```

**Format:** `[PERF] FunctionName/StepName: HH:MM:SS.mmm`

### Step-to-Step Calculation
The benchmark script parses `StepStart` events and calculates elapsed time between consecutive steps:

```powershell
# Find StepStart events with action names
$steps = $events | Where-Object { $_.Event -eq 'StepStart' -and $_.Line -match 'action=([^|]+)' }

# Pair consecutive steps to compute durations
$elapsed = ($nextStep.StartTs - $currentStep.StartTs).TotalSeconds
```

**Output:**
```
Step  Action                               Elapsed
----------------------------------------------------
23    Copy-Back                              12.6s
24    CrossLibraryDedup                      30.5s
```

### Gotcha: Aggregated Steps
Some operations (like Cross-Library Dedup) happen between formal pipeline steps and get aggregated into the previous step's timing when using step-to-step calculation.

**Solution:** Always check the PERF log line for the true step time:
- Step-to-step timing: includes everything until next StepStart event
- PERF line timing: actual function execution time

## Scale Projection Formula

**SampleSet multiplier:** 118,310 files ÷ 500 files = **237×**

**Projection:**
```
Estimated SampleSet time = Benchmark time × 237
```

**Example (Copy-Back optimization):**
- Baseline benchmark: 79.2s
- Baseline SampleSet: 79.2s × 237 = **5.2 hours**
- Optimized benchmark: 12.6s
- Optimized SampleSet: 12.6s × 237 = **50 minutes**
- **Savings: 4.3 hours**

## Key Metrics to Track

### Per-Step Timing
| Step | Baseline | Optimized | Savings | % Reduction |
|------|----------|-----------|---------|-------------|
| Copy-Back | 79.2s | 12.6s | 66.6s | 84% |
| Check-Integrity | 50.6s | - | - | - |
| Add-EmbeddedThumbnail | 53.8s | - | - | - |

### I/O Operation Counts
- Test-Path calls eliminated
- File.Exists calls eliminated
- Get-ChildItem scans eliminated
- HashSet lookups added (O(1) vs O(n) disk I/O)

### Parallelization Wins
- Serial operations: `N files × operation_time`
- Parallel operations: `(N files / worker_count) × operation_time + overhead`
- Typical worker count: 16 (ForEach-Object -ThrottleLimit 16)

## Interpreting Results

### Expected vs Actual
**Task 2 (Remove Defensive Checks):**
- Plan estimate: ~30s target
- Actual result: 12.6s
- **Exceeded target by 17.4s** (58% better than estimate)

### Noise Tolerance
Benchmark runs on HDD source → NVMe temp → HDD dest:
- ±1-2s variance is normal (disk caching, background I/O)
- Rerun 3× if results differ by >10%
- Use median of 3 runs for final validation

### Cross-Library Dedup Impact
Cross-library dedup time depends on existing library size:
- Empty dest: ~1-2s (no duplicates to compare)
- Populated dest: 30-50s (hash comparison against existing batch)
- **Not representative of real-world library workflow** (library grows over time)

## Usage Pattern

### 1. Baseline Measurement
```powershell
# Run once to establish baseline
pwsh -NoProfile -File temp/run-pipeline-benchmark.ps1 -RunLabel 'baseline'
```

### 2. Per-Task Validation
```powershell
# After each optimization task
pwsh -NoProfile -File temp/run-pipeline-benchmark.ps1 -RunLabel 'task2-remove-checks'
```

### 3. Comparison
```
Baseline Copy-Back: 79.2s
Task 2 Copy-Back:   12.6s
Improvement:        66.6s (84% reduction)
```

### 4. Scale Projection
```
SampleSet impact: 66.6s × 237 = 4.4 hours saved
```

## Limitations

1. **Fixed dataset:** 500 files doesn't test edge cases at 100k+ scale
   - Memory pressure
   - Hash table size growth
   - Parallelization overhead

2. **Cold vs warm cache:** First run hits cold disk cache
   - Subsequent runs may show artificially fast I/O
   - Clean old folders before each run to reset state

3. **HDD vs SSD variance:** Benchmark uses HDD source
   - Test-Path overhead higher on HDD (~100ms vs 10ms on SSD)
   - Optimization savings will be smaller on all-SSD setups

4. **Background processes:** Defender, indexing, other I/O
   - Suspend Windows Search indexing during benchmark
   - Close heavy background apps
   - Run on dedicated test machine when possible

## Benchmark Checklist

- [ ] Close heavy background applications
- [ ] Run script from `f:\PsScripts` working directory
- [ ] Source template exists at `E:\MediaPerfTest_src_20260519_042941`
- [ ] E:\ drive has 10+ GB free space
- [ ] Check PERF log lines for actual step timing
- [ ] Compare step-to-step timing vs PERF timing
- [ ] Calculate SampleSet projection (× 237)
- [ ] Document result in feature plan Progress Summary

## Example Run

```powershell
PS> cd f:/PsScripts
PS> pwsh -NoProfile -File temp/run-pipeline-benchmark.ps1 -RunLabel 'task2-defensive-checks'

=== PIPELINE BENCHMARK: task2-defensive-checks ===
Source template : E:\MediaPerfTest_src_20260519_042941
Run source      : E:\PerfRun_src_20260520_051639
Run dest        : E:\PerfRun_dest_20260520_051639

[1] Copying test files...
    500 files copied in 29.6s

[2] Importing module...
    Module imported.

[3] Running Repair-MediaFiles -Perf...
    Pipeline finished in 445.4s

[4] Per-step timings from log:
  Step  Action                               Elapsed
  ----------------------------------------------------
  23    Copy-Back                              12.6s

  Total pipeline: 445.4s

=== DONE ===
```

**Key Result:** Copy-Back = 12.6s (from PERF line, not step-to-step timing)
