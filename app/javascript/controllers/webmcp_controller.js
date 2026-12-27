import { Controller } from "@hotwired/stimulus"

const BASEMAPS = ["voyager", "light", "dark", "satellite", "osm"]
const COLORS = ["coral", "indigo", "emerald", "amber", "sky", "violet", "teal", "slate"]
const ICONS = ["pin", "utensils", "coffee", "camera", "bed", "tree", "star", "bag"]

const PHOTO_URLS_SCHEMA = {
  type: "array",
  maxItems: 5,
  items: { type: "string" },
  description: "Preferred: public http/https URLs to PNG, JPEG, WebP, or GIF images (downloaded server-side, max 10 MB each, max 5 total photos per marker)."
}

const PHOTOS_BASE64_SCHEMA = {
  type: "array",
  maxItems: 5,
  items: {
    type: "object",
    required: ["data"],
    properties: {
      data: { type: "string", description: "Base64-encoded PNG, JPEG, WebP, or GIF image (or data URI). Max 5 MB decoded." },
      filename: { type: "string", description: "Optional filename hint." }
    }
  },
  description: "Fallback when no public URL is available (prefer photo_urls). Max 5 total photos per marker."
}

const MARKER_ITEM_SCHEMA = {
  type: "object",
  required: ["title"],
  properties: {
    title: { type: "string", maxLength: 150, description: "Spot name." },
    address: { type: "string", maxLength: 255, description: "Street address or neighborhood/city. Also used for fallback geocoding if latitude/longitude are omitted." },
    latitude: { type: "number", minimum: -90, maximum: 90, description: "Latitude (-90 to 90). Strongly recommended — always provide when known to avoid slow server-side geocoding." },
    longitude: { type: "number", minimum: -180, maximum: 180, description: "Longitude (-180 to 180). Strongly recommended — always provide when known to avoid slow server-side geocoding." },
    notes: { type: "string", description: "Plain text notes or tips for this spot." },
    color: { type: "string", enum: COLORS, description: "Pin color (default: coral)." },
    icon: { type: "string", enum: ICONS, description: "Pin icon (default: pin)." },
    photo_urls: PHOTO_URLS_SCHEMA,
    photos_base64: PHOTOS_BASE64_SCHEMA
  }
}

const NEAR_SCHEMA = {
  type: "object",
  required: ["latitude", "longitude"],
  properties: {
    latitude: { type: "number", minimum: -90, maximum: 90 },
    longitude: { type: "number", minimum: -180, maximum: 180 }
  },
  description: "Optional center coordinate to bias place geocoding near a city or region."
}

export default class extends Controller {
  static values = {
    endpoint: { type: String, default: "/mcp" },
    currentSlug: String,
    currentTitle: String
  }

  async connect() {
    this.disconnected = false
    this.registeredNames = []
    this.usedProvideContext = false
    this.rpcId = 1

    const mc = this.getModelContext()
    if (!mc) return

    const tools = this.buildTools()

    try {
      if (typeof mc.registerTool === "function") {
        for (const tool of tools) {
          if (this.disconnected) return
          await mc.registerTool(tool)
          if (this.disconnected) {
            try {
              mc.unregisterTool?.(tool.name)
            } catch {
              // ignore cleanup errors on disconnect
            }
            return
          }
          this.registeredNames.push(tool.name)
        }
      } else if (typeof mc.provideContext === "function") {
        await mc.provideContext({ tools })
        this.usedProvideContext = true
      }
    } catch {
      // Browser WebMCP spec is evolving; fail silently without disrupting page UX
    }
  }

  disconnect() {
    this.disconnected = true
    const mc = this.getModelContext()
    if (!mc) return

    if (this.registeredNames.length > 0 && typeof mc.unregisterTool === "function") {
      for (const name of this.registeredNames) {
        try {
          mc.unregisterTool(name)
        } catch {
          // ignore cleanup errors
        }
      }
      this.registeredNames = []
    }

    if (this.usedProvideContext && typeof mc.clearContext === "function") {
      try {
        mc.clearContext()
      } catch {
        // ignore cleanup errors
      }
      this.usedProvideContext = false
    }
  }

  getModelContext() {
    return document.modelContext || navigator.modelContext || null
  }

  getMapController() {
    const mapEl = document.querySelector("[data-controller~='map']")
    if (!mapEl || !this.application) return null
    return this.application.getControllerForElementAndIdentifier(mapEl, "map")
  }

  buildTools() {
    const hasCurrentMap = this.hasCurrentSlugValue && Boolean(this.currentSlugValue)
    const slugDescription = hasCurrentMap
      ? `Map slug or URL (defaults to current map: ${this.currentSlugValue}).`
      : "Map slug or full Mark My Spots URL."

    const tools = [
      {
        name: "create_map",
        title: "Create Map",
        description: "Create a new Mark My Spots interactive map, optionally with initial markers (up to 50). Returns the live map URL and navigates to it by default.",
        inputSchema: {
          type: "object",
          required: ["title"],
          properties: {
            title: { type: "string", maxLength: 120, description: "Map title." },
            description: { type: "string", maxLength: 500, description: "Short summary of the map." },
            slug: { type: "string", description: "Optional custom URL slug (lowercase letters, numbers, hyphens, underscores)." },
            basemap: { type: "string", enum: BASEMAPS, description: "Map style (default: voyager)." },
            edit_secret: { type: "string", description: "Optional Map Edit Key to restrict future edits. Never echoed back in responses." },
            creator_email: { type: "string", description: "Optional email to send the map link and a private Manage Map Key link." },
            near: NEAR_SCHEMA,
            markers: {
              type: "array",
              maxItems: 50,
              items: MARKER_ITEM_SCHEMA,
              description: "Optional initial spots to pin on the newly created map."
            },
            navigate: {
              type: "boolean",
              description: "Whether to navigate the current browser tab to the new map (default: true)."
            }
          }
        },
        annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true },
        execute: async (args = {}) => {
          const { navigate = true, ...remoteArgs } = args
          const result = await this.callRemoteTool("create_map", remoteArgs)
          if (!result.isError && navigate !== false) {
            const data = this.parseResultJson(result)
            if (data?.url) {
              setTimeout(() => {
                if (window.Turbo?.visit) {
                  window.Turbo.visit(data.url)
                } else {
                  window.location.href = data.url
                }
              }, 0)
            }
          }
          return result
        }
      },
      {
        name: "get_map",
        title: "Get Map",
        description: "Fetch a map's details and all of its pinned markers by slug or full Mark My Spots URL.",
        inputSchema: {
          type: "object",
          required: hasCurrentMap ? [] : ["slug"],
          properties: {
            slug: { type: "string", description: slugDescription }
          }
        },
        annotations: { readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false },
        execute: async (args = {}) => {
          return this.callRemoteTool("get_map", this.withDefaultSlug(args))
        }
      },
      {
        name: "update_map",
        title: "Update Map",
        description: "Update a map's title, description, or basemap style.",
        inputSchema: {
          type: "object",
          required: hasCurrentMap ? [] : ["slug"],
          properties: {
            slug: { type: "string", description: slugDescription },
            edit_secret: { type: "string", description: "Map Edit Key (required if the map is protected)." },
            title: { type: "string", maxLength: 120 },
            description: { type: "string", maxLength: 500 },
            basemap: { type: "string", enum: BASEMAPS }
          }
        },
        annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
        execute: async (args = {}) => {
          const finalArgs = this.withDefaultSlug(args)
          const result = await this.callRemoteTool("update_map", finalArgs)
          this.refreshIfCurrentMap(result, finalArgs.slug)
          return result
        }
      },
      {
        name: "add_markers",
        title: "Add Markers",
        description: "Add 1 to 50 markers to a map. Missing coordinates are geocoded server-side (up to 15 geocodes per call).",
        inputSchema: {
          type: "object",
          required: hasCurrentMap ? ["markers"] : ["slug", "markers"],
          properties: {
            slug: { type: "string", description: slugDescription },
            edit_secret: { type: "string", description: "Map Edit Key (required if the map is protected)." },
            near: NEAR_SCHEMA,
            markers: {
              type: "array",
              minItems: 1,
              maxItems: 50,
              items: MARKER_ITEM_SCHEMA
            }
          }
        },
        annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true },
        execute: async (args = {}) => {
          const finalArgs = this.withDefaultSlug(args)
          const result = await this.callRemoteTool("add_markers", finalArgs)
          this.refreshIfCurrentMap(result, finalArgs.slug)
          return result
        }
      },
      {
        name: "update_marker",
        title: "Update Marker",
        description: "Update fields or attach photos on an existing marker by map slug and marker_id.",
        inputSchema: {
          type: "object",
          required: hasCurrentMap ? ["marker_id"] : ["slug", "marker_id"],
          properties: {
            slug: { type: "string", description: slugDescription },
            marker_id: { type: "integer", description: "ID of the marker to update." },
            edit_secret: { type: "string", description: "Map Edit Key (required if the map is protected)." },
            title: { type: "string", maxLength: 150 },
            address: { type: "string", maxLength: 255 },
            latitude: { type: "number", minimum: -90, maximum: 90 },
            longitude: { type: "number", minimum: -180, maximum: 180 },
            notes: { type: "string" },
            color: { type: "string", enum: COLORS },
            icon: { type: "string", enum: ICONS },
            photo_urls: PHOTO_URLS_SCHEMA,
            photos_base64: PHOTOS_BASE64_SCHEMA
          }
        },
        annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
        execute: async (args = {}) => {
          const finalArgs = this.withDefaultSlug(args)
          const result = await this.callRemoteTool("update_marker", finalArgs)
          this.refreshIfCurrentMap(result, finalArgs.slug)
          return result
        }
      },
      {
        name: "delete_marker",
        title: "Delete Marker",
        description: "Permanently delete a marker from a map.",
        inputSchema: {
          type: "object",
          required: hasCurrentMap ? ["marker_id"] : ["slug", "marker_id"],
          properties: {
            slug: { type: "string", description: slugDescription },
            marker_id: { type: "integer", description: "ID of the marker to delete." },
            edit_secret: { type: "string", description: "Map Edit Key (required if the map is protected)." }
          }
        },
        annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false },
        execute: async (args = {}) => {
          const finalArgs = this.withDefaultSlug(args)
          const result = await this.callRemoteTool("delete_marker", finalArgs)
          this.refreshIfCurrentMap(result, finalArgs.slug)
          return result
        }
      },
      {
        name: "search_places",
        title: "Search Places",
        description: "Look up real-world place names, addresses, and coordinates before pinning markers.",
        inputSchema: {
          type: "object",
          required: ["query"],
          properties: {
            query: { type: "string", minLength: 2, description: "Place name or address to search." },
            near_latitude: { type: "number", minimum: -90, maximum: 90, description: "Optional latitude to bias results." },
            near_longitude: { type: "number", minimum: -180, maximum: 180, description: "Optional longitude to bias results." }
          }
        },
        annotations: { readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: true },
        execute: async (args = {}) => {
          return this.callRemoteTool("search_places", args)
        }
      }
    ]

    if (hasCurrentMap) {
      tools.push(
        {
          name: "get_current_map",
          title: "Get Current Map",
          description: "Read the map currently open in this browser tab, including its live pins and edit status, without making a network request.",
          inputSchema: { type: "object", properties: {} },
          annotations: { readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false },
          execute: async () => this.executeGetCurrentMap()
        },
        {
          name: "focus_marker",
          title: "Focus Marker",
          description: "Fly the visible map to a pinned spot by marker_id or title and open its detail drawer.",
          inputSchema: {
            type: "object",
            properties: {
              marker_id: { type: "integer", description: "ID of the marker to focus." },
              title: { type: "string", description: "Spot title (case-insensitive match) if marker_id is unknown." }
            }
          },
          annotations: { readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false },
          execute: async (args = {}) => this.executeFocusMarker(args)
        }
      )
    }

    return tools
  }

  executeGetCurrentMap() {
    const mapCtrl = this.getMapController()
    const markers = mapCtrl ? Array.from(mapCtrl.markerData.values()) : []
    const payload = {
      slug: this.currentSlugValue,
      title: this.hasCurrentTitleValue ? this.currentTitleValue : document.title,
      url: window.location.href,
      can_edit: Boolean(mapCtrl?.canEditValue),
      markers_count: markers.length,
      markers: markers.map((m) => ({
        id: m.id,
        title: m.title,
        address: m.address,
        latitude: m.latitude,
        longitude: m.longitude,
        color: m.color,
        icon: m.icon,
        excerpt: m.excerpt
      }))
    }
    return this.textResult(payload, false)
  }

  executeFocusMarker(args = {}) {
    const mapCtrl = this.getMapController()
    if (!mapCtrl || !mapCtrl.map) {
      return this.textResult("No interactive map is loaded on this page.", true)
    }

    const markers = Array.from(mapCtrl.markerData.values())
    let target = null

    if (args.marker_id != null) {
      target = mapCtrl.markerData.get(Number(args.marker_id)) || null
    } else if (typeof args.title === "string" && args.title.trim()) {
      const needle = args.title.trim().toLowerCase()
      target = markers.find((m) => m.title.toLowerCase() === needle) ||
        markers.find((m) => m.title.toLowerCase().includes(needle)) ||
        null
    } else {
      return this.textResult("Provide either marker_id or title.", true)
    }

    if (!target) {
      return this.textResult("Marker not found on the current map.", true)
    }

    mapCtrl.map.flyTo([target.latitude, target.longitude], Math.max(mapCtrl.map.getZoom(), 14), {
      duration: 0.65
    })
    mapCtrl.openMarker(target.id)
    return this.textResult(target, false)
  }

  withDefaultSlug(args = {}) {
    if (args.slug || !this.hasCurrentSlugValue || !this.currentSlugValue) return args
    return { ...args, slug: this.currentSlugValue }
  }

  refreshIfCurrentMap(result, targetSlug) {
    if (result?.isError || !this.hasCurrentSlugValue || !this.currentSlugValue) return
    const normalized = this.extractSlug(targetSlug)
    if (normalized !== this.currentSlugValue.toLowerCase()) return

    setTimeout(() => {
      if (window.Turbo?.visit) {
        window.Turbo.visit(window.location.href, { action: "replace" })
      } else {
        window.location.reload()
      }
    }, 0)
  }

  extractSlug(raw) {
    let text = String(raw || "").trim()
    if (!text) return ""
    if (text.startsWith("http://") || text.startsWith("https://")) {
      try {
        const path = new URL(text).pathname
        text = path.split("/").filter(Boolean)[0] || ""
      } catch {
        return ""
      }
    }
    return text.replace(/^\/+|\/+$/g, "").toLowerCase()
  }

  async callRemoteTool(name, args) {
    try {
      const response = await fetch(this.endpointValue, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "Accept": "application/json"
        },
        body: JSON.stringify({
          jsonrpc: "2.0",
          id: this.rpcId++,
          method: "tools/call",
          params: { name, arguments: args || {} }
        })
      })

      const json = await response.json()
      if (json.error) {
        return this.textResult(json.error.message || "MCP error", true)
      }
      return json.result || this.textResult("Empty MCP response", true)
    } catch (error) {
      return this.textResult(error?.message || "Network error calling MCP endpoint", true)
    }
  }

  parseResultJson(result) {
    const text = result?.content?.[0]?.text
    if (typeof text !== "string") return null
    try {
      return JSON.parse(text)
    } catch {
      return null
    }
  }

  textResult(payload, isError = false) {
    const text = typeof payload === "string" ? payload : JSON.stringify(payload, null, 2)
    return {
      content: [{ type: "text", text }],
      isError
    }
  }
}
