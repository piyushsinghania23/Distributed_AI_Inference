$ErrorActionPreference = "Stop"

$root = "c:\Users\Admin\Desktop\Distributed AI Inference System"
$runLogs = Join-Path $root ".runlogs"
$pidFile = Join-Path $runLogs "local-stack.pids.json"
$ts = Get-Date -Format "yyyyMMdd-HHmmss"
$sessionDir = Join-Path $runLogs "live-$ts"
New-Item -ItemType Directory -Force -Path $sessionDir | Out-Null

$env:III_URL = "ws://127.0.0.1:49134"
if (-not $env:HF_HUB_OFFLINE) { $env:HF_HUB_OFFLINE = "0" }
if (-not $env:TRANSFORMERS_OFFLINE) { $env:TRANSFORMERS_OFFLINE = "0" }

$procs = @()

function Test-TrackedProcessMatch {
  param(
    [Parameter(Mandatory = $true)]
    $TrackedProcess
  )

  $trackedPid = [int]$TrackedProcess.id
  $current = Get-Process -Id $trackedPid -ErrorAction SilentlyContinue
  if (-not $current) {
    return $false
  }

  $hasProcessName = $TrackedProcess.PSObject.Properties.Name -contains "process_name"
  $hasStartedAtUtc = $TrackedProcess.PSObject.Properties.Name -contains "started_at_utc"
  if ($hasProcessName -and $hasStartedAtUtc -and $TrackedProcess.process_name -and $TrackedProcess.started_at_utc) {
    if ($current.ProcessName -ne [string]$TrackedProcess.process_name) {
      return $false
    }
    try {
      $expectedStartUtc = [DateTimeOffset]::Parse([string]$TrackedProcess.started_at_utc).UtcDateTime
      $actualStartUtc = $current.StartTime.ToUniversalTime()
      return [Math]::Abs(($actualStartUtc - $expectedStartUtc).TotalSeconds) -lt 2
    } catch {
      return $false
    }
  }

  switch ([string]$TrackedProcess.name) {
    "engine" { return $current.ProcessName -ieq "iii" }
    "model-worker" { return $current.ProcessName -ilike "python*" }
    "api-gateway" { return $current.ProcessName -ilike "python*" }
    "caller-worker" { return @("cmd", "node", "npm") -contains $current.ProcessName.ToLowerInvariant() }
    "state-worker" { return @("cmd", "node", "npm") -contains $current.ProcessName.ToLowerInvariant() }
    default { return $false }
  }
}

function New-ProcRecord {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Name,
    [Parameter(Mandatory = $true)]
    [System.Diagnostics.Process]$Proc,
    [Parameter(Mandatory = $true)]
    [string]$Out,
    [Parameter(Mandatory = $true)]
    [string]$Err
  )

  $startedAtUtc = $null
  try {
    $startedAtUtc = (Get-Process -Id $Proc.Id -ErrorAction Stop).StartTime.ToUniversalTime().ToString("o")
  } catch {}

  return [ordered]@{
    name = $Name
    id = $Proc.Id
    process_name = $Proc.ProcessName
    started_at_utc = $startedAtUtc
    out = $Out
    err = $Err
  }
}

if (Test-Path $pidFile) {
  $existing = $null
  try {
    $existing = Get-Content $pidFile -Raw | ConvertFrom-Json
  } catch {}

  $hasLiveTrackedProcess = $false
  if ($existing -and $existing.processes) {
    foreach ($tracked in $existing.processes) {
      if (Test-TrackedProcessMatch -TrackedProcess $tracked) {
        $hasLiveTrackedProcess = $true
        break
      }
    }
  }

  if ($hasLiveTrackedProcess) {
    Write-Output "A previous stack appears to be running. Stop it first with scripts\\stop-local-stack.ps1"
    exit 1
  }

  Write-Output "Found stale pid file at $pidFile. Removing it and continuing startup."
  Remove-Item $pidFile -Force
}

$engineOut = Join-Path $sessionDir "engine.out.log"
$engineErr = Join-Path $sessionDir "engine.err.log"
$modelOut = Join-Path $sessionDir "model.out.log"
$modelErr = Join-Path $sessionDir "model.err.log"
$callerOut = Join-Path $sessionDir "caller.out.log"
$callerErr = Join-Path $sessionDir "caller.err.log"
$stateOut = Join-Path $sessionDir "state.out.log"
$stateErr = Join-Path $sessionDir "state.err.log"
$apiOut = Join-Path $sessionDir "api.out.log"
$apiErr = Join-Path $sessionDir "api.err.log"

$startupSucceeded = $false

try {
  $procs += Start-Process -FilePath "$root\tools\iii\iii.exe" -ArgumentList "--use-default-config", "--no-update-check" -WorkingDirectory $root -PassThru -RedirectStandardOutput $engineOut -RedirectStandardError $engineErr

  $engineHealthy = $false
  for ($i = 1; $i -le 40; $i++) {
    Start-Sleep -Milliseconds 700
    try {
      & "$root\tools\iii\iii.exe" trigger engine::health::check > $null
      if ($LASTEXITCODE -eq 0) {
        $engineHealthy = $true
        break
      }
    } catch {}
  }
  if (-not $engineHealthy) {
    throw "Engine failed health check. See $engineOut and $engineErr"
  }

  $procs += Start-Process -FilePath "$root\.venv-model\Scripts\python.exe" -ArgumentList "workers/model-worker/worker.py" -WorkingDirectory $root -PassThru -RedirectStandardOutput $modelOut -RedirectStandardError $modelErr
  $procs += Start-Process -FilePath "cmd.exe" -ArgumentList "/c", "npm run start" -WorkingDirectory "$root\workers\caller-worker" -PassThru -RedirectStandardOutput $callerOut -RedirectStandardError $callerErr
  $procs += Start-Process -FilePath "cmd.exe" -ArgumentList "/c", "npm run start" -WorkingDirectory "$root\workers\state-worker" -PassThru -RedirectStandardOutput $stateOut -RedirectStandardError $stateErr
  $procs += Start-Process -FilePath "$root\.venv-api\Scripts\python.exe" -ArgumentList "-m", "uvicorn", "app:app", "--host", "127.0.0.1", "--port", "8080" -WorkingDirectory "$root\api-gateway" -PassThru -RedirectStandardOutput $apiOut -RedirectStandardError $apiErr

  $modelReady = $false
  for ($i = 1; $i -le 90; $i++) {
    Start-Sleep -Seconds 1
    try {
      $functions = & "$root\tools\iii\iii.exe" trigger engine::functions::list
      if (($functions | Out-String) -match "model::infer" -and ($functions | Out-String) -match "inference::generate") {
        $modelReady = $true
        break
      }
    } catch {}
  }
  if (-not $modelReady) {
    throw "Workers did not register in time. Check logs in $sessionDir"
  }

  $apiReady = $false
  for ($i = 1; $i -le 40; $i++) {
    Start-Sleep -Milliseconds 500
    try {
      $health = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:8080/health" -TimeoutSec 2
      if ($health.StatusCode -eq 200) {
        $apiReady = $true
        break
      }
    } catch {}
  }
  if (-not $apiReady) {
    throw "API did not become ready on port 8080. Check $apiOut and $apiErr"
  }

  $payload = [ordered]@{
    started_at = (Get-Date).ToString("o")
    session_dir = $sessionDir
    url = "http://127.0.0.1:8080/"
    processes = @(
      (New-ProcRecord -Name "engine" -Proc $procs[0] -Out $engineOut -Err $engineErr)
      (New-ProcRecord -Name "model-worker" -Proc $procs[1] -Out $modelOut -Err $modelErr)
      (New-ProcRecord -Name "caller-worker" -Proc $procs[2] -Out $callerOut -Err $callerErr)
      (New-ProcRecord -Name "state-worker" -Proc $procs[3] -Out $stateOut -Err $stateErr)
      (New-ProcRecord -Name "api-gateway" -Proc $procs[4] -Out $apiOut -Err $apiErr)
    )
  }
  $payload | ConvertTo-Json -Depth 6 | Set-Content -Path $pidFile -Encoding UTF8

  Write-Output "Stack is running."
  Write-Output "Open: http://127.0.0.1:8080/"
  Write-Output "PID file: $pidFile"
  Write-Output "Logs: $sessionDir"
  $startupSucceeded = $true
} finally {
  if (-not $startupSucceeded) {
    foreach ($proc in $procs) {
      if ($proc -and (Get-Process -Id $proc.Id -ErrorAction SilentlyContinue)) {
        Stop-Process -Id $proc.Id -Force
      }
    }
    if (Test-Path $pidFile) {
      Remove-Item $pidFile -Force
    }
  }
}
