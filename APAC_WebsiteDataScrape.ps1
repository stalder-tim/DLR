# =====================================================================
# Digital Realty - FULL Metro + Facility Attribute Harvester
# ---------------------------------------------------------------------
# What this does:
#
# 1. Starts at regional listing page
#    Example:
#    https://www.digitalrealty.com/data-centers/asia-pacific
#
# 2. Pulls ALL metros from facilities
#
# 3. Opens EACH metro page
#    Example:
#    /data-centers/asia-pacific/chennai
#
# 4. Opens EACH facility page
#    Example:
#    /data-centers/asia-pacific/chennai/maa10
#
# 5. Flattens ALL field_* attributes from BOTH:
#       - metro page
#       - facility page
#
# 6. Combines into ONE flat object
#
# 7. Exports clean JSON
#
# =====================================================================

# ---------------------------------------------------------------------
# CONFIG
# ---------------------------------------------------------------------

$baseUrl   = "https://www.digitalrealty.com"
$regionUrl = "$baseUrl/data-centers/asia-pacific"

$outputFile = "C:\Temp\digitalrealty-apac-full-flat.json"

# ---------------------------------------------------------------------
# DOWNLOAD PAGE
# ---------------------------------------------------------------------

function Get-PageJson {

    param(
        [string]$Url
    )

    Write-Host "Reading: $Url"

    try {
        $response = Invoke-WebRequest -Uri $Url -UseBasicParsing
        $html = $response.Content
    }
    catch {
        Write-Warning "Failed: $Url"
        return $null
    }

    $pattern = '<script[^>]*id=["'']__NEXT_DATA__["''][^>]*>(.*?)</script>'

    $match = [regex]::Match(
        $html,
        $pattern,
        [System.Text.RegularExpressions.RegexOptions]::Singleline
    )

    if (!$match.Success) {
        Write-Warning "__NEXT_DATA__ not found"
        return $null
    }

    Add-Type -AssemblyName System.Web

    $jsonText = [System.Web.HttpUtility]::HtmlDecode(
        $match.Groups[1].Value.Trim()
    )

    try {
        return ($jsonText | ConvertFrom-Json)
    }
    catch {
        Write-Warning "JSON parse failure"
        return $null
    }
}

# ---------------------------------------------------------------------
# CLEAN PROPERTY NAME
# ---------------------------------------------------------------------

function Normalize-PropertyName {

    param(
        [string]$Name
    )

    $Name = $Name -replace '^field_', ''
    $Name = $Name -replace '[^a-zA-Z0-9]', '_'
    $Name = $Name -replace '_+', '_'
    $Name = $Name.Trim('_')

    return $Name.ToLower()
}

# ---------------------------------------------------------------------
# EXTRACT VALUE
# Handles:
#   arrays
#   taxonomy
#   value objects
#   nested objects
# ---------------------------------------------------------------------

function Convert-FieldValue {

    param(
        $Value
    )

    if ($null -eq $Value) {
        return $null
    }

    # -------------------------------------------------------------
    # Arrays
    # -------------------------------------------------------------
    if ($Value -is [System.Array]) {

        if ($Value.Count -eq 0) {
            return $null
        }

        $results = @()

        foreach ($item in $Value) {

            if ($null -eq $item) {
                continue
            }

            # taxonomy style
            if ($item.PSObject.Properties.Name -contains "name") {
                $results += $item.name
                continue
            }

            # value style
            if ($item.PSObject.Properties.Name -contains "value") {
                $results += $item.value
                continue
            }

            # nested objects
            $results += ($item | ConvertTo-Json -Depth 20 -Compress)
        }

        if ($results.Count -eq 1) {
            return $results[0]
        }

        return $results
    }

    # -------------------------------------------------------------
    # Simple object with value
    # -------------------------------------------------------------
    if ($Value.PSObject.Properties.Name -contains "value") {
        return $Value.value
    }

    return $Value
}

# ---------------------------------------------------------------------
# FLATTEN OBJECT
# Pull ALL field_* attributes dynamically
# ---------------------------------------------------------------------

function Flatten-Fields {

    param(
        $SourceObject,
        [string]$Prefix
    )

    $flat = @{}

    if ($null -eq $SourceObject) {
        return $flat
    }

    foreach ($prop in $SourceObject.PSObject.Properties) {

        $name = $prop.Name

        # only flatten field_* plus core attrs
        if (
            $name -like "field_*" -or
            $name -in @(
                "title",
                "metro",
                "country",
                "region",
                "url-alias",
                "node_id",
                "content_type"
            )
        ) {

            $cleanName = Normalize-PropertyName $name

            $finalName = "$Prefix$cleanName"

            $flat[$finalName] = Convert-FieldValue $prop.Value
        }
    }

    return $flat
}

# ---------------------------------------------------------------------
# LOAD REGIONAL PAGE
# ---------------------------------------------------------------------

$rootData = Get-PageJson $regionUrl

if ($null -eq $rootData) {
    throw "Could not load regional page."
}

$facilities = $rootData.props.pageProps.data.facilities

if (!$facilities) {
    throw "Facilities array not found."
}

# ---------------------------------------------------------------------
# BUILD UNIQUE METRO LIST
# ---------------------------------------------------------------------

$metroLookup = @{}

foreach ($facility in $facilities) {

    $facilityAlias = $facility.'url-alias'

    if ([string]::IsNullOrWhiteSpace($facilityAlias)) {
        continue
    }

    $parts = $facilityAlias.Trim("/") -split "/"

    if ($parts.Count -lt 4) {
        continue
    }

    # remove facility code
    $metroAlias = "/" + ($parts[0..($parts.Count - 2)] -join "/")

    if (!$metroLookup.ContainsKey($metroAlias)) {
        $metroLookup[$metroAlias] = $true
    }
}

$metroAliases = $metroLookup.Keys

Write-Host ""
Write-Host "========================================"
Write-Host "Metros Found:" $metroAliases.Count
Write-Host "========================================"

# ---------------------------------------------------------------------
# FINAL RESULTS
# ---------------------------------------------------------------------

$results = @()

$metroCounter = 1

foreach ($metroAlias in $metroAliases) {

    Write-Host ""
    Write-Host "========================================"
    Write-Host "Metro $metroCounter / $($metroAliases.Count)"
    Write-Host $metroAlias
    Write-Host "========================================"

    $metroUrl = "$baseUrl$metroAlias"

    $metroJson = Get-PageJson $metroUrl

    if ($null -eq $metroJson) {
        continue
    }

    $metroData = $metroJson.props.pageProps.data

    # -------------------------------------------------------------
    # Flatten metro fields
    # -------------------------------------------------------------
    $metroFlat = Flatten-Fields `
        -SourceObject $metroData `
        -Prefix "metro_"

    # -------------------------------------------------------------
    # Metro facilities
    # -------------------------------------------------------------
    $metroFacilities = $metroData.facilities

    if (!$metroFacilities) {

        # fallback
        $metroFacilities = @()

        foreach ($f in $facilities) {

            if ($f.metro -eq $metroData.metro) {
                $metroFacilities += $f
            }
        }
    }

    Write-Host "Facilities:" $metroFacilities.Count

    foreach ($facility in $metroFacilities) {

        $facilityAlias = $facility.'url-alias'

        if ([string]::IsNullOrWhiteSpace($facilityAlias)) {
            continue
        }

        $facilityUrl = "$baseUrl$facilityAlias"

        # ---------------------------------------------------------
        # Load FULL facility page
        # ---------------------------------------------------------
        $facilityJson = Get-PageJson $facilityUrl

        $facilityData = $null

        if ($facilityJson -ne $null) {
            $facilityData = $facilityJson.props.pageProps.data
        }

        if ($null -eq $facilityData) {
            $facilityData = $facility
        }

        # ---------------------------------------------------------
        # Flatten facility fields
        # ---------------------------------------------------------
        $facilityFlat = Flatten-Fields `
            -SourceObject $facilityData `
            -Prefix "facility_"

        # ---------------------------------------------------------
        # Combine metro + facility
        # ---------------------------------------------------------
        $combined = [ordered]@{}

        foreach ($k in $metroFlat.Keys) {
            $combined[$k] = $metroFlat[$k]
        }

        foreach ($k in $facilityFlat.Keys) {
            $combined[$k] = $facilityFlat[$k]
        }

        # ---------------------------------------------------------
        # Helpful metadata
        # ---------------------------------------------------------
        $combined["metro_url"]    = $metroUrl
        $combined["facility_url"] = $facilityUrl
        $combined["extracted_utc"] = (Get-Date).ToUniversalTime()

        # ---------------------------------------------------------
        # Save row
        # ---------------------------------------------------------
        $results += [PSCustomObject]$combined

        Start-Sleep -Milliseconds 250
    }

    $metroCounter++
}

# ---------------------------------------------------------------------
# EXPORT JSON
# ---------------------------------------------------------------------

$results |
    ConvertTo-Json -Depth 50 |
    Set-Content -Path $outputFile -Encoding UTF8

# ---------------------------------------------------------------------
# SUMMARY
# ---------------------------------------------------------------------

Write-Host ""
Write-Host "================================================="
Write-Host "COMPLETED"
Write-Host "================================================="
Write-Host "Rows Exported :" $results.Count
Write-Host "Output File   :" $outputFile
Write-Host "================================================="