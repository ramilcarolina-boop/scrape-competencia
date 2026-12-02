# CLAUDE.md

# Scraper de análisis de competencia

## Qué es este proyecto

Herramienta web para analizar competidores en Instagram y Meta Ads Library usando Apify y Claude API. Un solo archivo HTML que se abre en el browser.

## Reglas

– Siempre respondé en español

– El proyecto es un solo archivo HTML con CSS y JS incluidos

– Leé memory.md al inicio de cada sesión

## Credenciales

- El scraping se hará con **Apify**. El token está en `.env` como `APIFY_API_TOKEN` (ignorado por git). Léelo desde el entorno; nunca lo copies al código, a logs ni a mensajes.

## Cómo se usa y se prueba

- Abrir `analisis-competencia.html` con doble clic (file://). Probado: Apify, Anthropic y images.weserv.nl responden con `Access-Control-Allow-Origin: *`, así que no hace falta servidor. En esta PC no hay Python ni Node; si algún día hiciera falta servir el archivo, usar un servidor de PowerShell (`System.Net.HttpListener`), no `python -m http.server`.
- Las keys se cargan en el modal ⚙️ y quedan en localStorage (base64, no cifrado). El token de `.env` no se usa desde el HTML.
- Prueba sin gastar créditos: `analisis-competencia.html#demo` abre el reporte de ejemplo. Prueba automática: Edge headless `msedge --headless=new --dump-dom "file:///…/analisis-competencia.html#demo"` y revisar el DOM.
- Diagnóstico del actor de anuncios: `powershell -ExecutionPolicy Bypass -File debug\diagnostico_anuncios.ps1 -Url <página FB> -Limit 50` → `debug-anuncios.json`. Los `debug-*.json` están en `.gitignore`.
- `ConvertFrom-Json` de PowerShell falla con los datasets de anuncios (claves `adArchiveID`/`adArchiveId` y `pageID`/`pageId` que solo difieren en mayúsculas): renombrar antes de parsear.

## Arquitectura (todo en `analisis-competencia.html`)

Flujo de `startAnalysis()`: Instagram → página de Facebook → anuncios → métricas → Claude → historial.

- **Apify** (`runActor`): POST `/v2/acts/{actor}/runs` (actor con `~`, no `/`), polling cada 5 s, estados finales incluyen `TIMING-OUT`/`ABORTING`, a los 10 min `POST /actor-runs/{id}/abort`. Cancelar aborta todos los runs activos.
- **Instagram** (`apify~instagram-scraper`): una corrida `posts` para todas las cuentas con `addParentData: true` (trae seguidores, nombre y link de la bio en `metaData`, no hace falta `details`). Se agrupa por `inputUrl`, no por `ownerUsername` (los colabs vienen con otro dueño). Reels: `videoPlayCount`. `latestComments` alimenta "preguntas y objeciones". Corrida `details` solo si falta el perfil.
- **IDs de página a mano** (campo "IDs de página de Facebook" de cada card, uno o más): tienen prioridad absoluta sobre todo lo demás y salteán la detección automática. Los anuncios se piden **siempre por ID de página** (`view_all_page_id`), nunca por nombre; con varias páginas se hace una consulta por ID, el límite por competidor se reparte entre ellas y los totales se suman. IDs conocidos por institución en `PAGE_ID_PRESETS` (Universidad Austral → 161477200565998, Facultad de Ingeniería) más los que se guardan solos en localStorage (`gaia_page_ids`) tras un análisis exitoso; se autocompletan cuando el nombre de la card coincide.
- **Página de Facebook desde Instagram** (`resolvePages`/`findCandidates`, solo si la card no tiene IDs): Facebook manual > vínculo guardado en localStorage (`gaia_fb_links`) > `facebook.com/{usuario IG}` con `resultsLimit: 3` + `onlyTotal` > búsqueda por `fullName` en la Biblioteca. Una página solo se marca verificada si el dominio de sus anuncios coincide con el de la bio; siempre se confirma con el usuario la primera vez.
- **Anuncios — descarga** (`curious_coder~facebook-ads-library-scraper`, `CFG.ADS_LIST_ACTOR`): desde el 01/12/2026 `apify~facebook-ads-scraper` deja de traer los anuncios de algunas páginas (Universidad Austral 161477200565998: informa `totalCount: 112` en AR pero devuelve 0 anuncios con cualquier URL, país u orden; con UdeSA sí anda). El actor nuevo recibe `urls: [{url}]` (URL de la Biblioteca con `view_all_page_id` + país), `limitPerSource`/`count`, `scrapePageAds.activeStatus/countryCode/sortBy` y el query param `?maxItems=` (mínimo 10, si no falla con "Maximum charged results… at least 10"). Trae el total activo en el campo `total` de cada anuncio, así que no hace falta corrida `onlyTotal`. Devuelve snake_case: `camelize()` lo pasa a camelCase antes de `normAd`. Cuesta USD 0,00075 por anuncio. Si devuelve 0, se confirma con `onlyTotal` del actor viejo: total > 0 ⇒ error "no se pudieron descargar", no "0 activos".
- **Anuncios — buscar la página y su ID** (`apify~facebook-ads-scraper`): sigue usándose para `findCandidates` y para leer el ID desde una URL de página. Su `onlyTotal` ahora informa el total en la **raíz** (`totalCount`) con `results: []`; `parseTotal` prioriza la raíz (antes devolvía 0).
- **Anuncios — formato común**: Campos en camelCase (`snapshot.body.text`, `snapshot.cards[]`, `ctaText`, `linkUrl`, `startDate` en segundos, `collationId/collationCount`, `displayFormat` IMAGE/VIDEO/DCO). En DCO el `body.text` es plantilla `{{…}}`: el texto real está en `cards[].body`. Se deduplica por `collationId`.
- **Métricas** (`computeAccount`): engagement = (likes + comentarios) / seguidores. Códigos de cita `P{slot}.{rank por engagement}` y `A{slot}.{rank por días activo}`; slot 0 = Mi cuenta, 1–3 = competidores. "Probado" = top 25% de días activos de su cuenta **y** más de una versión.
- **Claude** (`INSIGHT_DEFS` / `generateInsights`): una sección = un pedido, todos en paralelo (máx. 4 a la vez, `withClaudeSlot`), `max_tokens` = `CFG.CLAUDE_SECTION_TOKENS` (2000). Tipos (`kind`): `list` (4 listas), `plan`, `summary` (resumen en 1 minuto), `table` (próximos pasos) y `classify` (ángulo de cada post/anuncio, un pedido por cuenta, se parte en dos si se corta). Si `stop_reason` es `max_tokens`, reintenta una vez pidiendo menos puntos; 429/529 se reintentan 2 veces. `parseJSONLoose` limpia fences, texto extra, comas finales y comillas tipográficas. Cada sección guarda su estado en `report.insightStatus[k]` y se reintenta sola desde la pestaña Insights (no vuelve a scrapear). Las respuestas completas quedan en `console.log` como `[Claude · <sección>]`. Antes era una única respuesta de 6000 tokens que se cortaba.
- **Orgánico vs. pauta** (`classifyPaid`): un post es "Con pauta" si su caption coincide con el texto de un anuncio de la misma cuenta (tokens normalizados: Dice ≥ 0,6 o contenido ≥ 85%) o si la imagen coincide (dHash de 64 bits vía weserv, Hamming ≤ 6; `hashImages` corre en la etapa "patrones" y guarda `p.imgHash` / `ad.imgHashes`). "Posible pauta": engagement o reproducciones ≥ 3 veces la mediana de la cuenta (con al menos 5 posts). El engagement orgánico (`M.avgEngOrganic`) excluye ambos; `p.mult` es relativo al promedio orgánico. Los códigos `P` siguen ordenados por engagement total.
- **Anuncios que se sostienen** (antes "Probado"): `ad.sustained` = top 25% de días activos de su cuenta (`M.adsP75`) y más de una versión. Las duraciones se muestran con `fmtDuration` (días si es menos de 1 mes, si no meses).
- **Plataformas y tipos**: cada post y anuncio lleva `platChip` (Instagram, Meta Ads, Google Ads, LinkedIn Ads, en gris tinta) + `typeBadge` (Orgánico lavanda, Con pauta / Pauta coral, Posible pauta con borde coral). Google Ads y LinkedIn Ads todavía no tienen fuente de datos (`NO_SOURCE`): aparecen como "—" con el motivo. Pestañas: Resumen, Por competidor, Orgánico, Pauta (subpestañas por plataforma), Insights.
- **Ángulos** (`ANGLES`, `applyAngles`): Claude (`insights.angulos`) o, si falta, `localAngle` por palabras clave. Alimentan el gráfico por competidor, "Lo que mejor le funciona" y "Ellos vs. nosotros" (`versusData`, solo si hay "Mi cuenta").
- **PDF** (`buildPDF`, asíncrono): portada → resumen en 1 minuto + matriz por plataforma → resumen ejecutivo → engagement orgánico vs. total → ángulos (un competidor por página, con miniaturas JPEG vía weserv si cargan) → ellos vs. nosotros → una sección por plataforma por competidor → insights → próximos pasos → glosario. Helvetica, con etiquetas en texto ("Meta Ads · Pauta").
- **Precios** en `CFG` (plan FREE de Apify): USD 0,0027 por post de Instagram, USD 0,00075 por anuncio descargado (`PRICE_AD_LIST`) y USD 0,0058 por anuncio del actor viejo, que se usa para encontrar páginas (`PRICE_AD`).
- **Prueba de punta a punta sin UI**: Edge headless con una copia del HTML en el scratchpad que lee el token desde `location.hash` (nunca escribirlo en archivos), completa las cards, llama `startAnalysis()` y vuelca `CURRENT` al DOM. Verificado 01/12/2026: Austral (Mi cuenta) 30 de 112, UDESA (93599837478) 30 de 235, Di Tella (111198858907642) 30 de 66, en AR, sin error de concurrencia.
- LinkedIn: el campo existe pero todavía no se analiza (se muestra "próximamente").
- **Límite de Apify (plan FREE: 5 corridas simultáneas)**: `runActor` encola con `CFG.MAX_CONCURRENT` (4); si Apify igual responde "concurrent Actor runs", espera 15 s y reintenta (hasta 12 veces). Al empezar cada análisis, `abortLeftoverRuns()` cancela corridas RUNNING/READY de los dos actores que quedaron vivas de intentos anteriores.
- **IDs de página**: los `PAGE_ID_PRESETS` (alias por palabra completa: "universidad austral", "austral", "ua") se suman siempre a los IDs de la card y ganan a lo guardado en `gaia_page_ids`. Solo se recuerdan IDs que devolvieron anuncios. Si una página devuelve 0, el aviso "Redes sin datos" muestra qué ID se consultó.
