# bootstrap

One command to set up a fresh Windows or Linux machine from your own
[chezmoi](https://www.chezmoi.io/) config repo, with logins taken from your
[Keeper](https://www.keepersecurity.com/) vault.

The installer contains nothing personal. You tell it which config repo to
use, and it gets everything private from your logins.

## What it does

1. Installs Python 3, git, GitHub CLI and chezmoi from official sources
   (winget on Windows, apt or dnf on Linux). On Windows it installs winget
   first if it's missing.
2. Installs Keeper Commander.
3. Logs you in to Keeper once, then registers the machine with persistent
   login for 30 days.
4. Logs in to GitHub with each token stored in Keeper (see below), and makes
   the config repo's owner the active account.
5. Applies your config repo with chezmoi. No questions are asked.
6. Runs a health check: the config is fully applied, and if your config
   installs Claude Code hooks, a live test that they block what they should.

## Keeper records it expects

For each GitHub account, one record:

- **Title:** `GitHub token: <account name>`
- **Password:** a GitHub personal access token (classic), with at least the
  `repo` and `read:org` scopes, plus `gist`, `workflow` and `project` as your
  config needs.

If there are no such records, it falls back to logging in through the browser.

## For config repo authors

The installer sets `BOOTSTRAP_HEADLESS` to `1` on machines without a screen
and `0` otherwise. A `.chezmoi.toml.tmpl` can read it instead of asking:

```
{{- $headless := eq (env "BOOTSTRAP_HEADLESS") "1" -}}
```

## Running it safely: signed launch commands

Don't pipe the installer straight from the web into a shell. Whoever controls
the download controls your machine. The launch commands instead:

1. download the installer and its signature,
2. check the signature against a list of trusted keys **built into the
   command itself**,
3. and run the installer only if the check passes.

Generate your launch commands once, and keep them in your password manager:

```powershell
tools\launch-commands.ps1 -Repo https://github.com/<you>/<config>.git
```

The output has a Windows version (paste into Windows PowerShell) and a Linux
version (paste into a terminal; needs `curl`).

The check works in one of two modes, chosen automatically:

- **Signatures**, once `allowed_signers` lists your keys (see below): any
  installer signed by one of your keys is accepted, so the command keeps
  working across updates. Uses `ssh-keygen`, which ships with Windows 10/11
  and most Linux systems.
- **Fingerprint**, until then: the command accepts only the exact installer
  it was generated for (SHA-256). It's equally strict, but you regenerate the
  command whenever an installer changes.

## Maintaining your own copy (signing)

Signatures use hardware security keys (FIDO2: YubiKey, Titan, ...) through
OpenSSH, so the signing key never leaves the device.

1. For each security key, create a signing key (touch the key when asked):

   ```
   ssh-keygen -t ed25519-sk -O application=ssh:bootstrap -C "bootstrap <key name>" -f ~/.ssh/bootstrap_<key name>
   ```

2. List every key's public half in `allowed_signers`, one line each:

   ```
   bootstrap-signer namespaces="bootstrap-installer" <contents of ~/.ssh/bootstrap_<key name>.pub>
   ```

3. After every change to an installer, sign with any one key:

   ```powershell
   tools\sign.ps1 -KeyFile ~/.ssh/bootstrap_<key name>
   ```

   Then commit the installers together with their `.sig` files.

Losing a key: delete its line from `allowed_signers` and regenerate your
launch commands. Signatures from your other keys keep working.

## License

[0BSD](LICENSE): use it for anything, no conditions.
