import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"
import { test } from "node:test"

const path = new URL("../../app/javascript/controllers/feed_controller.js", import.meta.url)
const source = await readFile(path, "utf8")
const moduleSource = `class Controller {}
const PlayerState = { PLAYING: 1, ENDED: 0 };
` + source.replace(/^import .*$/gm, "")
const { default: FeedController } = await import(
  `data:text/javascript;base64,${Buffer.from(moduleSource).toString("base64")}`
)

function setup(t) {
  t.mock.timers.enable({ apis: ["setTimeout"] })
  const originalDocument = globalThis.document
  globalThis.document = { hidden: false }
  t.after(() => { globalThis.document = originalDocument })

  const controller = new FeedController()
  let playCount = 0
  let ready
  const readiness = new Promise((resolve) => { ready = resolve })
  const entry = {
    embedAutoplay: true,
    adapter: {
      whenReady: () => readiness,
      playVideo: () => { playCount += 1 },
    },
  }
  controller.current = entry
  return { controller, entry, ready, playCount: () => playCount }
}

test("a TikTok card that stalls on swipe gets one play command after readiness", async (t) => {
  const { controller, entry, ready, playCount } = setup(t)
  const watching = controller.watchEmbedAutoplay(entry)

  t.mock.timers.tick(5000)
  assert.equal(playCount(), 0)
  ready()
  await watching
  t.mock.timers.tick(1200)
  assert.equal(playCount(), 1)
  t.mock.timers.tick(5000)
  assert.equal(playCount(), 1)
})

test("a stale or already playing TikTok card does not get a retry", async (t) => {
  const { controller, entry, ready, playCount } = setup(t)
  ready()
  await controller.watchEmbedAutoplay(entry)
  controller.current = {}
  t.mock.timers.tick(1200)
  assert.equal(playCount(), 0)

  controller.current = entry
  await controller.watchEmbedAutoplay(entry)
  controller.playing = true
  t.mock.timers.tick(1200)
  assert.equal(playCount(), 0)
})

test("YouTube starts before subtitles load and seeks only after playback starts", async (t) => {
  const { controller, entry } = setup(t)
  const slide = { dataset: {} }
  const commands = []
  let loadTrack
  const track = new Promise((resolve) => { loadTrack = resolve })
  Object.assign(entry, { slide, embedAutoplay: false, state: -1 })
  entry.adapter.seekTo = (start) => commands.push(["seek", start])
  Object.assign(controller, {
    slideTargets: [slide, {}, {}],
    deactivate() {},
    playerFor: () => entry,
    loadSubtitles: () => track,
    startTicking() {},
    keepNeighbours() {},
    play: () => commands.push(["play"]),
  })

  controller.activate(slide)
  assert.deepEqual(commands, [["play"]])
  loadTrack({ start: 17 })
  await track
  assert.deepEqual(commands, [["play"]])

  controller.stateChanged(entry, 1)
  controller.stateChanged(entry, 1)
  assert.deepEqual(commands, [["play"], ["seek", 17]])
})

test("preloaded feed defers the visible card until tab selection", (t) => {
  const { controller } = setup(t)
  const slide = {}
  const activated = []
  Object.assign(controller, {
    suspended: true,
    activate: (target) => activated.push(target),
  })

  controller.intersected([{ intersectionRatio: 1, target: { closest: () => slide } }])
  assert.deepEqual(activated, [])
  controller.resume()
  assert.deepEqual(activated, [slide])
})

test("the next five cards are requested once when the active card nears the end", async (t) => {
  const { controller } = setup(t)
  const slides = Array.from({ length: 5 }, () => ({}))
  const inserted = []
  Object.assign(controller, {
    activeSlide: slides[0],
    slideTargets: slides,
    nextUrlValue: "/app/feed/page.json?cursor=next",
    element: { insertAdjacentHTML: (_position, html) => inserted.push(html) },
    keepNeighbours() {},
  })
  const fetchPage = t.mock.method(globalThis, "fetch", async () => ({
    ok: true,
    json: async () => ({ html: "<section>Next batch</section>", next_url: "/app/feed/page.json?cursor=later" }),
  }))

  await controller.loadNextPage()
  assert.equal(fetchPage.mock.callCount(), 0)
  controller.activeSlide = slides[3]
  await Promise.all([controller.loadNextPage(), controller.loadNextPage()])
  assert.equal(fetchPage.mock.callCount(), 1)
  assert.deepEqual(inserted, ["<section>Next batch</section>"])
  assert.equal(controller.nextUrlValue, "/app/feed/page.json?cursor=later")
})

test("turning on TikTok sound replaces the locked embed at the same position", async (t) => {
  const { controller, entry } = setup(t)
  const slide = { dataset: { playing: "true" } }
  const commands = []
  entry.slide = slide
  entry.adapter.getCurrentTime = async () => 23
  const replacement = {
    slide,
    embedAutoplay: true,
    soundEnabled: true,
    adapter: {
      unMute: () => commands.push("unmute"),
      mute: () => commands.push("mute"),
      seekTo: (time) => commands.push(["seek", time]),
    },
  }
  Object.assign(controller, {
    destroyPlayer: (target) => assert.equal(target, slide),
    playerFor: (target, options) => {
      assert.equal(target, slide)
      assert.deepEqual(options, { soundEnabled: true })
      return replacement
    },
    loadTrack() {},
    watchEmbedAutoplay() {},
  })

  await controller.toggleTikTokSound(entry)
  assert.equal(controller.current, replacement)
  assert.equal(slide.dataset.sound, "on")
  controller.stateChanged(replacement, 1)
  await controller.toggleTikTokSound(replacement)
  assert.equal(slide.dataset.sound, "muted")
  assert.deepEqual(commands, ["unmute", ["seek", 23], "mute"])
})

test("later TikTok cards use the sound choice for this Feed visit", async (t) => {
  const { controller, entry } = setup(t)
  const options = []
  const makeSlide = () => ({ dataset: { provider: "tiktok" } })
  let unmuteCount = 0
  entry.adapter.unMute = () => { unmuteCount += 1 }
  entry.adapter.mute = () => {}
  Object.assign(controller, {
    tiktokSoundEnabled: true,
    deactivate() {},
    loadTrack() {},
    keepNeighbours() {},
    watchEmbedAutoplay() {},
    playerFor(slide, settings) {
      options.push(settings)
      return { ...entry, slide, soundEnabled: settings.soundEnabled }
    },
  })

  controller.activate(makeSlide())
  assert.equal(controller.current.slide.dataset.sound, "on")
  await controller.toggleTikTokSound(controller.current)
  controller.activate(makeSlide())

  assert.deepEqual(options, [{ soundEnabled: true }, { soundEnabled: false }])
  assert.equal(unmuteCount, 1)
})
