// "A copy is a copy" on the tour: tells Squid (site/src/colony.sq) which cell somebody presses, and shows what it did. If it cannot run,
// there is the film.
const place = document.querySelector('.division'), said = place.querySelector('.ran'), [toA, toB, join] = place.querySelectorAll('button')
const canvas = document.createElement('canvas'), less = matchMedia('(prefers-reduced-motion:reduce)')
canvas.ariaHidden = 'true'

const giveUp = () => {
  canvas.remove()
  place.classList.remove('alive')
  for (const n of place.querySelectorAll('noscript')) n.replaceWith(document.createRange().createContextualFragment(n.textContent))
}

const start = async () => {
  try {
    if (less.matches) throw 0
    const { card, play } = await import('./gl.js'), gl = card(canvas, { alpha: true })
    if (!gl) throw 0
    const squid = await (await import('./colony.js')).default()
    if (less.matches) throw 0
    place.prepend(canvas)
    const live = play(canvas, gl, squid, giveUp), { signal } = live
    const show = () => {
      said.innerHTML = squid.ran()
      place.classList.toggle('apart', squid.divided())
      join.disabled = !squid.divided()
    }
    const at = (e, tell) => {
      const box = canvas.getBoundingClientRect()
      return tell(e.clientX - box.x, e.clientY - box.y)
    }
    canvas.addEventListener('pointermove', e => at(e, (x, y) => squid.point(true, x, y)), { signal })
    for (const name of ['pointerleave', 'pointercancel']) canvas.addEventListener(name, () => squid.point(false, 0, 0), { signal })
    canvas.addEventListener('click', e => { if (at(e, squid.press)) show() }, { signal })
    toA.addEventListener('click', () => { squid.some(false); show() }, { signal })
    toB.addEventListener('click', () => { squid.some(true); show() }, { signal })
    join.addEventListener('click', () => { squid.join(); show() }, { signal })
    less.addEventListener('change', () => { if (less.matches) live.stop() }, { signal })
    show()
    place.classList.add('alive')
  } catch (e) {
    giveUp()
    if (e) console.warn(e)
  }
}
new IntersectionObserver((all, me) => {
  if (!all.some(x => x.isIntersecting)) return
  me.disconnect()
  start()
}, { rootMargin: '300px' }).observe(place)
