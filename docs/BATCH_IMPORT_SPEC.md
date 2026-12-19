# Mark My Spots — Agent Batch Import Specification (`v1`)

Use this specification whenever an AI agent or scraper builds a batch import package for **Mark My Spots** (`markmyspots.dpdns.org`). Packages built to this spec can be imported directly with `bin/import_map` (local) or `bin/import_map_prod` (production) in a single command.

---

## 1. Package Format (`.zip`)

Deliver a **single `.zip` archive** named `<map-slug>-batch-import.zip` containing:

```text
<map-slug>-batch-import.zip
├── batch.json
└── photos/
    ├── 00-example-spot.jpg
    ├── 01-another-spot.jpg
    └── ...
```

- Keep `batch.json` and `photos/` at the zip root (do **not** bundle redundant `.csv` or `.geojson` files unless the user explicitly asks for them).
- Avoid hidden/system files (`__MACOSX`, `.DS_Store`).

---

## 2. Canonical `batch.json` Schema (`v1`)

```json
{
  "schema_version": "1.0",
  "map": {
    "slug": "sf-bay-area-bbq",
    "title": "SF Bay Area BBQ",
    "description": "Best Bay Area barbecue spots recommended by locals.",
    "basemap": "voyager"
  },
  "new_spots": [
    {
      "name": "Breakwater Barbecue",
      "address": "10151 Cabrillo Hwy, El Granada, CA 94018",
      "latitude": 37.517638,
      "longitude": -122.500177,
      "description": "Wood-fired Texas-style brisket, ribs, and sides on the coast.",
      "recommended_item": "Brisket, ribs, smoked meats",
      "hours": "Thu–Sun 12:00 until sold out",
      "color": "coral",
      "icon": "utensils",
      "photos": [
        "photos/00-breakwater-barbecue.jpg"
      ],
      "image_url": "https://example.com/fallback.jpg"
    }
  ],
  "existing_spot_updates": [
    {
      "match_name": "Existing Place Name",
      "recommended_item": "Dish name",
      "reddit_user": "u/example",
      "description_append": "Must-order: Dish name (u/example)."
    }
  ],
  "optional_spots": {
    "roadtrip_spots": [],
    "review_only_spots": []
  },
  "excluded_mentions": [
    {
      "name": "Closed or Ambiguous Place",
      "reason": "Permanently closed"
    }
  ]
}
```

### Field Reference

#### `map` (object)
| Field | Required | Rules |
| --- | --- | --- |
| `slug` | Yes | Lowercase `a-z0-9-_`, 2–80 chars. Cannot be a reserved route (`maps`, `markers`, `geocode`, `up`, `rails`, `assets`, `active_storage`, `new`, `edit`, `admin`, `api`, `m`, `login`, `logout`, `metrics`). |
| `title` | Yes | Display title, max 120 chars. |
| `description` | No | Summary shown in the map's Spots drawer and meta description, max 500 chars. |
| `basemap` | No | One of: `voyager` (default), `light`, `dark`, `satellite`, `osm`. |

#### `new_spots` (array of objects)
| Field | Required | Rules |
| --- | --- | --- |
| `name` | Yes | Venue name, max 150 chars. Used for alphabetical sorting and deduplication. |
| `address` | Yes | Full street address (`Street, City, ST ZIP`), max 255 chars. Omit trailing `, USA`. |
| `latitude` | Yes | Decimal degrees (`-90.0..90.0`), 6 decimal places recommended. Must match the verified location (never use `(0, 0)` or fabricated coordinates). |
| `longitude` | Yes | Decimal degrees (`-180.0..180.0`), 6 decimal places recommended. |
| `description` | No | Clean, reader-facing summary of why people recommend it. **Do not include internal agent/audit notes** (e.g., geocoding method, image license reminders, or verification disclaimers). |
| `recommended_item` | No | Short list of standout dishes/items (rendered automatically as `Must order: ...`). |
| `hours` | No | Concise hours string (rendered automatically as `Hours: ...`). |
| `content_html` | No | Optional raw ActionText HTML override (if provided, replaces auto-formatting from `description`/`recommended_item`/`hours`). |
| `color` | No | One of: `coral` (default), `indigo`, `emerald`, `amber`, `sky`, `violet`, `teal`, `slate`. |
| `icon` | No | One of: `pin` (default), `utensils`, `coffee`, `camera`, `bed`, `tree`, `star`, `bag`. |
| `photos` | No | Array of relative paths inside the zip (e.g. `["photos/00-place.jpg"]`). Bundled photos are preferred over remote URLs. |
| `image_url` | No | Optional HTTPS fallback URL used only if `photos` is empty or missing. |

#### `existing_spot_updates` (array, optional)
Used only when enriching an existing map without overwriting original notes:
- `match_name`: exact name of the existing pin.
- `description_append`: single line appended with `<br>` if missing.
- `recommended_item` & `reddit_user`: optional deduplication hints so re-running the import does not append the same recommendation twice.

---

## 3. Quality & Safety Rules for Agents

1. **Pre-download & bundle photos inside `photos/`:**
   - Download candidate images while building the package rather than leaving raw external URLs (third-party CDNs expire or block server requests).
   - Verify each image is a real **JPEG, PNG, WebP, or GIF** (not HTML, AVIF, or SVG).
   - Resize large images so the long edge is **≤ 1600px** and file size is **< 2 MB** (hard app limit is 15 MB per photo).
   - Name files cleanly: `photos/<zero-padded-index>-<slug>.jpg` (e.g. `photos/00-breakwater-barbecue.jpg`). Use relative paths only — never `/...` or `../`.
2. **Pre-geocode every pin accurately:**
   - Resolve `latitude` and `longitude` via a real geocoder (US Census, NYC GeoSearch, OSM Nominatim, Photon) and sanity-check they fall inside the target region.
   - Omit spots that cannot be confidently located into `excluded_mentions` rather than guessing coordinates.
3. **Deduplicate before exporting:**
   - Deduplicate `new_spots` by normalized `name` and normalized street `address`. Multi-branch businesses should have distinct branch names (e.g. `"Fikscue Craft BBQ"` vs `"Fikscue Craft BBQ – Thrive City"`) or distinct street addresses.
4. **Keep metadata separate from pin descriptions:**
   - Internal fields (`source_url`, `geocode_method`, `verification_url`, `operating_status`, `notes`, `checked_on`) are fine at top-level JSON keys for auditing — the importer ignores them so pin cards stay clean. Never mix audit notes into `description`.

---

## 4. Importing a Package

### Local (Docker Compose)
```bash
docker-compose exec -T web bundle exec bin/import_map /app/path/to/import.zip \
  --slug sf-bay-area-bbq \
  --title "SF Bay Area BBQ"
```

### Production (from Mac via SSH to Pi)
```bash
bin/import_map_prod /path/to/bay-area-best-bbq-bulk-import.zip \
  --slug sf-bay-area-bbq \
  --title "SF Bay Area BBQ" \
  --description "Bay Area BBQ spots recommended on Reddit."
```

Useful flags:
- `--dry-run` — validate JSON, coordinates, duplicates, and photos without writing to DB
- `--include-groups roadtrip_spots` — also import optional sub-arrays
- `--basemap voyager|light|dark|satellite|osm`
- `--edit-secret YOUR-KEY` — lock edits when creating a new map
- `--no-remote-photos` — disable downloading `image_url` fallbacks

---

## 5. Prompt Snippet You Can Give ChatGPT / Agents

> Export results as `<slug>-batch-import.zip` following the Mark My Spots v1 Batch Import Spec:
> - Include `batch.json` at the zip root with `schema_version: "1.0"`, `map` (`slug`, `title`, `description`, `basemap`), and `new_spots`.
> - Every entry in `new_spots` must have verified `name`, `address`, decimal `latitude` & `longitude`, clean `description`, `recommended_item`, and `hours` (no internal audit/source notes inside `description`).
> - Download and validate one photo per spot into `photos/<idx>-<slug>.jpg` (JPEG/PNG/WebP, resized to ≤1200px, <2MB) and reference it via `"photos": ["photos/..."]`.
> - Put closed/unlocatable/mobile-only places in `excluded_mentions` instead of `new_spots`.
