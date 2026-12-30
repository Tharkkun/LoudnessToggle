$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    [void][System.Windows.Forms.MessageBox]::Show(
        "Please run Loudness Toggle as administrator.`r`n`r`nAdministrator access is needed to write the setting and restart Windows Audio.",
        'Loudness Toggle', 'OK', 'Information')
    return
}

try {
    if (-not ('LoudnessToggle.AudioEndpoint' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace LoudnessToggle {
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    internal class MMDeviceEnumeratorComObject { }
    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceEnumerator {
        [PreserveSig] int EnumAudioEndpoints(int flow, uint mask, out IntPtr devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device);
    }
    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDevice {
        [PreserveSig] int Activate(ref Guid iid, uint context, IntPtr args, out IntPtr instance);
        [PreserveSig] int OpenPropertyStore(uint access, out IntPtr properties);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
        [PreserveSig] int GetState(out uint state);
    }
    public static class AudioEndpoint {
        public static string GetDefaultRenderId() {
            IMMDeviceEnumerator enumerator = null;
            IMMDevice device = null;
            try {
                enumerator = (IMMDeviceEnumerator)new MMDeviceEnumeratorComObject();
                // Render = 0; Multimedia = 1.
                Marshal.ThrowExceptionForHR(enumerator.GetDefaultAudioEndpoint(0, 1, out device));
                string id;
                Marshal.ThrowExceptionForHR(device.GetId(out id));
                return id;
            } finally {
                if (device != null) Marshal.ReleaseComObject(device);
                if (enumerator != null) Marshal.ReleaseComObject(enumerator);
            }
        }
    }
}
'@
    }
} catch {
    [void][System.Windows.Forms.MessageBox]::Show(
        $_.Exception.Message, 'Loudness Toggle - Startup Error', 'OK', 'Error')
    return
}

$script:flagName = '{1da5d803-d492-4edd-8c23-e0c0ffee7f0e},5'
$script:loudnessName = '{fc52a749-4be9-4510-896e-966ba6525980},3'
$script:busy = $false
$script:statusDetail = ''
$script:lastOperationError = ''
$script:windowIcon = $null

function Get-DefaultEndpointPath {
    $deviceId = [LoudnessToggle.AudioEndpoint]::GetDefaultRenderId()
    $match = [regex]::Match($deviceId, '\{[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}\}$')
    if (-not $match.Success) { throw 'Could not identify the default playback endpoint.' }
    $path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render\' + $match.Value
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($path, $false)
        if ($null -eq $key) { throw 'The default playback endpoint was not found in the registry.' }
    } finally {
        if ($null -ne $key) { $key.Dispose() }
    }
    return $path
}

function Find-LoudnessProperty {
    param([Parameter(Mandatory = $true)][string]$Path)
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($Path, $false)
        if ($null -eq $key) { throw "Registry key is unavailable: $Path" }
        if ($key.GetValueNames() -contains $script:loudnessName) {
            [pscustomobject]@{
                Path = $Path
                Kind = $key.GetValueKind($script:loudnessName)
                Data = $key.GetValue($script:loudnessName, $null)
            }
        }
        $children = @($key.GetSubKeyNames())
    } finally {
        if ($null -ne $key) { $key.Dispose() }
    }
    foreach ($child in $children) { Find-LoudnessProperty -Path "$Path\$child" }
}

function Get-EffectsSnapshot {
    param([Parameter(Mandatory = $true)][string]$EndpointPath)
    $result = [pscustomobject]@{
        EndpointPath = $EndpointPath
        PropertyPath = $null
        State = 'Unknown'
        SavedState = 'Unknown'
        MasterFlag = $null
        RawValue = ''
        Data = $null
        CanWrite = $false
        Reason = ''
    }
    $fxPath = "$EndpointPath\FxProperties"
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($fxPath, $false)
        if ($null -eq $key) {
            $result.State = 'Unavailable'
            $result.Reason = 'The default endpoint has no FxProperties key.'
            return $result
        }
        $master = $key.GetValue($script:flagName, $null)
        if ($null -ne $master) {
            if ($key.GetValueKind($script:flagName) -eq [Microsoft.Win32.RegistryValueKind]::DWord -and
                ([int]$master -eq 0 -or [int]$master -eq 1)) {
                $result.MasterFlag = [int]$master
            }
        }
    } finally {
        if ($null -ne $key) { $key.Dispose() }
    }
    $properties = @(Find-LoudnessProperty -Path $fxPath)
    if ($properties.Count -eq 0) {
        $result.State = 'Unavailable'
        $result.Reason = 'No existing Loudness Equalization property was found.'
        return $result
    }
    if ($properties.Count -ne 1) {
        $result.Reason = "Found $($properties.Count) Loudness properties. This version will not guess which copy to use."
        return $result
    }
    $property = $properties[0]
    $result.PropertyPath = $property.Path
    $data = $property.Data
    if ($property.Kind -ne [Microsoft.Win32.RegistryValueKind]::Binary -or $data -isnot [byte[]]) {
        $result.Reason = 'The property is not in the tested binary format.'
        return $result
    }
    $hex = [BitConverter]::ToString($data)
    $result.RawValue = $hex
    $result.Data = $data
    switch ($hex) {
        '0B-00-00-00-01-00-00-00-00-00-00-00' { $result.SavedState = 'Off' }
        '0B-00-00-00-01-00-00-00-FF-FF-00-00' { $result.SavedState = 'On' }
        default {
            $result.Reason = 'The binary value does not match either tested state.'
            return $result
        }
    }
        if ($null -eq $result.MasterFlag) {
        $result.State = $result.SavedState
        $result.CanWrite = $true
        $result.Reason = (
            'The individual saved Loudness Equalization setting was read successfully. ' +
            'The separate master-effects flag is absent or unrecognized. ' +
            'The displayed state represents the individual saved setting only; ' +
            'it does not verify whether a master bypass is active.'
        )
        return $result
    }
    if ($result.MasterFlag -eq 1) {
        $result.State = 'Off'
        $result.Reason = "Saved Loudness setting: $($result.SavedState). All enhancements are disabled by the master switch. This application will not change that switch."
        return $result
    }
    $result.State = $result.SavedState
    $result.CanWrite = $true
    $result.Reason = 'The individual saved setting was read successfully.'
    return $result
}

function Set-EffectsState {
    param(
        [Parameter(Mandatory = $true)][string]$EndpointPath,
        [Parameter(Mandatory = $true)][bool]$Enabled
    )
    $before = Get-EffectsSnapshot -EndpointPath $EndpointPath
    if (-not $before.CanWrite) { throw $before.Reason }
    [byte[]]$newData = $before.Data.Clone()
    $newData[8] = 0
    $newData[9] = 0
    if ($Enabled) { $newData[8] = 255; $newData[9] = 255 }
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(
            $before.PropertyPath,
            [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree,
            [System.Security.AccessControl.RegistryRights]::SetValue)
        if ($null -eq $key) { throw 'The existing Loudness property key could not be opened.' }
        $key.SetValue($script:loudnessName, $newData, [Microsoft.Win32.RegistryValueKind]::Binary)
    } finally {
        if ($null -ne $key) { $key.Dispose() }
    }
    $verified = Get-EffectsSnapshot -EndpointPath $EndpointPath
    $expected = if ($Enabled) { 'On' } else { 'Off' }
    if ($verified.SavedState -ne $expected -or -not $verified.CanWrite) {
        throw "Saved-state verification failed. Expected $expected. $($verified.Reason)"
    }
}

$script:form = New-Object System.Windows.Forms.Form
$script:form.Text = 'Loudness Toggle'
$script:form.ClientSize = New-Object System.Drawing.Size(400, 155)
$script:form.StartPosition = 'CenterScreen'
$script:form.FormBorderStyle = 'FixedDialog'
$script:form.MaximizeBox = $false
$script:form.MinimizeBox = $true
$script:form.Font = New-Object System.Drawing.Font('Segoe UI', 10)
$script:form.BackColor = [System.Drawing.Color]::White
$script:form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi
try {
    $processPath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    $processName = [System.IO.Path]::GetFileName($processPath)
    if ($processName -notmatch '^(powershell|powershell_ise|pwsh)\.exe$') {
        $script:windowIcon = [System.Drawing.Icon]::ExtractAssociatedIcon($processPath)
    } elseif ($PSScriptRoot) {
        $iconPath = Join-Path $PSScriptRoot 'please.ico'
        if (Test-Path -LiteralPath $iconPath) {
            $script:windowIcon = New-Object System.Drawing.Icon($iconPath)
        }
    }
    if ($null -ne $script:windowIcon) { $script:form.Icon = $script:windowIcon }
} catch { }

$script:enableButton = New-Object System.Windows.Forms.Button
$script:enableButton.Text = 'Enable'
$script:enableButton.Location = New-Object System.Drawing.Point(40, 25)
$script:enableButton.Size = New-Object System.Drawing.Size(150, 40)
$script:disableButton = New-Object System.Windows.Forms.Button
$script:disableButton.Text = 'Disable'
$script:disableButton.Location = New-Object System.Drawing.Point(210, 25)
$script:disableButton.Size = New-Object System.Drawing.Size(150, 40)
$statusCaption = New-Object System.Windows.Forms.Label
$statusCaption.Text = 'Loudness Equalization'
$statusCaption.Location = New-Object System.Drawing.Point(40, 96)
$statusCaption.AutoSize = $true
$script:statusValue = New-Object System.Windows.Forms.Label
$script:statusValue.Text = 'Checking...'
$script:statusValue.Location = New-Object System.Drawing.Point(255, 93)
$script:statusValue.Size = New-Object System.Drawing.Size(140, 30)
$script:statusValue.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
$script:statusValue.ForeColor = [System.Drawing.Color]::DimGray
$script:form.Controls.AddRange([System.Windows.Forms.Control[]]@(
    $script:enableButton, $script:disableButton, $statusCaption, $script:statusValue))
$script:toolTip = New-Object System.Windows.Forms.ToolTip
$script:toolTip.SetToolTip($statusCaption,
    'Reads saved Loudness Equalization configuration for the default multimedia playback device. No Properties window is required. This is not an audio-signal measurement.')

function Set-StatusDisplay {
    param([Parameter(Mandatory = $true)][string]$State,
          [Parameter(Mandatory = $true)][string]$Detail)
    $script:statusValue.Text = $State
    switch ($State) {
        'On' { $script:statusValue.ForeColor = [System.Drawing.Color]::Green }
        'Off' { $script:statusValue.ForeColor = [System.Drawing.Color]::Red }
        default { $script:statusValue.ForeColor = [System.Drawing.Color]::DimGray }
    }
    $script:statusDetail = $Detail
    $script:toolTip.SetToolTip($script:statusValue, $Detail)
}

function Initialize-Status {
    try {
        $endpointPath = Get-DefaultEndpointPath
        $snapshot = Get-EffectsSnapshot -EndpointPath $endpointPath
        $masterText = if ($null -eq $snapshot.MasterFlag) { '(absent or unrecognized)' } else { [string]$snapshot.MasterFlag }
        $details = @(
            "Displayed state: $($snapshot.State)"
            "Saved Loudness setting: $($snapshot.SavedState)"
            "Master effects disable flag: $masterText"
            ''
            $snapshot.Reason
            ''
            'The Properties window is not used.'
            'This reads saved configuration, not the audio signal.'
            ''
            'Default multimedia endpoint:'
            $snapshot.EndpointPath
            ''
            'Individual property location:'
            $snapshot.PropertyPath
            ''
            'Raw Loudness value:'
            $snapshot.RawValue
        ) -join "`r`n"
        if ($script:lastOperationError) {
            $details += "`r`n`r`nLast operation error:`r`n$($script:lastOperationError)"
        }
        Set-StatusDisplay -State $snapshot.State -Detail $details
        $script:enableButton.Enabled = $snapshot.CanWrite
        $script:disableButton.Enabled = $snapshot.CanWrite
    } catch {
        Set-StatusDisplay -State 'Unknown' -Detail $_.Exception.Message
        $script:enableButton.Enabled = $false
        $script:disableButton.Enabled = $false
    }
}

function Invoke-SetLoudness {
    param([bool]$Enabled)
    if ($script:busy) { return }
    $script:busy = $true
    $script:lastOperationError = ''
    $script:enableButton.Enabled = $false
    $script:disableButton.Enabled = $false
    $script:form.UseWaitCursor = $true
    $settingSaved = $false
    try {
        $endpointPath = Get-DefaultEndpointPath
        $requestedState = if ($Enabled) { 'On' } else { 'Off' }
        Set-EffectsState -EndpointPath $endpointPath -Enabled $Enabled
        $settingSaved = $true
        Set-StatusDisplay -State 'Applying...' -Detail 'Individual Loudness setting saved. Restarting Windows Audio...'
        $script:form.Refresh()
        Restart-Service -Name Audiosrv -Force -ErrorAction Stop
        $audioService = Get-Service -Name Audiosrv -ErrorAction Stop
        try {
            $audioService.WaitForStatus(
                [System.ServiceProcess.ServiceControllerStatus]::Running,
                [TimeSpan]::FromSeconds(15))
        } finally { $audioService.Dispose() }
        $verified = Get-EffectsSnapshot -EndpointPath $endpointPath
        if ($verified.State -ne $requestedState -or $verified.SavedState -ne $requestedState) {
            throw "Post-restart saved-state verification failed. Requested: $requestedState. Read: $($verified.State). $($verified.Reason)"
        }
    } catch {
        $failureMessage = $_.Exception.Message
        $message = if ($settingSaved) {
            "The setting was saved and verified before applying, but applying or checking it afterward failed.`r`n`r`n$failureMessage`r`n`r`nThe saved setting was not rolled back."
        } else {
            "The operation failed before a successful write was verified.`r`n`r`n$failureMessage"
        }
        $script:lastOperationError = $message
        [void][System.Windows.Forms.MessageBox]::Show(
            $script:form, $message, 'Loudness Toggle - Error', 'OK', 'Error')
    } finally {
        $script:form.UseWaitCursor = $false
        $script:busy = $false
        Initialize-Status
    }
}

$script:enableButton.Add_Click({ Invoke-SetLoudness -Enabled $true })
$script:disableButton.Add_Click({ Invoke-SetLoudness -Enabled $false })
$script:statusValue.Add_Click({
    if ($script:statusDetail) {
        [void][System.Windows.Forms.MessageBox]::Show(
            $script:form, $script:statusDetail, 'Loudness Toggle - Status Details', 'OK', 'Information')
    }
})
$script:refreshTimer = New-Object System.Windows.Forms.Timer
$script:refreshTimer.Interval = 2000
$script:refreshTimer.Add_Tick({ if (-not $script:busy) { Initialize-Status } })
$script:form.Add_Shown({ Initialize-Status; $script:refreshTimer.Start() })
try {
    [void]$script:form.ShowDialog()
} finally {
    $script:refreshTimer.Stop()
    $script:refreshTimer.Dispose()
    $script:toolTip.Dispose()
    $script:form.Dispose()
    if ($null -ne $script:windowIcon) { $script:windowIcon.Dispose() }
}
