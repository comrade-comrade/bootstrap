<#
  Print the two launch commands (Windows and Linux) for one config repo.
  Save the output in your password manager and paste it on a fresh machine.

  Usage:  tools\launch-commands.ps1 -Repo https://github.com/<you>/<config>.git

  Two modes, chosen automatically:
  - Signatures (allowed_signers present): the command trusts any installer
    signed by one of the listed security keys. Survives installer updates.
  - Fingerprint (no allowed_signers yet): the command trusts only the exact
    installer it was generated for (SHA-256). Equally strict, but must be
    regenerated whenever an installer changes.

  Either way the trust anchor is embedded in the command, never downloaded:
  whoever controls the download site cannot also change what is trusted.
  License: 0BSD.
#>
param([Parameter(Mandatory = $true)][string]$Repo)

$root = Split-Path -Parent $PSScriptRoot
if ($Repo -match "['`"]") { throw "repo URL must not contain quotes" }
$base = 'https://raw.githubusercontent.com/comrade-comrade/bootstrap/main'
$signersFile = Join-Path $root 'allowed_signers'
$signers = $null
if (Test-Path $signersFile) {
    $signers = (Get-Content $signersFile | Where-Object { $_ -and $_ -notmatch '^\s*#' }) -join "`n"
}

if ($signers) {
    $mode = 'signatures'
    $winFetch = "foreach (`$f in 'install.ps1', 'install.ps1.sig') { Invoke-WebRequest ('$base/' + `$f) -OutFile (Join-Path `$d `$f) -UseBasicParsing }"
    $winCheck = @"
`$signers = @'
$signers
'@
[IO.File]::WriteAllText((Join-Path `$d 'allowed_signers'), `$signers + "``n")
cmd /c "ssh-keygen -Y verify -f ""`$d\allowed_signers"" -I bootstrap-signer -n bootstrap-installer -s ""`$d\install.ps1.sig"" < ""`$d\install.ps1"""
`$ok = (`$LASTEXITCODE -eq 0)
"@
    $linFetch = "curl -fsSL `"`$base/install.sh`" -o `"`$d/install.sh`" && curl -fsSL `"`$base/install.sh.sig`" -o `"`$d/install.sh.sig`" || exit 1"
    $linCheck = @"
cat > "`$d/allowed_signers" <<'SIGNERS'
$signers
SIGNERS
ssh-keygen -Y verify -f "`$d/allowed_signers" -I bootstrap-signer -n bootstrap-installer -s "`$d/install.sh.sig" < "`$d/install.sh"
"@
} else {
    $mode = 'fingerprint'
    $hWin = (Get-FileHash (Join-Path $root 'install.ps1') -Algorithm SHA256).Hash.ToLower()
    $hLin = (Get-FileHash (Join-Path $root 'install.sh') -Algorithm SHA256).Hash.ToLower()
    $winFetch = "Invoke-WebRequest '$base/install.ps1' -OutFile (Join-Path `$d 'install.ps1') -UseBasicParsing"
    $winCheck = @"
`$got = (Get-FileHash (Join-Path `$d 'install.ps1') -Algorithm SHA256).Hash.ToLower()
`$ok = (`$got -eq '$hWin')
if (-not `$ok) { Write-Host "Fingerprint mismatch: expected $hWin, got `$got" }
"@
    $linFetch = "curl -fsSL `"`$base/install.sh`" -o `"`$d/install.sh`" || exit 1"
    $linCheck = "echo '$hLin  '`"`$d/install.sh`" | sha256sum -c --status"
}

$windows = @"
& {
`$d = Join-Path `$env:TEMP ('bootstrap-' + [guid]::NewGuid()); New-Item -ItemType Directory `$d | Out-Null
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$winFetch
$winCheck
if (`$ok) { powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path `$d 'install.ps1') -Repo '$Repo' }
else { Write-Host 'Installer check FAILED: it was not run.' -ForegroundColor Red }
}
"@

$linux = @"
(
d=`$(mktemp -d); base=$base
$linFetch
if
$linCheck
then
  bash "`$d/install.sh" --repo '$Repo'
else
  echo 'Installer check FAILED: it was not run.'
fi
)
"@

Write-Host "Mode: $mode"
Write-Host "----- Windows (paste into Windows PowerShell) -----"
Write-Output $windows
Write-Host ""
Write-Host "----- Linux (paste into a terminal) -----"
Write-Output $linux
