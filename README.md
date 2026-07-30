# TOOL_ROLA â€” Supply Chain Routing Optimizer

Claude Code skill for MercadoLibre's supply chain routing optimization across 3 countries.

## What it does

TOOL_ROLA calculates optimal routing fractions between fulfillment zones based on:
- **IBP** (Integrated Business Planning): planned warehouse volumes by month
- **Share Destino**: geographic demand distribution by zone
- **PenetraciÃ³n**: local delivery target range per zone

The core formula:
```
X_LOCAL = LEAST(90%, P_TARGET Ã— S_zone / V_zone)
```
Residual demand is distributed proportionally across all destination zones.

## Sites

| Code | Country | Zones |
|------|---------|-------|
| MCO | Colombia | COAN, COAT, COBO, COCU, COVA |
| MLC | Chile | CLAN, CLBB, CLCO, CLRM |
| MLA | Argentina | ARBA, ARCO |

## Installation

Copy the `.claude/commands/` folder to your project root:

```bash
cp -r .claude/commands/ /your/project/.claude/commands/
```

Or install globally:
```bash
cp -r .claude/commands/ ~/.claude/commands/
```

## Usage

```
/tool-rola full              # Full pipeline for all 3 sites
/tool-rola full MCO          # Full pipeline for Colombia only
/tool-rola update-input MLC  # Reload Chile share destino from Google Sheets
/tool-rola run-optim MLA     # Re-optimize Argentina
/tool-rola run-output        # Regenerate unified output table
/tool-rola dashboard         # Regenerate HTML dashboard
/tool-rola checklist         # Validate output integrity
```

## Files

```
.claude/commands/tool-rola.md    # Skill definition (main entry point)
sql/optim_mco.sql                # MCO optimization query
sql/optim_mlc.sql                # MLC optimization query  
sql/optim_mla.sql                # MLA optimization query
sql/tool_rola_output.sql         # Unified output table query
scripts/tool_rola_dashboard.ps1  # HTML dashboard generator (PowerShell)
```

## Requirements

- Google Cloud SDK with `bq` CLI authenticated
- BigQuery access to `meli-bi-data.SBOX_SHIPPINGSOP`
- Claude Code with Google Drive MCP connector (for input updates)
- Python 3 with `openpyxl` (for Excel parsing)
- PowerShell 5+ (for dashboard generation)

## Output

**BigQuery**: `meli-bi-data.SBOX_SHIPPINGSOP.TOOL_ROLA_OUTPUT`  
**Dashboard**: `$TEMP/tool_rola_dashboard.html` (interactive HTML, 3 tabs)

Dashboard KPIs per zone Ã— month:
- Share Origen (% volume leaving from zone)
- Share Destino (% volume arriving to zone)
- PenetraciÃ³n (% local demand served locally)
- NOT OK (% volume routed outside home zone)
