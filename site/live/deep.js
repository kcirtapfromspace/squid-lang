// Starts the live shoal at the bottom of the front page (site/src/shoal.sq) for those who come that far. If it cannot run, there is the
// drawn one.
const place = document.querySelector('.deep'), flash = place.querySelector('.startle'), canvas = document.createElement('canvas'), less = matchMedia('(prefers-reduced-motion:reduce)')
canvas.className = 'shoal'
canvas.ariaHidden = 'true'

const giveUp = () => {
  canvas.remove()
  place.classList.remove('alive')
  for (const n of place.querySelectorAll('noscript')) n.replaceWith(document.createRange().createContextualFragment(n.textContent))
}

const start = async () => {
  try {
    if (less.matches) throw 0
    const { card, play, follow } = await import('./gl.js'), gl = card(canvas, { antialias: true })
    if (!gl) throw 0
    const squid = await (await import('./shoal.js')).default()
    if (less.matches) throw 0
    place.prepend(canvas)
    const live = play(canvas, gl, squid, giveUp), { signal } = live
    place.classList.add('alive')
    follow(canvas, place, canvas, squid, live)
    flash.addEventListener('click', () => squid.flash(), { signal })
    less.addEventListener('change', () => { if (less.matches) live.stop() }, { signal })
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
