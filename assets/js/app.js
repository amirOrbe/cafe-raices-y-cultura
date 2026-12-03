// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/crc"
import topbar from "../vendor/topbar"
import {disconnectWhenHidden} from "./disconnect_when_hidden"

// ---------------------------------------------------------------------------
// Hooks
// ---------------------------------------------------------------------------

/**
 * CarouselAutoplay — pushes "carousel_next" event to the server every 6 seconds
 * while `data-autoplay="true"` (the server owns the pause toggle).
 * Pauses on hover / touch to avoid interrupting the user, and
 * asks the server to stay paused when the visitor prefers reduced motion.
 */
const CarouselAutoplay = {
  mounted() {
    this.interval = null
    this._touchStartX = null
    this._hovering = false

    if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) {
      this.pushEvent("disable_autoplay", {})
    } else {
      this.syncAutoplay()
    }

    this.el.addEventListener("mouseenter", () => { this._hovering = true; this.stopAutoplay() })
    this.el.addEventListener("mouseleave", () => { this._hovering = false; this.syncAutoplay() })
    this.el.addEventListener("touchstart", (e) => {
      this.stopAutoplay()
      this._touchStartX = e.touches[0].clientX
    }, {passive: true})
    this.el.addEventListener("touchend", (e) => {
      if (this._touchStartX !== null) {
        const dx = e.changedTouches[0].clientX - this._touchStartX
        if (Math.abs(dx) > 50) {
          this.pushEvent(dx < 0 ? "carousel_next" : "carousel_prev", {})
        }
        this._touchStartX = null
      }
      clearTimeout(this._touchTimeout)
      this._touchTimeout = setTimeout(() => this.syncAutoplay(), 3000)
    }, {passive: true})
  },
  updated() {
    // Re-sync only when the pause state flips, so slide changes don't reset the timer
    if (this.enabled() !== (this.interval !== null) && !this._hovering) this.syncAutoplay()
  },
  destroyed() {
    this.stopAutoplay()
    clearTimeout(this._touchTimeout)
  },
  enabled() {
    return this.el.dataset.autoplay === "true"
  },
  syncAutoplay() {
    if (this.enabled()) {
      this.startAutoplay()
    } else {
      this.stopAutoplay()
    }
  },
  startAutoplay() {
    this.stopAutoplay()
    this.interval = setInterval(() => {
      this.pushEvent("carousel_next", {})
    }, 6000)
  },
  stopAutoplay() {
    if (this.interval) {
      clearInterval(this.interval)
      this.interval = null
    }
  }
}

/**
 * SoundNotifier — plays audio cues via Web Audio API when the server pushes
 * a "play_sound" event. No audio files required.
 *
 * Sound types:
 *   "new_order"  — two quick bell hits → cocina/barra cuando llega una comanda
 *   "item_ready" — three-note ascending chime → mesero cuando el platillo está listo
 */
const SoundNotifier = {
  mounted() {
    this._userInteracted = false

    // Track first user interaction so the AudioContext can be created unlocked.
    // Tablets stay silent until then, so the stations show a "Toca para activar
    // el sonido" button (#sound-hint) that disappears on the first touch.
    const onInteract = () => {
      this._userInteracted = true
      document.getElementById("sound-hint")?.classList.add("hidden")
    }
    document.addEventListener("click",    onInteract, { passive: true })
    document.addEventListener("touchend", onInteract, { passive: true })

    // Tapping the hint itself plays the alert once, so staff know what to listen for
    document.getElementById("sound-hint")?.addEventListener("click", () => this._play("new_order"))

    this.handleEvent("play_sound", ({ type }) => {
      this._play(type)
    })
  },

  // Creates a short-lived AudioContext, plays the sound, then closes it
  // immediately so the browser never shows persistent media controls.
  _play(type) {
    try {
      const ctx  = new (window.AudioContext || window.webkitAudioContext)()
      const tones = type === "new_order"
        ? [{ freq: 880, t: 0, dur: 0.22 }, { freq: 880, t: 0.26, dur: 0.22 }]
        : [{ freq: 523.25, t: 0, dur: 0.20 }, { freq: 659.25, t: 0.14, dur: 0.20 }, { freq: 783.99, t: 0.28, dur: 0.38 }]

      const totalDuration = Math.max(...tones.map(n => n.t + n.dur))

      tones.forEach(({ freq, t, dur }) => {
        const osc  = ctx.createOscillator()
        const gain = ctx.createGain()
        osc.connect(gain)
        gain.connect(ctx.destination)
        osc.type = "sine"
        osc.frequency.value = freq
        gain.gain.setValueAtTime(0.28, ctx.currentTime + t)
        gain.gain.exponentialRampToValueAtTime(0.001, ctx.currentTime + t + dur)
        osc.start(ctx.currentTime + t)
        osc.stop(ctx.currentTime + t + dur + 0.05)
      })

      // Close the context once all tones have finished — no lingering session
      setTimeout(() => ctx.close(), (totalDuration + 0.15) * 1000)
    } catch (_e) {
      // AudioContext unavailable — silently ignore
    }
  }
}

/**
 * GeolocationClockIn — requests the device's GPS position and pushes it to
 * the LiveView so the server can verify the employee is near the café.
 *
 * Events pushed to the server:
 *   "location_requesting"     — {} (GPS query started, show loading state)
 *   "clock_in_with_location"  — { latitude, longitude }
 *   "location_denied"         — { reason: "permission_denied" | "unavailable" | "timeout" }
 */
const GeolocationClockIn = {
  mounted() {
    this.el.addEventListener("click", (e) => {
      e.preventDefault()
      this.requestLocation()
    })
  },

  requestLocation() {
    if (!navigator.geolocation) {
      this.pushEvent("location_denied", {reason: "unavailable"})
      return
    }

    // Notify server that we're waiting for GPS (show loading spinner)
    this.pushEvent("location_requesting", {})

    navigator.geolocation.getCurrentPosition(
      (position) => {
        this.pushEvent("clock_in_with_location", {
          latitude: position.coords.latitude,
          longitude: position.coords.longitude
        })
      },
      (err) => {
        // GeolocationPositionError codes:
        //   1 = PERMISSION_DENIED  → user must change browser settings, can't retry
        //   2 = POSITION_UNAVAILABLE → GPS hardware issue, may retry
        //   3 = TIMEOUT            → took too long, may retry
        const reason = err.code === 1 ? "permission_denied"
                     : err.code === 2 ? "unavailable"
                     : "timeout"
        this.pushEvent("location_denied", {reason})
      },
      // Allow positions up to 60 s old so slow indoor GPS can still succeed
      {enableHighAccuracy: true, timeout: 12000, maximumAge: 60000}
    )
  }
}

/**
 * FloorMapEditor — enables drag-and-drop repositioning of table chips on the
 * admin floor-map canvas. On drop, pushes a "table_moved" event to the server
 * with { id, x_pct, y_pct } so the new position can be persisted.
 *
 * Usage: <div id="..." phx-hook="FloorMapEditor">
 *          <div data-table-id="1" style="left: 30%; top: 50%">...</div>
 *        </div>
 */
const FloorMapEditor = {
  mounted() {
    const container = this.el
    let dragging = null
    let startClientX = 0, startClientY = 0
    let origLeft = 0, origTop = 0
    let moved = false

    container.addEventListener('pointerdown', (e) => {
      // Let clicks on action buttons (edit, etc.) propagate normally
      if (e.target.closest('[data-no-drag]')) return
      const chip = e.target.closest('[data-table-id]')
      if (!chip || e.button !== 0) return
      // Don't prevent default yet — wait to see if user actually drags
      // (prevents stealing touch-scroll when just tapping)

      dragging = chip
      moved = false
      startClientX = e.clientX
      startClientY = e.clientY
      origLeft = parseFloat(chip.style.left)
      origTop  = parseFloat(chip.style.top)

      chip.style.zIndex     = '50'
      chip.style.transition = 'none'
      container.setPointerCapture(e.pointerId)
    })

    container.addEventListener('pointermove', (e) => {
      if (!dragging) return
      const rect = container.getBoundingClientRect()
      const dx = (e.clientX - startClientX) / rect.width  * 100
      const dy = (e.clientY - startClientY) / rect.height * 100

      if (Math.abs(dx) > 0.5 || Math.abs(dy) > 0.5) {
        moved = true
        e.preventDefault() // Only steal scroll once we know it's a drag
      }

      dragging.style.left = clamp(origLeft + dx, 3, 97) + '%'
      dragging.style.top  = clamp(origTop  + dy, 3, 97) + '%'
    }, { passive: false })

    container.addEventListener('pointerup', (e) => {
      if (!dragging) return
      if (moved) {
        this.pushEvent('table_moved', {
          id:    parseInt(dragging.dataset.tableId),
          x_pct: parseFloat(dragging.style.left),
          y_pct: parseFloat(dragging.style.top)
        })
      } else {
        // Short tap (no drag) — treat as click: open the edit modal
        const id = parseInt(dragging.dataset.tableId)
        this.pushEvent('edit_table', { id: id })
      }
      dragging.style.zIndex     = ''
      dragging.style.transition = ''
      dragging = null
    })

    function clamp(v, min, max) { return Math.min(max, Math.max(min, v)) }
  }
}

/**
 * DismissableTip — hides an onboarding tip panel and remembers the choice
 * in localStorage so it never shows again for this browser.
 *
 * The tip's content must be static and the element needs phx-update="ignore":
 * otherwise every re-render (e.g. a station's clock tick) wipes the inline
 * display:none and the dismissed tip reappears.
 *
 * Usage: <div id="tip-cocina" phx-hook="DismissableTip" phx-update="ignore" data-tip-id="cocina">
 *          ...content...
 *          <button data-dismiss-tip>Entendido</button>
 *        </div>
 */
const DismissableTip = {
  mounted() {
    const tipId = this.el.dataset.tipId
    const key   = `crc_tip_dismissed_${tipId}`

    // Already dismissed in a previous session — vanish immediately
    if (localStorage.getItem(key)) {
      this.el.style.display = "none"
      return
    }

    const btn = this.el.querySelector("[data-dismiss-tip]")
    if (btn) {
      btn.addEventListener("click", () => {
        localStorage.setItem(key, "1")
        this.el.style.transition = "opacity 0.25s"
        this.el.style.opacity    = "0"
        setTimeout(() => { this.el.style.display = "none" }, 280)
      })
    }
  }
}

/**
 * AutoDismissFlash — hides a flash toast automatically after a few seconds.
 * Reuses the flash element's own phx-click (clear-flash + hide) so the server
 * flash is also cleared. Hovering keeps it on screen.
 */
const AutoDismissFlash = {
  mounted() {
    this._delay = 5000
    this._arm()
    this.el.addEventListener("mouseenter", () => clearTimeout(this._t))
    this.el.addEventListener("mouseleave", () => this._arm())
  },
  _arm() {
    clearTimeout(this._t)
    this._t = setTimeout(() => this.el.click(), this._delay)
  },
  destroyed() {
    clearTimeout(this._t)
  }
}

/**
 * ScheduleShare — "Compartir / Descargar horario" button on /admin/horarios.
 *
 * Draws the week grid on a <canvas> (designed to be read inside WhatsApp)
 * from the JSON in data-schedule. The PNG is prepared ahead of time, on
 * mount and whenever the schedule changes, because iOS only opens the share
 * sheet when navigator.share() runs directly inside the tap.
 *
 * Phones that can share image files get "Compartir horario" (share sheet →
 * WhatsApp, or "Guardar imagen"); everything else gets "Descargar horario".
 */
const SCHEDULE_COLORS = {
  // cafe-light theme converted to hex (canvas can't rely on oklch()).
  page: "#fbf4ea", head: "#f1e6d8", line: "#e3d5c4", ink: "#1f0b02",
  primary: "#723c23", cream: "#fbf4ea", label: "rgba(211, 141, 56, 0.22)",
}

function drawSchedule({days, updated, rows}) {
  const C = SCHEDULE_COLORS
  const font = getComputedStyle(document.body).fontFamily
  const W = 760, PAD = 20, NAME_W = 132, BAND_H = 92, HEAD_H = 40, ROW_H = 50
  const colW = (W - PAD * 2 - NAME_W) / days.length
  const tableH = HEAD_H + rows.length * ROW_H
  const H = BAND_H + PAD + tableH + 52
  const scale = 2

  const canvas = document.createElement("canvas")
  canvas.width = W * scale
  canvas.height = H * scale
  const ctx = canvas.getContext("2d")
  ctx.scale(scale, scale)
  ctx.textBaseline = "middle"

  const setFont = (weight, size) => { ctx.font = `${weight} ${size}px ${font}` }
  const fit = (text, maxW) => {
    if (ctx.measureText(text).width <= maxW) return text
    let t = text
    while (t.length > 1 && ctx.measureText(t + "…").width > maxW) t = t.slice(0, -1)
    return t.trimEnd() + "…"
  }

  // Page + header band
  ctx.fillStyle = C.page
  ctx.fillRect(0, 0, W, H)
  ctx.fillStyle = C.primary
  ctx.fillRect(0, 0, W, BAND_H)
  ctx.fillStyle = C.cream
  setFont(700, 30)
  ctx.fillText("Horarios", PAD, 38)
  setFont(500, 14)
  ctx.globalAlpha = 0.85
  ctx.fillText(["Café Raíces y Cultura", updated].filter(Boolean).join("  ·  "), PAD, 68)
  ctx.globalAlpha = 1

  // Table frame
  const top = BAND_H + PAD
  const left = PAD, right = W - PAD
  ctx.save()
  ctx.beginPath()
  ctx.roundRect(left, top, right - left, tableH, 12)
  ctx.clip()
  ctx.fillStyle = "#fffaf3"
  ctx.fillRect(left, top, right - left, tableH)
  ctx.fillStyle = C.head
  ctx.fillRect(left, top, right - left, HEAD_H)

  // Day headers
  ctx.textAlign = "center"
  ctx.fillStyle = C.ink
  setFont(700, 15)
  days.forEach((d, i) => ctx.fillText(d, left + NAME_W + colW * (i + 0.5), top + HEAD_H / 2))

  // Rows
  rows.forEach((row, r) => {
    const y = top + HEAD_H + r * ROW_H
    const mid = y + ROW_H / 2

    ctx.textAlign = "left"
    ctx.fillStyle = C.ink
    setFont(700, 16)
    ctx.fillText(fit(row.name, NAME_W - 24), left + 14, mid)

    row.cells.forEach((cell, i) => {
      const x = left + NAME_W + colW * i
      const cx = x + colW / 2
      ctx.textAlign = "center"

      if (!cell) {
        ctx.fillStyle = C.ink
        ctx.globalAlpha = 0.45
        setFont(500, 15)
        ctx.fillText("Off", cx, mid)
        ctx.globalAlpha = 1
        return
      }
      if (cell.label) {
        ctx.fillStyle = C.label
        ctx.fillRect(x, y, colW, ROW_H)
      }
      ctx.fillStyle = C.ink
      if (cell.label && cell.hours) {
        setFont(700, 12)
        ctx.fillText(fit(cell.label, colW - 10), cx, mid - 10)
        setFont(600, 15)
        ctx.fillText(fit(cell.hours, colW - 8), cx, mid + 10)
      } else if (cell.label) {
        setFont(700, 14)
        ctx.fillText(fit(cell.label, colW - 10), cx, mid)
      } else {
        // Long shifts ("8:30 a 2:30") shrink a little, then split in two lines.
        let size = 16
        setFont(600, size)
        while (size > 13 && ctx.measureText(cell.hours).width > colW - 10) setFont(600, --size)
        if (ctx.measureText(cell.hours).width <= colW - 10) {
          ctx.fillText(cell.hours, cx, mid)
        } else {
          const [from, to] = cell.hours.split(" a ")
          ctx.fillText(fit(`${from} a`, colW - 8), cx, mid - 9)
          ctx.fillText(fit(to || "", colW - 8), cx, mid + 9)
        }
      }
    })
  })

  // Grid lines
  ctx.strokeStyle = C.line
  ctx.lineWidth = 1
  ctx.beginPath()
  for (let r = 0; r <= rows.length; r++) {
    const y = Math.round(top + HEAD_H + r * ROW_H) + 0.5
    ctx.moveTo(left, y); ctx.lineTo(right, y)
  }
  for (let i = 0; i <= days.length; i++) {
    const x = Math.round(left + NAME_W + colW * i) + 0.5
    ctx.moveTo(x, top); ctx.lineTo(x, top + tableH)
  }
  ctx.stroke()
  ctx.restore()
  ctx.strokeStyle = C.line
  ctx.beginPath()
  ctx.roundRect(left + 0.5, top + 0.5, right - left - 1, tableH - 1, 12)
  ctx.stroke()

  // Footer
  ctx.textAlign = "left"
  ctx.fillStyle = C.ink
  ctx.globalAlpha = 0.65
  setFont(500, 13)
  ctx.fillText("Consulta tu horario en la app, en «Mi horario».", PAD, top + tableH + 26)
  ctx.globalAlpha = 1

  return canvas
}

const ScheduleShare = {
  mounted() {
    const probe = new File([new Blob()], "x.png", {type: "image/png"})
    this.canShare = !!(navigator.canShare && navigator.canShare({files: [probe]}))
    this.el.querySelector('[data-mode="share"]').classList.toggle("hidden", !this.canShare)
    this.el.querySelector('[data-mode="share"]').classList.toggle("inline-flex", this.canShare)
    this.el.querySelector('[data-mode="download"]').classList.toggle("hidden", this.canShare)
    this.el.querySelector('[data-mode="download"]').classList.toggle("inline-flex", !this.canShare)

    this.el.addEventListener("click", () => this.share())
    this.prepare()
  },
  updated() { this.prepare() },
  async prepare() {
    const data = JSON.parse(this.el.dataset.schedule)
    const token = (this._token = {})
    this.file = null
    if (!data.rows.length) return
    await document.fonts.ready
    drawSchedule(data).toBlob((blob) => {
      if (this._token !== token || !blob) return
      this.file = new File([blob], "horarios-crc.png", {type: "image/png"})
    }, "image/png")
  },
  share() {
    if (!this.file) return
    if (this.canShare) {
      navigator.share({files: [this.file], title: "Horarios CRC"}).catch((err) => {
        if (err.name !== "AbortError") this.download()
      })
    } else {
      this.download()
    }
  },
  download() {
    const url = URL.createObjectURL(this.file)
    const a = document.createElement("a")
    a.href = url
    a.download = this.file.name
    document.body.appendChild(a)
    a.click()
    a.remove()
    setTimeout(() => URL.revokeObjectURL(url), 1000)
    this.pushEvent("schedule_downloaded", {})
  }
}

/**
 * ShiftCellInput — the text box of the admin schedule grid (/admin/horarios).
 * After saving a cell the server moves the editor to the next day and pushes
 * that day's text here, so the SAME input is reused: on phones the keyboard
 * stays open and the admin can fill a whole row like a spreadsheet.
 * Escape closes the editor.
 */
const ShiftCellInput = {
  mounted() {
    this.el.focus()
    this.el.select()
    this.handleEvent("shift-cell:set", ({value}) => {
      this.el.value = value
      this.el.focus()
      this.el.select()
    })
    this.el.addEventListener("keydown", (e) => {
      if (e.key === "Escape") this.pushEvent("close_cell", {})
    })
  }
}

// ---------------------------------------------------------------------------
// LiveSocket setup
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// LiveView external uploader for La Vera photo galleries: the browser PUTs each file
// straight to the (presigned) bucket URL — the files never pass through the app server.
// Photos also get a ~640px JPEG thumbnail made here, uploaded first to its own URL.
// ---------------------------------------------------------------------------

const putWithProgress = (url, body, onProgress) =>
  new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest()
    xhr.open("PUT", url)
    xhr.upload.onprogress = (e) => { if (e.lengthComputable) onProgress(e.loaded / e.total) }
    xhr.onload = () => (xhr.status >= 200 && xhr.status < 300 ? resolve() : reject(new Error(`HTTP ${xhr.status}`)))
    xhr.onerror = () => reject(new Error("network"))
    xhr.ontimeout = () => reject(new Error("timeout"))
    xhr.send(body)
  })

const makeThumbnail = async (file, width = 640) => {
  try {
    const bitmap = await createImageBitmap(file, {resizeWidth: width, resizeQuality: "medium"})
    const canvas = document.createElement("canvas")
    canvas.width = bitmap.width
    canvas.height = bitmap.height
    canvas.getContext("2d").drawImage(bitmap, 0, 0)
    bitmap.close && bitmap.close()
    return await new Promise((res) => canvas.toBlob(res, "image/jpeg", 0.8))
  } catch (_e) {
    return null // the gallery falls back to the full image
  }
}

const uploadEntry = async (entry) => {
  const {file, meta} = entry
  try {
    if (meta.thumb_url) {
      const thumb = await makeThumbnail(file)
      if (thumb) await putWithProgress(meta.thumb_url, thumb, () => {}).catch(() => {})
    }
    // Hold at 99% until the main object is stored: 100 tells the server it is done.
    await putWithProgress(meta.url, file, (f) => entry.progress(Math.min(99, Math.round(f * 100))))
    entry.progress(100)
  } catch (_e) {
    entry.error()
  }
}

const Uploaders = {
  S3: (entries) => {
    const queue = [...entries]
    const worker = async () => { while (queue.length) await uploadEntry(queue.shift()) }
    Array.from({length: Math.min(3, queue.length)}, worker)
  },
}

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  uploaders: Uploaders,
  hooks: {
    ...colocatedHooks,
    AutoDismissFlash,
    CarouselAutoplay,
    DismissableTip,
    FloorMapEditor,
    GeolocationClockIn,
    ScheduleShare,
    ShiftCellInput,
    SoundNotifier,
  },
})

// Show progress bar on live navigation and form submits
// #724c21 = --color-primary (cafe-light); canvas gradients need a plain hex
topbar.config({barColors: {0: "#724c21"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// Smooth-scrolls a target into view — used by <.step_link> in
// admin_components.ex to make a modal's "step flow" breadcrumb actually
// jump to the section it names, instead of being a decorative progress
// indicator that looks clickable but isn't.
window.addEventListener("phx:scroll-to", ({detail}) => {
  document.getElementById(detail.id)?.scrollIntoView({behavior: "smooth", block: "start"})
})

// connect if there are any LiveViews on the page
liveSocket.connect()
disconnectWhenHidden(liveSocket)

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}
