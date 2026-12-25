#Requires -RunAsAdministrator
# Opens KAY Drop's port for incoming connections on PRIVATE/DOMAIN networks only.
#   TCP 53317  -> file transfers (HTTPS) + subnet-scan discovery
#   UDP 53317  -> multicast device discovery
foreach ($proto in 'TCP', 'UDP') {
    $name = "KAY Drop ($proto 53317)"
    if (-not (Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -DisplayName $name -Direction Inbound -Protocol $proto `
            -LocalPort 53317 -Action Allow -Profile Private, Domain | Out-Null
        Write-Host "Added rule: $name"
    } else {
        Write-Host "Rule already exists: $name"
    }
}

Write-Host "`nCurrent network profiles (must be 'Private' for discovery to work):"
Get-NetConnectionProfile | Format-Table Name, InterfaceAlias, NetworkCategory

# To switch your Wi-Fi to Private:
#   Set-NetConnectionProfile -InterfaceAlias "Wi-Fi" -NetworkCategory Private
