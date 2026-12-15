<#
  bootstrap: set up a fresh Windows machine from a chezmoi config repo.

  Usage (normally run by the signature-checking launch command; see README):
      install.ps1 -Repo <config repo url>

  Order: Python and tools -> Keeper login -> GitHub logins (tokens from
  Keeper) -> apply the config repo -> health check.

  Generic: nothing in this file belongs to any particular person. The config
  repo comes in as an argument; GitHub tokens and personal values come from
  the person's own Keeper vault.

  Written for Windows PowerShell 5.1, which every Windows 10/11 has.
  License: 0BSD.
#>
param(
    [Parameter(Mandatory = $true)][string]$Repo,
    [string]$LogDir
)

# Keeper records titled like this hold one GitHub token each:
#   title "GitHub token: <account>", password = the token.
$TokenTitlePrefix = 'GitHub token: '

$script:Results = New-Object System.Collections.ArrayList

function Step([string]$Name, [scriptblock]$Body) {
    <# Run one stage, record PASS/FAIL, and keep going so a single run
       reports every problem. #>
    Write-Host ""
    Write-Host "=== $Name ===" -ForegroundColor Cyan
    $t = Get-Date
    try { & $Body; $status = 'PASS' }
    catch {
        Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
        $status = 'FAIL: ' + $_.Exception.Message
    }
    [void]$script:Results.Add([pscustomobject]@{
        Step = $Name; Result = $status; Seconds = [int]((Get-Date) - $t).TotalSeconds })
}

function Refresh-Path {
    <# Pick up programs installed during this run without a new window. #>
    $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' +
                [Environment]::GetEnvironmentVariable('Path', 'User')
}

function Ensure-Winget {
    <# Bare Windows (and Windows Sandbox) can lack winget; install it with
       Microsoft's own module from the PowerShell Gallery. #>
    if (Get-Command winget -ErrorAction SilentlyContinue) { Write-Host "winget present"; return }
    Write-Host "winget missing; installing it via Microsoft.WinGet.Client"
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope CurrentUser | Out-Null
    Set-PSRepository -Name PSGallery -InstallationPolicy Trusted
    Install-Module -Name Microsoft.WinGet.Client -Scope CurrentUser -Force -AllowClobber
    Import-Module Microsoft.WinGet.Client
    Repair-WinGetPackageManager -AllUsers -Latest -Force
    Refresh-Path
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw "winget still not available" }
}

function Install-Pkg([string]$Id, [string]$Scope) {
    <# Install one package by exact ID from the official winget source.
       winget reports "already installed" as an error, so callers check the
       result instead of the exit code. #>
    Write-Host "installing $Id"
    $wargs = @('install', '--id', $Id, '--exact', '--silent', '--source', 'winget',
               '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
    if ($Scope) { $wargs += @('--scope', $Scope) }
    & winget @wargs | Out-Host
}

function Find-Python {
    <# Return a python.exe that really runs, skipping the Microsoft Store
       stub; fall back to the standard install folders. #>
    foreach ($c in @('python', 'py')) {
        $cmd = Get-Command $c -ErrorAction SilentlyContinue
        if ($cmd -and $cmd.Source -notmatch 'WindowsApps') {
            & $cmd.Source -c "import sys" 2>$null
            if ($LASTEXITCODE -eq 0) { return $cmd.Source }
        }
    }
    $found = Get-ChildItem 'C:\Program Files\Python3*\python.exe', "$env:LOCALAPPDATA\Programs\Python\Python3*\python.exe" -ErrorAction SilentlyContinue |
             Sort-Object FullName -Descending | Select-Object -First 1
    if ($found) {
        $env:Path = $found.DirectoryName + ';' + $found.DirectoryName + '\Scripts;' + $env:Path
        return $found.FullName
    }
    return $null
}

function Keeper-LoggedIn {
    <# True when Commander can reach the vault without asking anything. #>
    $out = $null | keeper this-device 2>&1 | Out-String
    return ($LASTEXITCODE -eq 0 -and $out -match 'Persistent Login:\s*ON')
}

function Main {
    if ($LogDir) {
        Start-Transcript -Path (Join-Path $LogDir ("install-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + ".log")) | Out-Null
    }
    # Continue, not Stop: under Stop, PowerShell 5.1 treats any stderr line
    # from a program as fatal. Each step checks its own result.
    $ErrorActionPreference = 'Continue'
    Write-Host "bootstrap: config repo $Repo"

    Step "1/7 Package manager (winget)" { Ensure-Winget }

    Step "2/7 Tools: Python, git, GitHub CLI, chezmoi" {
        Install-Pkg 'Python.Python.3.13' 'machine'
        Install-Pkg 'Git.Git'
        Install-Pkg 'GitHub.cli'
        Install-Pkg 'twpayne.chezmoi' 'machine'
        Refresh-Path
        foreach ($t in 'git', 'gh', 'chezmoi') {
            if (-not (Get-Command $t -ErrorAction SilentlyContinue)) { throw "$t not found after install" }
        }
        $script:Python = Find-Python
        if (-not $script:Python) { throw "no working Python after install" }
        Write-Host "python: $script:Python"
    }

    Step "3/7 Keeper Commander" {
        & $script:Python -m pip install --user --quiet --disable-pip-version-check --no-warn-script-location keepercommander
        $scripts = & $script:Python -c "import sysconfig; print(sysconfig.get_path('scripts', 'nt_user'))"
        $env:Path = "$scripts;$env:Path"
        $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
        if (($userPath -split ';') -notcontains $scripts) {
            [Environment]::SetEnvironmentVariable('Path', ($userPath.TrimEnd(';') + ';' + $scripts), 'User')
        }
        if (-not (Get-Command keeper -ErrorAction SilentlyContinue)) { throw "keeper not found after install" }
    }

    Step "4/7 Keeper login" {
        if (Keeper-LoggedIn) { Write-Host "already logged in (persistent login)"; return }
        Write-Host "Log in to Keeper (email, master password, two-factor)." -ForegroundColor Yellow
        Write-Host "This machine is then registered with persistent login for 30 days."
        $batch = Join-Path $env:TEMP ("keeper-setup-" + [guid]::NewGuid() + ".txt")
        [IO.File]::WriteAllLines($batch, @('this-device register', 'this-device persistent-login on', 'this-device timeout 30d'))
        try { keeper run-batch $batch } finally { Remove-Item $batch -ErrorAction SilentlyContinue }
        if (-not (Keeper-LoggedIn)) { throw "Keeper persistent login is not on" }
    }

    Step "5/7 GitHub logins (tokens from Keeper)" {
        $found = $null | keeper search --regex ("^" + [regex]::Escape($TokenTitlePrefix)) -c r --format json 2>$null | Out-String
        $records = @()
        if ($found.Trim()) { $records = @($found | ConvertFrom-Json) }
        if ($records.Count -eq 0) {
            Write-Host "No '$TokenTitlePrefix<account>' records in Keeper; falling back to browser login." -ForegroundColor Yellow
            gh auth login --hostname github.com --git-protocol https --web
        }
        foreach ($r in $records) {
            $account = $r.name.Substring($TokenTitlePrefix.Length).Trim()
            # The token goes straight from Keeper into GitHub CLI's secure
            # store; it is never printed or written to disk here.
            $token = ($null | keeper get $r.uid --format password 2>$null | Out-String).Trim()
            if (-not $token) { throw "Keeper record for $account has no token in its password field" }
            $token | gh auth login --hostname github.com --git-protocol https --with-token
            if ($LASTEXITCODE -ne 0) { throw "GitHub rejected the token for $account (expired, or missing scopes repo/read:org?)" }
            Write-Host "logged in: $account"
        }
        Remove-Variable token -ErrorAction SilentlyContinue
        gh auth setup-git
        if ($Repo -match 'github\.com[/:]([^/]+)/') {
            gh auth switch --hostname github.com --user $Matches[1] 2>$null | Out-Null
        }
        gh auth status
    }

    Step "6/7 Apply the config repo" {
        # Contract with config repos: BOOTSTRAP_HEADLESS is 1 on machines
        # without a screen, 0 otherwise (always 0 on Windows).
        $env:BOOTSTRAP_HEADLESS = '0'
        chezmoi init --apply --promptDefaults --keep-going $Repo
        if ($LASTEXITCODE -ne 0) { throw "chezmoi exited $LASTEXITCODE" }
    }

    Step "7/7 Health check" {
        $bad = @()
        $drift = chezmoi status
        Write-Host "unapplied changes: $(if ($drift) { $drift -join '; ' } else { 'none' })"
        if ($drift) { $bad += 'config not fully applied' }
        $who = git -C (chezmoi source-path) config user.name
        Write-Host "git identity in the config repo: $(if ($who) { $who } else { 'none' })"
        $settings = Join-Path $HOME '.claude\settings.json'
        if (Test-Path $settings) {
            # If the config installs Claude Code hooks, prove the bulk-staging
            # hook blocks, run exactly as Claude Code runs it (through bash).
            $hook = ((Get-Content $settings -Raw | ConvertFrom-Json).hooks.PreToolUse |
                     Where-Object { $_.matcher -match 'Bash' } | Select-Object -First 1).hooks[0].command
            if ($hook) {
                $bash = 'C:\Program Files\Git\bin\bash.exe'
                $sh = Join-Path $env:TEMP 'bootstrap-hooktest.sh'
                [IO.File]::WriteAllText($sh, $hook)
                $payload = '{"tool_name":"Bash","tool_input":{"command":"git add --all"}}'
                $payload | & $bash $sh 2>$null
                Write-Host "Claude Code hook test: exit $LASTEXITCODE (2 = blocks as intended)"
                if ($LASTEXITCODE -ne 2) { $bad += "hook did not block (exit $LASTEXITCODE)" }
            }
        }
        if ($bad) { throw ($bad -join '; ') }
    }

    Write-Host ""
    Write-Host "=== Summary ===" -ForegroundColor Cyan
    $script:Results | Format-Table -AutoSize -Wrap | Out-String -Width 200 | Write-Host
    if ($LogDir) { Stop-Transcript | Out-Null }
}

# Nothing runs until this line, so a partly downloaded file does nothing.
Main
