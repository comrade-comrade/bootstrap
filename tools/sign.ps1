<#
  Sign the installers with a security key (YubiKey, Titan, ...).

  Usage:  tools\sign.ps1 -KeyFile $HOME\.ssh\bootstrap_yubikey1

  Writes install.ps1.sig and install.sh.sig next to the installers. Each
  signature needs a touch of the key (and its PIN if one is set). Any one
  of the keys listed in allowed_signers can sign; the launch commands accept
  a signature from any of them.

  Sign after the final edit and before committing: the signature covers the
  exact bytes, so any later change (even line endings) invalidates it.
  License: 0BSD.
#>
param([Parameter(Mandatory = $true)][string]$KeyFile)

$root = Split-Path -Parent $PSScriptRoot
$namespace = 'bootstrap-installer'
foreach ($f in 'install.ps1', 'install.sh') {
    $path = Join-Path $root $f
    Remove-Item "$path.sig" -ErrorAction SilentlyContinue
    Write-Host "Signing $f - touch your security key when it blinks."
    ssh-keygen -Y sign -f $KeyFile -n $namespace $path
    if ($LASTEXITCODE -ne 0) { throw "signing $f failed" }
}

# Prove the new signatures verify against the committed signer list.
$signers = Join-Path $root 'allowed_signers'
foreach ($f in 'install.ps1', 'install.sh') {
    $path = Join-Path $root $f
    cmd /c "ssh-keygen -Y verify -f ""$signers"" -I bootstrap-signer -n $namespace -s ""$path.sig"" < ""$path"""
    if ($LASTEXITCODE -ne 0) { throw "verification of $f failed" }
}
Write-Host "Both installers signed and verified."
