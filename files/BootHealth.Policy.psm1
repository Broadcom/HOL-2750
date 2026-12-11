Set-StrictMode -Version Latest

function Assert-BootRepairStorage {
    param([object[]]$ObjectHealth, [object]$Resync, [bool]$DatastoresAccessible)
    if (!$DatastoresAccessible) { throw 'A datastore is inaccessible or in maintenance; stop before HA repair.' }
    if (!$ObjectHealth -or !($ObjectHealth | Where-Object HealthStatus -eq 'healthy')) {
        throw 'vSAN object health was not returned; refusing repair.'
    }
    foreach ($row in $ObjectHealth) {
        if ([long]$row.NumberOfObjects -gt 0 -and $row.HealthStatus -ne 'healthy') {
            throw "vSAN objects require investigation: $($row.HealthStatus)."
        }
    }
    if ($null -eq $Resync -or $null -eq $Resync.TotalNumberOfResyncingObjects) {
        throw 'vSAN resync status is unknown; refusing repair.'
    }
    if ([long]$Resync.TotalNumberOfResyncingObjects -ne 0) { throw 'vSAN is resyncing; wait before HA repair.' }
}

function Test-BootHAHealthy {
    param([object[]]$Hosts)
    if (!$Hosts -or @($Hosts | Where-Object { $_.Connection -ne 'connected' -or $_.Maintenance -or $_.HA -notin @('master','connectedToMaster') }).Count) { return $false }
    return @($Hosts | Where-Object HA -eq 'master').Count -eq 1
}

Export-ModuleMember -Function Assert-BootRepairStorage, Test-BootHAHealthy
