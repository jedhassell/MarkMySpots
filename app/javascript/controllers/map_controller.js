import { Controller } from "@hotwired/stimulus"

const BASEMAP_LAYERS = {
  voyager: {
    urls: [
      "https://server.arcgisonline.com/ArcGIS/rest/services/World_Topo_Map/MapServer/tile/{z}/{y}/{x}"
    ],
    attribution: "Tiles &copy; Esri &mdash; Esri, DeLorme, NAVTEQ, TomTom, Intermap, iPC, USGS, FAO, NPS, NRCAN, GeoBase, IGN, Kadaster NL, Ordnance Survey, Esri Japan, METI, Esri China (Hong Kong), and the GIS User Community",
    maxZoom: 19
  },
  light: {
    urls: [
      "https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Light_Gray_Base/MapServer/tile/{z}/{y}/{x}",
      "https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Light_Gray_Reference/MapServer/tile/{z}/{y}/{x}"
    ],
    attribution: "Tiles &copy; Esri &mdash; Esri, DeLorme, NAVTEQ",
    maxZoom: 16
  },
  dark: {
    urls: [
      "https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Dark_Gray_Base/MapServer/tile/{z}/{y}/{x}",
      "https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Dark_Gray_Reference/MapServer/tile/{z}/{y}/{x}"
    ],
    attribution: "Tiles &copy; Esri &mdash; Esri, DeLorme, NAVTEQ",
    maxZoom: 16
  },
  satellite: {
    urls: [
      "https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}",
      "https://server.arcgisonline.com/ArcGIS/rest/services/Reference/World_Boundaries_and_Places/MapServer/tile/{z}/{y}/{x}"
    ],
    attribution: "Tiles &copy; Esri &mdash; Source: Esri, Maxar, Earthstar Geographics, and the GIS User Community",
    maxZoom: 19
  },
  osm: {
    urls: [
      "https://server.arcgisonline.com/ArcGIS/rest/services/World_Street_Map/MapServer/tile/{z}/{y}/{x}"
    ],
    attribution: "Tiles &copy; Esri &mdash; Source: Esri, DeLorme, NAVTEQ, USGS, Intermap, iPC, NRCAN, Esri Japan, METI, Esri China (Hong Kong), Esri (Thailand), TomTom",
    maxZoom: 19
  }
}

const ICON_SVG_INNER = {
  pin: '<circle cx="12" cy="12" r="4" fill="white"/>',
  utensils: '<path d="M5 4v6c0 1 .8 1.8 1.8 1.8h2.4c1 0 1.8-.8 1.8-1.8V4M8 4v16M18 14V4a4 4 0 0 0-4 4v4c0 1 .8 1.8 1.8 1.8H18v6.2" fill="none" stroke="white" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
  coffee: '<path d="M16 9h1a3 3 0 1 1 0 6h-1M4 9h12v7a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3V9Z" fill="none" stroke="white" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
  camera: '<path d="M14.5 6h-5L7.5 8H5a2 2 0 0 0-2 2v7a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-7a2 2 0 0 0-2-2h-2.5L14.5 6z" fill="none" stroke="white" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/><circle cx="12" cy="13" r="2.7" fill="none" stroke="white" stroke-width="2"/>',
  bed: '<path d="M3 6v12M3 10h16a2 2 0 0 1 2 2v6M3 15h18M7 10v5" fill="none" stroke="white" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
  tree: '<path d="M12 20v-5M17 15H7l5-10 5 10z" fill="none" stroke="white" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
  star: '<polygon points="12 4 14.6 9.3 20.4 10.1 16.2 14.2 17.2 20 12 17.2 6.8 20 7.8 14.2 3.6 10.1 9.4 9.3 12 4" fill="white"/>',
  bag: '<path d="M6 4 4 8v11a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8l-2-4H6ZM4 8h16M15 11a3 3 0 0 1-6 0" fill="none" stroke="white" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>'
}

export default class extends Controller {
  static targets = ["canvas", "panelWrapper", "panelFrame", "dropPinBtn", "dropPinLabel", "dropPinHint", "basemapOption"]
  static values = {
    slug: String,
    basemap: { type: String, default: "voyager" },
    canEdit: { type: Boolean, default: false },
    markers: { type: Array, default: [] },
    newMarkerUrl: String,
    reverseGeocodeUrl: String
  }

  async connect() {
    this.markerLayers = new Map()
    this.markerData = new Map()
    this.selectedMarkerId = null
    this.tempMarker = null
    this.dropPinMode = false
    this.reverseGeocodeAbort = null

    await this.ensureLeaflet()
    this.initMap()
    this.loadInitialMarkers()
  }

  ensureLeaflet() {
    if (window.L) return Promise.resolve(window.L)
    return new Promise((resolve) => {
      const check = () => {
        if (window.L) {
          resolve(window.L)
        } else {
          setTimeout(check, 40)
        }
      }
      check()
    })
  }

  disconnect() {
    if (this.reverseGeocodeAbort) {
      this.reverseGeocodeAbort.abort()
      this.reverseGeocodeAbort = null
    }
    if (this.map) {
      this.map.remove()
      this.map = null
    }
  }

  initMap() {
    const L = window.L
    if (!L) return

    this.map = L.map(this.canvasTarget, {
      center: [37.7749, -122.4194],
      zoom: 4,
      zoomControl: false,
      attributionControl: false,
      doubleClickZoom: !this.canEditValue
    })

    L.control.zoom({ position: "bottomright" }).addTo(this.map)
    this.setTileLayer(this.basemapValue)

    this.map.on("moveend", () => this.broadcastViewport())

    if (this.canEditValue) {
      this.map.on("click", (e) => {
        if (this.dropPinMode) {
          this.toggleDropPinMode()
          this.startNewMarkerAt(e.latlng.lat, e.latlng.lng)
        }
      })

      this.map.on("dblclick", (e) => {
        this.startNewMarkerAt(e.latlng.lat, e.latlng.lng)
      })
    }
  }

  broadcastViewport() {
    if (!this.map) return
    const center = this.map.getCenter()
    const bounds = this.map.getBounds()
    const bbox = [
      bounds.getWest().toFixed(5),
      bounds.getSouth().toFixed(5),
      bounds.getEast().toFixed(5),
      bounds.getNorth().toFixed(5)
    ].join(",")

    this.dispatch("viewport-changed", {
      detail: {
        lat: center.lat.toFixed(5),
        lng: center.lng.toFixed(5),
        zoom: Math.round(this.map.getZoom()),
        bbox
      }
    })
  }

  setTileLayer(styleKey) {
    const L = window.L
    const config = BASEMAP_LAYERS[styleKey] || BASEMAP_LAYERS.voyager

    if (this.tileLayerGroup) {
      this.map.removeLayer(this.tileLayerGroup)
    }

    const layers = config.urls.map((url, idx) =>
      L.tileLayer(url, {
        attribution: idx === 0 ? config.attribution : "",
        maxZoom: config.maxZoom || 19
      })
    )
    this.tileLayerGroup = L.layerGroup(layers).addTo(this.map)
  }

  selectBasemap(event) {
    const key = event.currentTarget.dataset.basemapKey
    if (!key) return
    this.setTileLayer(key)

    this.basemapOptionTargets.forEach((btn) => {
      const isCurrent = btn.dataset.basemapKey === key
      btn.classList.toggle("text-[#C2412D]", isCurrent)
      btn.classList.toggle("font-semibold", isCurrent)
      btn.classList.toggle("text-[#2B2721]", !isCurrent)
      const existingDot = btn.querySelector("[data-active-dot]")
      if (isCurrent && !existingDot) {
        btn.insertAdjacentHTML("beforeend", '<span class="w-1.5 h-1.5 rounded-full bg-[#C2412D]" data-active-dot></span>')
      } else if (!isCurrent && existingDot) {
        existingDot.remove()
      }
    })
  }

  loadInitialMarkers() {
    this.markersValue.forEach((m) => this.upsertMarker(m))
    this.fitAll()
    this.broadcastViewport()
  }

  buildPinIcon(colorHex, iconKey, { selected = false, temp = false } = {}) {
    const L = window.L
    const inner = ICON_SVG_INNER[iconKey] || ICON_SVG_INNER.pin
    const stateClass = `${selected ? "mms-pin--selected" : ""} ${temp ? "mms-pin--temp" : ""}`

    const html = `
      <div class="mms-pin ${stateClass}">
        <svg width="38" height="46" viewBox="0 0 38 46" fill="none" xmlns="http://www.w3.org/2000/svg">
          <path d="M19 44.5C19 44.5 35 29.8 35 18C35 9.16344 27.8366 2 19 2C10.1634 2 3 9.16344 3 18C3 29.8 19 44.5 19 44.5Z" fill="${colorHex}" stroke="white" stroke-width="2.5"/>
          <g transform="translate(8.5, 7.5) scale(0.88)">
            ${inner}
          </g>
        </svg>
      </div>
    `

    return L.divIcon({
      className: "mms-pin-wrapper",
      html,
      iconSize: [38, 46],
      iconAnchor: [19, 44],
      popupAnchor: [0, -40]
    })
  }

  upsertMarker(data) {
    const L = window.L
    if (!this.map || !L) return

    this.clearTempMarker()
    this.markerData.set(data.id, data)

    if (this.markerLayers.has(data.id)) {
      const existing = this.markerLayers.get(data.id)
      existing.setLatLng([data.latitude, data.longitude])
      existing.setIcon(this.buildPinIcon(data.color_hex, data.icon, { selected: this.selectedMarkerId === data.id }))
      existing.unbindTooltip()
      existing.bindTooltip(this.escapeHtml(data.title), { direction: "top", offset: [0, -40] })
      return
    }

    const pin = L.marker([data.latitude, data.longitude], {
      icon: this.buildPinIcon(data.color_hex, data.icon, { selected: this.selectedMarkerId === data.id }),
      draggable: this.canEditValue
    }).addTo(this.map)

    pin.bindTooltip(this.escapeHtml(data.title), { direction: "top", offset: [0, -40] })

    pin.on("click", () => {
      this.openMarker(data.id)
    })

    if (this.canEditValue) {
      pin.on("dragend", (e) => {
        const pos = e.target.getLatLng()
        this.persistMarkerPosition(data.id, pos.lat, pos.lng)
      })
    }

    this.markerLayers.set(data.id, pin)
  }

  removeMarker(markerId) {
    const pin = this.markerLayers.get(markerId)
    if (pin) {
      this.map.removeLayer(pin)
      this.markerLayers.delete(markerId)
    }
    this.markerData.delete(markerId)

    if (this.selectedMarkerId === markerId) {
      this.selectedMarkerId = null
      this.closePanel()
    }
  }

  openMarker(markerId) {
    const data = this.markerData.get(markerId)
    if (!data) return

    this.setSelectedMarker(markerId)
    this.showPanel()
    this.panelFrameTarget.src = data.show_url
  }

  selectMarkerFromCard(event) {
    const card = event.currentTarget
    const markerId = Number(card.dataset.markerId)
    const data = this.markerData.get(markerId)
    if (!data) return

    this.map.flyTo([data.latitude, data.longitude], Math.max(this.map.getZoom(), 14), {
      duration: 0.65
    })
    this.openMarker(markerId)
  }

  setSelectedMarker(markerId) {
    const previousId = this.selectedMarkerId
    this.selectedMarkerId = markerId

    if (previousId && this.markerLayers.has(previousId)) {
      const prevData = this.markerData.get(previousId)
      this.markerLayers.get(previousId).setIcon(this.buildPinIcon(prevData.color_hex, prevData.icon, { selected: false }))
    }

    if (markerId && this.markerLayers.has(markerId)) {
      const currData = this.markerData.get(markerId)
      this.markerLayers.get(markerId).setIcon(this.buildPinIcon(currData.color_hex, currData.icon, { selected: true }))
    }

    document.querySelectorAll(".mms-spot-card").forEach((el) => {
      const isMatch = markerId && Number(el.dataset.markerId) === Number(markerId)
      el.classList.toggle("mms-spot-card--selected", Boolean(isMatch))
      if (isMatch) {
        el.scrollIntoView({ behavior: "smooth", block: "nearest" })
      }
    })
  }

  toggleDropPinMode() {
    if (!this.canEditValue) return

    this.dropPinMode = !this.dropPinMode
    this.element.classList.toggle("mms-drop-pin-mode", this.dropPinMode)

    if (this.hasDropPinHintTarget) {
      this.dropPinHintTarget.classList.toggle("hidden", !this.dropPinMode)
    }
    if (this.hasDropPinLabelTarget) {
      this.dropPinLabelTarget.textContent = this.dropPinMode ? "Click Map..." : "Add Spot"
    }
  }

  async startNewMarkerAt(lat, lng, { title = "", address = "" } = {}) {
    if (!this.canEditValue) return

    const roundedLat = Number(lat).toFixed(6)
    const roundedLng = Number(lng).toFixed(6)

    this.placeTempMarker(lat, lng)
    this.setSelectedMarker(null)

    let resolvedAddress = address
    if (!resolvedAddress && this.reverseGeocodeUrlValue) {
      if (this.reverseGeocodeAbort) this.reverseGeocodeAbort.abort()
      const controller = new AbortController()
      this.reverseGeocodeAbort = controller

      try {
        const res = await fetch(`${this.reverseGeocodeUrlValue}?lat=${roundedLat}&lng=${roundedLng}`, {
          signal: controller.signal
        })
        if (res.ok) {
          const json = await res.json()
          resolvedAddress = json.address || ""
        }
      } catch (err) {
        if (err.name === "AbortError") return
      }
    }

    const params = new URLSearchParams({
      latitude: roundedLat,
      longitude: roundedLng
    })
    if (title) params.set("title", title)
    if (resolvedAddress) params.set("address", resolvedAddress)

    this.showPanel()
    this.panelFrameTarget.src = `${this.newMarkerUrlValue}?${params.toString()}`
  }

  placeTempMarker(lat, lng) {
    const L = window.L
    this.clearTempMarker()
    this.tempMarker = L.marker([lat, lng], {
      icon: this.buildPinIcon("#F43F5E", "pin", { temp: true })
    }).addTo(this.map)
  }

  clearTempMarker() {
    if (this.tempMarker && this.map) {
      this.map.removeLayer(this.tempMarker)
      this.tempMarker = null
    }
  }

  handleSearchResult(event) {
    const { name, address, latitude, longitude } = event.detail
    if (!this.map) return

    this.map.flyTo([latitude, longitude], 15, { duration: 0.8 })
    this.placeTempMarker(latitude, longitude)

    if (this.canEditValue) {
      this.startNewMarkerAt(latitude, longitude, { title: name, address })
    } else if (this.tempMarker) {
      this.tempMarker
        .bindPopup(`<div class="text-xs"><strong>${this.escapeHtml(name)}</strong><br><span class="text-slate-500">${this.escapeHtml(address)}</span></div>`)
        .openPopup()
    }
  }

  handleSync(event) {
    const { action, marker, markerId } = event.detail
    if (action === "upsert" && marker) {
      this.upsertMarker(marker)
      this.setSelectedMarker(marker.id)
      this.map.panTo([marker.latitude, marker.longitude])
    } else if (action === "delete" && markerId) {
      this.removeMarker(Number(markerId))
    }
  }

  async persistMarkerPosition(markerId, lat, lng) {
    const data = this.markerData.get(markerId)
    if (!data) return

    const csrfToken = document.querySelector('meta[name="csrf-token"]')?.content
    try {
      const res = await fetch(data.move_url, {
        method: "PATCH",
        headers: {
          "Content-Type": "application/json",
          "X-CSRF-Token": csrfToken,
          Accept: "application/json"
        },
        body: JSON.stringify({
          latitude: Number(lat).toFixed(6),
          longitude: Number(lng).toFixed(6)
        })
      })
      if (res.ok) {
        const json = await res.json()
        if (json.marker) {
          this.markerData.set(markerId, json.marker)
        }
      } else {
        this.markerLayers.get(markerId)?.setLatLng([data.latitude, data.longitude])
      }
    } catch (_) {
      this.markerLayers.get(markerId)?.setLatLng([data.latitude, data.longitude])
    }
  }

  fitAll() {
    const L = window.L
    if (!this.map || !L) return

    const layers = Array.from(this.markerLayers.values())
    if (layers.length === 0) {
      this.map.setView([37.7749, -122.4194], 4)
      return
    }

    if (layers.length === 1) {
      this.map.setView(layers[0].getLatLng(), 14)
      return
    }

    const group = L.featureGroup(layers)
    this.map.fitBounds(group.getBounds(), {
      paddingTopLeft: [70, 90],
      paddingBottomRight: [70, 70],
      maxZoom: 15
    })
  }

  showPanel() {
    this.panelWrapperTarget.classList.remove("hidden")
    this.dispatch("panel-opened")
  }

  panelLoaded() {
    if (this.panelFrameTarget.innerHTML.trim().length > 0) {
      this.showPanel()
    }
  }

  closePanel() {
    this.clearTempMarker()
    this.setSelectedMarker(null)
    this.panelFrameTarget.innerHTML = ""
    this.panelFrameTarget.removeAttribute("src")
    this.panelWrapperTarget.classList.add("hidden")
  }

  escapeHtml(str) {
    return String(str || "")
      .replaceAll("&", "&amp;")
      .replaceAll("<", "&lt;")
      .replaceAll(">", "&gt;")
      .replaceAll('"', "&quot;")
  }
}
