# =============================================================================
# TOOL_ROLA Dashboard Generator
# Generates a 2-tab HTML dashboard (MCO and MLC) for supply chain KPIs
# =============================================================================

$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Web

$OutputHtml = "$env:TEMP\tool_rola_dashboard.html"

Write-Host "=== TOOL_ROLA Dashboard Generator ===" -ForegroundColor Cyan
Write-Host "Output: $OutputHtml"
Write-Host ""

# =============================================================================
# HELPER: Write SQL to temp file with ASCII encoding (no BOM)
# =============================================================================
function Write-SqlFile {
    param([string]$Path, [string]$Sql)
    [System.IO.File]::WriteAllText($Path, $Sql, [System.Text.Encoding]::ASCII)
}

# =============================================================================
# HELPER: Run BQ query from a SQL file, return raw output lines
# =============================================================================
function Invoke-BqQuery {
    param([string]$SqlPath, [string]$Label)
    Write-Host "  Running: $Label ..." -NoNewline
    $result = & cmd /c "bq query --use_legacy_sql=false --format=csv < ""$SqlPath"" 2>&1"
    Write-Host " done." -ForegroundColor Green
    return $result
}

# =============================================================================
# HELPER: Parse CSV output from BQ (filter out progress/info lines)
# =============================================================================
function Parse-BqCsv {
    param([string[]]$Lines)
    $csvLines = $Lines | Where-Object {
        $_ -match '^[A-Za-z0-9"_,.\-]' -and
        $_ -notmatch '^\s*(Waiting|Current|Job|Processed|Bytes|Billed|Cache|Creation|Start|End|Total|In queue|Table|File|Request|Moved)\s' -and
        $_ -notmatch '^\s*$'
    }
    if ($csvLines.Count -lt 2) { return @() }

    $headers = $csvLines[0] -split ','
    $headers = $headers | ForEach-Object { $_.Trim().Trim('"') }

    $records = @()
    for ($i = 1; $i -lt $csvLines.Count; $i++) {
        $line = $csvLines[$i]
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $values = $line -split ','
        $ht = @{}
        for ($j = 0; $j -lt $headers.Count; $j++) {
            $val = if ($j -lt $values.Count) { $values[$j].Trim().Trim('"') } else { '' }
            $ht[$headers[$j]] = $val
        }
        $records += $ht
    }
    return $records
}

# =============================================================================
# SQL QUERY BUILDERS
# =============================================================================

function Build-ShareOrigenSql {
    param([string]$Table, $Periods)
    $selects = $Periods | ForEach-Object {
        $y = $_.Year; $m = $_.Month; $col = $_.Col -replace '-','_'
        "  ROUND(SUM(IF(YEAR=$y AND MONTH=$m, VOL_ROUTED, 0)) / NULLIF(SUM(SUM(IF(YEAR=$y AND MONTH=$m, VOL_ROUTED, 0))) OVER (), 0) * 100, 2) AS ``$col``"
    }
    $selectStr = $selects -join ",`n"
    $sql = @"
SELECT
  ZONA_ORIGEN AS ZONA,
$selectStr
FROM ``$Table``
GROUP BY ZONA_ORIGEN
ORDER BY ZONA_ORIGEN
"@
    return $sql
}

function Build-ShareDestinoSql {
    param([string]$Table, $Periods)
    $selects = $Periods | ForEach-Object {
        $y = $_.Year; $m = $_.Month; $col = $_.Col -replace '-','_'
        "  ROUND(SUM(IF(YEAR=$y AND MONTH=$m, VOL_ROUTED, 0)) / NULLIF(SUM(SUM(IF(YEAR=$y AND MONTH=$m, VOL_ROUTED, 0))) OVER (), 0) * 100, 2) AS ``$col``"
    }
    $selectStr = $selects -join ",`n"
    $sql = @"
SELECT
  ZONA_DESTINO AS ZONA,
$selectStr
FROM ``$Table``
GROUP BY ZONA_DESTINO
ORDER BY ZONA_DESTINO
"@
    return $sql
}

function Build-PenetracionSql {
    param([string]$Table, $Periods)
    $selects = $Periods | ForEach-Object {
        $y = $_.Year; $m = $_.Month; $col = $_.Col -replace '-','_'
        "  MAX(IF(YEAR=$y AND MONTH=$m AND ZONA_ORIGEN=ZONA_DESTINO, PENETRACION_PCT, NULL)) AS ``$col``"
    }
    $selectStr = $selects -join ",`n"
    $sql = @"
SELECT
  ZONA_DESTINO AS ZONA,
$selectStr
FROM ``$Table``
GROUP BY ZONA_DESTINO
ORDER BY ZONA_DESTINO
"@
    return $sql
}

function Build-NotOkSql {
    param([string]$Table, $Periods)
    $selects = $Periods | ForEach-Object {
        $y = $_.Year; $m = $_.Month; $col = $_.Col -replace '-','_'
        "  MAX(IF(YEAR=$y AND MONTH=$m, NOTOK_PCT, NULL)) AS ``$col``"
    }
    $selectStr = $selects -join ",`n"
    $sql = @"
WITH nok AS (
  SELECT YEAR, MONTH, ZONA_ORIGEN,
    SUM(CASE WHEN ZONA_ORIGEN = ZONA_DESTINO THEN 0 ELSE VOL_ROUTED END)
      / NULLIF(SUM(VOL_ROUTED), 0) * 100 AS NOTOK_PCT
  FROM ``$Table``
  GROUP BY YEAR, MONTH, ZONA_ORIGEN
)
SELECT
  ZONA_ORIGEN AS ZONA,
$selectStr
FROM nok
GROUP BY ZONA_ORIGEN
ORDER BY ZONA_ORIGEN
"@
    return $sql
}

# =============================================================================
# COLOR FUNCTIONS
# =============================================================================

function Get-BlueColor {
    param([double]$Value, [double]$Min, [double]$Max)
    if ($Max -le $Min) { return '#1a2a4a' }
    $ratio = [Math]::Max(0, [Math]::Min(1, ($Value - $Min) / ($Max - $Min)))
    $r = [int](10 + $ratio * 40)
    $g = [int](30 + $ratio * 80)
    $b = [int](80 + $ratio * 160)
    return "#{0:X2}{1:X2}{2:X2}" -f $r, $g, $b
}

function Get-GreenColor {
    param([double]$Value, [double]$Min, [double]$Max)
    if ($Max -le $Min) { return '#1a2a1a' }
    $ratio = [Math]::Max(0, [Math]::Min(1, ($Value - $Min) / ($Max - $Min)))
    # Low = red, High = green
    $r = [int](180 - $ratio * 160)
    $g = [int](40 + $ratio * 160)
    $b = [int](40)
    return "#{0:X2}{1:X2}{2:X2}" -f $r, $g, $b
}

function Get-RedColor {
    param([double]$Value, [double]$Min, [double]$Max)
    if ($Max -le $Min) { return '#2a1a1a' }
    $ratio = [Math]::Max(0, [Math]::Min(1, ($Value - $Min) / ($Max - $Min)))
    # Low = ok (dark), High = red
    $r = [int](40 + $ratio * 180)
    $g = [int](40 - $ratio * 20)
    $b = [int](40 - $ratio * 20)
    $g = [Math]::Max(0, $g)
    $b = [Math]::Max(0, $b)
    return "#{0:X2}{1:X2}{2:X2}" -f $r, $g, $b
}

# =============================================================================
# PIVOT TABLE HTML BUILDER
# =============================================================================

function Build-PivotTable {
    param(
        [array]$Data,
        [string[]]$Months,
        [scriptblock]$ColorFn,
        [string]$Fmt,
        [switch]$ShowZero   # if set, render 0.0% instead of —
    )

    if ($Data.Count -eq 0) {
        return '<p style="color:#ff6b6b;padding:16px;">No data available.</p>'
    }

    # Collect all numeric values for color scaling
    $allValues = @()
    foreach ($row in $Data) {
        foreach ($m in $Months) {
            $v = $row[$m]
            if (-not [string]::IsNullOrWhiteSpace($v) -and $v -ne 'null') {
                $num = 0.0
                if ([double]::TryParse($v, [System.Globalization.NumberStyles]::Float,
                    [System.Globalization.CultureInfo]::InvariantCulture, [ref]$num)) {
                    if ($num -ne 0) { $allValues += $num }
                }
            }
        }
    }

    $minVal = if ($allValues.Count -gt 0) { ($allValues | Measure-Object -Minimum).Minimum } else { 0 }
    $maxVal = if ($allValues.Count -gt 0) { ($allValues | Measure-Object -Maximum).Maximum } else { 1 }

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<div class="table-wrapper"><table class="pivot-table"><thead><tr>')
    [void]$sb.Append('<th>ZONA</th>')
    foreach ($m in $Months) {
        [void]$sb.Append("<th>$m</th>")
    }
    [void]$sb.Append('</tr></thead><tbody>')

    foreach ($row in $Data) {
        [void]$sb.Append('<tr>')
        $zona = [System.Web.HttpUtility]::HtmlEncode($row['ZONA'])
        [void]$sb.Append("<td class='zona-cell'>$zona</td>")

        foreach ($m in $Months) {
            $raw = $row[$m]
            $isEmpty = [string]::IsNullOrWhiteSpace($raw) -or $raw -eq 'null' -or $raw -eq 'NULL'
            $num = 0.0
            $parsed = $false
            if (-not $isEmpty) {
                $parsed = [double]::TryParse($raw, [System.Globalization.NumberStyles]::Float,
                    [System.Globalization.CultureInfo]::InvariantCulture, [ref]$num)
            }

            if ($isEmpty -or (-not $parsed) -or ($Fmt -eq 'pct' -and $num -eq 0 -and -not $ShowZero)) {
                [void]$sb.Append('<td class="empty-cell">&#8212;</td>')
            } else {
                $bg = & $ColorFn $num $minVal $maxVal
                if ($Fmt -eq 'pct') {
                    $display = "{0:F2}%" -f $num
                } else {
                    $display = "{0:F2}" -f $num
                }
                [void]$sb.Append("<td style='background:$bg;color:#e8eaf6;text-align:right;'>$display</td>")
            }
        }
        [void]$sb.Append('</tr>')
    }

    [void]$sb.Append('</tbody></table></div>')
    return $sb.ToString()
}

# =============================================================================
# MAIN: DEFINE SITES
# =============================================================================

$monthNames = @{1='Jan';2='Feb';3='Mar';4='Apr';5='May';6='Jun';7='Jul';8='Aug';9='Sep';10='Oct';11='Nov';12='Dec'}
function Make-Periods([int[]]$years2026, [int[]]$years2027) {
    $p = @()
    foreach ($m in $years2026) { $p += @{Year=2026; Month=$m; Col="$($monthNames[$m])-26"} }
    foreach ($m in $years2027) { $p += @{Year=2027; Month=$m; Col="$($monthNames[$m])-27"} }
    return $p
}

$sites = @(
    @{
        Id      = 'mco'
        Label   = 'MCO'
        Table   = 'meli-bi-data.SBOX_SHIPPINGSOP.OPTIM_ROUTING_MCO_FULL'
        Periods = Make-Periods @(6,7,8,9,10,11,12) @(1,2,3,4,5,6,7,8,9,10,11,12)
    },
    @{
        Id      = 'mlc'
        Label   = 'MLC'
        Table   = 'meli-bi-data.SBOX_SHIPPINGSOP.OPTIM_ROUTING_MLC_FULL'
        Periods = Make-Periods @(8,9,10,11,12) @(1,2,3,4,5,6,7,8,9,10,11,12)
    },
    @{
        Id      = 'mla'
        Label   = 'MLA'
        Table   = 'meli-bi-data.SBOX_SHIPPINGSOP.OPTIM_ROUTING_MLA_FULL'
        Periods = Make-Periods @(6,7,8,9,10,11,12) @(1,2,3,4,5,6,7,8,9,10,11,12)
    }
)

# =============================================================================
# MAIN: BUILD AND RUN QUERIES
# =============================================================================

$siteData = @{}

foreach ($site in $sites) {
    Write-Host "--- $($site.Label) queries ---" -ForegroundColor Yellow

    $tmpBase = "$env:TEMP\tool_rola_$($site.Id)"
    $siteData[$site.Id] = @{}

    # Q1 Share Origen
    $sqlPath = "${tmpBase}_q1_share_origen.sql"
    $sql = Build-ShareOrigenSql -Table $site.Table -Periods $site.Periods
    Write-SqlFile -Path $sqlPath -Sql $sql
    $raw = Invoke-BqQuery -SqlPath $sqlPath -Label "$($site.Label) Q1 Share Origen"
    $siteData[$site.Id]['ShareOrigen'] = Parse-BqCsv -Lines $raw

    # Q2 Share Destino
    $sqlPath = "${tmpBase}_q2_share_destino.sql"
    $sql = Build-ShareDestinoSql -Table $site.Table -Periods $site.Periods
    Write-SqlFile -Path $sqlPath -Sql $sql
    $raw = Invoke-BqQuery -SqlPath $sqlPath -Label "$($site.Label) Q2 Share Destino"
    $siteData[$site.Id]['ShareDestino'] = Parse-BqCsv -Lines $raw

    # Q3 Penetracion
    $sqlPath = "${tmpBase}_q3_penetracion.sql"
    $sql = Build-PenetracionSql -Table $site.Table -Periods $site.Periods
    Write-SqlFile -Path $sqlPath -Sql $sql
    $raw = Invoke-BqQuery -SqlPath $sqlPath -Label "$($site.Label) Q3 Penetracion"
    $siteData[$site.Id]['Penetracion'] = Parse-BqCsv -Lines $raw

    # Q4 NOT OK
    $sqlPath = "${tmpBase}_q4_notok.sql"
    $sql = Build-NotOkSql -Table $site.Table -Periods $site.Periods
    Write-SqlFile -Path $sqlPath -Sql $sql
    $raw = Invoke-BqQuery -SqlPath $sqlPath -Label "$($site.Label) Q4 NOT OK"
    $siteData[$site.Id]['NotOk'] = Parse-BqCsv -Lines $raw
}

Write-Host ""
Write-Host "All queries complete. Building HTML..." -ForegroundColor Cyan

# =============================================================================
# HTML BUILDER
# =============================================================================

function Build-SiteHtml {
    param($SiteId, $SiteLabel, $MonthCols, $Data)

    $blueScriptBlock  = { param($v,$mn,$mx) Get-BlueColor  $v $mn $mx }
    $greenScriptBlock = { param($v,$mn,$mx) Get-GreenColor $v $mn $mx }
    $redScriptBlock   = { param($v,$mn,$mx) Get-RedColor   $v $mn $mx }

    $shareOrigenHtml  = Build-PivotTable -Data $Data['ShareOrigen']  -Months $MonthCols -ColorFn $blueScriptBlock  -Fmt 'pct'
    $shareDestinoHtml = Build-PivotTable -Data $Data['ShareDestino'] -Months $MonthCols -ColorFn $blueScriptBlock  -Fmt 'pct'
    $penetracionHtml  = Build-PivotTable -Data $Data['Penetracion']  -Months $MonthCols -ColorFn $greenScriptBlock -Fmt 'pct'
    $notOkHtml        = Build-PivotTable -Data $Data['NotOk']        -Months $MonthCols -ColorFn $redScriptBlock   -Fmt 'pct' -ShowZero

    return @"
<div id="tab-$SiteId" class="tab-content$(if($SiteId -eq 'mco'){' active'} else {''})">
  <main class="dashboard-grid">
    <section class="chart-card">
      <h2 class="chart-title">Share Origen <span class="site-badge">$SiteLabel</span></h2>
      <p class="chart-desc">% del volumen total enrutado desde cada zona de origen por mes</p>
      $shareOrigenHtml
    </section>
    <section class="chart-card">
      <h2 class="chart-title">Share Destino <span class="site-badge">$SiteLabel</span></h2>
      <p class="chart-desc">% del volumen total enrutado hacia cada zona de destino por mes</p>
      $shareDestinoHtml
    </section>
    <section class="chart-card">
      <h2 class="chart-title">Penetracion <span class="site-badge">$SiteLabel</span></h2>
      <p class="chart-desc">Penetracion pct (ZONA_ORIGEN = ZONA_DESTINO) por zona y mes</p>
      $penetracionHtml
    </section>
    <section class="chart-card">
      <h2 class="chart-title">NOT OK <span class="site-badge">$SiteLabel</span></h2>
      <p class="chart-desc">% volumen enrutado fuera de zona (ZONA_ORIGEN != ZONA_DESTINO) por mes</p>
      $notOkHtml
    </section>
  </main>
</div>
"@
}

$mcoHtml = Build-SiteHtml -SiteId 'mco' -SiteLabel 'MCO' -MonthCols ($sites[0].Periods | ForEach-Object { $_.Col -replace '-','_' }) -Data $siteData['mco']
$mlcHtml = Build-SiteHtml -SiteId 'mlc' -SiteLabel 'MLC' -MonthCols ($sites[1].Periods | ForEach-Object { $_.Col -replace '-','_' }) -Data $siteData['mlc']
$mlaHtml = Build-SiteHtml -SiteId 'mla' -SiteLabel 'MLA' -MonthCols ($sites[2].Periods | ForEach-Object { $_.Col -replace '-','_' }) -Data $siteData['mla']

$generatedAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')

$html = @"
<!DOCTYPE html>
<html lang="es">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>TOOL_ROLA Dashboard</title>
  <style>
    *, *::before, *::after { box-sizing: border-box; margin: 0; padding: 0; }

    body {
      font-family: 'Segoe UI', Arial, sans-serif;
      background: #0d0d1a;
      color: #c8d0e8;
      min-height: 100vh;
    }

    /* ---- Header ---- */
    header {
      background: linear-gradient(135deg, #111130 0%, #0d1b3e 50%, #111130 100%);
      border-bottom: 1px solid #2a3a6a;
      padding: 20px 32px;
      display: flex;
      align-items: center;
      gap: 16px;
    }
    .header-title {
      font-size: 24px;
      font-weight: 700;
      color: #8fb3ff;
      letter-spacing: 3px;
      text-transform: uppercase;
    }
    .header-subtitle {
      font-size: 12px;
      color: #5a7ab5;
      margin-top: 4px;
      letter-spacing: 1px;
    }
    .header-dot {
      width: 8px;
      height: 8px;
      background: #4a8fff;
      border-radius: 50%;
      box-shadow: 0 0 8px #4a8fff;
    }

    /* ---- Tab navigation ---- */
    .tab-nav {
      display: flex;
      gap: 8px;
      padding: 12px 32px;
      background: #0d0d1a;
      border-bottom: 1px solid #1a2a4a;
    }
    .tab-btn {
      padding: 8px 24px;
      border: 1px solid #4a6fa5;
      background: transparent;
      color: #8fb3ff;
      cursor: pointer;
      border-radius: 4px;
      font-size: 14px;
      font-weight: 600;
      letter-spacing: 1px;
      transition: background 0.2s, color 0.2s, border-color 0.2s;
    }
    .tab-btn:hover {
      background: #1a2a4a;
      color: #b8d0ff;
    }
    .tab-btn.active {
      background: #2a4080;
      color: #fff;
      border-color: #5a8fff;
      box-shadow: 0 0 8px rgba(90,143,255,0.3);
    }
    .tab-content { display: none; }
    .tab-content.active { display: block; }

    /* ---- Dashboard grid: 2x2 ---- */
    .dashboard-grid {
      display: grid;
      grid-template-columns: 1fr 1fr;
      gap: 20px;
      padding: 24px 32px;
      max-width: 1800px;
      margin: 0 auto;
    }

    @media (max-width: 1100px) {
      .dashboard-grid { grid-template-columns: 1fr; }
    }

    /* ---- Chart card ---- */
    .chart-card {
      background: #111130;
      border: 1px solid #1e2e5a;
      border-radius: 8px;
      padding: 20px;
      overflow: hidden;
    }
    .chart-title {
      font-size: 15px;
      font-weight: 700;
      color: #8fb3ff;
      text-transform: uppercase;
      letter-spacing: 2px;
      margin-bottom: 6px;
      display: flex;
      align-items: center;
      gap: 10px;
    }
    .site-badge {
      font-size: 11px;
      background: #1a3060;
      color: #6a9fff;
      border: 1px solid #2a4a8a;
      border-radius: 3px;
      padding: 2px 7px;
      letter-spacing: 1px;
    }
    .chart-desc {
      font-size: 11px;
      color: #4a6090;
      margin-bottom: 14px;
    }

    /* ---- Pivot table ---- */
    .table-wrapper {
      overflow-x: auto;
    }
    .pivot-table {
      border-collapse: collapse;
      width: 100%;
      font-size: 12px;
    }
    .pivot-table thead tr {
      background: #0a1020;
    }
    .pivot-table th {
      padding: 7px 10px;
      color: #6a8fc8;
      font-weight: 600;
      text-align: center;
      letter-spacing: 1px;
      border-bottom: 1px solid #1e2e5a;
      white-space: nowrap;
    }
    .pivot-table th:first-child {
      text-align: left;
    }
    .pivot-table td {
      padding: 6px 10px;
      border-bottom: 1px solid #0f1828;
      text-align: center;
      white-space: nowrap;
      font-variant-numeric: tabular-nums;
    }
    .pivot-table tbody tr:hover td {
      filter: brightness(1.25);
    }
    .zona-cell {
      text-align: left !important;
      color: #8098c8;
      font-weight: 600;
      min-width: 120px;
    }
    .empty-cell {
      color: #2a3a5a !important;
      background: #0d0d1a !important;
    }

    /* ---- Footer ---- */
    footer {
      text-align: center;
      padding: 20px;
      color: #2a3a5a;
      font-size: 11px;
      letter-spacing: 1px;
      border-top: 1px solid #111128;
      margin-top: 8px;
    }
    footer span {
      color: #3a5a9a;
    }

    /* ---- Scrollbar ---- */
    ::-webkit-scrollbar { width: 6px; height: 6px; }
    ::-webkit-scrollbar-track { background: #0d0d1a; }
    ::-webkit-scrollbar-thumb { background: #2a3a6a; border-radius: 3px; }
    ::-webkit-scrollbar-thumb:hover { background: #3a5a9a; }
  </style>
</head>
<body>

<header>
  <div class="header-dot"></div>
  <div>
    <div class="header-title">TOOL_ROLA</div>
    <div class="header-subtitle">Supply Chain Optimization KPIs &mdash; Auto-generated $generatedAt</div>
  </div>
</header>

<nav class="tab-nav">
  <button class="tab-btn active" onclick="showTab('mco', event)">MCO</button>
  <button class="tab-btn" onclick="showTab('mlc', event)">MLC</button>
  <button class="tab-btn" onclick="showTab('mla', event)">MLA</button>
</nav>

$mcoHtml

$mlcHtml

$mlaHtml

<footer>
  <span>meli-bi-data.SBOX_SHIPPINGSOP</span> &middot; TOOL_ROLA &middot; Auto-generated
</footer>

<script>
  function showTab(t, e) {
    document.querySelectorAll('.tab-content').forEach(function(el) {
      el.classList.remove('active');
    });
    document.querySelectorAll('.tab-btn').forEach(function(el) {
      el.classList.remove('active');
    });
    document.getElementById('tab-' + t).classList.add('active');
    var btn = e ? e.target : document.querySelector('.tab-btn');
    if (btn) btn.classList.add('active');
  }
</script>

</body>
</html>
"@

# =============================================================================
# WRITE OUTPUT FILE
# =============================================================================

[System.IO.File]::WriteAllText($OutputHtml, $html, [System.Text.Encoding]::UTF8)

Write-Host ""
Write-Host "HTML saved to: $OutputHtml" -ForegroundColor Green
