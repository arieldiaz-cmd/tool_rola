# TOOL_ROLA — Supply Chain Routing Optimizer

Automates the TOOL_ROLA optimization workflow for MercadoLibre's 3 fulfillment networks: **MCO** (Colombia), **MLC** (Chile), **MLA** (Argentina).

## Usage

```
/tool-rola [command] [site]
```

| Command | Description |
|---------|-------------|
| `update-input [site]` | Reload share destino from BigQuery / Google Sheets |
| `run-optim [site]` | Re-run optimization model for a site |
| `run-output` | Regenerate TOOL_ROLA_OUTPUT table (all sites) |
| `dashboard` | Regenerate HTML dashboard |
| `full [site]` | Full pipeline: input → optim → output → dashboard |
| `checklist` | Run validation checklist on current output |

**Sites**: `MCO`, `MLC`, `MLA`, or omit for all 3.

Examples:
- `/tool-rola full MCO` — end-to-end for Colombia
- `/tool-rola run-optim MLC` — re-optimize Chile only  
- `/tool-rola dashboard` — regenerate HTML dashboard
- `/tool-rola checklist` — validate output integrity

---

## Context

### BigQuery Tables

| Table | Description |
|-------|-------------|
| `meli-bi-data.SBOX_SHIPPINGSOP.SHARE_DESTINO_MCO` | Demand share by zone — Colombia |
| `meli-bi-data.SBOX_SHIPPINGSOP.SHARE_DESTINO_MLC` | Demand share by zone — Chile |
| `meli-bi-data.SBOX_SHIPPINGSOP.SHARE_DESTINO_MLA` | Demand share by zone — Argentina |
| `meli-bi-data.SBOX_SHIPPINGSOP.PENETRACION_ROLA_MCO` | Penetration targets — Colombia |
| `meli-bi-data.SBOX_SHIPPINGSOP.PENETRACION_ROLA_MLC` | Penetration targets — Chile |
| `meli-bi-data.SBOX_SHIPPINGSOP.PENETRACION_ROLA_MLA` | Penetration targets — Argentina |
| `meli-bi-data.SBOX_SHIPPINGSOP.OPTIM_ROUTING_MCO_FULL` | Optimization output — Colombia |
| `meli-bi-data.SBOX_SHIPPINGSOP.OPTIM_ROUTING_MLC_FULL` | Optimization output — Chile |
| `meli-bi-data.SBOX_SHIPPINGSOP.OPTIM_ROUTING_MLA_FULL` | Optimization output — Argentina |
| `meli-bi-data.SBOX_SHIPPINGSOP.TOOL_ROLA_OUTPUT` | Final unified output table |
| `meli-bi-data.WHOWNER.DM_SOP_OUTPUT_OUTBOUND_IBP` | IBP source (origin volumes) |

### IBP Source
- Filter: `VERSION_IBP = MAX(VERSION_IBP)`, `SCENARIO_TYPE = 'BASELINE'`, `PICKING_TYPE = 'FULL'`
- Period: 2026–2027 real data

### Warehouse → Zone Mapping
**MCO**: COAN01→COAN, COAT01→COAT, COBO01→COBO, COCU02→COCU, COVA01→COVA  
**MLC**: CLAN01→CLAN, CLBB02→CLBB, CLCO01→CLCO, CLRM03/04/05→CLRM  
**MLA**: ARBA01/02/03/04→ARBA, ARCO01→ARCO

### IBP Period by Site
- **MCO**: Jun-26 → Dec-27
- **MLC**: Aug-26 → Dec-27 (CLBB02 Aug-26 synthesized from Sep-26)
- **MLA**: Jun-26 → Dec-27 (ARCO01 from Sep-27 real data)

### Special Model Rules
- `X_LOCAL = LEAST(0.9, P_TARGET × S / V_ZONE)` — local routing fraction
- **MCO COAT ramp**: Apr-27 begins 8% ramp (steals share from COCU over 4 months)
- **MLA ARBA**: P_TARGET = 1.0 (100% penetration) until ARCO zone exists in share destino
- **MLA ARCO IBP**: real gradual ramp Sep-Dec 2027
- **MLC CLAN**: starts Aug-26 (no Jul-26 IBP or share destino data)
- **MCO**: COCU03 excluded entirely

---

## Step-by-Step Execution

### 1. update-input [site]

Load share destino from Google Sheets into BigQuery.

Google Sheets file ID: `1AbUKMf5oYZlPdCOxdvN7u2aPpHj4B35qnoEPXavBNUQ`
- Sheet MCO: gid=0
- Sheet MLC: gid=1772273930  
- Sheet MLA: (third data sheet)

For each site, download the XLSX with Google Drive MCP, extract the relevant sheet with Python/openpyxl, filter `PICKING_TYPE='FULL'`, and upload to `SHARE_DESTINO_{SITE}` with:
```
bq load --replace --source_format=CSV --skip_leading_rows=1 \
  meli-bi-data:SBOX_SHIPPINGSOP.SHARE_DESTINO_{SITE} {csv_file} \
  "SITE:STRING,YEAR_NUMBER:INTEGER,MONTH_NUMBER:INTEGER,TIPO_PRODUCTO:STRING,INICIATIVA:STRING,TIPO_LOGISTICO:STRING,DIMENSION_ITEM:STRING,PICKING_TYPE:STRING,ZONA_DESTINO:STRING,PCT_SIS:FLOAT64"
```

Verify with:
```sql
SELECT COUNT(*) AS FILAS, MIN(YEAR_NUMBER*100+MONTH_NUMBER) AS PRIMER_MES,
  MAX(YEAR_NUMBER*100+MONTH_NUMBER) AS ULTIMO_MES,
  STRING_AGG(DISTINCT ZONA_DESTINO ORDER BY ZONA_DESTINO) AS ZONAS
FROM `meli-bi-data.SBOX_SHIPPINGSOP.SHARE_DESTINO_{SITE}`
WHERE PICKING_TYPE='FULL'
```

### 2. run-optim [site]

Run the optimization SQL for the site. SQL files are in `sql/optim_{site_lower}.sql`. Execute with:
```
bq query --use_legacy_sql=false < sql/optim_{site}.sql
```

After running, verify warehouses and first month:
```sql
SELECT WAREHOUSE, MIN(FORMAT('%d-%02d',YEAR,MONTH)) AS PRIMER_MES,
  COUNT(DISTINCT FORMAT('%d-%02d',YEAR,MONTH)) AS MESES
FROM `meli-bi-data.SBOX_SHIPPINGSOP.OPTIM_ROUTING_{SITE}_FULL`
GROUP BY 1 ORDER BY 2,1
```

### 3. run-output

Execute `sql/tool_rola_output.sql`:
```
bq query --use_legacy_sql=false < sql/tool_rola_output.sql
```

The output uses `FORMAT('%02d/%d', MONTH, YEAR) AS ANO_MES` (MM/AAAA format).

### 4. dashboard

Run the PowerShell script:
```
.\scripts\tool_rola_dashboard.ps1
```

Output: `$env:TEMP\tool_rola_dashboard.html`

To share, upload to Google Drive using the Google Drive MCP `create_file` tool with `contentMimeType=text/html` and `disableConversionToGoogleType=true`.

### 5. checklist

Run these validation queries:

**C1 — Routing fractions sum to 1:**
```sql
SELECT COUNT(*) AS FAILS FROM (
  SELECT SITE,ANO_MES,ZO,WAREHOUSE,INICIATIVA,TIPOLOGIA,TIPO_PRODUTO,DIMENSION_ITEM,
    ABS(SUM(SHARE_FC)-1) AS DIFF
  FROM `meli-bi-data.SBOX_SHIPPINGSOP.TOOL_ROLA_OUTPUT`
  GROUP BY 1,2,3,4,5,6,7,8
  HAVING ABS(SUM(SHARE_FC)-1)>0.001
)
```

**C2 — No negatives:**
```sql
SELECT COUNT(*) AS FAILS FROM `meli-bi-data.SBOX_SHIPPINGSOP.TOOL_ROLA_OUTPUT`
WHERE VOL_FC<0 OR SIS<0 OR SHARE_FC<0
```

**C3 — Volumes by site/year:**
```sql
SELECT SITE, EXTRACT(YEAR FROM MES) AS ANO,
  COUNT(DISTINCT WAREHOUSE) AS N_WH,
  COUNT(DISTINCT ANO_MES) AS N_MESES,
  ROUND(SUM(VOL_FC)/1000000,1) AS VOL_M
FROM `meli-bi-data.SBOX_SHIPPINGSOP.TOOL_ROLA_OUTPUT`
GROUP BY 1,2 ORDER BY 1,2
```

**C4 — New FCs open correct month:**
```sql
SELECT WAREHOUSE, MIN(ANO_MES) AS PRIMER
FROM `meli-bi-data.SBOX_SHIPPINGSOP.TOOL_ROLA_OUTPUT`
WHERE WAREHOUSE IN ('ARCO01','CLRM05','CLAN01','CLBB02')
GROUP BY 1 ORDER BY 2
```
Expected: CLAN01/CLBB02 → Aug-26, ARCO01/CLRM05 → Sep-27

**C5 — No COCU03:**
```sql
SELECT COUNT(*) FROM `meli-bi-data.SBOX_SHIPPINGSOP.TOOL_ROLA_OUTPUT`
WHERE WAREHOUSE='COCU03'
```
Expected: 0

**C6 — ARBA 100% penetration before ARCO:**
```sql
SELECT YEAR,MONTH,ZONA_ORIGEN,ROUND(PENETRACION_PCT,2) AS PENET
FROM `meli-bi-data.SBOX_SHIPPINGSOP.OPTIM_ROUTING_MLA_FULL`
WHERE ZONA_ORIGEN='ARBA' AND YEAR=2026
GROUP BY 1,2,3,4 ORDER BY 1,2
```
Expected: 100% for all 2026 months.

---

## Output Table Schema

`meli-bi-data.SBOX_SHIPPINGSOP.TOOL_ROLA_OUTPUT`

| Column | Description |
|--------|-------------|
| SITE | MCO / MLC / MLA |
| MES | DATE (first day of month) |
| ANO | Year |
| ANO_MES | MM/AAAA format |
| INICIATIVA | 1P / 3P |
| TIPOLOGIA | TOT / NON_TOT |
| TIPO_PRODUTO | GENERAL / SPM / etc. |
| DIMENSION_ITEM | GM / etc. |
| ZO | Zona Origen |
| WAREHOUSE | Warehouse code |
| ZD | Zona Destino |
| VOL_FC | Origin volume (IBP) |
| SUM_VOL_ZO | Total zone origin volume |
| SHARE | Warehouse share within zone |
| FULFILLED | OK (ZO=ZD) / NOT_OK (ZO≠ZD) |
| NOT_OKS_PERCENTAGE | Routing fraction to destination |
| SIS | Routed volume = VOL_FC × SHARE_FC |
| SHARE_FC | Normalized routing fraction |
| UPLOAD_DATETIME_UTC | Timestamp |

---

## KPI Definitions

- **Share Origen**: % of total routed volume leaving from each zone
- **Share Destino**: % of total routed volume arriving at each zone  
- **Penetración** (ZD perspective): `VOL_ROUTED[ZO=ZD] / V_ZD` — diagonal of coverage matrix
- **NOT OK** (ZO perspective): `SUM(VOL_ROUTED where ZO≠ZD) / V_ZO` — % routed outside home zone

---

## Key Business Rules & Known Structural Behaviors

1. **COAN/COAT/COVA NOT OK target**: 15–25% (tuned via PENETRACION_ROLA_MCO)
2. **CLRM NOT OK**: structurally high (~28–36%) — RM serves all Chile regions
3. **ARBA NOT OK = 0%** before ARCO opens — only one zone, nowhere else to route
4. **ARCO NOT OK Sep-27**: ~5% structural (V_ZONE_ARCO tiny at opening vs large S_ARCO)
5. **CLRM→CLRM rises progressively**: new regional zones (CLAN/CLBB/CLCO) extract demand that was historically absorbed by RM
6. **MCO COAT ramp Apr-27**: share steals from COCU: COAT -8% over 4 months, COCU +8%
