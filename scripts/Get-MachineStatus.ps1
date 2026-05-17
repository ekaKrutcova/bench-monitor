<#
.SYNOPSIS
    Collect status, env vars and tool versions from a list of remote Windows test machines.

.DESCRIPTION
    Reads machines.json, probes each host for SSH/RDP/WinRM port availability,
    then opens an SSH session (password auth) to pull environment variables and
    installed tool versions. Writes results.json next to this script's parent.

    Designed as a drop-in collector for the bench_monitor dashboard.

.PARAMETER ConfigPath
    Path to machines.json. Defaults to ..\machines.json relative to this script.

.PARAMETER OutputPath
    Path to results.json. Defaults to ..\results.json relative to this script.

.PARAMETER Password
    SSH password. If omitted, will read $env:BENCH_PASS, then prompt.

.EXAMPLE
    .\Get-MachineStatus.ps1
    .\Get-MachineStatus.ps1 -ConfigPath .\machines.json -OutputPath .\results.json

.NOTES
    Requires:
      - OpenSSH client on the runner (built-in on Windows 10+ / Server 2019+)
      - posh-ssh module for password-based SSH         Install-Module Posh-SSH -Scope CurrentUser
      - OpenSSH server running on each target machine (port 22 open)
#>

[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\machines.json'),
    [string]$OutputPath = (Join-Path $PSScriptRoot '..\results.json'),
    [string]$Password
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Load config
# ---------------------------------------------------------------------------
if (-not (Test-Path $ConfigPath)) {
    throw "Config file not found: $ConfigPath"
}
$config = Get-Content -Raw $ConfigPath | ConvertFrom-Json

# ---------------------------------------------------------------------------
# Credentials
# ---------------------------------------------------------------------------
if (-not $Password) { $Password = $env:BENCH_PASS }
if (-not $Password) {
    $sec = Read-Host -AsSecureString "Enter SSH password for remote test machines"
    $Password = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
        [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
function Test-Port {
    param([string]$ComputerName, [int]$Port, [int]$TimeoutMs = 1500)
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $iar = $client.BeginConnect($ComputerName, $Port, $null, $null)
        $ok  = $iar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)
        if ($ok -and $client.Connected) { $client.EndConnect($iar); $client.Close(); return $true }
        $client.Close(); return $false
    } catch { return $false }
}

function Invoke-RemoteCommand {
    param($Session, [string]$Command)
    try {
        $r = Invoke-SSHCommand -SSHSession $Session -Command $Command -TimeOut 15
        return ($r.Output -join "`n").Trim()
    } catch {
        return $null
    }
}

function New-Status {
    param($Ports)
    if (-not $Ports.ssh -and -not $Ports.rdp -and -not $Ports.winrm) { return 'offline' }
    if (-not $Ports.ssh -or  -not $Ports.rdp)                        { return 'degraded' }
    return 'online'
}

# ---------------------------------------------------------------------------
# Make sure Posh-SSH is available
# ---------------------------------------------------------------------------
if (-not (Get-Module -ListAvailable Posh-SSH)) {
    Write-Host "Installing Posh-SSH (one-time)..." -ForegroundColor Yellow
    Install-Module Posh-SSH -Scope CurrentUser -Force -AllowClobber
}
Import-Module Posh-SSH

# ---------------------------------------------------------------------------
# Collect per machine
# ---------------------------------------------------------------------------
$results = @()

foreach ($m in $config.machines) {
    Write-Host ("Probing {0} ({1})..." -f $m.name, $m.host) -ForegroundColor Cyan

    $ports = [ordered]@{
        ssh   = Test-Port -ComputerName $m.host -Port $m.ssh_port
        rdp   = Test-Port -ComputerName $m.host -Port $m.rdp_port
        winrm = Test-Port -ComputerName $m.host -Port $m.winrm_port
    }

    $entry = [ordered]@{
        name             = $m.name
        host             = $m.host
        os               = $m.os
        tags             = $m.tags
        status           = New-Status -Ports $ports
        ports            = $ports
        uptime           = $null
        cpu_load_pct     = $null
        memory_used_pct  = $null
        disk_free_gb     = $null
        last_seen        = (Get-Date).ToString('o')
        env_vars         = @{}
        tools            = @{}
        errors           = @()
    }

    if (-not $ports.ssh) {
        $entry.errors += "SSH port $($m.ssh_port) closed - skipping data collection"
        $results += $entry
        continue
    }

    # Open SSH session
    $cred    = New-Object System.Management.Automation.PSCredential(
                   $m.username,
                   (ConvertTo-SecureString $Password -AsPlainText -Force))
    $session = $null
    try {
        $session = New-SSHSession -ComputerName $m.host -Port $m.ssh_port `
                                   -Credential $cred -AcceptKey -ConnectionTimeout 10
    } catch {
        $entry.errors += "SSH connect failed: $($_.Exception.Message)"
        $results += $entry
        continue
    }

    # ---- env vars ------------------------------------------------------
    foreach ($v in $config.env_vars_to_show) {
        $val = Invoke-RemoteCommand $session "powershell -NoProfile -Command `"[Environment]::GetEnvironmentVariable('$v')`""
        $entry.env_vars[$v] = $val
    }

    # ---- tool versions -------------------------------------------------
    foreach ($t in $config.tools_to_check) {
        $val = Invoke-RemoteCommand $session "powershell -NoProfile -Command `"$($t.command)`""
        if ([string]::IsNullOrWhiteSpace($val)) { $val = 'not installed' }
        $entry.tools[$t.name] = $val
    }

    # ---- system metrics -----------------------------------------------
    $uptime = Invoke-RemoteCommand $session "powershell -NoProfile -Command `"((Get-Date) - (Get-CimInstance Win32_OperatingSystem).LastBootUpTime).ToString('d\d\ hh\h\ mm\m')`""
    $entry.uptime = $uptime

    $cpu = Invoke-RemoteCommand $session "powershell -NoProfile -Command `"(Get-CimInstance Win32_Processor | Measure-Object -Property LoadPercentage -Average).Average`""
    if ($cpu -match '^\d+$') { $entry.cpu_load_pct = [int]$cpu }

    $mem = Invoke-RemoteCommand $session @"
powershell -NoProfile -Command "`$o=Get-CimInstance Win32_OperatingSystem; [math]::Round(100 - (`$o.FreePhysicalMemory / `$o.TotalVisibleMemorySize * 100),0)"
"@
    if ($mem -match '^\d+$') { $entry.memory_used_pct = [int]$mem }

    $disk = Invoke-RemoteCommand $session "powershell -NoProfile -Command `"[math]::Round((Get-PSDrive C).Free/1GB,1)`""
    if ($disk -match '^\d+(\.\d+)?$') { $entry.disk_free_gb = [double]$disk }

    Remove-SSHSession -SSHSession $session | Out-Null
    $results += $entry
}

# ---------------------------------------------------------------------------
# Write output
# ---------------------------------------------------------------------------
$payload = [ordered]@{
    collected_at = (Get-Date).ToString('o')
    machines     = $results
}

$payload | ConvertTo-Json -Depth 8 | Set-Content -Path $OutputPath -Encoding UTF8

Write-Host ""
Write-Host ("Wrote {0} machine(s) to {1}" -f $results.Count, $OutputPath) -ForegroundColor Green
