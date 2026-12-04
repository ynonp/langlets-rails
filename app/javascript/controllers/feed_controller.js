import { Controller } from "@hotwired/stimulus"
import YoutubeAdapter from "../players/youtube_adapter"
import TiktokAdapter from "../players/tiktok_adapter"
import { PlayerState } from "../players/player_states"

// The Feed tab (App::FeedController): a vertical, scroll-snapped stack of the
// user's own videos. Deliberately NOT built on main-video-player — that engine
// plays one lesson segment with a transcript; this plays many videos in a row
// and needs only a loop, a subtitle line and a mute switch.
//
// YouTube neighbours can load offscreen, but playback starts on the active
// slide. TikTok's autoplay is triggered by mounting its iframe on activation.
const CAPTION_MODES = ["both", "original", "off"]
const TICK_MS = 150
const AUTOPLAY_GRACE_MS = 1200
const STORAGE_MUTED = "langlets:feed:muted"
const STORAGE_CAPTIONS = "langlets:feed:captions"

export default class extends Controller {
  static targets = ["slide"]
  static values = { nextUrl: String }

  connect() {
    this.subtitles = new Map()
    this.players = new Map()
    this.tiktokSoundEnabled = true
    this.muted = this.readSetting(STORAGE_MUTED, "true") === "true"
    this.captionMode = this.readSetting(STORAGE_CAPTIONS, "both")
    if (!CAPTION_MODES.includes(this.captionMode)) this.captionMode = "both"
    const preloading = new URLSearchParams(window.location.search).has("feed_preload")
    if (preloading && window.langletsFeedVisible === undefined) window.langletsFeedVisible = false
    this.suspended = window.langletsFeedVisible === false
    this.pendingSlide = null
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
    this.slideTargets.forEach((slide) => this.slideTargetConnected(slide))

    if (this.suspended && this.slideTargets.length > 0) {
      const first = this.slideTargets[0]
      this.loadSubtitles(first)
      if (first.dataset.provider === "youtube") this.playerFor(first)
    }
  }

  // Watch slides as each batch lands.
  slideTargetConnected(slide) {
    this.observer?.observe(slide.querySelector("[data-feed-player]"))
  }

  disconnect() {
    this.pageRequest?.abort()
    this.observer?.disconnect()
    document.removeEventListener("visibilitychange", this.handleVisibility)
    window.removeEventListener("native-tab:hidden", this.handleTabHidden)
    window.removeEventListener("native-tab:shown", this.handleTabShown)
    this.teardown()
  }

  // --- actions -----------------------------------------------------------

  togglePlay() {
    if (!this.current) return
    if (this.playing) {
      this.userPaused = true
      this.current.adapter.pauseVideo()
    } else {
      this.userPaused = false
      this.play(this.current)
    }
  }

  toggleMute() {
    if (this.current?.embedAutoplay) {
      this.toggleTikTokSound(this.current)
      return
    }

    if (this.autoMuted) {
      // Muted by the autoplay fallback, not by choice: one tap gives sound.
      this.autoMuted = false
      this.muted = false
    } else {
      this.muted = !this.muted
    }
    this.writeSetting(STORAGE_MUTED, String(this.muted))
    this.applyMute()
    this.renderSettings()
  }

  async toggleTikTokSound(entry) {
    const { slide } = entry
    if (entry.soundEnabled) {
      entry.muted = !entry.muted
      this.tiktokSoundEnabled = !entry.muted
      slide.dataset.sound = entry.muted ? "muted" : "on"
      if (entry.muted) {
        entry.adapter.mute()
        if (!this.playing && this.canAutoplay(entry)) this.play(entry)
      } else {
        entry.adapter.unMute()
      }
      return
    }

    // TikTok's force_muted parameter locks the iframe's volume. Replace
    // that embed only when the learner asks for sound.
    const resumeAt = await entry.adapter.getCurrentTime()
    if (entry !== this.current || this.suspended || document.hidden) return

    this.tiktokSoundEnabled = true
    clearTimeout(this.autoplayTimer)
    this.destroyPlayer(slide)
    const replacement = this.playerFor(slide, { soundEnabled: true })
    replacement.resumeAt = resumeAt
    this.current = replacement
    replacement.adapter.unMute()
    this.playing = false
    slide.dataset.playing = "false"
    slide.dataset.sound = "on"
    this.loadTrack(replacement)
    if (!this.userPaused) this.watchEmbedAutoplay(replacement)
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
    if (!target) {
      if (offset > 0) this.loadNextPage()
      return
    }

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
    this.current?.adapter.pauseVideo()
  }

  // --- slide lifecycle ---------------------------------------------------

  intersected(entries) {
    const visible = entries.filter((entry) => entry.intersectionRatio >= 0.6)
    if (visible.length === 0) {
      const leaving = entries.map((entry) => entry.target.closest(".feed-slide"))
      if (leaving.includes(this.pendingSlide)) this.pendingSlide = null
      if (leaving.includes(this.activeSlide)) this.deactivate()
      return
    }

    const best = visible.sort((a, b) => b.intersectionRatio - a.intersectionRatio)[0]
    const slide = best.target.closest(".feed-slide")
    if (this.suspended || document.hidden) this.pendingSlide = slide
    else this.activate(slide)
  }

  activate(slide) {
    if (slide === this.activeSlide) return

    this.deactivate()
    this.activeSlide = slide
    this.userPaused = false
    slide.dataset.active = "true"

    this.loadNextPage()

    const soundEnabled = slide.dataset.provider === "tiktok" && this.tiktokSoundEnabled
    const entry = this.playerFor(slide, { soundEnabled })
    this.current = entry
    if (soundEnabled) {
      slide.dataset.sound = "on"
      entry.adapter.unMute()
    }
    entry.positioned = false
    entry.track = null
    this.playing = entry.state === PlayerState.PLAYING
    slide.dataset.playing = String(this.playing)

    this.loadTrack(entry)

    if (entry.embedAutoplay) this.watchEmbedAutoplay(entry)
    else if (this.canAutoplay(entry)) this.play(entry)
    this.keepNeighbours(slide)
  }

  loadTrack(entry) {
    this.loadSubtitles(entry.slide).then((track) => {
      if (this.current !== entry) return
      entry.track = track
      this.track = track
      if (this.playing) this.positionAtTranscriptStart(entry)
      this.startTicking()
    })
  }

  async loadNextPage() {
    if (!this.nextUrlValue || this.pageRequest || !this.activeSlide) return
    if (this.slideTargets.indexOf(this.activeSlide) < this.slideTargets.length - 2) return

    const request = new AbortController()
    this.pageRequest = request
    try {
      const response = await fetch(this.nextUrlValue, {
        headers: { Accept: "application/json" },
        credentials: "same-origin",
        signal: request.signal,
      })
      if (!response.ok) return
      const { html, next_url: nextUrl } = await response.json()
      if (request.signal.aborted) return
      this.element.insertAdjacentHTML("beforeend", html)
      this.nextUrlValue = nextUrl || ""
      if (this.activeSlide) this.keepNeighbours(this.activeSlide)
    } catch (error) {
      if (!request.signal.aborted) console.warn("Could not load the next feed cards", error)
    } finally {
      if (this.pageRequest === request) this.pageRequest = null
    }
  }

  // Keep the previous YouTube player warm. TikTok autoplays on a fresh mount.
  deactivate() {
    clearInterval(this.ticker)
    clearTimeout(this.autoplayTimer)
    this.ticker = null
    this.track = null
    this.playing = false
    const slide = this.activeSlide
    if (slide) {
      this.current?.adapter.pauseVideo()
      delete slide.dataset.active
      delete slide.dataset.playing
      this.renderLine(slide, null)
      this.renderProgress(slide, 0)
    }
    if (this.current?.embedAutoplay) this.destroyPlayer(slide)
    this.current = null
    this.activeSlide = null
  }

  teardown() {
    this.deactivate()
    ;[...this.players.keys()].forEach((slide) => this.destroyPlayer(slide))
  }

  // Warm the next subtitle track and YouTube iframe without playing offscreen.
  keepNeighbours(slide) {
    const index = this.slideTargets.indexOf(slide)
    const previous = this.slideTargets[index - 1]
    const next = this.slideTargets[index + 1]
    const keep = new Set([previous, slide, next].filter(Boolean))

    ;[...this.players.keys()].forEach((other) => {
      if (!keep.has(other)) this.destroyPlayer(other)
    })
    if (next) {
      this.loadSubtitles(next)
      if (next.dataset.provider === "youtube") this.playerFor(next)
    }
  }

  playerFor(slide, { soundEnabled = false } = {}) {
    if (this.players.has(slide)) return this.players.get(slide)

    const mount = document.createElement("div")
    mount.className = "feed-player-mount"
    slide.querySelector("[data-feed-player]").replaceChildren(mount)

    const embedAutoplay = slide.dataset.provider === "tiktok"
    const Adapter = embedAutoplay ? TiktokAdapter : YoutubeAdapter
    const entry = {
      slide,
      adapter: new Adapter(mount, {
        videoId: slide.dataset.videoId,
        controls: !embedAutoplay || soundEnabled,
        allowAutoplay: !embedAutoplay,
        hl: document.documentElement.lang,
        autoplay: embedAutoplay && !document.hidden && !this.suspended && !this.userPaused,
        forceMuted: embedAutoplay && !soundEnabled,
      }),
      embedAutoplay,
      soundEnabled,
      state: PlayerState.UNSTARTED,
      track: null,
    }
    entry.adapter.onStateChange((state) => this.stateChanged(entry, state))
    this.players.set(slide, entry)
    return entry
  }

  destroyPlayer(slide) {
    const entry = this.players.get(slide)
    if (!entry) return
    this.players.delete(slide)
    try {
      entry.adapter.destroy()
    } catch (_error) {
      // A provider iframe that never finished loading can throw on destroy.
    }
    slide.querySelector("[data-feed-player]")?.replaceChildren()
    delete slide.dataset.started
    delete slide.dataset.sound
  }

  stateChanged(entry, state) {
    entry.state = state
    if (state === PlayerState.PLAYING && (entry !== this.current || this.suspended || document.hidden)) {
      entry.adapter.pauseVideo()
      return
    }
    if (entry !== this.current) return

    if (state === PlayerState.PLAYING) {
      entry.slide.dataset.started = "true"
      this.positionAtTranscriptStart(entry)
      this.userPaused = false
    }

    this.playing = state === PlayerState.PLAYING
    entry.slide.dataset.playing = String(this.playing)
    if (this.playing) clearTimeout(this.autoplayTimer)
    // A loop is driven by the tick; ENDED only happens on the last frame of
    // videos whose transcript runs to the very end.
    if (state === PlayerState.ENDED && !this.userPaused) this.restart()
  }

  positionAtTranscriptStart(entry) {
    const resumeAt = entry.resumeAt > 0 ? entry.resumeAt : entry.track?.start
    if (entry.positioned || !Number.isFinite(resumeAt)) return
    entry.positioned = true
    // YouTube can fall back to UNSTARTED if seekTo runs before the first play.
    if (resumeAt > 0) entry.adapter.seekTo(resumeAt)
  }

  async watchEmbedAutoplay(entry) {
    await entry.adapter.whenReady()
    if (this.canAutoplay(entry) && !this.playing) this.scheduleAutoplayRetry(entry)
  }

  canAutoplay(entry) {
    return this.current === entry && !this.userPaused && !this.suspended && !document.hidden
  }

  async play(entry) {
    if (entry.embedAutoplay) {
      clearTimeout(this.autoplayTimer)
      entry.adapter.playVideo()
      return
    }

    await entry.adapter.whenReady()
    if (!this.canAutoplay(entry)) return

    this.applyMute()
    entry.adapter.playVideo()
    this.scheduleAutoplayRetry(entry)
  }

  scheduleAutoplayRetry(entry) {
    clearTimeout(this.autoplayTimer)
    this.autoplayTimer = setTimeout(() => {
      if (!this.canAutoplay(entry) || this.playing) return
      // An embed can stall while its card is still scrolling into view.
      if (!entry.embedAutoplay && !this.muted && !this.autoMuted) {
        this.autoMuted = true
        this.renderSettings()
        this.applyMute()
      }
      entry.adapter.playVideo()
    }, AUTOPLAY_GRACE_MS)
  }

  restart() {
    if (!this.current) return
    this.current.adapter.seekTo(this.track?.start ?? 0)
    this.current.adapter.playVideo()
  }

  suspend() {
    this.suspended = true
    this.current?.adapter.pauseVideo()
  }

  resume() {
    this.suspended = false
    if (document.hidden) return
    if (this.pendingSlide) {
      const slide = this.pendingSlide
      this.pendingSlide = null
      if (slide !== this.activeSlide) {
        this.activate(slide)
        return
      }
    }
    if (!this.userPaused && this.current) this.play(this.current)
  }

  handleVisibility() {
    if (document.hidden) this.suspend()
    else if (window.langletsFeedVisible !== false) this.resume()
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
    const entry = this.current
    const track = this.track
    if (!entry || !track) return
    const slide = entry.slide

    const time = await entry.adapter.getCurrentTime()
    if (entry !== this.current || !Number.isFinite(time)) return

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
    if (!this.current || this.current.embedAutoplay) return
    const { adapter } = this.current
    if (this.muted || this.autoMuted) adapter.mute()
    else adapter.unMute()
  }

  renderSettings() {
    this.element.dataset.muted = String(this.muted || this.autoMuted)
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
