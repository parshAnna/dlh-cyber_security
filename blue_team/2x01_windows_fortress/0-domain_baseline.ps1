# Script: 0-domain_baseline.ps1 | Purpose: Read-only MedDefense AD security inventory
# Author: Junior Security Analyst | Date: 2026-12-18
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory -ErrorAction Stop; Import-Module GroupPolicy -ErrorAction Stop
$domain = Get-ADDomain; $forest = Get-ADForest
$dcs = @(Get-ADDomainController -Filter * | Select-Object HostName,Site,IPv4Address)
$users = @(Get-ADUser -Filter * -Properties LastLogonDate,PasswordLastSet,PasswordNeverExpires,TrustedForDelegation,'msDS-SupportedEncryptionTypes' | Select-Object Name,SamAccountName,Enabled,LastLogonDate,PasswordLastSet,PasswordNeverExpires,TrustedForDelegation,DistinguishedName,@{Name='KerberosMask';Expression={$_.'msDS-SupportedEncryptionTypes'}})
$groups = @(Get-ADGroup -Filter * -Properties member | Select-Object Name,SamAccountName,DistinguishedName,@{Name='DirectMembers';Expression={@($_.member | Where-Object { $_ })}})
$services = @($users | Where-Object { $_.Name -match 'svc' -or $_.SamAccountName -match 'svc' -or $_.DistinguishedName -match '(?i),OU=Service Accounts,' })
$managed = @(Get-ADServiceAccount -Filter * -Properties TrustedForDelegation,'msDS-SupportedEncryptionTypes' | Select-Object Name,SamAccountName,TrustedForDelegation,@{Name='KerberosMask';Expression={$_.'msDS-SupportedEncryptionTypes'}})
$gpos = @(Get-GPO -All | Select-Object DisplayName,Id,GpoStatus)
$links = @((Get-ADObject -Identity $domain.DistinguishedName -Properties gPLink | Select-Object DistinguishedName,gPLink)) + @(Get-ADOrganizationalUnit -Filter * -Properties gPLink | Select-Object DistinguishedName,gPLink)
$policy = Get-ADDefaultDomainPasswordPolicy
$admins = [ordered]@{ DomainAdmins=@(Get-ADGroupMember 'Domain Admins' -Recursive | Select-Object Name,SamAccountName,ObjectClass); EnterpriseAdmins=@(Get-ADGroupMember 'Enterprise Admins' -Recursive | Select-Object Name,SamAccountName,ObjectClass) }
$computers = @(Get-ADComputer -Filter * -Properties 'msDS-SupportedEncryptionTypes' | Select-Object Name,@{Name='KerberosMask';Expression={$_.'msDS-SupportedEncryptionTypes'}})
$checks = @(
    [pscustomobject]@{Severity='High';Finding='Password minimum under 14';Present=($policy.MinPasswordLength -lt 14)}; [pscustomobject]@{Severity='High';Finding='Password complexity disabled';Present=(-not $policy.ComplexityEnabled)}
    [pscustomobject]@{Severity='Critical';Finding='Account lockout disabled';Present=($policy.LockoutThreshold -eq 0)}; [pscustomobject]@{Severity='High';Finding='Non-expiring user passwords';Present=(@($users | Where-Object PasswordNeverExpires).Count -gt 0)}
    [pscustomobject]@{Severity='Critical';Finding='Unconstrained delegation on service user';Present=(@($services | Where-Object TrustedForDelegation).Count -gt 0)}; [pscustomobject]@{Severity='Critical';Finding='Unconstrained delegation on managed service account';Present=(@($managed | Where-Object TrustedForDelegation).Count -gt 0)}
    [pscustomobject]@{Severity='Medium';Finding='RC4 or DES enabled on explicitly configured user keys';Present=(@($users | Where-Object { $null -ne $_.KerberosMask -and (($_.KerberosMask -band 7) -ne 0) }).Count -gt 0)}
)
$findings = @($checks | Where-Object Present | Select-Object Severity,Finding)
$report = [ordered]@{ CapturedAt=(Get-Date).ToUniversalTime().ToString('o'); Domain=$domain.DNSRoot; Forest=$forest.Name; ForestMode="$($forest.ForestMode)"; DomainMode="$($domain.DomainMode)"; DomainControllers=$dcs; Users=$users; Groups=$groups; ServiceAccounts=$services; ManagedServiceAccounts=$managed; GPOs=$gpos; GpoLinksRaw=$links; PasswordPolicy=$policy; AccountLockout= $(if($policy.LockoutThreshold -eq 0){'NOT CONFIGURED'}else{$policy.LockoutThreshold}); Kerberos=@{MasksReference=@{'1'='DES_CBC_CRC';'2'='DES_CBC_MD5';'4'='RC4_HMAC';'8'='AES128';'16'='AES256'};Computers=$computers;Note='Null mask means unspecified; effective policy requires separate verification'}; PrivilegedMembers=$admins; Findings=$findings; Summary=@{Users=$users.Count;PasswordNeverExpires=@($users | Where-Object PasswordNeverExpires).Count;ServiceAccounts=($services.Count+$managed.Count);GPOs=$gpos.Count;Findings=$findings.Count;Critical=@($findings | Where-Object Severity -EQ Critical).Count;High=@($findings | Where-Object Severity -EQ High).Count;Medium=@($findings | Where-Object Severity -EQ Medium).Count} }
$report | ConvertTo-Json -Depth 12 | Set-Content -Path (Join-Path $PSScriptRoot '0-domain_baseline.json') -Encoding UTF8; $report.Summary | Format-List; Write-Host 'Report saved: 0-domain_baseline.json (PRIVATE: do not commit)'
