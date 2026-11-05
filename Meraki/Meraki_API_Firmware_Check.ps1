# --- CONFIGURATION ---
$ApiKey = Read-host "What is your Meraki API Key (keep it secure)"
$OutputFile = "C:\Databranch\meraki_firmware_report.csv"
# ---------------------

$BaseUrl = "https://api.meraki.com/api/v1"

# Shared headers mapped to curl array format
$BaseCurlArgs = @(
    "-s",
    "-L",
    "-H", "X-Cisco-Meraki-API-Key: $ApiKey",
    "-H", "Accept: application/json, text/plain, */*",
    "-H", "User-Agent: Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
    "-H", "Accept-Language: en-US,en;q=0.9",
    "-H", "Connection: keep-alive"
)

Write-Host "Fetching organizations..." -ForegroundColor Cyan
try {
    $Response = & curl.exe @BaseCurlArgs "$BaseUrl/organizations"
    $Orgs = $Response | ConvertFrom-Json
    if (-not $Orgs) { throw "Empty response received." }
} catch {
    Write-Error "Failed to fetch organizations. Error: $_"
    return
}

Write-Host "Successfully connected! Found $($Orgs.Count) organizations.`n" -ForegroundColor Green
$Report = [System.Collections.Generic.List[PSCustomObject]]::new()

# Loop through each Organization using curl
foreach ($Org in $Orgs) {
    Write-Host "Processing Organization: $($Org.name) (ID: $($Org.id))..." -ForegroundColor Yellow
    
    try {
        # 1. Fetch device inventory via curl
        $InventoryResponse = & curl.exe @BaseCurlArgs "$BaseUrl/organizations/$($Org.id)/devices"
        $Inventory = $InventoryResponse | ConvertFrom-Json
        
        # 2. Fetch device live statuses via curl
        $StatusesResponse = & curl.exe @BaseCurlArgs "$BaseUrl/organizations/$($Org.id)/devices/statuses"
        $Statuses = $StatusesResponse | ConvertFrom-Json
        
        # Skip if the organization has no hardware deployed
        if ($Inventory.Count -eq 0 -or -not $Inventory) {
            Write-Host "No devices found or empty response in this organization." -ForegroundColor Gray
            continue
        }
        
        # Create a fast lookup table for device statuses by Serial Number
        $StatusMap = @{}
        foreach ($Status in $Statuses) {
            if ($Status.serial) {
                $StatusMap[$Status.serial] = $Status
            }
        }
        
        # Combine Inventory details with Status (Firmware) details
       foreach ($Device in $Inventory) {
            #$DeviceStatus = $StatusMap[$Device.serial]
            
            # Build the custom report object
            $DeviceObj = [PSCustomObject]@{
                "Organization Name" = $Org.name
                "Organization ID"   = $Org.id
                "Network ID"        = $Device.networkId
                "Device Name"       = $Device.name
                "Model"             = $Device.model
                "Serial Number"     = $Device.serial
                "MAC Address"       = $Device.mac
                "Firmware Version"  = $Device.Firmware
            }
            $Report.Add($DeviceObj)
        }
        Write-Host "Successfully processed $($Inventory.Count) devices." -ForegroundColor Green
        
    } catch {
        Write-Warning "Failed to retrieve data for Organization $($Org.name). Skipping..."
    }
}

# Export data to a unified CSV file
if ($Report.Count -gt 0) {
    Write-Host "`nExporting report to $OutputFile..." -ForegroundColor Green
    $Report | Export-Csv -Path $OutputFile -NoTypeInformation -Encoding UTF8
    Write-Host "Export complete! Your firmware report is ready." -ForegroundColor Green
} else {
    Write-Host "`nNo device data was gathered. CSV file was not created." -ForegroundColor Red
}



<#
# 1. Fetch all Organizations

Write-Host "Fetching organizations using native curl..." -ForegroundColor Cyan

# Use curl.exe directly to avoid PowerShell's native web engine signatures
try {
    $Response = curl.exe -s -H "X-Cisco-Meraki-API-Key: $ApiKey" -H "Accept: application/json" "$BaseUrl/organizations"
    $Orgs = $Response | ConvertFrom-Json
    
    if (-not $Orgs) { throw "Empty response received." }
} catch {
    Write-Error "Failed to fetch organizations. Connection dropped by CDN. Error: $_"
    return
}

# (If this works, you can swap the inner Invoke-RestMethod calls with curl.exe loops as well)
Write-Host "Successfully connected! Found $($Orgs.Count) organizations." -ForegroundColor Green

Write-Host "Fetching organizations..." -ForegroundColor Cyan
try {
    $Orgs = Invoke-RestMethod -Uri "$BaseUrl/organizations" -Method Get -Headers $Headers
} catch {
    Write-Error "Failed to fetch organizations. Check your API key. Error: $_"
    return
}

$Report = [System.Collections.Generic.List[PSCustomObject]]::new()


# 2. Loop through each Organization
foreach ($Org in $Orgs) {
    Write-Host "Processing Organization: $($Org.name) (ID: $($Org.id))..." -ForegroundColor Yellow
    
    # Fetch device inventory to map friendly names and models
    $InventoryUrl = "$BaseUrl/organizations/$($Org.id)/devices"
    # Fetch device statuses to get the actual firmware version
    $StatusesUrl = "$BaseUrl/organizations/$($Org.id)/devices/statuses"
    
    try {
        $Inventory = Invoke-RestMethod -Uri $InventoryUrl -Method Get -Headers $Headers
        $Statuses = Invoke-RestMethod -Uri $StatusesUrl -Method Get -Headers $Headers
        
        if ($Inventory.Count -eq 0) {
            Write-Host "No devices found in this organization." -ForegroundColor Gray
            continue
        }
        
        # Create a fast lookup table for device statuses by Serial Number
        $StatusMap = @{}
        foreach ($Status in $Statuses) {
            $StatusMap[$Status.serial] = $Status
        }
        
        # Combine Inventory details with Live Status (Firmware) details
        foreach ($Device in $Inventory) {
            $DeviceStatus = $StatusMap[$Device.serial]
            
            $FirmwareVersion = "Unknown"
            if ($DeviceStatus -and $DeviceStatus.firmware) {
                $FirmwareVersion = $DeviceStatus.firmware
            }
            
            # Build the custom report object
            $DeviceObj = [PSCustomObject]@{
                "Organization Name" = $Org.name
                "Organization ID"   = $Org.id
                "Network ID"        = $Device.networkId
                "Device Name"       = $Device.name
                "Model"             = $Device.model
                "Serial Number"     = $Device.serial
                "MAC Address"       = $Device.mac
                "Firmware Version"  = $FirmwareVersion
            }
            $Report.Add($DeviceObj)
        }
        
    } catch {
        Write-Warning "Failed to retrieve data for Organization $($Org.name). Skipping..."
    }
}

# 3. Export data to a unified CSV file
if ($Report.Count -gt 0) {
    Write-Host "Exporting report to $OutputFile..." -ForegroundColor Green
    $Report | Export-Csv -Path $OutputFile -NoTypeInformation -Encoding UTF8
    Write-Host "Export complete!" -ForegroundColor Green
} else {
    Write-Host "No device data gathered. CSV was not created." -ForegroundColor Red
}
#>