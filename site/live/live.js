// The one script of this site that somebody wrote. A browser lets nothing but JavaScript start WebAssembly, or speak to
// the graphics card. So this carries messages and decides nothing: Squid (site/src/water.sq) is told the time and where
// the pointer is, and answers with the calls to make. `water.js`, which loads it, is written by squidc.
const hero = document.querySelector('.hero'), scene = hero.querySelector('.scene'), film = scene.querySelector('noscript'), button = scene.querySelector('.startle')
const canvas = document.createElement('canvas'), text = new TextDecoder(), less = matchMedia('(prefers-reduced-motion:reduce)')
let over = false

// What everybody sees who has no script: the film, and the squid as a drawing.
const giveUp = () => {
  over = true
  canvas.remove()
  hero.classList.remove('alive')
  if (film.isConnected) film.replaceWith(document.createRange().createContextualFragment(film.textContent))
}

try {
  if (less.matches) throw 0
  const gl = canvas.getContext('webgl2', { alpha: false, antialias: false, depth: false, powerPreference: 'high-performance', failIfMajorPerformanceCaveat: true })
  if (!gl) throw 0
  const squid = await (await import('./water.js')).default(), made = []
  const run = bytes => {
    const from = bytes.byteOffset + 4 + new DataView(bytes.buffer, bytes.byteOffset).getUint32(0, true)
    const real = a => a?.m ? made[a.m] : a?.b ? new Uint8Array(bytes.buffer, from + a.b[0], a.b[1]) : a?.w ? new Uint16Array(bytes.buffer, from + a.w[0], a.w[1] / 2) : a
    for (const [name, to, ...args] of JSON.parse(text.decode(new Uint8Array(bytes.buffer, bytes.byteOffset + 4, from - bytes.byteOffset - 4)))) {
      if (name === 'stop') throw Error('too slow for live water')
      if (name === 'size') {
        [canvas.width, canvas.height] = args
        if (gl.drawingBufferWidth !== args[0] || gl.drawingBufferHeight !== args[1]) throw Error(name)
        continue
      }
      const answer = gl[name](...args.map(real))
      if (to > 0) made[to] = answer
      if (to < 0 && answer != -to && !gl.isContextLost()) throw Error(name)
    }
  }
  const draw = now => run(squid.frame(now, canvas.clientWidth, canvas.clientHeight, devicePixelRatio))

  let seen = true, asked = 0, owner = null
  const next = now => {
    asked = 0
    if (over) return
    try { draw(now) } catch (e) { giveUp(); throw e }
    ask()
  }
  const ask = () => { if (seen && !asked && !over) asked = requestAnimationFrame(next) }
  const tell = (kind, e) => {
    const box = canvas.getBoundingClientRect()
    if (!over) squid.point(kind, e.clientX - box.x, e.clientY - box.y)
  }
  // One pointer holds the water, and only that one lets it go.
  const letGo = e => {
    if (owner === null || e.pointerId !== undefined && e.pointerId !== owner.pointerId) return
    const last = e.pointerId === undefined ? owner : e
    owner = null
    tell(last.pointerType === 'mouse' ? 2 : 3, last)
  }

  canvas.setAttribute('role', 'img')
  canvas.setAttribute('aria-label', 'Clear water with a squid in it. It follows the pointer.')
  film.before(canvas)
  draw(performance.now())
  hero.classList.add('alive')

  hero.addEventListener('pointermove', e => { if (owner ? e.pointerId === owner.pointerId : e.isPrimary) tell(0, e) })
  hero.addEventListener('pointerleave', e => { if (!owner && e.isPrimary) tell(3, e) })
  canvas.addEventListener('pointerdown', e => {
    if (owner || e.button || !e.isPrimary || over) return
    owner = e
    canvas.setPointerCapture(e.pointerId)
    tell(1, e)
  })
  for (const name of ['pointerup', 'pointercancel', 'lostpointercapture']) canvas.addEventListener(name, letGo)
  addEventListener('blur', letGo)
  document.addEventListener('visibilitychange', letGo)
  canvas.addEventListener('touchmove', e => { if (!over && e.touches.length === 1 && squid.holds()) e.preventDefault() }, { passive: false })
  canvas.addEventListener('contextmenu', e => { if (!over && squid.holds()) e.preventDefault() })
  button.addEventListener('click', () => { if (!over) squid.startle() })
  canvas.addEventListener('webglcontextlost', giveUp)
  // Whoever asks for less motion gets the still at once. For more, load the page again.
  less.addEventListener('change', () => { if (less.matches) giveUp() })
  new IntersectionObserver(all => { seen = all.at(-1).isIntersecting; ask() }).observe(canvas)
} catch (e) {
  giveUp()
  if (e) console.warn(e)
}
