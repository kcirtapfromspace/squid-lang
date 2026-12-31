// The one script of this site. A browser lets nothing but JavaScript start WebAssembly, or speak to the graphics card.
// So this carries messages and decides nothing: Squid (site/src/water.sq) is told the time and where the pointer is, and
// answers with the calls to make. Without it, or without WebGL 2, the page shows the film.
import load from './water.js'

const hero = document.querySelector('.hero'), scene = hero.querySelector('.scene'), film = scene.querySelector('noscript')
const canvas = document.createElement('canvas'), text = new TextDecoder()
const giveUp = () => {
  canvas.remove()
  hero.classList.remove('alive')
  if (film.isConnected) film.replaceWith(document.createRange().createContextualFragment(film.textContent))
}

try {
  if (matchMedia('(prefers-reduced-motion:reduce)').matches) throw 0
  const gl = canvas.getContext('webgl2', { alpha: false, antialias: false, depth: false, powerPreference: 'high-performance', failIfMajorPerformanceCaveat: true })
  const squid = await load(), made = []
  const run = bytes => {
    const from = bytes.byteOffset + 4 + new DataView(bytes.buffer, bytes.byteOffset).getUint32(0, true)
    const real = a => a?.m ? made[a.m] : a?.b ? new Uint8Array(bytes.buffer, from + a.b[0], a.b[1]) : a?.w ? new Uint16Array(bytes.buffer, from + a.w[0], a.w[1] / 2) : a
    for (const [name, to, ...args] of JSON.parse(text.decode(new Uint8Array(bytes.buffer, bytes.byteOffset + 4, from - bytes.byteOffset - 4)))) {
      if (name === 'size') [canvas.width, canvas.height] = args
      else if (name === 'stop') throw Error('too slow for live water')
      else {
        const answer = gl[name](...args.map(real))
        if (to > 0) made[to] = answer
        if (to < 0 && answer != -to) throw Error(name)
      }
    }
  }
  let seen = true, asked = 0, broken = false
  const next = now => {
    asked = 0
    if (broken) return
    try { run(squid.frame(now, canvas.clientWidth, canvas.clientHeight, devicePixelRatio)) } catch (e) { broken = true; giveUp(); throw e }
    ask()
  }
  const ask = () => { if (seen && !asked && !broken) asked = requestAnimationFrame(next) }
  const tell = (kind, e) => {
    const box = canvas.getBoundingClientRect()
    if (e.isPrimary && !broken) squid.point(kind, e.clientX - box.x, e.clientY - box.y)
  }

  canvas.tabIndex = 0
  canvas.setAttribute('role', 'img')
  canvas.setAttribute('aria-label', 'Clear water with a squid in it. Stir it, click for a splash, hold to lift water out. The squid follows the pointer; press Enter to startle it.')
  film.before(canvas)
  run(squid.frame(performance.now(), canvas.clientWidth, canvas.clientHeight, devicePixelRatio))
  hero.classList.add('alive')

  hero.addEventListener('pointermove', e => tell(0, e))
  hero.addEventListener('pointerleave', e => tell(3, e))
  canvas.addEventListener('pointerdown', e => { if (!e.button) { canvas.setPointerCapture(e.pointerId); tell(1, e) } })
  for (const name of ['pointerup', 'pointercancel']) canvas.addEventListener(name, e => tell(e.pointerType === 'mouse' ? 2 : 3, e))
  canvas.addEventListener('touchmove', e => { if (squid.holds()) e.preventDefault() }, { passive: false })
  canvas.addEventListener('contextmenu', e => { if (squid.holds()) e.preventDefault() })
  canvas.addEventListener('keydown', e => { if (e.key === 'Enter') squid.startle() })
  canvas.addEventListener('webglcontextlost', () => { broken = true; giveUp() })
  new IntersectionObserver(all => { seen = all.at(-1).isIntersecting; ask() }).observe(canvas)
} catch (e) {
  giveUp()
  if (e) console.warn(e)
}
