$ErrorActionPreference = "Stop"

$root = "c:\Users\Admin\Desktop\Distributed AI Inference System"
$runLogs = Join-Path $root ".runlogs"
$pidFile = Join-Path $runLogs "local-stack.pids.json"

function Test-TrackedProcessMatch {
  param(
    [Parameter(Mandatory = $true)]
    $TrackedProcess,
    [Parameter(Mandatory = $true)]
    [System.Diagnostics.Process]$CurrentProcess
  )

  $hasProcessName = $TrackedProcess.PSObject.Properties.Name -contains "process_name"
  $hasStartedAtUtc = $TrackedProcess.PSObject.Properties.Name -contains "started_at_utc"
  if ($hasProcessName -and $hasStartedAtUtc -and $TrackedProcess.process_name -and $TrackedProcess.started_at_utc) {
    if ($CurrentProcess.ProcessName -ne [string]$TrackedProcess.process_name) {
      return $false
    }
    try {
      $expectedStartUtc = [DateTimeOffset]::Parse([string]$TrackedProcess.started_at_utc).UtcDateTime
      $actualStartUtc = $CurrentProcess.StartTime.ToUniversalTime()
      return [Math]::Abs(($actualStartUtc - $expectedStartUtc).TotalSeconds) -lt 2
    } catch {
      return $false
    }
  }

  switch ([string]$TrackedProcess.name) {
    "engine" { return $CurrentProcess.ProcessName -ieq "iii" }
    "model-worker" { return $CurrentProcess.ProcessName -ilike "python*" }
    "api-gateway" { return $CurrentProcess.ProcessName -ilike "python*" }
    "caller-worker" { return @("cmd", "node", "npm") -contains $CurrentProcess.ProcessName.ToLowerInvariant() }
    "state-worker" { return @("cmd", "node", "npm") -contains $CurrentProcess.ProcessName.ToLowerInvariant() }
    default { return $false }
  }
}

if (-not (Test-Path $pidFile)) {
  Write-Output "No running stack pid file found at $pidFile"
  exit 0
}

$content = Get-Content $pidFile -Raw | ConvertFrom-Json

foreach ($proc in $content.processes) {
  $trackedPid = [int]$proc.id
  $current = Get-Process -Id $trackedPid -ErrorAction SilentlyContinue
  if ($current) {
    if (Test-TrackedProcessMatch -TrackedProcess $proc -CurrentProcess $current) {
      Stop-Process -Id $trackedPid -Force
      Write-Output ("Stopped {0} (PID {1})" -f $proc.name, $trackedPid)
    } else {
      Write-Output ("Skipped PID {0} for {1}: process does not match tracked stack identity" -f $trackedPid, $proc.name)
    }
  } else {
    Write-Output ("Already stopped {0} (PID {1})" -f $proc.name, $trackedPid)
  }
}

Remove-Item $pidFile -Force
Write-Output "Stack stopped."
