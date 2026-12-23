# Template for deploy-web.ps1's per-machine settings.
# Copy this file to  deploy-web.config.ps1  (gitignored) and fill in YOUR values.
# Nothing here is committed to the public repo.

# Login user and address of the server (needs SSH-key access):
$VmSshTarget = "<user>@<server>"

# Repo directory on the VM, relative to that user's home (~):
$RemoteDir = "fireplace"
