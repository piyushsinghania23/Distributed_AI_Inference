$ErrorActionPreference = "Stop"

$root = "c:\Users\Admin\Desktop\Distributed AI Inference System"
$env:III_URL = "ws://127.0.0.1:49134"
$runLogs = Join-Path $root ".runlogs"
New-Item -ItemType Directory -Force -Path $runLogs | Out-Null
$ts = Get-Date -Format "yyyyMMdd-HHmmss"

$procs = @()

try {
  $engine = Start-Process -FilePath "$root\tools\iii\iii.exe" -ArgumentList "--use-default-config", "--no-update-check" -WorkingDirectory $root -PassThru -RedirectStandardOutput (Join-Path $runLogs "engine-$ts.out.log") -RedirectStandardError (Join-Path $runLogs "engine-$ts.err.log")
  $procs += $engine

  $engineHealthy = $false
  for ($i = 1; $i -le 30; $i++) {
    Start-Sleep -Milliseconds 800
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

  if (-not $env:HF_HUB_OFFLINE) { $env:HF_HUB_OFFLINE = "0" }
  if (-not $env:TRANSFORMERS_OFFLINE) { $env:TRANSFORMERS_OFFLINE = "0" }
  $procs += Start-Process -FilePath "$root\.venv-model\Scripts\python.exe" -ArgumentList "workers/model-worker/worker.py" -WorkingDirectory $root -PassThru -RedirectStandardOutput (Join-Path $runLogs "model-$ts.out.log") -RedirectStandardError (Join-Path $runLogs "model-$ts.err.log")
  $procs += Start-Process -FilePath "cmd.exe" -ArgumentList "/c", "npm run start" -WorkingDirectory "$root\workers\caller-worker" -PassThru -RedirectStandardOutput (Join-Path $runLogs "caller-$ts.out.log") -RedirectStandardError (Join-Path $runLogs "caller-$ts.err.log")
  $procs += Start-Process -FilePath "cmd.exe" -ArgumentList "/c", "npm run start" -WorkingDirectory "$root\workers\state-worker" -PassThru -RedirectStandardOutput (Join-Path $runLogs "state-$ts.out.log") -RedirectStandardError (Join-Path $runLogs "state-$ts.err.log")
  $procs += Start-Process -FilePath "$root\.venv-api\Scripts\python.exe" -ArgumentList "-m", "uvicorn", "app:app", "--host", "127.0.0.1", "--port", "8080" -WorkingDirectory "$root\api-gateway" -PassThru -RedirectStandardOutput (Join-Path $runLogs "api-$ts.out.log") -RedirectStandardError (Join-Path $runLogs "api-$ts.err.log")

  $modelReady = $false
  for ($i = 1; $i -le 120; $i++) {
    Start-Sleep -Seconds 1
    try {
      $functions = & "$root\tools\iii\iii.exe" trigger engine::functions::list
      if (($functions | Out-String) -match "model::infer") {
        $modelReady = $true
        Write-Output "model_ready_at_sec=$i"
        break
      }
    } catch {}
  }
  if (-not $modelReady) {
    throw "model::infer did not become available"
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
    throw "API did not become ready on port 8080"
  }

  try {
    $homeResponse = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:8080/" -TimeoutSec 5
    Write-Output ("home_status=" + $homeResponse.StatusCode)
    $homeContent = [string]$homeResponse.Content
    Write-Output ("ui_contains_run_button=" + ($homeContent -like "*Run Inference*"))
  } catch {
    Write-Output ("home_request_failed_but_continuing_to_inference_retries: " + $_.Exception.Message)
  }

  $inferOk = $false
  $inferContent = ""
  $inferError = ""
  for ($i = 1; $i -le 120; $i++) {
    Start-Sleep -Seconds 1
    try {
      $body = @{
        prompt = "Explain distributed inference in one sentence."
        max_new_tokens = 24
        temperature = 0.7
      } | ConvertTo-Json

      $infer = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:8080/v1/infer" -Method POST -ContentType "application/json" -Body $body -TimeoutSec 260
      if ($infer.StatusCode -eq 200) {
        $inferOk = $true
        $inferContent = $infer.Content
        Write-Output "infer_ok_at_sec=$i"
        break
      }
    } catch {
      $inferError = $_.Exception.Message
      if ($_.Exception.Response) {
        try {
          $reader = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream())
          $body = $reader.ReadToEnd()
          if ($body) {
            $inferError = "$inferError`n$body"
          }
        } catch {}
      }
    }
  }
  if (-not $inferOk) {
    if ($inferError) {
      Write-Output "last_infer_error:"
      Write-Output $inferError
    }
    Write-Output "api_stderr_tail:"
    if (Test-Path (Join-Path $runLogs "api-$ts.err.log")) {
      Get-Content (Join-Path $runLogs "api-$ts.err.log") | Select-Object -Last 40
    }
    Write-Output "api_stdout_tail:"
    if (Test-Path (Join-Path $runLogs "api-$ts.out.log")) {
      Get-Content (Join-Path $runLogs "api-$ts.out.log") | Select-Object -Last 40
    }
    Write-Output "engine_stdout_tail:"
    if (Test-Path (Join-Path $runLogs "engine-$ts.out.log")) {
      Get-Content (Join-Path $runLogs "engine-$ts.out.log") | Select-Object -Last 40
    }
    throw "Inference endpoint did not return success in time"
  }

  $hist = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:8080/v1/history?limit=2" -TimeoutSec 20

  Write-Output "home_url=http://127.0.0.1:8080/"
  Write-Output "infer_response:"
  Write-Output $inferContent
  Write-Output "history_response:"
  Write-Output $hist.Content
} finally {
  foreach ($proc in $procs) {
    if ($proc -and (Get-Process -Id $proc.Id -ErrorAction SilentlyContinue)) {
      Stop-Process -Id $proc.Id -Force
    }
  }
}
