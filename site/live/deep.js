// Starts the live shoal at the bottom of the front page (site/src/deep.sq) for those who come that far. Until then, and if it cannot run,
// there is the drawn one.
const place = document.querySelector('.deep'), still = place.querySelector('noscript'), less = matchMedia('(prefers-reduced-motion:reduce)')
const canvas = document.createElement('canvas')
canvas.className = 'shoal'
canvas.ariaHidden = 'true'

const giveUp = () => {
  canvas.remove()
  place.classList.remove('alive')
  if (still.isConnected) still.replaceWith(document.createRange().createContextualFragment(still.textContent))
}

const start = async () => {
  if (less.matches) return giveUp()
  try {
    const { card, play, follow } = await import('./gl.js'), gl = card(canvas, { antialias: true })
    if (!gl) throw 0
    const squid = await (await import('./shoal.js')).default()
    still.before(canvas)
    const live = play(canvas, gl, squid, giveUp)
    place.classList.add('alive')
    follow(canvas, place, canvas, squid, live)
    less.addEventListener('change', () => { if (less.matches) live.stop() })
  } catch (e) {
    giveUp()
    if (e) console.warn(e)
  }
}
new IntersectionObserver((all, me) => {
  if (!all.some(x => x.isIntersecting)) return
  me.disconnect()
  start()
}, { rootMargin: '700px' }).observe(place)
