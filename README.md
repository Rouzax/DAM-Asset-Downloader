# DAM-Asset-Downloader

PowerShell script to bulk download PSD assets from an Adobe Experience Manager (AEM) DAM instance using CSV metadata exports.

## Features

- **CSV-driven**: reads standard AEM DAM metadata CSV exports
- **Smart folder structure**: dynamically creates subfolders based on the DAM URL path
- **Intelligent file naming**:
  - Product assets (servers, etc.): uses cleaned original filename with prefix normalization
  - Lifestyle/background assets: uses the asset Title, falling back to original filename for duplicates
- **Filename cleanup**: strips `dell-`/`dellemc-` prefixes, converts product codes (`pexe` → `XE`, `pexr` → `XR`, `per` → `R`, `pet` → `T`), removes `poweredge-`
- **Resume-friendly**: skips files that already exist on disk
- **Retry with backoff**: retries failed downloads up to 3 times with exponential backoff
- **Cookie authentication**: supports authenticated downloads via cookie header or cookie file
- **Safe filenames**: full Windows filename sanitization (invalid chars, reserved names, length limits, non-ASCII)

## Requirements

- PowerShell 5.1+ (Windows) or PowerShell 7+ (cross-platform)
- Network access to the DAM instance

## Usage

### Basic (unauthenticated)

```powershell
.\Download-DamAssets.ps1 -CsvPath ".\Metadata.csv" -OutputDir ".\Downloads"
```

### With cookie authentication (inline)

```powershell
.\Download-DamAssets.ps1 -CsvPath ".\Metadata.csv" -OutputDir ".\Downloads" -CookieHeader "session_id=abc123; auth_token=xyz789"
```

### With cookie file (recommended for long cookies)

```powershell
.\Download-DamAssets.ps1 -CsvPath ".\Metadata.csv" -OutputDir ".\Downloads" -CookieFile ".\dam-cookie.txt"
```

## Getting the Cookie

1. Open the DAM in your browser and log in
2. Press **F12** → **Network** tab
3. Click on any request to the DAM
4. In the **Headers** tab, find `Cookie:` under **Request Headers**
5. Copy the full value and either:
   - Pass it with `-CookieHeader`
   - Save it to a text file and use `-CookieFile`

> **Note**: Cookies expire. If downloads start failing, grab a fresh cookie from the browser.

## CSV Requirements

The script expects a CSV with at least these columns:

| Column | Description |
|---|---|
| `Title` | Asset title (used for filename on non-product assets) |
| `DT DAM URL` | Full DAM URL containing the `.psd` path |

Additional columns like `Product Name` are optional and used for context when available.

## Output Structure

The script mirrors the DAM folder hierarchy locally:

```
OutputDir/
├── servers/
│   └── poweredge/
│       ├── xr8720t/
│       │   ├── xr8720t-server-c-00000ff-chassis-gy.psd
│       │   └── xr8720t-server-c-45045lf-no-bezel-node-optimized-gy.psd
│       └── xe9780l/
│           └── XE9780l-server-rack-front-straight-door.psd
├── things/
│   └── backgrounds/
│       └── abstract/
│           ├── Wavy Sheets Turquoise.psd
│           └── High Resolution Full Frame Blurry Wave.psd
└── places/
    └── landscapes/
        └── mountains/
            └── Scenic View of Mountains.psd
```

## Parameters

| Parameter | Required | Default | Description |
|---|---|---|---|
| `-CsvPath` | Yes | — | Path to the metadata CSV file |
| `-OutputDir` | No | `.\DAM_Downloads` | Root output directory |
| `-CookieHeader` | No | — | Cookie string for authenticated downloads |
| `-CookieFile` | No | — | Path to a text file containing the cookie string |
