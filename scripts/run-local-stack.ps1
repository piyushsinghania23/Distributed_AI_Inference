$ErrorActionPreference = "Stop"

$root = "c:\Users\Admin\Desktop\Distributed AI Inference System"
$runLogs = Join-Path $root ".runlogs"
$ts = Get-Date -Format "yyyyMMdd-HHmmss"
$sessionDir = Join-Path $runLogs "interactive-$ts"
New-Item -ItemType Directory -Force -Path $sessionDir | Out-Null

$env:III_URL = "ws://127.0.0.1:49134"
if (-not $env:HF_HUB_OFFLINE) { $env:HF_HUB_OFFLINE = "0" }
if (-not $env:TRANSFORMERS_OFFLINE) { $env:TRANSFORMERS_OFFLINE = "0" }

$procs = @()

try {
  Get-Process iii, node, python -ErrorAction SilentlyContinue | Stop-Process -Force
  Start-Sleep -Milliseconds 600

  $procs += Start-Process -FilePath "$root\tools\iii\iii.exe" -ArgumentList "--use-default-config", "--no-update-check" -WorkingDirectory $root -PassThru -RedirectStandardOutput (Join-Path $sessionDir "engine.out.log") -RedirectStandardError (Join-Path $sessionDir "engine.err.log")

  $engineHealthy = $false
  for ($i = 1; $i -le 40; $i++) {
    Start-Sleep -Milliseconds 700
    try {
      & "$root\tools\iii\iii.exe" trigger engine::health::check > $null
      if ($LASTEXITCODE -eq 0) {
        $engineHealthy = $true
        Write-Output "engine_healthy_at_try=$i"
        break
      }
    } catch {}
  }
  if (-not $engineHealthy) {
    throw "Engine failed health check"
  }

  $procs += Start-Process -FilePath "$root\.venv-model\Scripts\python.exe" -ArgumentList "workers/model-worker/worker.py" -WorkingDirectory $root -PassThru -RedirectStandardOutput (Join-Path $sessionDir "model.out.log") -RedirectStandardError (Join-Path $sessionDir "model.err.log")
  $procs += Start-Process -FilePath "cmd.exe" -ArgumentList "/c", "npm run start" -WorkingDirectory "$root\workers\caller-worker" -PassThru -RedirectStandardOutput (Join-Path $sessionDir "caller.out.log") -RedirectStandardError (Join-Path $sessionDir "caller.err.log")
  $procs += Start-Process -FilePath "cmd.exe" -ArgumentList "/c", "npm run start" -WorkingDirectory "$root\workers\state-worker" -PassThru -RedirectStandardOutput (Join-Path $sessionDir "state.out.log") -RedirectStandardError (Join-Path $sessionDir "state.err.log")
  $procs += Start-Process -FilePath "$root\.venv-api\Scripts\python.exe" -ArgumentList "-m", "uvicorn", "app:app", "--host", "127.0.0.1", "--port", "8080" -WorkingDirectory "$root\api-gateway" -PassThru -RedirectStandardOutput (Join-Path $sessionDir "api.out.log") -RedirectStandardError (Join-Path $sessionDir "api.err.log")

  $workersReady = $false
  for ($i = 1; $i -le 120; $i++) {
    Start-Sleep -Seconds 1
    try {
      $functions = & "$root\tools\iii\iii.exe" trigger engine::functions::list
      $txt = $functions | Out-String
      if ($txt -match "model::infer" -and $txt -match "inference::generate") {
        $workersReady = $true
        Write-Output "workers_ready_at_sec=$i"
        break
      }
    } catch {}
  }
  if (-not $workersReady) {
    throw "Workers failed to register in time"
  }

  $apiReady = $false
  for ($i = 1; $i -le 40; $i++) {
    Start-Sleep -Milliseconds 600
    try {
      $health = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:8080/health" -TimeoutSec 2
      if ($health.StatusCode -eq 200) {
        $apiReady = $true
        Write-Output "api_ready_at_try=$i"
        break
      }
    } catch {}
  }
  if (-not $apiReady) {
    throw "API health check failed"
  }

  Write-Output ""
  Write-Output "Stack is running."
  Write-Output "Open: http://127.0.0.1:8080/"
  Write-Output "Logs: $sessionDir"
  Write-Output "Press Ctrl+C here to stop."
  Write-Output ""

  while ($true) {
    Start-Sleep -Seconds 2
    foreach ($p in $procs) {
      if (-not (Get-Process -Id $p.Id -ErrorAction SilentlyContinue)) {
        throw "A required process exited unexpectedly (PID $($p.Id)). Check logs in $sessionDir"
      }
    }
  }
} finally {
  foreach ($p in $procs) {
    if ($p -and (Get-Process -Id $p.Id -ErrorAction SilentlyContinue)) {
      Stop-Process -Id $p.Id -Force
    }
  }
}
