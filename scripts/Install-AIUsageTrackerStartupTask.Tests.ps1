BeforeAll {
    . (Join-Path $PSScriptRoot 'Install-AIUsageTrackerStartupTask.ps1')
    $script:currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value.ToUpperInvariant()
    $script:otherSid = 'S-1-5-21-1111111111-2222222222-3333333333-1001'
}

Describe 'Test-StartupTaskStoredUserBinding' {
    BeforeEach {
        $script:store = Join-Path $TestDrive ('task-store-' + [guid]::NewGuid().ToString('N'))
        $folder = Join-Path $script:store 'SevGrp\Startup'
        [void][IO.Directory]::CreateDirectory($folder)
    }

    It 'accepts a task file storing the operator SID in principal and logon trigger' {
        $xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <Triggers><LogonTrigger><UserId>$($script:currentSid)</UserId><Delay>PT8S</Delay></LogonTrigger></Triggers>
  <Principals><Principal id="Author"><UserId>$($script:currentSid)</UserId><LogonType>InteractiveToken</LogonType></Principal></Principals>
</Task>
"@
        [IO.File]::WriteAllText((Join-Path $script:store 'SevGrp\Startup\AIUsageTracker UI'), $xml)

        $result = Test-StartupTaskStoredUserBinding -TaskPath '\SevGrp\Startup\' -TaskName 'AIUsageTracker UI' -ExpectedSid $script:currentSid -StoreRoot $script:store
        $result.Status | Should -Be 'Current'
        $result.Finding | Should -BeNullOrEmpty
    }

    It 'flags COMPUTER\user in the logon trigger as NeedsReregistration' {
        $currentName = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <Triggers><LogonTrigger><UserId>$currentName</UserId><Delay>PT8S</Delay></LogonTrigger></Triggers>
  <Principals><Principal id="Author"><UserId>$($script:currentSid)</UserId><LogonType>InteractiveToken</LogonType></Principal></Principals>
</Task>
"@
        [IO.File]::WriteAllText((Join-Path $script:store 'SevGrp\Startup\AIUsageTracker UI'), $xml)

        $result = Test-StartupTaskStoredUserBinding -TaskPath '\SevGrp\Startup\' -TaskName 'AIUsageTracker UI' -ExpectedSid $script:currentSid -StoreRoot $script:store
        $result.Status | Should -Be 'NeedsReregistration'
        $result.Finding | Should -Be 'UserBindingNeedsReregistration'
    }

    It 'flags a different account SID as Mismatch' {
        $xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <Triggers><LogonTrigger><UserId>$($script:otherSid)</UserId></LogonTrigger></Triggers>
  <Principals><Principal id="Author"><UserId>$($script:otherSid)</UserId></Principal></Principals>
</Task>
"@
        [IO.File]::WriteAllText((Join-Path $script:store 'SevGrp\Startup\AIUsageTracker UI'), $xml)

        $result = Test-StartupTaskStoredUserBinding -TaskPath '\SevGrp\Startup\' -TaskName 'AIUsageTracker UI' -ExpectedSid $script:currentSid -StoreRoot $script:store
        $result.Status | Should -Be 'Mismatch'
        $result.Finding | Should -Be 'UserBindingMismatch'
    }

    It 'flags an absent task file as NotChecked' {
        $result = Test-StartupTaskStoredUserBinding -TaskPath '\SevGrp\Startup\' -TaskName 'AIUsageTracker UI' -ExpectedSid $script:currentSid -StoreRoot $script:store
        $result.Status | Should -Be 'NotChecked'
        $result.Finding | Should -Be 'UserBindingNotChecked'
    }
}

Describe 'Get-AIUsageTrackerStartupTaskContract' {
    It 'derives the RunW launcher from MACHINE_TOOLS_ROOT without hardcoded drive letters' {
        Mock Get-StartupTaskPersistedRoleRoot { 'E:\' }
        $contract = Get-AIUsageTrackerStartupTaskContract -DelaySeconds 8
        $contract.TaskPath | Should -Be '\SevGrp\Startup\'
        $contract.TaskName | Should -Be 'AIUsageTracker UI'
        $contract.Execute | Should -Be '%MACHINE_TOOLS_ROOT%SevLocal\Bin\runw\runw.exe'
        $contract.Delay | Should -Be 'PT8S'
        $contract.Arguments | Should -Match '--startup$'
    }
}
