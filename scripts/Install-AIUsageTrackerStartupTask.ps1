<#
.SYNOPSIS
    Install or validate the AIUsageTracker Slim UI startup scheduled task.
.DESCRIPTION
    Manages \SevGrp\Startup\AIUsageTracker UI using RunW and an operator SID
    principal and logon trigger (8-second delay) so a computer rename does not
    break the task. -Validate checks the live scheduled task contract and reads
    the raw task file on disk to reject COMPUTER\user bindings.
#>
#Requires -Version 5.1
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$Validate,
    [ValidateRange(0, 300)]
    [int]$LogonDelaySeconds = 8,

    [Parameter(DontShow)]
    [string]$TaskStoreRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-StartupTaskPersistedRoleRoot {
    param([Parameter(Mandatory)][string]$Name)

    foreach ($scope in @('User', 'Machine')) {
        $value = [Environment]::GetEnvironmentVariable($Name, $scope)
        if (-not [string]::IsNullOrWhiteSpace($value)) {
            return $value.Trim()
        }
    }
    throw "Persisted environment variable '$Name' is not configured at User or Machine scope."
}

function Resolve-StartupTaskAccountSid {
    param([AllowNull()][AllowEmptyString()][string]$Account)

    if ([string]::IsNullOrWhiteSpace($Account)) { return $null }
    $trimmed = $Account.Trim()
    if ($trimmed -match '^S-1-\d+(-\d+)+$') {
        try { return ([Security.Principal.SecurityIdentifier]::new($trimmed)).Value.ToUpperInvariant() }
        catch { return $null }
    }
    try {
        return ([Security.Principal.NTAccount]::new($trimmed)).Translate([Security.Principal.SecurityIdentifier]).Value.ToUpperInvariant()
    }
    catch {
        return $null
    }
}

function Get-StartupTaskStoreFilePath {
    param(
        [Parameter(Mandatory)][string]$TaskPath,
        [Parameter(Mandatory)][string]$TaskName,
        [string]$StoreRoot
    )

    $root = if ([string]::IsNullOrWhiteSpace($StoreRoot)) {
        Join-Path ([Environment]::GetFolderPath('Windows')) 'System32\Tasks'
    }
    else {
        $StoreRoot
    }
    $fullRoot = [IO.Path]::GetFullPath($root).TrimEnd('\', '/')
    $relative = ($TaskPath.Trim('\') + '\' + $TaskName.Trim('\')).Trim('\')
    $candidate = [IO.Path]::GetFullPath((Join-Path $fullRoot $relative))
    if (-not $candidate.StartsWith($fullRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Task path escapes task store root: $TaskPath$TaskName"
    }
    return $candidate
}

function Test-StartupTaskStoredUserBinding {
    param(
        [Parameter(Mandatory)][string]$TaskPath,
        [Parameter(Mandatory)][string]$TaskName,
        [Parameter(Mandatory)][string]$ExpectedSid,
        [string]$StoreRoot
    )

    $filePath = Get-StartupTaskStoreFilePath -TaskPath $TaskPath -TaskName $TaskName -StoreRoot $StoreRoot
    if (-not (Test-Path -LiteralPath $filePath -PathType Leaf)) {
        return [pscustomobject]@{ Status = 'NotChecked'; Finding = 'UserBindingNotChecked'; Detail = 'Task file is absent from the task store.' }
    }

    try {
        [xml]$doc = [IO.File]::ReadAllText($filePath)
    }
    catch {
        return [pscustomobject]@{ Status = 'NotChecked'; Finding = 'UserBindingNotChecked'; Detail = 'Task file XML could not be parsed.' }
    }

    if ($null -eq $doc -or $null -eq $doc.DocumentElement -or $doc.DocumentElement.LocalName -cne 'Task') {
        return [pscustomobject]@{ Status = 'NotChecked'; Finding = 'UserBindingNotChecked'; Detail = 'Task file root is not a Task element.' }
    }

    $principalUsers = @($doc.SelectNodes("/*[local-name()='Task']/*[local-name()='Principals']/*[local-name()='Principal']/*[local-name()='UserId']") |
        ForEach-Object { [string]$_.InnerText })
    $logonUsers = @($doc.SelectNodes("/*[local-name()='Task']/*[local-name()='Triggers']/*[local-name()='LogonTrigger']/*[local-name()='UserId']") |
        ForEach-Object { [string]$_.InnerText })

    if ($principalUsers.Count -eq 0) {
        return [pscustomobject]@{ Status = 'Mismatch'; Finding = 'UserBindingMismatch'; Detail = 'Task file stores no principal user.' }
    }

    $expected = $ExpectedSid.ToUpperInvariant()
    foreach ($entry in @(
        @{ Kind = 'Principal'; Values = $principalUsers },
        @{ Kind = 'LogonTrigger'; Values = $logonUsers }
    )) {
        foreach ($stored in $entry.Values) {
            if ([string]::IsNullOrWhiteSpace($stored)) {
                if ($entry.Kind -eq 'Principal') {
                    return [pscustomobject]@{ Status = 'Mismatch'; Finding = 'UserBindingMismatch'; Detail = 'Principal UserId is empty.' }
                }
                continue
            }
            if ($stored.Contains('\')) {
                $sid = Resolve-StartupTaskAccountSid -Account $stored
                if ($null -ne $sid -and $sid -cne $expected) {
                    return [pscustomobject]@{ Status = 'Mismatch'; Finding = 'UserBindingMismatch'; Detail = "$($entry.Kind) stores a different account." }
                }
                return [pscustomobject]@{ Status = 'NeedsReregistration'; Finding = 'UserBindingNeedsReregistration'; Detail = "$($entry.Kind) stores a computer-qualified name rather than a SID." }
            }
            $sid = Resolve-StartupTaskAccountSid -Account $stored
            if ($null -eq $sid -or $sid -cne $expected) {
                return [pscustomobject]@{ Status = 'Mismatch'; Finding = 'UserBindingMismatch'; Detail = "$($entry.Kind) does not resolve to the expected account SID." }
            }
        }
    }

    return [pscustomobject]@{ Status = 'Current'; Finding = $null; Detail = 'Task file stores a rename-safe user binding.' }
}

function Invoke-StartupTaskIdentityGate {
    $verifier = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'common_dev\v2\Test-LocalMachineIdentity.ps1'
    if (-not (Test-Path -LiteralPath $verifier -PathType Leaf)) {
        throw "Machine identity verifier is missing at $verifier."
    }
    $identity = @(& $verifier)
    if ($identity.Count -ne 1 -or
        -not $identity[0].PSObject.Properties['status'] -or [string]$identity[0].status -cne 'VERIFIED' -or
        -not $identity[0].PSObject.Properties['machineId'] -or [string]$identity[0].machineId -cne 'snd-desk' -or
        -not $identity[0].PSObject.Properties['instanceId'] -or [string]$identity[0].instanceId -cne 'ca96d510-7d87-4cec-8e1a-bd8fc3866903') {
        throw 'Task installation requires the verified snd-desk machine instance.'
    }
}

function Get-AIUsageTrackerStartupTaskContract {
    param([int]$DelaySeconds = 8)

    $toolsRoot = Get-StartupTaskPersistedRoleRoot -Name 'MACHINE_TOOLS_ROOT'
    $runwPath = Join-Path $toolsRoot 'SevLocal\Bin\runw\runw.exe'
    $desktopDir = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Programs\AIUsageTracker\Desktop\current'
    $desktopExe = Join-Path $desktopDir 'AIUsageTracker.exe'
    return [pscustomobject]@{
        TaskPath         = '\SevGrp\Startup\'
        TaskName         = 'AIUsageTracker UI'
        OwnerTag         = '[DevHome AIUsageTracker UI v1]'
        Description      = '[DevHome AIUsageTracker UI v1] Starts the Slim UI through RunW eight seconds after user logon. Target is the cli-home-env Release build.'
        RunwPath         = $runwPath
        Execute          = '%MACHINE_TOOLS_ROOT%SevLocal\Bin\runw\runw.exe'
        DesktopDir       = $desktopDir
        DesktopExe       = $desktopExe
        Arguments        = ('/quiet /cwd:"{0}" "{1}" --startup' -f $desktopDir, $desktopExe)
        WorkingDirectory = $desktopDir
        Delay            = ('PT{0}S' -f $DelaySeconds)
    }
}

if ($MyInvocation.InvocationName -eq '.') { return }

$contract = Get-AIUsageTrackerStartupTaskContract -DelaySeconds $LogonDelaySeconds
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value

if (-not $Validate) {
    foreach ($required in @($contract.RunwPath, $contract.DesktopExe)) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
            throw "Missing task dependency: $required"
        }
    }
    $existing = Get-ScheduledTask -TaskPath $contract.TaskPath -TaskName $contract.TaskName -ErrorAction SilentlyContinue
    if ($existing -and -not ([string]$existing.Description).StartsWith($contract.OwnerTag, [StringComparison]::Ordinal)) {
        throw 'An existing task with this name has a different owner.'
    }
    Invoke-StartupTaskIdentityGate
    if (-not $PSCmdlet.ShouldProcess(($contract.TaskPath + $contract.TaskName), 'Install AIUsageTracker UI startup task by SID')) {
        return
    }
    $action = New-ScheduledTaskAction -Execute $contract.Execute -Argument $contract.Arguments -WorkingDirectory $contract.WorkingDirectory
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $sid
    if ($LogonDelaySeconds -gt 0) {
        $trigger.Delay = $contract.Delay
    }
    $principal = New-ScheduledTaskPrincipal -UserId $sid -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -StartWhenAvailable
    Register-ScheduledTask -TaskPath $contract.TaskPath -TaskName $contract.TaskName `
        -Action $action -Trigger $trigger -Principal $principal -Settings $settings `
        -Description $contract.Description -Force | Out-Null
}

$task = Get-ScheduledTask -TaskPath $contract.TaskPath -TaskName $contract.TaskName -ErrorAction Stop
$actions = @($task.Actions)
$actualPrincipalSid = Resolve-StartupTaskAccountSid -Account ([string]$task.Principal.UserId)
if ($actions.Count -ne 1 -or
    [string]$actions[0].Execute -cne $contract.Execute -or
    [string]$actions[0].Arguments -cne $contract.Arguments -or
    [string]$actions[0].WorkingDirectory -cne $contract.WorkingDirectory -or
    $actualPrincipalSid -cne $sid.ToUpperInvariant() -or
    [string]$task.Principal.LogonType -cne 'Interactive' -or
    [string]$task.Principal.RunLevel -cne 'Limited' -or
    -not ([string]$task.Description).StartsWith($contract.OwnerTag, [StringComparison]::Ordinal) -or
    -not $task.Settings.Enabled -or [string]$task.State -ceq 'Disabled') {
    throw 'AIUsageTracker UI startup task contract mismatch.'
}

$binding = Test-StartupTaskStoredUserBinding -TaskPath $contract.TaskPath -TaskName $contract.TaskName -ExpectedSid $sid -StoreRoot $TaskStoreRoot
if ($binding.Finding) {
    throw "AIUsageTracker UI startup task user binding mismatch: $($binding.Finding) ($($binding.Detail)). Re-register the task."
}

$info = Get-ScheduledTaskInfo -TaskPath $contract.TaskPath -TaskName $contract.TaskName
[pscustomobject]@{
    Result         = 'PASS'
    Task           = $contract.TaskPath + $contract.TaskName
    UserBinding    = $binding.Status
    State          = [string]$task.State
    LastTaskResult = ('0x{0:X8}' -f [uint32]$info.LastTaskResult)
    NextRunTime    = $info.NextRunTime
}
