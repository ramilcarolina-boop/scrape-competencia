# Diagnostico del scraping de anuncios (apify/facebook-ads-scraper)
# Uso:  powershell -ExecutionPolicy Bypass -File debug\diagnostico_anuncios.ps1 -Url "https://www.facebook.com/PAGINA" [-Limit 50] [-Country ALL]
# Hace 2 corridas: 1) onlyTotal (total de anuncios activos que ve el actor)  2) hasta -Limit anuncios activos.
# Guarda el dataset crudo en debug-anuncios.json (raiz del proyecto) y un resumen de campos por consola.
param(
  [Parameter(Mandatory = $true)][string]$Url,
  [int]$Limit = 50,
  [string]$Country = "ALL",
  [int]$TimeoutMin = 10
)
$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$tok = ((Get-Content (Join-Path $root ".env") | Where-Object { $_ -match '^APIFY_API_TOKEN=' }) -replace '^APIFY_API_TOKEN=', '').Trim()
if (-not $tok) { throw "Falta APIFY_API_TOKEN en .env" }
$H = @{ Authorization = "Bearer $tok" }
$API = "https://api.apify.com/v2"
$ACTOR = "apify~facebook-ads-scraper"

# Si es una URL de pagina (no de Ads Library), la dejamos tal cual: el actor acepta paginas de Facebook.
# Si es de Ads Library, forzamos active_status=active y country si no vienen.
if ($Url -match 'facebook\.com/ads/library') {
  if ($Url -notmatch 'active_status=') { $Url += "&active_status=active" }
  if ($Url -notmatch '[?&]country=') { $Url += "&country=$Country" }
}

function Invoke-ActorRun($inputObj) {
  $body = $inputObj | ConvertTo-Json -Depth 6
  $run = (Invoke-RestMethod -Method Post -Uri "$API/acts/$ACTOR/runs" -Headers $H -ContentType "application/json" -Body $body).data
  Write-Host "  run $($run.id) iniciado"
  $final = @("SUCCEEDED", "FAILED", "ABORTED", "TIMED-OUT", "TIMING-OUT", "ABORTING")
  $t0 = Get-Date
  while ($true) {
    Start-Sleep -Seconds 5
    $run = (Invoke-RestMethod -Uri "$API/actor-runs/$($run.id)" -Headers $H).data
    $secs = [int]((Get-Date) - $t0).TotalSeconds
    Write-Host "  estado: $($run.status) ($secs s)"
    if ($final -contains $run.status) { break }
    if ($secs -gt $TimeoutMin * 60) {
      Invoke-RestMethod -Method Post -Uri "$API/actor-runs/$($run.id)/abort" -Headers $H | Out-Null
      throw "Timeout: run abortado"
    }
  }
  if ($run.status -ne "SUCCEEDED") { throw "Run termino en $($run.status): $($run.statusMessage)" }
  $r = Invoke-WebRequest -UseBasicParsing -Uri "$API/actor-runs/$($run.id)/dataset/items?clean=true&format=json" -Headers $H
  $bytes = $r.RawContentStream.ToArray()
  return @{ run = $run; json = [Text.Encoding]::UTF8.GetString($bytes) }
}

Write-Host "URL: $Url"
Write-Host "`n[1/2] Total de anuncios activos (onlyTotal)..."
$tot = Invoke-ActorRun @{ startUrls = @(@{ url = $Url }); onlyTotal = $true; activeStatus = "active" }
Write-Host "  resultado: $($tot.json)"

Write-Host "`n[2/2] Extrayendo hasta $Limit anuncios activos..."
$res = Invoke-ActorRun @{ startUrls = @(@{ url = $Url }); resultsLimit = $Limit; activeStatus = "active" }
$out = Join-Path $root "debug-anuncios.json"
[IO.File]::WriteAllText($out, $res.json, (New-Object Text.UTF8Encoding $false))
Write-Host "  guardado en $out"
Write-Host "  costo del run: USD $($res.run.usageTotalUsd)"

# El dataset trae claves que solo difieren en mayusculas (adArchiveID/adArchiveId, pageID/pageId);
# ConvertFrom-Json de PowerShell no las tolera, asi que renombramos los duplicados antes de parsear.
$items = ($res.json -creplace '"adArchiveID"', '"adArchiveID_dup"' -creplace '"pageID"', '"pageID_dup"') | ConvertFrom-Json
Write-Host "`n=== RESUMEN ==="
Write-Host "items: $($items.Count)"
if ($items.Count -gt 0) {
  Write-Host "campos raiz: " (($items[0].PSObject.Properties.Name) -join ', ')
  if ($items[0].snapshot) { Write-Host "campos snapshot: " (($items[0].snapshot.PSObject.Properties.Name) -join ', ') }
  $cnt = @{ body = 0; cta = 0; link = 0; img = 0; vid = 0; cards = 0; start = 0; active = 0 }
  foreach ($a in $items) {
    $s = $a.snapshot
    if ($s.body.text) { $cnt.body++ }
    if ($s.ctaText) { $cnt.cta++ }
    if ($s.linkUrl) { $cnt.link++ }
    if ($s.images.Count) { $cnt.img++ }
    if ($s.videos.Count) { $cnt.vid++ }
    if ($s.cards.Count) { $cnt.cards++ }
    if ($a.start_date -or $a.startDate) { $cnt.start++ }
    if ($a.is_active -or $a.isActive) { $cnt.active++ }
  }
  $cnt.GetEnumerator() | Sort-Object Name | ForEach-Object { Write-Host ("  con {0}: {1}" -f $_.Name, $_.Value) }
  $sd = $items | ForEach-Object { if ($_.start_date) { $_.start_date } else { $_.startDate } } | Select-Object -First 3
  Write-Host "  ejemplos start_date: $($sd -join ' | ')"
  Write-Host "  pageName(s): " ((($items | ForEach-Object { $_.pageName }) | Sort-Object -Unique) -join ', ')
  Write-Host "  con varias versiones (collationCount>1): " (@($items | Where-Object { $_.collationCount -gt 1 }).Count)
}
