# Copy
# Edit
<#
    Script:       Set-TeamsNumberAssignment.ps1
    Author:       Cloudcook (refactor of Roman's 2021 classic)
    Purpose:      Assign/unassign/reassign phone numbers for Users & Resource Accounts in Teams
    Date:         2025-08-08
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --- Paths & Logging ---
$LogRoot   = 'C:\ProgramData\CorpIT\Logs'
$TempRoot  = 'C:\ProgramData\CorpIT\Temp'
$null = New-Item -Path $LogRoot -ItemType Directory -Force -ErrorAction SilentlyContinue
$null = New-Item -Path $TempRoot -ItemType Directory -Force -ErrorAction SilentlyContinue
Start-Transcript -Path (Join-Path $LogRoot "Set-TeamsNumberAssignment-$(Get-Date -Format yyyyMMdd-HHmmss).log") -Append | Out-Null

# --- Module / Connect ---
# Microsoft changed Teams PS more times than Windows changed default browsers.
# The current module 'MicrosoftTeams' (>=5.x) is still the right one for these cmdlets.
if (-not (Get-Module -ListAvailable -Name MicrosoftTeams)) {
    Write-Host "Installing MicrosoftTeams module..." -ForegroundColor Yellow
    Install-Module MicrosoftTeams -Scope AllUsers -Force
}
Import-Module MicrosoftTeams -Force
Connect-MicrosoftTeams


# --- Helpers ---
function Write-Info   { param([string]$m) Write-Host $m -ForegroundColor Cyan }
function Write-Ok     { param([string]$m) Write-Host $m -ForegroundColor Green }
function Write-Warn2  { param([string]$m) Write-Host $m -ForegroundColor Yellow }
function Write-Err2   { param([string]$m) Write-Host $m -ForegroundColor Red }

function Test-E164 {
    <#
        .SYNOPSIS
            Validates/normalizes input to E.164 (basic check). Returns "+<digits>" or throws.
    #>
    param([Parameter(Mandatory)][string]$Phone)
    $p = $Phone.Trim()
    # allow with or without "tel:" prefix; strip spaces, hyphens, parentheses
    $p = $p -replace '^tel:\s*',''
    $p = $p -replace '[\s\-\(\)]',''
    if ($p -notmatch '^\+\d{6,15}$') {
        throw "Phone number must be E.164, e.g. +41445556677. Got: '$Phone'"
    }
    return $p
}

function Get-UserLine {
    param([Parameter(Mandatory)][string]$Identity)
    # Returns LineURI without the 'tel:' prefix, or $null
    $u = Get-CsOnlineUser -Identity $Identity -ErrorAction Stop
    if ($null -ne $u.LineURI) { return ($u.LineURI -replace '^tel:','') }
    return $null
}

function Assign-UserNumber {
    param(
        [Parameter(Mandatory)][string]$Identity,
        [Parameter(Mandatory)][string]$PhoneE164,
        [Parameter(Mandatory)][ValidateSet('SwisscomET4T','SunriseUnlimited','Peoplefone')]
        [string]$VoiceRoutingPolicy
    )
    Write-Info "Assigning $PhoneE164 to user $Identity with VRP '$VoiceRoutingPolicy'..."
    Set-CsPhoneNumberAssignment -Identity $Identity -PhoneNumber $PhoneE164 -PhoneNumberType DirectRouting
    Grant-CsOnlineVoiceRoutingPolicy -Identity $Identity -PolicyName $VoiceRoutingPolicy
    # Grant-CsTeamsUpgradePolicy is dead; TeamsOnly is the default world now.
    Write-Ok   "Assigned $PhoneE164 to $Identity and granted VRP '$VoiceRoutingPolicy'."
}

function Assign-ResourceNumber {
    param(
        [Parameter(Mandatory)][string]$Identity,   # Resource Account UPN/Id
        [Parameter(Mandatory)][string]$PhoneE164
    )
    Write-Info "Assigning $PhoneE164 to resource account $Identity..."
    Set-CsPhoneNumberAssignment -Identity $Identity -PhoneNumber $PhoneE164 -PhoneNumberType DirectRouting
    Write-Ok   "Assigned $PhoneE164 to resource account $Identity."
}

function Remove-UserNumber {
    param([Parameter(Mandatory)][string]$Identity)
    Write-Info "Removing all phone number assignments from $Identity..."
    Remove-CsPhoneNumberAssignment -Identity $Identity -RemoveAll
    Write-Ok   "Removed phone number(s) from $Identity."
}

function Reassign-UserNumber {
    param([Parameter(Mandatory)][string]$Identity)
    $current = Get-UserLine -Identity $Identity
    if (-not $current) { throw "User $Identity has no current LineURI." }

    Write-Info "Reassigning the same number ($current) to $Identity (force refresh)..."
    Remove-CsPhoneNumberAssignment -Identity $Identity -RemoveAll
    Start-Sleep -Seconds 5
    Set-CsPhoneNumberAssignment -Identity $Identity -PhoneNumber $current -PhoneNumberType DirectRouting
    Write-Ok   "Reassigned $current to $Identity."
}

function Export-AssignedNumbers {
    param([string]$Path = 'C:\Temp\Nummern.csv')
    $dir = Split-Path $Path -Parent
    if ($dir -and -not (Test-Path $dir)) { $null = New-Item -Path $dir -ItemType Directory -Force }
    $data = Get-CsOnlineUser | Where-Object { $_.LineURI -ne $null } |
        Select-Object DisplayName, UserPrincipalName, @{n='LineURI';e={$_.LineURI -replace '^tel:',''}}
    $data | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
    Write-Ok "Exported $(($data | Measure-Object).Count) assignments to $Path"
}

function Import-CsvAssignments {
    <#
        CSV format (semicolon-delimited): name;phone;policy
        - name   : UPN or SIP/Id
        - phone  : E.164 number (e.g. +41445556677)
        - policy : SwisscomET4T | SunriseUnlimited | Peoplefone
    #>
    param([Parameter(Mandatory)][string]$CsvPath)

    if (-not (Test-Path $CsvPath)) { throw "CSV path not found: $CsvPath" }

    $rows = Import-Csv -Path $CsvPath -Delimiter ';'
    foreach ($row in $rows) {
        $name   = $row.name
        $phone  = Test-E164 -Phone $row.phone
        $policy = $row.policy

        if ([string]::IsNullOrWhiteSpace($name) -or [string]::IsNullOrWhiteSpace($policy)) {
            Write-Warn2 "Skipping row with missing name/policy: $($row | ConvertTo-Json -Compress)"
            continue
        }

        Assign-UserNumber -Identity $name -PhoneE164 $phone -VoiceRoutingPolicy $policy
    }
}

# --- Menu UI ---

function Show-Menu {
    Clear-Host
    Write-Host "================= Teams Functions V2.0 ================="
        Write-Host @"
          _____                    _____           _______                   _____                    _____                    _____                   _______                  _______                   _____          
         /\    \                  /\    \         /::\    \                 /\    \                  /\    \                  /\    \                 /::\    \                /::\    \                 /\    \         
        /::\    \                /::\____\       /::::\    \               /::\____\                /::\    \                /::\    \               /::::\    \              /::::\    \               /::\____\        
       /::::\    \              /:::/    /      /::::::\    \             /:::/    /               /::::\    \              /::::\    \             /::::::\    \            /::::::\    \             /:::/    /        
      /::::::\    \            /:::/    /      /::::::::\    \           /:::/    /               /::::::\    \            /::::::\    \           /::::::::\    \          /::::::::\    \           /:::/    /         
     /:::/\:::\    \          /:::/    /      /:::/~~\:::\    \         /:::/    /               /:::/\:::\    \          /:::/\:::\    \         /:::/~~\:::\    \        /:::/~~\:::\    \         /:::/    /          
    /:::/  \:::\    \        /:::/    /      /:::/    \:::\    \       /:::/    /               /:::/  \:::\    \        /:::/  \:::\    \       /:::/    \:::\    \      /:::/    \:::\    \       /:::/____/           
   /:::/    \:::\    \      /:::/    /      /:::/    / \:::\    \     /:::/    /               /:::/    \:::\    \      /:::/    \:::\    \     /:::/    / \:::\    \    /:::/    / \:::\    \     /::::\    \           
  /:::/    / \:::\    \    /:::/    /      /:::/____/   \:::\____\   /:::/    /      _____    /:::/    / \:::\    \    /:::/    / \:::\    \   /:::/____/   \:::\____\  /:::/____/   \:::\____\   /::::::\____\________  
 /:::/    /   \:::\    \  /:::/    /      |:::|    |     |:::|    | /:::/____/      /\    \  /:::/    /   \:::\ ___\  /:::/    /   \:::\    \ |:::|    |     |:::|    ||:::|    |     |:::|    | /:::/\:::::::::::\    \ 
/:::/____/     \:::\____\/:::/____/       |:::|____|     |:::|    ||:::|    /      /::\____\/:::/____/     \:::|    |/:::/____/     \:::\____\|:::|____|     |:::|    ||:::|____|     |:::|    |/:::/  |:::::::::::\____\
\:::\    \      \::/    /\:::\    \        \:::\    \   /:::/    / |:::|____\     /:::/    /\:::\    \     /:::|____|\:::\    \      \::/    / \:::\    \   /:::/    /  \:::\    \   /:::/    / \::/   |::|~~~|~~~~~     
 \:::\    \      \/____/  \:::\    \        \:::\    \ /:::/    /   \:::\    \   /:::/    /  \:::\    \   /:::/    /  \:::\    \      \/____/   \:::\    \ /:::/    /    \:::\    \ /:::/    /   \/____|::|   |          
  \:::\    \               \:::\    \        \:::\    /:::/    /     \:::\    \ /:::/    /    \:::\    \ /:::/    /    \:::\    \                \:::\    /:::/    /      \:::\    /:::/    /          |::|   |          
   \:::\    \               \:::\    \        \:::\__/:::/    /       \:::\    /:::/    /      \:::\    /:::/    /      \:::\    \                \:::\__/:::/    /        \:::\__/:::/    /           |::|   |          
    \:::\    \               \:::\    \        \::::::::/    /         \:::\__/:::/    /        \:::\  /:::/    /        \:::\    \                \::::::::/    /          \::::::::/    /            |::|   |          
     \:::\    \               \:::\    \        \::::::/    /           \::::::::/    /          \:::\/:::/    /          \:::\    \                \::::::/    /            \::::::/    /             |::|   |          
      \:::\    \               \:::\    \        \::::/    /             \::::::/    /            \::::::/    /            \:::\    \                \::::/    /              \::::/    /              |::|   |          
       \:::\____\               \:::\____\        \::/____/               \::::/    /              \::::/    /              \:::\____\                \::/____/                \::/____/               \::|   |          
        \::/    /                \::/    /         ~~                      \::/____/                \::/____/                \::/    /                 ~~                       ~~                      \:|   |          
         \/____/                  \/____/                                   ~~                       ~~                       \/____/                                                                    \|___|          
"@ -ForegroundColor Yellow
    Write-Host ""
    Write-Host "1) Add Number to a User"
    Write-Host "2) Add Number to a Resource Account"
    Write-Host "3) Remove Number from a User"
    Write-Host "4) Reassign (refresh) Number for a User"
    Write-Host "5) Export all assigned Numbers"
    Write-Host "6) Mass Assign from CSV (name;phone;policy)"
    Write-Host "q) Quit"
    Write-Host ""
}

do {
    Show-Menu
    $selection = Read-Host "Choose an option"
    try {
        switch ($selection) {
            '1' {
                $u = Read-Host "User (UPN)"
                $p = Test-E164 -Phone (Read-Host "Phone number (E.164, e.g. +41312345678)")
                $pol = Read-Host "Voice Routing Policy [SwisscomET4T|SunriseUnlimited|Peoplefone]"
                Assign-UserNumber -Identity $u -PhoneE164 $p -VoiceRoutingPolicy $pol
            }
            '2' {
                $ra = Read-Host "Resource Account (UPN)"
                $p  = Test-E164 -Phone (Read-Host "Phone number (E.164, e.g. +41312345678)")
                Assign-ResourceNumber -Identity $ra -PhoneE164 $p
            }
            '3' {
                $u = Read-Host "User (UPN)"
                Remove-UserNumber -Identity $u
            }
            '4' {
                $u = Read-Host "User (UPN)"
                Reassign-UserNumber -Identity $u
            }
            '5' {
                $path = Read-Host "CSV output path [default: C:\Temp\Nummern.csv]"
                if ([string]::IsNullOrWhiteSpace($path)) { $path = 'C:\Temp\Nummern.csv' }
                Export-AssignedNumbers -Path $path
                $null = Read-Host "Press Enter to continue"
            }
            '6' {
                Write-Host "CSV format: name;phone;policy" -ForegroundColor Yellow
                $csv = Read-Host "Full path to CSV"
                Import-CsvAssignments -CsvPath $csv
                $null = Read-Host "Press Enter to continue"
            }
            default {
                if ($selection -ne 'q') { Write-Warn2 "Unknown option '$selection'." }
            }
        }
    }
    catch {
        Write-Err2 $_.Exception.Message
        if ($_.ErrorDetails.Message) { Write-Err2 $_.ErrorDetails.Message }
        # keep loop alive
        $null = Read-Host "Press Enter to continue"
    }
}
until ($selection -eq 'q')

Stop-Transcript | Out-Null
