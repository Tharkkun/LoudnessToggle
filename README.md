# Loudness Toggle

**A lightweight Windows utility for quickly enabling or disabling Loudness Equalization on your default playback device.**

![Loudness Toggle enabled](assets/loudness-toggle-on.png)

Loudness Toggle gives you a compact, one-click interface instead of navigating through Windows sound settings every time you want to change Loudness Equalization.

## Features

- **Enable / Disable** with one click
- Automatically targets the **default multimedia playback device**
- Shows the current saved Loudness Equalization state
- Checks that the setting was written successfully
- Restarts the Windows Audio service after a change
- Refreshes its status automatically
- Includes detailed status information through the status label

## Screenshot

| Loudness Equalization on | Loudness Equalization off |
|---|---|
| ![Enabled state](assets/loudness-toggle-on.png) | ![Disabled state](assets/loudness-toggle-off.png) |

## Requirements

- Windows
- Administrator privileges
- Loudness Equalization support on the default playback device
- Windows Audio service available

## Download and run

1. Download `Loudness Toggle - Copy.exe`.
2. Right-click the executable and select **Run as administrator**.
3. Use **Enable** or **Disable** to change Loudness Equalization.
4. Use the status label to view saved-state and device details.

The app requires elevation because it reads and updates registry settings and restarts `Audiosrv`.

## How it works

At startup, Loudness Toggle:

1. Identifies the default Windows multimedia playback device.
2. Reads its audio effects registry state.
3. Detects the Loudness Equalization saved setting.
4. Checks whether the master effects switch disables enhancements.
5. Refreshes the status every two seconds.

When you change a setting, the app writes the binary Loudness Equalization value, verifies the saved state, and restarts the Windows Audio service. It then verifies the state again after the restart.

The status label may show:

- **On** — Loudness Equalization is saved as enabled and the master effects switch does not report an override.
- **Off** — Loudness Equalization is saved as disabled, or all enhancements are disabled by the master effects switch.
- **Unknown** — The app could not determine or safely change the setting.
- **Unavailable** — A required effects property or endpoint was not found.

> Loudness Toggle reads the saved configuration. It does not measure the resulting audio signal.

## Building from source

Run `Buildme.ps1` from a PowerShell window in the project directory:

```powershell
.\Buildme.ps1
```

The build script:

- Uses the PS2EXE module
- Installs PS2EXE if it is missing
- Uses `Please.ico` as the application icon
- Produces `Loudness Toggle.exe`

You can also run the PowerShell source directly:

```powershell
powershell.exe -ExecutionPolicy Bypass -File ".\Loudness-Toggle.ps1"
```

## Repository contents

| File | Purpose |
|---|---|
| `Loudness-Toggle.ps1` | Main Windows application source |
| `Loudness Toggle - Copy.exe` | Ready-to-run Windows executable |
| `Buildme.ps1` | PS2EXE build script |
| `Please.ico` | Application icon |

## Notes

- If no existing Loudness Equalization property is found, the app disables its buttons because it cannot safely guess the required registry structure.
- The app does not change the separate master “disable all enhancements” switch.
- Restarting Windows Audio can briefly interrupt active playback.
