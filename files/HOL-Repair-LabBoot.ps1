#requires -Version 7.0
<#
.SYNOPSIS
Audit a nested vSAN lab after startup; optionally reconfigure HA agents on all cluster hosts.
.DESCRIPTION
Run once per vCenter/cluster. Default is read-only. -RepairHA permits only the
HostSystem.ReconfigureHostForDAS_Task operation, sequentially across all hosts
with a 30-second pause between hosts, after storage gates.
Does not restart hosts/management services, toggle HA/DRS, delete VMs, or alter
Supervisor packages. Optional kubeconfigs are used only for readiness checks.
#>
[CmdletBinding()]
param(
    [string]$VCenter = 'vc-wld01-a.site-a.vcf.lab',
    [string]$Cluster = 'cluster-wld01-01a',
    [string]$Username = 'administrator@wld.sso',
    [string]$PasswordFile = '/lmchol/home/holuser/Desktop/PASSWORD.txt',
    [pscredential]$Credential,
    [switch]$RepairHA = $true,
    [switch]$Insecure = $true,
    [string]$SupervisorKubeconfig,
    [string]$WorkloadKubeconfig,
    [ValidateRange(30,3600)][int]$TimeoutSeconds = 600,
    [ValidateRange(5,60)][int]$PollSeconds = 20,
    [string]$ReportPath = (Join-Path '/lmchol/hol' ("lab-boot-{0}.json" -f (Get-Date -Format 'yyyyMMddTHHmmss')))
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'BootHealth.Policy.psm1') -Force
Import-Module VMware.VimAutomation.Core
Import-Module VMware.VimAutomation.Storage
if ($Insecure) { Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -Scope Session -Confirm:$false | Out-Null }
if (!$Credential) {
    if (!(Test-Path -LiteralPath $PasswordFile -PathType Leaf)) {
        throw "Password file not found: $PasswordFile"
    }
    $plainPassword = (Get-Content -LiteralPath $PasswordFile -Raw).TrimEnd("`r", "`n")
    if ([string]::IsNullOrEmpty($plainPassword)) {
        throw "Password file is empty: $PasswordFile"
    }
    $securePassword = ConvertTo-SecureString -String $plainPassword -AsPlainText -Force
    $Credential = [pscredential]::new($Username, $securePassword)
}
$report = [ordered]@{StartedUTC=[DateTime]::UtcNow.ToString('o');VCenter=$VCenter;Cluster=$Cluster;RepairHA=[bool]$RepairHA;Actions=@();Snapshots=@();Result='Incomplete'}
$server = $null

function Get-HostSnapshot {
    @(Get-View -Server $server -Id $clusterView.Host -Property Name,Runtime.ConnectionState,Runtime.InMaintenanceMode,Runtime.DasHostState,ConfigIssue | ForEach-Object {
        [pscustomobject]@{Host=$_.Name;Id=$_.MoRef.Value;Connection=[string]$_.Runtime.ConnectionState;Maintenance=$_.Runtime.InMaintenanceMode;HA=[string]$_.Runtime.DasHostState.State;Issues=@($_.ConfigIssue | ForEach-Object FullFormattedMessage)}
    })
}
function Save-Report {
    $reportDir = Split-Path -Path $ReportPath -Parent
    if ($reportDir -and !(Test-Path -LiteralPath $reportDir)) {
        New-Item -ItemType Directory -Path $reportDir -Force | Out-Null
    }
    $report | ConvertTo-Json -Depth 25 | Set-Content -LiteralPath $ReportPath
}
function Get-KubeHealth([string]$Path, [string]$Label) {
    $nodesText = & kubectl --kubeconfig $Path --request-timeout=20s get nodes -o json
    if ($LASTEXITCODE -ne 0) { throw "$Label node query failed." }
    $podsText = & kubectl --kubeconfig $Path --request-timeout=20s get pods -A -o json
    if ($LASTEXITCODE -ne 0) { throw "$Label pod query failed." }
    $nodes = ($nodesText -join "`n" | ConvertFrom-Json).items
    $pods = ($podsText -join "`n" | ConvertFrom-Json).items
    $badNodes = @($nodes | Where-Object { !($_.status.conditions | Where-Object { $_.type -eq 'Ready' -and $_.status -eq 'True' }) } | ForEach-Object { $_.metadata.name })
    $badPods = @($pods | Where-Object {
        $_.status.phase -ne 'Succeeded' -and ($_.metadata.deletionTimestamp -or $_.status.phase -ne 'Running' -or
        @($_.status.containerStatuses | Where-Object ready).Count -ne @($_.spec.containers).Count)
    } | ForEach-Object { "$($_.metadata.namespace)/$($_.metadata.name)" })
    [pscustomobject]@{Label=$Label;Nodes=@($nodes).Count;Pods=@($pods).Count;UnreadyNodes=$badNodes;UnreadyPods=$badPods;Healthy=(@($nodes).Count -gt 0 -and !$badNodes.Count -and !$badPods.Count)}
}
try {
    if (Test-Path -LiteralPath $ReportPath) { throw 'Report already exists; choose a new ReportPath.' }
    foreach ($path in @($SupervisorKubeconfig,$WorkloadKubeconfig)) { if ($path -and !(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Kubeconfig does not exist: $path" } }
    $server = Connect-VIServer -Server $VCenter -Credential $Credential
    $clusters = @(Get-Cluster -Server $server | Where-Object Name -eq $Cluster)
    if ($clusters.Count -ne 1) { throw 'Cluster must match exactly one inventory cluster.' }
    $clusterObject = $clusters[0]
    $clusterView = $clusterObject.ExtensionData
    if (!$clusterObject.HAEnabled -or !$clusterObject.VsanEnabled) { throw 'This workflow requires HA and vSAN already enabled.' }
    $initial = Get-HostSnapshot
    $report.InitialHosts = $initial
    $report.Storage = @()
    foreach ($hostState in $initial) {
        if ($hostState.Connection -ne 'connected' -or $hostState.Maintenance) { throw "Host unavailable: $($hostState.Host)" }
        $hostObject = Get-VMHost -Server $server | Where-Object Name -eq $hostState.Host
        $cli = Get-EsxCli -Server $server -VMHost $hostObject -V2
        $objects = @($cli.vsan.debug.object.health.summary.get.Invoke())
        $resync = $cli.vsan.debug.resync.summary.get.Invoke()
        $datastores = @(Get-Datastore -Server $server -VMHost $hostObject)
        $accessible = $datastores.Count -gt 0 -and @($datastores | Where-Object { !$_.ExtensionData.Summary.Accessible -or $_.ExtensionData.Summary.MaintenanceMode -ne 'normal' }).Count -eq 0
        $report.Storage += [pscustomobject]@{Host=$hostState.Host;Objects=$objects;Resync=$resync;DatastoresAccessible=$accessible}
        Save-Report
        Assert-BootRepairStorage -ObjectHealth $objects -Resync $resync -DatastoresAccessible $accessible
    }
    if ($RepairHA) {
        for ($i = 0; $i -lt $initial.Count; $i++) {
            $hostState = $initial[$i]
            $hostView = Get-View -Server $server -Id "HostSystem-$($hostState.Id)" -Property Name,Runtime.DasHostState
            $currentHaState = [string]$hostView.Runtime.DasHostState.State
            Write-Host "Reconfiguring HA on $($hostState.Host) (current state: $currentHaState)"
            $task = Get-View -Server $server -Id ($hostView.ReconfigureHostForDAS_Task())
            $report.Actions += [pscustomobject]@{Host=$hostState.Host;PreviousHAState=$currentHaState;Operation='ReconfigureHostForDAS_Task';Task=$task.MoRef.Value}
            Save-Report
            $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
            while ($task.Info.State -in @('queued','running')) {
                if ([DateTime]::UtcNow -ge $deadline) { throw "HA task timed out; task $($task.MoRef.Value) may still be running. Inspect it before retrying." }
                Start-Sleep -Seconds 5
                $task.UpdateViewData('Info')
            }
            if ($task.Info.State -ne 'success') { throw "HA task failed: $($task.Info.Error.LocalizedMessage)" }
            if ($i -lt ($initial.Count - 1)) {
                Write-Host "Waiting 70 seconds before next host..."
                Start-Sleep -Seconds 70
            }
        }
    }
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        $hostsNow = Get-HostSnapshot
        $kube = @()
        if ($SupervisorKubeconfig) { $kube += Get-KubeHealth $SupervisorKubeconfig 'Supervisor' }
        if ($WorkloadKubeconfig) { $kube += Get-KubeHealth $WorkloadKubeconfig 'Workload' }
        $healthy = (Test-BootHAHealthy -Hosts $hostsNow) -and @($kube | Where-Object { !$_.Healthy }).Count -eq 0
        $report.Snapshots += [pscustomobject]@{UTC=[DateTime]::UtcNow.ToString('o');Hosts=$hostsNow;Kubernetes=$kube}
        Save-Report
        $hostsNow | Format-Table Host,HA,Connection
        if ($healthy -or !$RepairHA) { break }
        if ([DateTime]::UtcNow -ge $deadline) { throw 'Readiness timeout; report identifies remaining failures. No further actions attempted.' }
        Start-Sleep -Seconds $PollSeconds
    } while ($true)
    $report.Result = if ($healthy) { 'HealthyWithinCheckedScope' } else { 'Unhealthy' }
    if (!$SupervisorKubeconfig -or !$WorkloadKubeconfig) { Write-Warning 'Kubernetes checks cover only supplied kubeconfigs; HA health does not establish full Supervisor or workload health.' }
    Save-Report
    if (!$healthy) { throw 'Unhealthy; inspect report before selecting repair.' }
    Write-Host "Completed. Report: $ReportPath"
} catch {
    $report.Result='Failed'
    $report.Error=$_.Exception.Message
    # Never overwrite an existing report rejected by the initial path check.
    if ($server) { Save-Report }
    throw
} finally {
    if ($server) { Disconnect-VIServer -Server $server -Confirm:$false }
}


