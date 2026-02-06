<#
.SYNOPSIS
    Downloads PSD assets from Dell DAM based on a CSV metadata file.

.DESCRIPTION
    Reads a CSV with 'Title' and 'DT DAM URL' columns, extracts the direct .psd URL,
    dynamically creates subfolders based on the URL path structure
    (e.g. things/backgrounds/abstract, products/servers/poweredge/xr8720t).

    Naming rules:
    - Product assets (URLs under /products/): always use cleaned original filename
    - Other assets: use the Title as filename, falling back to cleaned original
      filename when duplicate titles are detected.

.PARAMETER CsvPath
    Path to the metadata CSV file.

.PARAMETER OutputDir
    Root output directory. Subfolders are created dynamically from the URL path.

.PARAMETER CookieHeader
    Optional cookie string for authenticated downloads. Copy from browser DevTools:
    F12 → Network tab → click any request → copy the Cookie header value.

.PARAMETER CookieFile
    Optional path to a text file containing the cookie string (one line).
    Useful when the cookie is very long. Overrides -CookieHeader if both are given.

.EXAMPLE
    .\Download-DamAssets.ps1 -CsvPath ".\Background_Metadata.csv" -OutputDir ".\Downloads"

.EXAMPLE
    .\Download-DamAssets.ps1 -CsvPath ".\Metadata.csv" -OutputDir ".\Downloads" -CookieHeader "session_id=abc123; auth_token=xyz789"

.EXAMPLE
    .\Download-DamAssets.ps1 -CsvPath ".\Metadata.csv" -OutputDir ".\Downloads" -CookieFile ".\dam-cookie.txt"
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$CsvPath,

    [Parameter()]
    [string]$OutputDir = ".\DAM_Downloads",

    [Parameter()]
    [string]$CookieHeader,

    [Parameter()]
    [string]$CookieFile
)

# ── Helper: sanitize a title for use as a filename ──────────────────────────
function Get-SafeFileName {
    param([string]$Name)
    # Replace characters not allowed in filenames
    $invalid = [IO.Path]::GetInvalidFileNameChars() -join ''
    $escaped = [Regex]::Escape($invalid)
    $safe    = $Name -replace "[$escaped]", '_'
    # Replace additional problematic characters (semicolons, commas, ampersands, etc.)
    $safe = $safe -replace '[;,&!@#$%^+=\[\]{}()''"""]', '_'
    # Replace non-ASCII characters (accented letters, special symbols, etc.)
    $safe = $safe -replace '[^\x20-\x7E]', '_'
    # Collapse multiple underscores and spaces
    $safe = ($safe -replace '[\s_]+', ' ').Trim()
    # Remove leading/trailing dots (Windows doesn't allow these)
    $safe = $safe.Trim('.')
    # Guard against Windows reserved names (CON, PRN, AUX, NUL, COM1-9, LPT1-9)
    if ($safe -match '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$') {
        $safe = "_$safe"
    }
    # Truncate to 200 chars to leave room for suffix + .psd (max path = 260)
    if ($safe.Length -gt 200) {
        $safe = $safe.Substring(0, 200).Trim()
    }
    # Fallback if nothing remains
    if ([string]::IsNullOrWhiteSpace($safe)) {
        $safe = 'Untitled'
    }
    return $safe
}

# ── Helper: extract subfolder path from URL (everything between lifestyle/[with|without]-product/ and filename) ──
function Get-SubFolderPath {
    param([string]$Url)
    # Match path segments after 'lifestyle/(with-product|without-product)/' up to the filename
    if ($Url -match 'lifestyle/(?:with-product|without-product)/(.+)/[^/]+\.psd') {
        return $Matches[1]
    }
    # Broader fallback: grab everything between /images/ and the filename
    if ($Url -match '/images/(.+)/[^/]+\.psd') {
        return $Matches[1]
    }
    return 'uncategorized'
}

# ── Helper: extract the .psd URL (strip everything after .psd) ─────────────
function Get-PsdUrl {
    param([string]$RawUrl)
    if ($RawUrl -match '^(.*?\.psd)') {
        return $Matches[1]
    }
    return $null
}

# ── Helper: extract and clean the original filename stem from the URL ──────
function Get-CleanedFilenameStem {
    param([string]$PsdUrl)
    # Extract filename without extension
    $stem = [IO.Path]::GetFileNameWithoutExtension($PsdUrl)
    # Remove leading dell- or dellemc-
    $stem = $stem -replace '^dellemc-', ''
    $stem = $stem -replace '^dell-', ''
    # Remove poweredge- anywhere in the name
    $stem = $stem -replace 'poweredge-', ''
    # Rename product code prefixes (order matters: longer prefixes first)
    $stem = $stem -replace '^pexe', 'XE'
    $stem = $stem -replace '^pexr', 'XR'
    $stem = $stem -replace '^per',  'R'
    $stem = $stem -replace '^pet',  'T'
    return $stem
}

# ── Main ────────────────────────────────────────────────────────────────────
$ErrorActionPreference = 'Stop'

if (-not (Test-Path $CsvPath)) {
    Write-Error "CSV file not found: $CsvPath"
    return
}

Write-Host "`n📂 Reading CSV: $CsvPath" -ForegroundColor Cyan
$rows = Import-Csv -Path $CsvPath -WarningAction SilentlyContinue

# Validate required columns
$requiredCols = @('Title', 'DT DAM URL')
foreach ($col in $requiredCols) {
    if ($col -notin $rows[0].PSObject.Properties.Name) {
        Write-Error "Missing required column: '$col'"
        return
    }
}

# ── Build request headers if cookie provided ───────────────────────────────
$requestHeaders = @{}
# Load cookie from file if specified (overrides -CookieHeader)
if (-not [string]::IsNullOrWhiteSpace($CookieFile)) {
    if (Test-Path $CookieFile) {
        $CookieHeader = (Get-Content $CookieFile -Raw).Trim()
        Write-Host "   🔑 Loaded cookie from: $CookieFile" -ForegroundColor DarkGray
    } else {
        Write-Error "Cookie file not found: $CookieFile"
        return
    }
}
if (-not [string]::IsNullOrWhiteSpace($CookieHeader)) {
    # Strip non-ASCII characters that cause header errors
    $CookieHeader = $CookieHeader -replace '[^\x00-\x7F]', ''
    # Remove any trailing/leading quotes (from JSON copy-paste)
    $CookieHeader = $CookieHeader.Trim('"').Trim()
    $requestHeaders['Cookie'] = $CookieHeader
    Write-Host "   🔑 Using provided cookie for authentication" -ForegroundColor DarkGray
}

Write-Host "   Found $($rows.Count) rows" -ForegroundColor DarkGray

# ── Pass 1: Build filename map & handle duplicates ──────────────────────────
# Count how many times each sanitized title appears
$titleCounts = @{}
foreach ($row in $rows) {
    $safe = Get-SafeFileName $row.Title
    if ($titleCounts.ContainsKey($safe)) {
        $titleCounts[$safe]++
    } else {
        $titleCounts[$safe] = 1
    }
}

# For titles that appear more than once, track an index counter
$dupCounters = @{}
foreach ($key in @($titleCounts.Keys)) {
    if ($titleCounts[$key] -gt 1) {
        $dupCounters[$key] = 0
        Write-Host "   ⚠ Duplicate title detected: '$key' (×$($titleCounts[$key]))" -ForegroundColor Yellow
    }
}

# ── Pass 2: Download each asset ────────────────────────────────────────────
$success = 0
$failed  = 0
$skipped = 0

foreach ($row in $rows) {
    $title  = $row.Title
    $rawUrl = $row.'DT DAM URL'

    # Guard: empty or null fields
    if ([string]::IsNullOrWhiteSpace($rawUrl)) {
        Write-Host "   ⏭ Skipping row — empty 'DT DAM URL'" -ForegroundColor DarkYellow
        $skipped++
        continue
    }
    if ([string]::IsNullOrWhiteSpace($title)) {
        Write-Host "   ⚠ Row has empty title, using fallback" -ForegroundColor Yellow
        $title = 'Untitled'
    }

    # Extract clean .psd URL
    $psdUrl = Get-PsdUrl $rawUrl
    if (-not $psdUrl) {
        Write-Host "   ⏭ Skipping '$title' — no .psd URL found in: $rawUrl" -ForegroundColor DarkYellow
        $skipped++
        continue
    }

    # Determine subfolder path from URL and ensure it exists
    $subPath  = Get-SubFolderPath $psdUrl
    $isProduct = $subPath -match '^products/'
    # Strip the top-level 'products/' folder
    $subPath = $subPath -replace '^products/', ''
    $targetDir = Join-Path $OutputDir $subPath
    if (-not (Test-Path $targetDir)) {
        New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
    }

    # Build filename
    # Products (servers etc.): always use cleaned original filename
    # Other assets: use sanitized title, with cleaned filename fallback for duplicates
    if ($isProduct) {
        $cleanStem = Get-CleanedFilenameStem $psdUrl
        $fileName  = "$cleanStem.psd"
    } else {
        $safeName = Get-SafeFileName $title
        if ($dupCounters.ContainsKey($safeName)) {
            $cleanStem = Get-CleanedFilenameStem $psdUrl
            $fileName  = "$cleanStem.psd"
        } else {
            $fileName = "$safeName.psd"
        }
    }

    $outPath = Join-Path $targetDir $fileName

    # Skip if file already exists (resume-friendly)
    if (Test-Path $outPath) {
        Write-Host "   ⏩ [$subPath] $fileName — already exists, skipping" -ForegroundColor DarkCyan
        $skipped++
        continue
    }

    # Download with retry (up to 3 attempts)
    Write-Host "   ⬇ [$subPath] $fileName" -ForegroundColor Green
    Write-Host "     $psdUrl" -ForegroundColor DarkGray

    $downloaded = $false
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            Invoke-WebRequest -Uri $psdUrl -OutFile $outPath -UseBasicParsing -Headers $requestHeaders
            $downloaded = $true
            break
        }
        catch {
            if ($attempt -lt 3) {
                Write-Host "     ⟳ Attempt $attempt failed, retrying in $($attempt * 2)s..." -ForegroundColor Yellow
                Start-Sleep -Seconds ($attempt * 2)
            }
            else {
                Write-Host "     ❌ Failed after 3 attempts: $($_.Exception.Message)" -ForegroundColor Red
                # Clean up partial download
                if (Test-Path $outPath) { Remove-Item $outPath -Force }
            }
        }
    }

    if ($downloaded) { $success++ } else { $failed++ }
}

Write-Host "`n✅ Done! Downloaded: $success | Skipped: $skipped | Failed: $failed" -ForegroundColor Cyan
Write-Host "   Output: $OutputDir`n" -ForegroundColor DarkGray
