<#
.SYNOPSIS
    los-bootstrap one-line installer for Windows.

.DESCRIPTION
    Detects winget or scoop, installs Python and android-platform-tools,
    then runs `pipx install "los-bootstrap[wizard]"`.

    What this does NOT do:
      - Bundle adb. We use whatever winget/scoop ships.
      - Install fastboot or heimdall (only needed for flash run / Samsung).
      - Modify any system config beyond installing those packages.

.PARAMETER DryRun
    Print the commands that would run, without executing them.

.PARAMETER Yes
    Skip the confirmation prompt.

.EXAMPLE
    irm https://raw.githubusercontent.com/richardkfm/los-bootstrap/main/scripts/install.ps1 | iex

.EXAMPLE
    .\install.ps1 -DryRun
#>

[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$Yes
)

$ErrorActionPreference = 'Stop'

function Write-Log {
    param([string]$Message)
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Write-Warn {
    param([string]$Message)
    Write-Host "!!  $Message" -ForegroundColor Yellow
}

function Invoke-Step {
    param(
        [string]$Command,
        [int[]]$OkExitCodes = @(0)
    )
    Write-Host "    $ $Command" -ForegroundColor DarkGray
    if ($DryRun) { return }
    & cmd /c $Command
    if ($OkExitCodes -notcontains $LASTEXITCODE) {
        throw "command failed (exit $LASTEXITCODE): $Command"
    }
}

# winget returns these when the package is already present, which is fine:
#   0x8A15002B APPINSTALLER_CLI_ERROR_UPDATE_NOT_APPLICABLE  (no newer version)
#   0x8A150061 APPINSTALLER_CLI_ERROR_PACKAGE_ALREADY_INSTALLED
$WingetOkExitCodes = @(0, -1978335189, -1978335135)

function Confirm-Or-Exit {
    param([string]$Prompt)
    if ($Yes -or $DryRun) { return }
    $answer = Read-Host "$Prompt [y/N]"
    if ($answer -notmatch '^(y|Y|yes|YES)$') {
        Write-Warn "aborted by user"
        exit 1
    }
}

# Detect package manager
$PM = $null
if (Get-Command winget -ErrorAction SilentlyContinue) {
    $PM = 'winget'
} elseif (Get-Command scoop -ErrorAction SilentlyContinue) {
    $PM = 'scoop'
} else {
    Write-Warn "neither winget nor scoop is installed."
    Write-Warn "winget ships with Windows 11 and modern Windows 10 (App Installer)."
    Write-Warn "Install it from https://aka.ms/getwinget, or install scoop from https://scoop.sh, then re-run."
    exit 1
}

Write-Log "detected package manager: $PM"

Write-Log "los-bootstrap installer plan"
Write-Host "    1. find a usable Python >= 3.10, or install one via $PM"
Write-Host "    2. install android-platform-tools via $PM (provides adb)"
Write-Host "    3. pipx ensurepath"
Write-Host "    4. pipx install `"los-bootstrap[wizard]`""
Write-Host ""
Write-Host "    fastboot and heimdall are NOT installed by default. The flash"
Write-Host "    subcommand will tell you when you need them."
Write-Host ""

if ($DryRun) {
    Write-Log "dry-run mode -- printing commands without executing"
}

Confirm-Or-Exit "proceed?"

# Locating Python. A bare `python` on PATH is not trustworthy on Windows: it
# may be the Microsoft Store placeholder in WindowsApps (prints "Python was
# not found" and exits 9009) or another tool's virtualenv without pip.
# Each candidate is run once to confirm it is a real, non-venv Python >= 3.10
# that has pip.
$PythonCheck = 'import sys; sys.exit(0 if sys.version_info >= (3, 10) and sys.prefix == sys.base_prefix else 1)'

function New-PythonCandidate {
    param([string]$Exe, [string[]]$PreArgs = @())
    [pscustomobject]@{ Exe = $Exe; PreArgs = $PreArgs }
}

function Format-Python {
    param($Candidate)
    (@($Candidate.Exe) + $Candidate.PreArgs) -join ' '
}

function Test-UsablePython {
    param($Candidate)
    # Windows PowerShell 5.1 turns redirected native stderr into errors, which
    # 'Stop' would make terminating. A failed probe just means "not usable".
    $ErrorActionPreference = 'Continue'
    $pre = $Candidate.PreArgs
    try {
        & $Candidate.Exe @pre -c $PythonCheck *> $null
        if ($LASTEXITCODE -ne 0) { return $false }
        & $Candidate.Exe @pre -m pip --version *> $null
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    }
}

function Find-Python {
    $candidates = New-Object System.Collections.Generic.List[object]
    if (Get-Command py -CommandType Application -ErrorAction SilentlyContinue) {
        $candidates.Add((New-PythonCandidate 'py' @('-3')))
    }
    foreach ($cmd in @(Get-Command python -All -CommandType Application -ErrorAction SilentlyContinue)) {
        $candidates.Add((New-PythonCandidate $cmd.Source))
    }
    # Fresh installs are not on this session's PATH yet; look where winget
    # (user and machine scope) and scoop put them.
    foreach ($root in @((Join-Path $env:LOCALAPPDATA 'Programs\Python'), $env:ProgramFiles)) {
        if (-not $root -or -not (Test-Path $root)) { continue }
        Get-ChildItem -Path $root -Directory -Filter 'Python3*' -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending |
            ForEach-Object {
                $exe = Join-Path $_.FullName 'python.exe'
                if (Test-Path $exe) { $candidates.Add((New-PythonCandidate $exe)) }
            }
    }
    $scoopPython = Join-Path $env:USERPROFILE 'scoop\apps\python\current\python.exe'
    if (Test-Path $scoopPython) { $candidates.Add((New-PythonCandidate $scoopPython)) }

    foreach ($c in $candidates) {
        if (Test-UsablePython $c) { return $c }
        Write-Log "skipping unusable python: $(Format-Python $c)"
    }
    return $null
}

function Invoke-Python {
    param([string[]]$Arguments)
    $shown = "$(Format-Python $Python) $($Arguments -join ' ')"
    Write-Host "    $ $shown" -ForegroundColor DarkGray
    if ($DryRun) { return }
    $pre = $Python.PreArgs
    & $Python.Exe @pre @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "command failed (exit $LASTEXITCODE): $shown"
    }
}

$Python = Find-Python
if ($Python) {
    Write-Log "using python: $(Format-Python $Python)"
} else {
    Write-Log "no usable python found (needs >= 3.10 with pip, not a virtualenv), installing one"
    switch ($PM) {
        # --silent + --accept-* avoids interactive prompts; --exact pins the id.
        # Python.Python.3.12 is the LTS-ish current line; bump as needed.
        'winget' { Invoke-Step "winget install --id Python.Python.3.12 -e --accept-package-agreements --accept-source-agreements --silent" -OkExitCodes $WingetOkExitCodes }
        'scoop'  { Invoke-Step "scoop install python" }
    }
    if ($DryRun) {
        $Python = New-PythonCandidate 'python'
    } else {
        $Python = Find-Python
        if (-not $Python) {
            Write-Warn "python was installed but could not be located."
            Write-Warn "open a new PowerShell window and re-run this installer."
            exit 1
        }
        Write-Log "using python: $(Format-Python $Python)"
    }
}

switch ($PM) {
    'winget' { Invoke-Step "winget install --id Google.PlatformTools -e --accept-package-agreements --accept-source-agreements --silent" -OkExitCodes $WingetOkExitCodes }
    'scoop'  { Invoke-Step "scoop install adb" }
}

# pipx itself is not in winget/scoop reliably, so install via pip.
Invoke-Python @('-m', 'pip', 'install', '--user', '--upgrade', 'pipx')
Invoke-Python @('-m', 'pipx', 'ensurepath')
Invoke-Python @('-m', 'pipx', 'install', '--force', 'los-bootstrap[wizard]')

# `pipx ensurepath` only updates the *user* PATH in the registry; this
# session (and every tab of an already-running Windows Terminal) keeps the
# old one. Add pipx's bin dir here too so the command works immediately.
function Get-PipxBinDir {
    $ErrorActionPreference = 'Continue'
    $pre = $Python.PreArgs
    try {
        $dir = & $Python.Exe @pre -m pipx environment --value PIPX_BIN_DIR 2> $null
        if ($LASTEXITCODE -eq 0 -and $dir) { return ([string](@($dir)[-1])).Trim() }
    } catch {}
    return (Join-Path $env:USERPROFILE '.local\bin')
}

$BinDir = $null
if (-not $DryRun) {
    $BinDir = Get-PipxBinDir
    $onPath = ($env:Path -split ';') | Where-Object { $_.TrimEnd('\') -ieq $BinDir.TrimEnd('\') }
    if (-not $onPath) {
        $env:Path = "$env:Path;$BinDir"
        Write-Log "added $BinDir to PATH for this session"
    }
}

Write-Log "done."
Write-Host ""
if ($BinDir) {
    Write-Host "    los-bootstrap was installed to: $BinDir"
    Write-Host "    It works in this window now. Other windows that were already"
    Write-Host "    open (including other Windows Terminal tabs) need a restart of"
    Write-Host "    the terminal before they see it."
}
Write-Host ""
Write-Host "    Next steps:"
Write-Host "      los-bootstrap version"
Write-Host "      los-bootstrap                    # interactive wizard"
Write-Host "      los-bootstrap audit              # privacy/degoogle audit"
