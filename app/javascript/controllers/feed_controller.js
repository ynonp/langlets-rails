import { Controller } from "@hotwired/stimulus"
import YoutubeAdapter from "../players/youtube_adapter"
import TiktokAdapter from "../players/tiktok_adapter"
import { PlayerState } from "../players/player_states"

// The Feed tab (App::FeedController): a vertical, scroll-snapped stack of the
// user's own videos. Deliberately NOT built on main-video-player — that engine
// plays one lesson segment with a transcript; this plays many videos in a row
// and needs only a loop, a subtitle line and a mute switch.
//
// Exactly one provider iframe exists at a time. A slide that scrolls into view
// gets a fresh adapter; the previous one is destroyed. Twenty live YouTube
// iframes would melt a phone, and the poster image covers the swap.
//
// Every slide carries a transparent tap layer above its iframe. Without it the
// iframe swallows the touch and a vertical swipe never reaches the scroller.
const CAPTION_MODES = ["both", "original", "off"]
const TICK_MS = 150
const STORAGE_MUTED = "langlets:feed:muted"
const STORAGE_CAPTIONS = "langlets:feed:captions"

export default class extends Controller {
  static targets = ["slide"]

  connect() {
    this.subtitles = new Map()
    // Pristine copies of the server-rendered slides, taken before any of them
    // is activated: each further round is built from these.
    this.templates = this.slideTargets.map((slide) => slide.cloneNode(true))
    this.muted = this.readSetting(STORAGE_MUTED, "false") === "true"
    this.captionMode = this.readSetting(STORAGE_CAPTIONS, "both")
    if (!CAPTION_MODES.includes(this.captionMode)) this.captionMode = "both"
    this.renderSettings()

    this.handleVisibility = this.handleVisibility.bind(this)
    this.handleTabHidden = () => this.suspend()
    this.handleTabShown = () => this.resume()
    document.addEventListener("visibilitychange", this.handleVisibility)
    window.addEventListener("native-tab:hidden", this.handleTabHidden)
    window.addEventListener("native-tab:shown", this.handleTabShown)

    this.observer = new IntersectionObserver((entries) => this.intersected(entries), {
      root: this.element,
      threshold: 0.6,
    })
    this.slideTargets.forEach((slide) => this.observer.observe(slide))
  }

  // Slides appended by appendRound() are targets too; watch them as they land.
  slideTargetConnected(slide) {
    this.observer?.observe(slide)
  }

  disconnect() {
    this.observer?.disconnect()
    document.removeEventListener("visibilitychange", this.handleVisibility)
    window.removeEventListener("native-tab:hidden", this.handleTabHidden)
    window.removeEventListener("native-tab:shown", this.handleTabShown)
    this.teardown()
  }

  // --- actions -----------------------------------------------------------

  togglePlay() {
    if (!this.adapter) return
    if (this.playing) {
      this.userPaused = true
      this.adapter.pauseVideo()
    } else {
      this.userPaused = false
      this.applyMute()
      this.adapter.playVideo()
    }
  }

  toggleMute() {
    this.muted = !this.muted
    this.writeSetting(STORAGE_MUTED, String(this.muted))
    this.applyMute()
    this.renderSettings()
  }

  cycleCaptions() {
    const next = (CAPTION_MODES.indexOf(this.captionMode) + 1) % CAPTION_MODES.length
    this.captionMode = CAPTION_MODES[next]
    this.writeSetting(STORAGE_CAPTIONS, this.captionMode)
    this.renderSettings()
  }

  // Arrow Down / Arrow Up: the keyboard equivalent of swiping up / down.
  next(event) {
    this.step(event, 1)
  }

  previous(event) {
    this.step(event, -1)
  }

  step(event, offset) {
    if (event.target.closest?.("input, textarea, select, [contenteditable]")) return
    event.preventDefault()
    if (event.repeat && this.stepping) return

    const current = this.activeSlide ? this.slideTargets.indexOf(this.activeSlide) : 0
    const target = this.slideTargets[current + offset]
    if (!target) return

    // Scroll the snap container itself; the IntersectionObserver activates the
    // slide once it lands, exactly as it does after a swipe.
    this.stepping = true
    this.element.scrollTo({ top: target.offsetTop, behavior: "smooth" })
    clearTimeout(this.steppingTimer)
    this.steppingTimer = setTimeout(() => (this.stepping = false), 350)
  }

  // Practice and course links leave the feed (a lesson opens as a native modal
  // on top of it), so stop the sound before the navigation starts.
  pause() {
    this.userPaused = true
    this.adapter?.pauseVideo()
  }

  // --- slide lifecycle ---------------------------------------------------

  intersected(entries) {
    const visible = entries.filter((entry) => entry.isIntersecting)
    if (visible.length === 0) return

    const best = visible.sort((a, b) => b.intersectionRatio - a.intersectionRatio)[0]
    this.activate(best.target)
  }

  activate(slide) {
    if (slide === this.activeSlide) return

    this.teardown()
    this.activeSlide = slide
    this.userPaused = false
    slide.dataset.active = "true"

    // Infinite feed: approaching the end appends another round of the same
    // library in a fresh random order, so there is always a slide to swipe to.
    if (this.slideTargets.indexOf(slide) >= this.slideTargets.length - 2) this.appendRound()

    const mount = document.createElement("div")
    mount.className = "feed-player-mount"
    slide.querySelector("[data-feed-player]").replaceChildren(mount)

    const Adapter = slide.dataset.provider === "tiktok" ? TiktokAdapter : YoutubeAdapter
    const adapter = new Adapter(mount, {
      videoId: slide.dataset.videoId,
      controls: false,
      hl: document.documentElement.lang,
    })
    this.adapter = adapter
    adapter.onStateChange((state) => {
      if (this.adapter !== adapter) return
      this.playing = state === PlayerState.PLAYING
      if (this.playing) slide.dataset.started = "true"
      slide.dataset.playing = String(this.playing)
      // A loop is driven by the tick; ENDED only happens on the last frame of
      // videos whose transcript runs to the very end.
      if (state === PlayerState.ENDED && !this.userPaused) this.restart()
    })

    this.loadSubtitles(slide).then((track) => {
      if (this.adapter !== adapter) return
      this.track = track
      this.applyMute()
      if (track) adapter.seekTo(track.start)
      if (!document.hidden && !this.suspended) adapter.playVideo()
      this.startTicking()
    })

    // Warm the next slide's transcript so swiping doesn't wait on the network.
    const next = this.slideTargets[this.slideTargets.indexOf(slide) + 1]
    if (next) this.loadSubtitles(next)
  }

  appendRound() {
    if (this.templates.length === 0) return

    const round = shuffle(this.templates)
    // Don't play the same video twice in a row across the round boundary.
    const last = this.slideTargets[this.slideTargets.length - 1]
    if (round.length > 1 && round[0].dataset.videoId === last?.dataset.videoId) {
      round.push(round.shift())
    }
    this.element.append(...round.map((template) => template.cloneNode(true)))
  }

  teardown() {
    clearInterval(this.ticker)
    this.ticker = null
    this.track = null
    this.playing = false
    if (this.activeSlide) {
      delete this.activeSlide.dataset.active
      delete this.activeSlide.dataset.started
      delete this.activeSlide.dataset.playing
      this.renderLine(this.activeSlide, null)
      this.renderProgress(this.activeSlide, 0)
      this.activeSlide.querySelector("[data-feed-player]")?.replaceChildren()
    }
    try {
      this.adapter?.destroy()
    } catch (_error) {
      // A provider iframe that never finished loading can throw on destroy.
    }
    this.adapter = null
    this.activeSlide = null
  }

  restart() {
    if (!this.adapter || !this.track) return
    this.adapter.seekTo(this.track.start)
    this.adapter.playVideo()
  }

  suspend() {
    this.suspended = true
    this.adapter?.pauseVideo()
  }

  resume() {
    this.suspended = false
    if (document.hidden || this.userPaused) return
    this.adapter?.playVideo()
  }

  handleVisibility() {
    if (document.hidden) this.suspend()
    else this.resume()
  }

  // --- subtitles ---------------------------------------------------------

  loadSubtitles(slide) {
    const url = slide.dataset.subtitlesUrl
    if (!this.subtitles.has(url)) {
      const request = fetch(url, { headers: { Accept: "application/json" }, credentials: "same-origin" })
        .then((response) => (response.ok ? response.json() : null))
        .catch(() => null)
        .then((track) => {
          // A failed fetch is retried the next time the slide is shown.
          if (!track) this.subtitles.delete(url)
          return track
        })
      this.subtitles.set(url, request)
    }
    return this.subtitles.get(url)
  }

  startTicking() {
    clearInterval(this.ticker)
    this.ticker = setInterval(() => this.tick(), TICK_MS)
  }

  async tick() {
    const adapter = this.adapter
    const slide = this.activeSlide
    const track = this.track
    if (!adapter || !slide || !track) return

    const time = await adapter.getCurrentTime()
    if (adapter !== this.adapter || !Number.isFinite(time)) return

    if (this.playing && track.end > track.start && time >= track.end) {
      this.restart()
      return
    }

    const phrase = track.phrases.find((row) => time >= row.start && time < row.end) || null
    this.renderLine(slide, phrase, track)

    const span = track.end - track.start
    this.renderProgress(slide, span > 0 ? (time - track.start) / span : 0)
  }

  renderLine(slide, phrase, track) {
    const original = slide.querySelector("[data-feed-original]")
    const translation = slide.querySelector("[data-feed-translation]")
    if (!original || !translation) return

    const id = phrase ? String(phrase.id) : ""
    if (original.dataset.phraseId === id) return
    original.dataset.phraseId = id

    original.textContent = phrase?.text || ""
    translation.textContent = phrase?.translation || ""
    if (track) {
      original.dir = track.l1_rtl ? "rtl" : "ltr"
      translation.dir = track.l2_rtl ? "rtl" : "ltr"
    }
    slide.querySelector("[data-feed-captions]")?.toggleAttribute("data-empty", !phrase)
  }

  renderProgress(slide, fraction) {
    const bar = slide.querySelector("[data-feed-progress]")
    if (bar) bar.style.transform = `scaleX(${Math.min(Math.max(fraction, 0), 1)})`
  }

  // --- settings ----------------------------------------------------------

  applyMute() {
    if (!this.adapter) return
    if (this.muted) this.adapter.mute()
    else this.adapter.unMute()
  }

  renderSettings() {
    this.element.dataset.muted = String(this.muted)
    this.element.dataset.captions = this.captionMode
  }

  readSetting(key, fallback) {
    try {
      return window.localStorage.getItem(key) ?? fallback
    } catch (_error) {
      return fallback
    }
  }

  writeSetting(key, value) {
    try {
      window.localStorage.setItem(key, value)
    } catch (_error) {
      // Private mode: the toggle still works for this visit.
    }
  }
}

// Fisher–Yates, on a copy.
function shuffle(items) {
  const result = [...items]
  for (let i = result.length - 1; i > 0; i--) {
    const j = Math.floor(Math.random() * (i + 1))
    ;[result[i], result[j]] = [result[j], result[i]]
  }
  return result
}
