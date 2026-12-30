$ErrorActionPreference = 'Stop'

try {
    Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force

    # Use the folder where PowerShell is currently open.
    $buildFolder = (Get-Location).Path

    $scriptPath = Join-Path $buildFolder 'Loudness-Toggle.ps1'
    $iconPath = Join-Path $buildFolder 'please.ico'
    $outputPath = Join-Path $buildFolder 'Loudness Toggle.exe'

    # Validate input files before installing anything.
    foreach ($file in @($scriptPath, $iconPath)) {
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            throw "Required file not found: $file"
        }
    }

    if (-not (Get-Module -ListAvailable -Name ps2exe)) {
        Write-Host 'Installing PS2EXE for the current user...'

        # Enable TLS 1.2 for the package download.
        [Net.ServicePointManager]::SecurityProtocol = (
            [Net.ServicePointManager]::SecurityProtocol -bor
            [Net.SecurityProtocolType]::Tls12
        )

        # Install the NuGet provider if it is missing or too old.
        $nuget = Get-PackageProvider `
            -Name NuGet `
            -ListAvailable `
            -ErrorAction SilentlyContinue |
            Where-Object {
                $_.Version -ge [version]'2.8.5.201'
            }

        if (-not $nuget) {
            Write-Host 'Installing the NuGet package provider...'

            Install-PackageProvider `
                -Name NuGet `
                -MinimumVersion '2.8.5.201' `
                -Scope CurrentUser `
                -Force | Out-Null
        }

        Install-Module `
            -Name ps2exe `
            -Scope CurrentUser `
            -Repository PSGallery `
            -Force `
            -Confirm:$false
    }

    Write-Host 'Importing PS2EXE...'
    Import-Module ps2exe -ErrorAction Stop

    $buildOptions = @{
    inputFile    = $scriptPath
    outputFile   = $outputPath
    iconFile     = $iconPath
    STA          = $true
    noConsole    = $true
    requireAdmin = $true
    title        = 'Loudness Toggle'
    product      = 'Loudness Toggle'
    description  = 'Default playback device system-effects toggle'
    version      = '0.0.0.42'
}

    Write-Host 'Building Loudness Toggle.exe...'
    Invoke-ps2exe @buildOptions

    if (-not (Test-Path -LiteralPath $outputPath -PathType Leaf)) {
        throw 'The build did not produce an executable.'
    }

    Write-Host "`nExecutable is present: $outputPath" -ForegroundColor Green
}
catch {
    Write-Host "`nBuild failed: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}